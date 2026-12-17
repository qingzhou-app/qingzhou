import Foundation
import QingzhouCore
import QingzhouSubscription
import QingzhouLogging

/// 查询远端最新正式版本的抽象 —— 便于单测注入假实现，跳过真实出网。
public protocol AppUpdateLookup: Sendable {
    /// 尚未发布任何正式 Release（如 GitHub 返回 404 或仅草稿/预发布）→ 返回 nil；
    /// 网络 / 接口异常 → 抛出错误（自动检查静默吞掉，手动检查展示错误提示）。
    func fetchLatest() async throws -> AppReleaseInfo?
}

/// 设置页「检查更新」的实时状态反馈。
public enum AppUpdateCheckStatus: Equatable, Sendable {
    case idle
    case checking
    case upToDate(checkedAt: Date)
    case updateAvailable(version: String)
    case failed(String)
}

/// 通过 GitHub Releases API 查询最新正式版本（无需自建服务端与鉴权）：
/// `https://api.github.com/repos/qingzhou-app/qingzhou/releases/latest`
///
/// 复用 `QingzhouSubscription` 的 `HTTPClient` 抽象（自带合理超时）。
public struct GitHubReleaseUpdateFetcher: AppUpdateLookup {
    public static let defaultRepo = "qingzhou-app/qingzhou"
    public static let defaultEndpoint = URL(
        string: "https://api.github.com/repos/qingzhou-app/qingzhou/releases/latest"
    )!
    public static let userAgent = "Qingzhou/1.0"
    static let maxReleaseNotesLength = 600

    private let client: HTTPClient
    private let endpoint: URL
    private let logger: Logger?

    public init(
        client: HTTPClient = URLSessionHTTPClient(),
        endpoint: URL = GitHubReleaseUpdateFetcher.defaultEndpoint,
        logger: Logger? = nil
    ) {
        self.client = client
        self.endpoint = endpoint
        self.logger = logger
    }

    public func fetchLatest() async throws -> AppReleaseInfo? {
        do {
            let (data, _) = try await client.get(endpoint, userAgent: Self.userAgent)
            return Self.parse(data)
        } catch SubscriptionRefreshError.httpStatus(404) {
            // 仓库尚无已发布的非草稿/非预发布 Release → 正常空态，不视为报错。
            logger?.info("GitHub release check: no published latest release (HTTP 404)", category: "app")
            return nil
        } catch {
            logger?.info("GitHub release check failed: \(error)", category: "app")
            throw error
        }
    }

    /// 解析 GitHub `/releases/latest` 响应 JSON。
    /// 过滤 `draft` / `prerelease`、校验 HTTPS 链接并裁剪过长更新说明。
    static func parse(_ data: Data) -> AppReleaseInfo? {
        struct ReleaseResponse: Decodable {
            let tag_name: String?
            let body: String?
            let html_url: String?
            let draft: Bool?
            let prerelease: Bool?
        }
        guard let resp = try? JSONDecoder().decode(ReleaseResponse.self, from: data) else {
            return nil
        }
        if resp.draft == true || resp.prerelease == true {
            return nil
        }
        guard let rawTag = resp.tag_name else { return nil }
        let version = UpdateChecker.normalizeVersion(rawTag)
        guard !version.isEmpty, version.first?.isNumber == true else {
            return nil
        }

        let cleanedNotes: String? = {
            guard let rawBody = resp.body else { return nil }
            let trimmed = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if trimmed.count <= maxReleaseNotesLength {
                return trimmed
            }
            return String(trimmed.prefix(maxReleaseNotesLength)) + "…"
        }()

        let safeURL: URL? = {
            guard let rawURL = resp.html_url,
                  let url = URL(string: rawURL),
                  url.scheme?.lowercased() == "https" else {
                return nil
            }
            return url
        }()

        return AppReleaseInfo(
            version: version,
            releaseNotes: cleanedNotes,
            releaseURL: safeURL
        )
    }
}

extension AppState {
    /// 启动或手动触发检查 GitHub Releases 是否有新版本。
    /// - Parameters:
    ///   - currentVersion: 当前 App 版本，默认读 `Bundle.main` 的 `CFBundleShortVersionString`；测试可显式传入。
    ///   - manual: `false` 为后台自动检查（受 `settings.autoCheckUpdates` 与 `ignoredUpdateVersion` 约束、失败静默、同会话成功后不重复）；
    ///             `true` 为用户在设置页主动点击检查（不受自动开关与历史忽略限制，展示明确状态反馈）。
    public func checkForAppUpdate(
        currentVersion: String? = nil,
        manual: Bool = false
    ) async {
        if !manual {
            guard settings.autoCheckUpdates,
                  !hasCompletedAutoUpdateCheck,
                  !isAutoUpdateCheckInFlight,
                  updateCheckStatus != .checking else { return }
        } else {
            guard updateCheckStatus != .checking else { return }
            updateCheckTask?.cancel()
            updateCheckTask = nil
        }

        let current = currentVersion
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            ?? ""
        guard !current.isEmpty else { return }

        if manual {
            updateCheckStatus = .checking
        } else {
            isAutoUpdateCheckInFlight = true
        }
        defer {
            if !manual {
                isAutoUpdateCheckInFlight = false
            }
        }

        let info: AppReleaseInfo?
        do {
            info = try await updateFetcher.fetchLatest()
        } catch {
            if manual {
                updateCheckStatus = .failed(L("检查失败：无法连接 GitHub，请检查网络或先开启 VPN 后重试"))
            }
            return
        }

        if !manual {
            guard !Task.isCancelled, settings.autoCheckUpdates, updateCheckStatus != .checking else {
                return
            }
            hasCompletedAutoUpdateCheck = true
        }

        let ignored = manual ? "" : settings.ignoredUpdateVersion
        if let info,
           UpdateChecker.shouldPrompt(latest: info.version, current: current, ignored: ignored) {
            availableUpdate = AvailableUpdate(
                version: info.version,
                releaseNotes: info.releaseNotes,
                releaseURL: info.releaseURL
            )
            updateCheckStatus = .updateAvailable(version: info.version)
            logger.info("App update available from GitHub Releases: \(info.version) (current \(current))", category: "app")
        } else if manual {
            updateCheckStatus = .upToDate(checkedAt: Date())
        }
    }

    /// 安排一次后台静默自动更新检查（若设置已关闭或本会话已完成则直接跳过）。
    func scheduleAutoUpdateCheck(delaySeconds: Int) {
        guard settings.autoCheckUpdates, !hasCompletedAutoUpdateCheck else { return }
        updateCheckTask?.cancel()
        updateCheckTask = Task { @MainActor [weak self] in
            if delaySeconds > 0 {
                try? await Task.sleep(for: .seconds(delaySeconds))
            }
            guard !Task.isCancelled else { return }
            await self?.checkForAppUpdate(manual: false)
        }
    }

    /// 用户点「忽略此版本」：记下该版本号并收起提示。
    /// 同一版本不再提示；出了更新的版本（语义化比较更大）才会再弹。
    public func ignoreUpdate(_ version: String) {
        settings.ignoredUpdateVersion = UpdateChecker.normalizeVersion(version)
        persist()
        availableUpdate = nil
        logger.info("User ignored update \(version)", category: "app")
    }

    /// 用户点「稍后」/ 打开了下载页：仅收起本次提示，不记忽略 —— 下次启动仍会再查再提示。
    public func dismissUpdate() {
        availableUpdate = nil
    }
}
