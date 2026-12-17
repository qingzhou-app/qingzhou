import Foundation
import QingzhouCore
import QingzhouLogging
#if canImport(MetricKit)
import MetricKit
#endif

/// 跨进程崩溃与异常采集器（Apple 原生 `MetricKit`）。
///
/// 收到的 `MXDiagnosticPayload`（含 `MXCrashDiagnostic` / Jetsam / CPU 异常 / 卡死快照）
/// 脱敏后落盘到 App Group `diagnostics/`，仅保留最近 5 份，排除整机备份。
public final class MetricKitDiagnostics: NSObject, @unchecked Sendable {
    public static let shared = MetricKitDiagnostics()
    private static let maxStoredPayloads = 5
    private var started = false
    private let lock = NSLock()

    private override init() {
        super.init()
    }

    public func start() {
        // 单元测试宿主内不注册系统 MetricKit 订阅器
        guard NSClassFromString("XCTestCase") == nil else { return }
        lock.lock()
        let shouldStart = !started
        started = true
        lock.unlock()
        guard shouldStart else { return }
        #if canImport(MetricKit)
        MXMetricManager.shared.add(self)
        #endif
    }

    /// 脱敏并落盘单份诊断 JSON（供 MetricKit 回调与单元测试共用）。
    @discardableResult
    public static func storeDiagnosticJSON(
        _ rawJSON: String,
        in directory: URL? = AppGroupStorage.diagnosticsDirectoryURL,
        now: Date = Date()
    ) -> URL? {
        guard let dir = directory else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        AppGroupStorage.excludeFromBackup(dir)
        let redacted = LogSanitizer.redact(DiagnosticBundleBuilder.redactJSONSecrets(rawJSON))
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let fileURL = dir.appendingPathComponent("metrickit-\(formatter.string(from: now)).json")
        guard let data = redacted.data(using: .utf8) else { return nil }
        #if os(iOS)
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: fileURL, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        #endif
        AppGroupStorage.excludeFromBackup(fileURL)
        pruneOldDiagnostics(in: dir)
        return FileManager.default.fileExists(atPath: fileURL.path) ? fileURL : nil
    }

    /// 读取最近 N 份 MetricKit 脱敏诊断摘要（按文件名降序）。
    public static func loadRecentSummaries(
        limit: Int = 3,
        from directory: URL? = AppGroupStorage.diagnosticsDirectoryURL
    ) -> [String] {
        guard let dir = directory,
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
            return []
        }
        let sorted = names
            .filter { $0.hasPrefix("metrickit-") && $0.hasSuffix(".json") }
            .sorted(by: >)
            .prefix(max(0, limit))
        return sorted.compactMap { name in
            let url = dir.appendingPathComponent(name)
            guard let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty else { return nil }
            let clipped = text.count > 8192 ? String(text.prefix(8192)) + "\n...(truncated)" : text
            return "--- \(name) ---\n\(clipped)"
        }
    }

    private static func pruneOldDiagnostics(in dir: URL) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        let sorted = names
            .filter { $0.hasPrefix("metrickit-") && $0.hasSuffix(".json") }
            .sorted(by: >)
        guard sorted.count > maxStoredPayloads else { return }
        for stale in sorted.dropFirst(maxStoredPayloads) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(stale))
        }
    }
}

#if canImport(MetricKit)
extension MetricKitDiagnostics: MXMetricManagerSubscriber {
    public func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            let data = payload.jsonRepresentation()
            if let text = String(data: data, encoding: .utf8) {
                Self.storeDiagnosticJSON(text)
            }
        }
    }
}
#endif

/// 一键完整诊断包组装器：聚合主 App 历史日志 + 隧道扩展日志 + `lastDisconnectError` +
/// `TunnelMemoryStats` + 脱敏生效 xray 配置 + 最近 3 份 MetricKit 崩溃摘要。
public enum DiagnosticBundleBuilder {
    private static let sensitiveJSONKeys: Set<String> = [
        "password", "pass", "auth", "id", "privatekey", "secretkey",
        "presharedkey", "shortid", "publickey", "serverpassword",
        "token", "secret", "key", "username", "user", "obfspassword", "email",
    ]

