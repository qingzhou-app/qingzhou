import XCTest
import QingzhouCore
import QingzhouSubscription
import QingzhouLogging
@testable import QingzhouApp

/// App 内更新提醒的网络解析层（GitHub Releases）+ AppState 开关与状态集成测试。
/// 纯版本比较逻辑在 QingzhouCoreTests/UpdateCheckerTests 里。
final class UpdateServiceTests: XCTestCase {

    // MARK: - GitHub Releases 响应解析

    func testParsesTagReleaseNotesAndHTMLURL() {
        let json = """
        {
          "tag_name": "v1.4.0",
          "name": "v1.4.0",
          "body": "修复若干问题并优化性能。",
          "html_url": "https://github.com/qingzhou-app/qingzhou/releases/tag/v1.4.0",
          "draft": false,
          "prerelease": false
        }
        """
        let info = GitHubReleaseUpdateFetcher.parse(Data(json.utf8))
        XCTAssertEqual(info?.version, "1.4.0")
        XCTAssertEqual(info?.releaseNotes, "修复若干问题并优化性能。")
        XCTAssertEqual(
            info?.releaseURL,
            URL(string: "https://github.com/qingzhou-app/qingzhou/releases/tag/v1.4.0")
        )
    }

    func testSkipsDraftAndPrerelease() {
        let draft = #"{"tag_name":"v1.5.0","draft":true,"prerelease":false}"#
        let pre = #"{"tag_name":"v1.5.0-beta.1","draft":false,"prerelease":true}"#
        XCTAssertNil(GitHubReleaseUpdateFetcher.parse(Data(draft.utf8)))
        XCTAssertNil(GitHubReleaseUpdateFetcher.parse(Data(pre.utf8)))
    }

    func testRejectsNonHTTPSURLAndTrimsEmptyBody() {
        let json = """
        {
          "tag_name": "v2.0.0",
          "body": "   \\n  ",
          "html_url": "http://insecure.example.com/release",
          "draft": false,
          "prerelease": false
        }
        """
        let info = GitHubReleaseUpdateFetcher.parse(Data(json.utf8))
        XCTAssertEqual(info?.version, "2.0.0")
        XCTAssertNil(info?.releaseNotes)
        XCTAssertNil(info?.releaseURL)
    }

    func testTruncatesVeryLongReleaseBodyForAlertReadability() {
        let longBody = String(repeating: "修复更新说明。", count: 200)
        let json = """
        {
          "tag_name": "v2.1.0",
          "body": "\(longBody)",
          "html_url": "https://github.com/qingzhou-app/qingzhou/releases/tag/v2.1.0",
          "draft": false,
          "prerelease": false
        }
        """
        let info = GitHubReleaseUpdateFetcher.parse(Data(json.utf8))
        XCTAssertNotNil(info?.releaseNotes)
        XCTAssertLessThanOrEqual(info?.releaseNotes?.count ?? 9999, 601)
        XCTAssertTrue(info?.releaseNotes?.hasSuffix("…") == true)
    }