    /// 脱敏任意 JSON 字符串中的敏感字段（不依赖 XrayConfig，保持 QingzhouApp 模块边界纯净）。
    public static func redactJSONSecrets(_ jsonString: String) -> String {
        guard let data = jsonString.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) else {
            return LogSanitizer.redact(jsonString)
        }
        let clean = redactJSONValue(raw)
        guard JSONSerialization.isValidJSONObject(clean),
              let outData = try? JSONSerialization.data(withJSONObject: clean, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: outData, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    private static func redactJSONValue(_ value: Any) -> Any {
        if let dict = value as? [String: Any] {
            var out: [String: Any] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict {
                if sensitiveJSONKeys.contains(k.lowercased()), !(v is [Any]), !(v is [String: Any]) {
                    out[k] = "<redacted>"
                } else {
                    out[k] = redactJSONValue(v)
                }
            }
            return out
        }
        if let arr = value as? [Any] {
            return arr.map { redactJSONValue($0) }
        }
        if let s = value as? String {
            return LogSanitizer.redact(s)
        }
        return value
    }

    public static func suggestedFileName(now: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return "Qingzhou-diagnostics-\(f.string(from: now)).txt"
    }

    /// 采集当前运行态并生成完整脱敏诊断文本。
    @MainActor
    public static func collectAndRender(state: AppState) async -> String {
        state.logger.flushFileSink()
        let appLogs = state.logger.snapshot()
        let memoryStats = state.tunnelMemory
        let disconnectError = await state.tunnelManager.lastDisconnectError()
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let appVersion = "\(v) (\(b))"

        let diskArtifacts = await Task.detached(priority: .utility) { () -> (
            tunnelLog: String?,
            persistedAppLog: String?,
            redactedConfig: String?,
            metricKit: [String]
        ) in
            let logsDir = AppGroupStorage.logsDirectoryURL
            let tunnelLog = Self.readRollingLog(named: "tunnel.log", in: logsDir)
            let persistedAppLog = Self.readRollingLog(named: "app.log", in: logsDir)
            var redactedConfig: String?
            if let cfgURL = AppGroupStorage.containerURL?.appendingPathComponent("xray-config.json"),
               let rawCfg = try? String(contentsOf: cfgURL, encoding: .utf8), !rawCfg.isEmpty {
                redactedConfig = Self.redactJSONSecrets(rawCfg)
            }
            let metricKit = MetricKitDiagnostics.loadRecentSummaries(limit: 3)
            return (tunnelLog, persistedAppLog, redactedConfig, metricKit)
        }.value

        return render(
            appLogs: appLogs,
            persistedAppLog: diskArtifacts.persistedAppLog,
            tunnelLogText: diskArtifacts.tunnelLog,
            lastDisconnectError: disconnectError,
            memoryStats: memoryStats,
            redactedXrayConfig: diskArtifacts.redactedConfig,
            metricKitSummaries: diskArtifacts.metricKit,
            appVersion: appVersion
        )
    }

    /// 纯文本渲染（无 IO，供单测直接验证脱敏与完整段结构）。
    public static func render(
        appLogs: [LogEntry],
        persistedAppLog: String? = nil,
        tunnelLogText: String?,
        lastDisconnectError: String?,
        memoryStats: TunnelMemoryStats?,
        redactedXrayConfig: String?,
        metricKitSummaries: [String],
        appVersion: String,
        generatedAt: Date = Date()
    ) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var sections: [String] = []

        #if os(macOS)
        let platform = "macOS"
        #else
        let platform = "iOS"
        #endif
        sections.append("""
        === Qingzhou Diagnostic Bundle ===
        GeneratedAt: \(iso.string(from: generatedAt))
        Platform: \(platform)
        AppVersion: \(appVersion)
        LastDisconnectError: \(LogSanitizer.redact(lastDisconnectError ?? "none"))
        """)

        if let mem = memoryStats {
            sections.append("""
            === Tunnel Memory Stats ===
            Footprint: \(ByteFormatter.format(mem.footprintBytes))
            SessionPeak: \(ByteFormatter.format(mem.sessionPeakBytes))
            AllTimePeak: \(ByteFormatter.format(mem.allTimePeakBytes))
            Limit: \(mem.limitBytes > 0 ? ByteFormatter.format(mem.limitBytes) : "unbounded")
            WarningCount: \(mem.warningCount)
            SampledAt: \(iso.string(from: mem.sampledAt))
            Error: \(LogSanitizer.redact(mem.error ?? "none"))
            """)
        } else {
            sections.append("=== Tunnel Memory Stats ===\n(no memory snapshot)")
        }

        if let cfg = redactedXrayConfig, !cfg.isEmpty {
            sections.append("=== Redacted Active Xray Config ===\n\(redactJSONSecrets(cfg))")
        } else {
            sections.append("=== Redacted Active Xray Config ===\n(none)")
        }

        if !metricKitSummaries.isEmpty {
            sections.append("=== MetricKit Diagnostics (Recent \(metricKitSummaries.count)) ===\n"
                + metricKitSummaries.map { LogSanitizer.redact($0) }.joined(separator: "\n\n"))
        } else {
            sections.append("=== MetricKit Diagnostics ===\n(no crash/diagnostic payloads recorded)")
        }

        if let tunnelLog = tunnelLogText, !tunnelLog.isEmpty {
            sections.append("=== Tunnel Extension Logs ===\n\(LogSanitizer.redact(tunnelLog))")
        } else {
            sections.append("=== Tunnel Extension Logs ===\n(no tunnel file logs yet)")
        }

        let renderedAppLogs: String
        if !appLogs.isEmpty {
            renderedAppLogs = appLogs
                .map { "\(iso.string(from: $0.timestamp)) [\($0.level.rawValue)] [\($0.category)] \(LogSanitizer.redact($0.message))" }
                .joined(separator: "\n")
        } else if let disk = persistedAppLog, !disk.isEmpty {
            renderedAppLogs = LogSanitizer.redact(disk)
        } else {
            renderedAppLogs = "(empty)"
        }
        sections.append("=== Main App Logs (\(appLogs.count) in-memory entries) ===\n\(renderedAppLogs)")

        return sections.joined(separator: "\n\n") + "\n"
    }

    private static func readRollingLog(named fileName: String, in dir: URL?) -> String? {
        guard let dir else { return nil }
        let currentURL = dir.appendingPathComponent(fileName)
        let prevURL = dir.appendingPathComponent(fileName + ".prev")
        var parts: [String] = []
        if let prev = try? String(contentsOf: prevURL, encoding: .utf8), !prev.isEmpty {
            parts.append(tailText(prev, maxBytes: 128 * 1024))
        }
        if let curr = try? String(contentsOf: currentURL, encoding: .utf8), !curr.isEmpty {
            parts.append(tailText(curr, maxBytes: 256 * 1024))
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    private static func tailText(_ text: String, maxBytes: Int) -> String {
        guard text.utf8.count > maxBytes else { return text }
        let suffix = String(text.suffix(maxBytes / 2))
        return "...(earlier lines truncated)\n" + suffix
    }
}