    func testMalformedJSONOrNonNumericTagReturnsNil() {
        XCTAssertNil(GitHubReleaseUpdateFetcher.parse(Data("not json".utf8)))
        XCTAssertNil(GitHubReleaseUpdateFetcher.parse(Data()))
        XCTAssertNil(GitHubReleaseUpdateFetcher.parse(Data(#"{"tag_name":"nightly"}"#.utf8)))
    }

    // MARK: - GitHubReleaseUpdateFetcher 网络调用

    func testFetcherRequestsDefaultGitHubLatestReleaseEndpointAndHandles404AsNil() async throws {
        final class RecordingHTTPClient: HTTPClient, @unchecked Sendable {
            private let lock = NSLock()
            private(set) var lastURL: URL?
            private(set) var lastUA: String?
            var response: Result<Data, Error> = .success(Data())

            func get(_ url: URL) async throws -> (Data, [String: String]) {
                try await get(url, userAgent: "")
            }

            func get(_ url: URL, userAgent: String) async throws -> (Data, [String: String]) {
                let res: Result<Data, Error> = lock.withLock {
                    lastURL = url
                    lastUA = userAgent
                    return response
                }
                return (try res.get(), [:])
            }
        }

        let client = RecordingHTTPClient()
        client.response = .success(Data(#"{"tag_name":"v2.1.0","html_url":"https://github.com/qingzhou-app/qingzhou/releases/tag/v2.1.0"}"#.utf8))
        let fetcher = GitHubReleaseUpdateFetcher(client: client)
        let info = try await fetcher.fetchLatest()
        XCTAssertEqual(info?.version, "2.1.0")
        XCTAssertEqual(client.lastURL, GitHubReleaseUpdateFetcher.defaultEndpoint)
        XCTAssertEqual(client.lastUA, GitHubReleaseUpdateFetcher.userAgent)

        // 仓库尚未发布正式 Release（HTTP 404）→ 返回 nil，不当作报错
        client.response = .failure(SubscriptionRefreshError.httpStatus(404))
        let noRelease = try await fetcher.fetchLatest()
        XCTAssertNil(noRelease)
    }

    // MARK: - 假查询器（AppState 集成用）

    final class StubLookup: AppUpdateLookup, @unchecked Sendable {
        private let lock = NSLock()
        var result: Result<AppReleaseInfo?, Error>
        private(set) var callCount = 0

        init(info: AppReleaseInfo?) {
            self.result = .success(info)
        }

        init(error: Error) {
            self.result = .failure(error)
        }

        func fetchLatest() async throws -> AppReleaseInfo? {
            let r: Result<AppReleaseInfo?, Error> = lock.withLock {
                callCount += 1
                return result
            }
            return try r.get()
        }
    }

    @MainActor
    private func makeState(lookup: any AppUpdateLookup) -> AppState {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("update-test-\(UUID().uuidString)", isDirectory: true)
        return AppState(
            logger: Logger(capacity: 100, minimumLevel: .debug),
            persistence: Persistence(directory: tmp),
            updateFetcher: lookup
        )
    }

    // MARK: - AppState.checkForAppUpdate（自动开关 + 手动检查）

    @MainActor
    func testAutoCheckSetsAvailableUpdateWhenEnabledByDefault() async {
        let lookup = StubLookup(info: AppReleaseInfo(
            version: "1.5.0",
            releaseNotes: "新增更新提醒。",
            releaseURL: URL(string: "https://github.com/qingzhou-app/qingzhou/releases/tag/v1.5.0")
        ))
        let state = makeState(lookup: lookup)
        XCTAssertTrue(state.settings.autoCheckUpdates)

        await state.checkForAppUpdate(currentVersion: "1.0.0")
        XCTAssertEqual(lookup.callCount, 1)
        XCTAssertEqual(state.availableUpdate?.version, "1.5.0")
        XCTAssertEqual(state.availableUpdate?.releaseNotes, "新增更新提醒。")
        XCTAssertEqual(
            state.availableUpdate?.releaseURL,
            URL(string: "https://github.com/qingzhou-app/qingzhou/releases/tag/v1.5.0")
        )
        XCTAssertEqual(state.updateCheckStatus, .updateAvailable(version: "1.5.0"))
    }

    /// 关闭「自动检查更新」开关后，自动检查绝不发起网络请求。
    @MainActor
    func testAutoCheckSkippedWhenSettingDisabled() async {
        let lookup = StubLookup(info: AppReleaseInfo(version: "1.5.0"))
        let state = makeState(lookup: lookup)
        state.settings.autoCheckUpdates = false

        await state.checkForAppUpdate(currentVersion: "1.0.0")
        XCTAssertEqual(lookup.callCount, 0)
        XCTAssertNil(state.availableUpdate)
    }

    /// 即使关闭了自动检查开关，用户在设置页点「检查更新」（manual: true）仍可立即检查，且不因曾忽略而静默吞掉。
    @MainActor
    func testManualCheckWorksWhenAutoCheckDisabledAndBypassesIgnoredVersion() async {
        let lookup = StubLookup(info: AppReleaseInfo(version: "1.5.0"))
        let state = makeState(lookup: lookup)
        state.settings.autoCheckUpdates = false
        state.settings.ignoredUpdateVersion = "1.5.0"

        await state.checkForAppUpdate(currentVersion: "1.0.0", manual: true)
        XCTAssertEqual(lookup.callCount, 1)
        XCTAssertEqual(state.availableUpdate?.version, "1.5.0")
        XCTAssertEqual(state.updateCheckStatus, .updateAvailable(version: "1.5.0"))
    }

    /// 手动检查已是最新时，设置 .upToDate 状态供设置页反馈；无结果（nil）同样视为已是最新。
    @MainActor
    func testManualCheckReportsUpToDateWhenCurrentOrNoRelease() async {
        let state = makeState(lookup: StubLookup(info: AppReleaseInfo(version: "1.0.0")))
        await state.checkForAppUpdate(currentVersion: "1.0.0", manual: true)
        XCTAssertNil(state.availableUpdate)
        if case .upToDate = state.updateCheckStatus {
            // expected
        } else {
            XCTFail("Expected .upToDate for equal version, got \(state.updateCheckStatus)")
        }

        let noReleaseState = makeState(lookup: StubLookup(info: nil))
        await noReleaseState.checkForAppUpdate(currentVersion: "1.0.0", manual: true)
        XCTAssertNil(noReleaseState.availableUpdate)
        if case .upToDate = noReleaseState.updateCheckStatus {
            // expected
        } else {
            XCTFail("Expected .upToDate for nil release, got \(noReleaseState.updateCheckStatus)")
        }
    }

    /// 自动检查失败保持静默；手动检查失败报告 .failed 供设置页提示。
    @MainActor
    func testFailureIsSilentOnAutoAndReportedOnManual() async {
        let lookup = StubLookup(error: URLError(.notConnectedToInternet))
        let state = makeState(lookup: lookup)

        await state.checkForAppUpdate(currentVersion: "1.0.0", manual: false)
        XCTAssertNil(state.availableUpdate)
        XCTAssertEqual(state.updateCheckStatus, .idle)

        await state.checkForAppUpdate(currentVersion: "1.0.0", manual: true)
        XCTAssertNil(state.availableUpdate)
        if case .failed(let msg) = state.updateCheckStatus {
            XCTAssertFalse(msg.isEmpty)
        } else {
            XCTFail("Expected .failed, got \(state.updateCheckStatus)")
        }
    }

    @MainActor
    func testAutoCheckRespectsIgnoredVersionAndPromptsOnNewer() async {
        let lookup = StubLookup(info: AppReleaseInfo(version: "1.5.0"))
        let state = makeState(lookup: lookup)
        state.settings.ignoredUpdateVersion = "1.5.0"

        await state.checkForAppUpdate(currentVersion: "1.0.0")
        XCTAssertNil(state.availableUpdate)

        // 新会话出现更高版本 → 再次提示
        let state2 = makeState(lookup: StubLookup(info: AppReleaseInfo(version: "1.6.0")))
        state2.settings.ignoredUpdateVersion = "1.5.0"
        await state2.checkForAppUpdate(currentVersion: "1.0.0")
        XCTAssertEqual(state2.availableUpdate?.version, "1.6.0")
    }

    @MainActor
    func testIgnorePersistsAndDismissDoesNotRecordIgnore() async {
        let state = makeState(lookup: StubLookup(info: AppReleaseInfo(version: "1.5.0")))
        await state.checkForAppUpdate(currentVersion: "1.0.0")
        XCTAssertNotNil(state.availableUpdate)
        state.dismissUpdate()
        XCTAssertNil(state.availableUpdate)
        XCTAssertEqual(state.settings.ignoredUpdateVersion, "")

        await state.checkForAppUpdate(currentVersion: "1.0.0", manual: true)
        state.ignoreUpdate("1.5.0")
        XCTAssertNil(state.availableUpdate)
        XCTAssertEqual(state.settings.ignoredUpdateVersion, "1.5.0")
    }

    @MainActor
    func testDisablingAutoCheckClearsPendingAvailableUpdate() async {
        let state = makeState(lookup: StubLookup(info: AppReleaseInfo(version: "1.5.0")))
        await state.checkForAppUpdate(currentVersion: "1.0.0")
        XCTAssertNotNil(state.availableUpdate)

        state.settings.autoCheckUpdates = false
        XCTAssertNil(state.availableUpdate)
    }

    /// 自动检查在同一会话内成功一次后，不再重复发起请求（直到手动检查或重启）。
    @MainActor
    func testAutoCheckDeduplicatesAfterFirstSuccessfulCheckInSession() async {
        let lookup = StubLookup(info: AppReleaseInfo(version: "1.0.0"))
        let state = makeState(lookup: lookup)

        await state.checkForAppUpdate(currentVersion: "1.0.0")
        await state.checkForAppUpdate(currentVersion: "1.0.0")
        XCTAssertEqual(lookup.callCount, 1)
    }

    /// 挂起中的自动检查结束后，不能覆盖并发/后发的手动检查状态。
    @MainActor
    func testInFlightAutoCheckDoesNotClobberManualCheckStatus() async {
        final class ControlledLookup: AppUpdateLookup, @unchecked Sendable {
            private let lock = NSLock()
            private var callIndex = 0
            private var firstContinuation: CheckedContinuation<AppReleaseInfo?, Error>?
            private var firstEnteredContinuation: CheckedContinuation<Void, Never>?
            private var firstEntered = false

            func waitForFirstCall() async {
                let already = lock.withLock { firstEntered }
                if already { return }
                await withCheckedContinuation { cont in
                    let shouldResumeNow = lock.withLock { () -> Bool in
                        if firstEntered { return true }
                        firstEnteredContinuation = cont
                        return false
                    }
                    if shouldResumeNow { cont.resume() }
                }
            }

            func finishFirstCall(with result: Result<AppReleaseInfo?, Error>) {
                let cont = lock.withLock { () -> CheckedContinuation<AppReleaseInfo?, Error>? in
                    let c = firstContinuation
                    firstContinuation = nil
                    return c
                }
                cont?.resume(with: result)
            }

            func fetchLatest() async throws -> AppReleaseInfo? {
                let idx = lock.withLock { () -> Int in
                    callIndex += 1
                    return callIndex
                }
                if idx == 1 {
                    return try await withCheckedThrowingContinuation { cont in
                        let enteredCont = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                            firstContinuation = cont
                            firstEntered = true
                            let c = firstEnteredContinuation
                            firstEnteredContinuation = nil
                            return c
                        }
                        enteredCont?.resume()
                    }
                }
                // 第二次调用（手动检查）立刻返回已是最新
                return AppReleaseInfo(version: "1.0.0")
            }
        }

        let lookup = ControlledLookup()
        let state = makeState(lookup: lookup)

        let autoTask = Task { await state.checkForAppUpdate(currentVersion: "1.0.0", manual: false) }
        await lookup.waitForFirstCall()

        // 自动检查仍在途时，用户主动触发手动检查并得到 .upToDate
        await state.checkForAppUpdate(currentVersion: "1.0.0", manual: true)
        guard case .upToDate = state.updateCheckStatus else {
            return XCTFail("Expected .upToDate after manual check, got \(state.updateCheckStatus)")
        }

        // 在途自动检查随后失败返回，不得把手动检查结果覆写回 .idle
        lookup.finishFirstCall(with: .failure(URLError(.timedOut)))
        await autoTask.value

        if case .upToDate = state.updateCheckStatus {
            // expected
        } else {
            XCTFail("Auto check clobbered manual status: \(state.updateCheckStatus)")
        }
    }

    /// 自动检查在途期间用户关闭开关，响应返回后不得再弹出更新提醒，也不应标记本会话已完成自动检查。
    @MainActor
    func testInFlightAutoCheckAbortsWhenAutoCheckDisabledMidFlight() async {
        final class SuspendableLookup: AppUpdateLookup, @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<AppReleaseInfo?, Error>?
            private var enteredContinuation: CheckedContinuation<Void, Never>?
            private var entered = false

            func waitUntilEntered() async {
                let already = lock.withLock { entered }
                if already { return }
                await withCheckedContinuation { cont in
                    let shouldResumeNow = lock.withLock { () -> Bool in
                        if entered { return true }
                        enteredContinuation = cont
                        return false
                    }
                    if shouldResumeNow { cont.resume() }
                }
            }

            func resume(with info: AppReleaseInfo?) {
                let cont = lock.withLock { () -> CheckedContinuation<AppReleaseInfo?, Error>? in
                    let c = continuation
                    continuation = nil
                    return c
                }
                cont?.resume(returning: info)
            }

            func fetchLatest() async throws -> AppReleaseInfo? {
                try await withCheckedThrowingContinuation { cont in
                    let enteredCont = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                        continuation = cont
                        entered = true
                        let c = enteredContinuation
                        enteredContinuation = nil
                        return c
                    }
                    enteredCont?.resume()
                }
            }
        }

        let lookup = SuspendableLookup()
        let state = makeState(lookup: lookup)

        let autoTask = Task { await state.checkForAppUpdate(currentVersion: "1.0.0", manual: false) }
        await lookup.waitUntilEntered()

        state.settings.autoCheckUpdates = false
        lookup.resume(with: AppReleaseInfo(version: "2.0.0"))
        await autoTask.value

        XCTAssertNil(state.availableUpdate, "关闭自动检查开关后，在途响应不得再弹出更新提示")
        XCTAssertFalse(state.hasCompletedAutoUpdateCheck)
    }
}
