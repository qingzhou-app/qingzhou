import Foundation
import QingzhouCore

/// 日志级别。`all` 仅作过滤用，不用于实际写入。
public enum LogLevel: String, Codable, Sendable, CaseIterable, Comparable {
    case all = "ALL"
    case debug = "DEBUG"
    case info = "INFO"
    case warn = "WARN"
    case error = "ERROR"

    private var rank: Int {
        switch self {
        case .all:   return 0
        case .debug: return 1
        case .info:  return 2
        case .warn:  return 3
        case .error: return 4
        }
    }

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.rank < rhs.rank
    }
}

public struct LogEntry: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public let timestamp: Date
    public let level: LogLevel
    public let category: String
    public let message: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        level: LogLevel,
        category: String,
        message: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.category = category
        self.message = message
    }
}

/// 内存环形缓冲 + 可选文件落盘的日志器。线程安全。
///
/// 设计选择：
/// - 用 `NSLock` 而不是 actor，因为 logger 经常被同步上下文调用（包括 PacketTunnel 的 packet 回调），
///   `await` 会导致调用方都被传染成 async，得不偿失。
/// - 环形容量默认 5000 条，超过则丢弃最老的条目。这是 UI 展示用的；如需归档要走文件 sink。
public final class Logger: @unchecked Sendable {
    private let lock = NSLock()
    /// 定长 O(1) 环形缓冲（满载后覆盖最旧槽位，消除 `removeFirst` 的 O(N) 数组搬移）。
    private var ring: [LogEntry?]
    private var head: Int = 0
    private var entryCount: Int = 0
    private let capacity: Int
    private var minimumLevel: LogLevel
    private var fileSink: FileSink?
    private var subscribers: [UUID: @Sendable (LogEntry) -> Void] = [:]

    public init(capacity: Int = 5000, minimumLevel: LogLevel = .info) {
        let safeCapacity = max(1, capacity)
        self.capacity = safeCapacity
        self.minimumLevel = minimumLevel
        self.ring = Array(repeating: nil, count: safeCapacity)
    }

    /// O(1) 返回当前内存中缓存的日志总条数（无需拷贝整个数组）。
    public var count: Int {
        lock.lock(); defer { lock.unlock() }
        return entryCount
    }

    public func setMinimumLevel(_ level: LogLevel) {
        lock.lock(); defer { lock.unlock() }
        minimumLevel = level
    }

    public func enableFileSink(at url: URL, maxFileBytes: Int = 1_572_864) throws {
        let sink = try FileSink(url: url, maxFileBytes: maxFileBytes)
        lock.lock(); defer { lock.unlock() }
        fileSink = sink
    }

    public func disableFileSink() {
        lock.lock()
        let old = fileSink
        fileSink = nil
        lock.unlock()
        old?.flush()
    }

    /// 等待文件 sink 串行队列中的待写日志全部落盘（供测试与退出收尾使用）。
    public func flushFileSink() {
        lock.lock()
        let sink = fileSink
        lock.unlock()
        sink?.flush()
    }

    /// 订阅新日志事件；返回取消令牌。订阅回调在调用 log 的线程上同步执行，回调内勿做重活。
    @discardableResult
    public func subscribe(_ handler: @escaping @Sendable (LogEntry) -> Void) -> UUID {
        lock.lock(); defer { lock.unlock() }
        let token = UUID()
        subscribers[token] = handler
        return token
    }

    public func unsubscribe(_ token: UUID) {
        lock.lock(); defer { lock.unlock() }
        subscribers.removeValue(forKey: token)
    }

    public func log(_ level: LogLevel, category: String = "app", _ message: @autoclosure () -> String) {
        // 先在锁内评估级别并立刻释放锁，再在锁外求值 `@autoclosure message()`，
        // 彻底避免闭包内间接触发日志导致同线程 NSLock 重入死锁。
        lock.lock()
        let shouldLog = level >= minimumLevel
        lock.unlock()
        guard shouldLog else { return }

        let text = message()
        let entry = LogEntry(level: level, category: category, message: text)

        lock.lock()
        if entryCount < capacity {
            let tail = (head + entryCount) % capacity
            ring[tail] = entry
            entryCount += 1
        } else {
            ring[head] = entry
            head = (head + 1) % capacity
        }
        let sink = fileSink
        let subs = Array(subscribers.values)
        lock.unlock()

        sink?.write(entry)
        for cb in subs { cb(entry) }
    }

    public func debug(_ message: @autoclosure () -> String, category: String = "app") {
        log(.debug, category: category, message())
    }
    public func info(_ message: @autoclosure () -> String, category: String = "app") {
        log(.info, category: category, message())
    }
    public func warn(_ message: @autoclosure () -> String, category: String = "app") {
        log(.warn, category: category, message())
    }
    public func error(_ message: @autoclosure () -> String, category: String = "app") {
        log(.error, category: category, message())
    }

    public func snapshot() -> [LogEntry] {
        lock.lock(); defer { lock.unlock() }
        guard entryCount > 0 else { return [] }
        var out: [LogEntry] = []
        out.reserveCapacity(entryCount)
        for offset in 0..<entryCount {
            if let entry = ring[(head + offset) % capacity] {
                out.append(entry)
            }
        }
        return out
    }

    public func clear() {
        lock.lock(); defer { lock.unlock() }
        for i in ring.indices { ring[i] = nil }
        head = 0
        entryCount = 0
    }

    /// 按级别过滤 + 关键字搜索（不区分大小写）。
    public func search(level: LogLevel = .all, keyword: String = "") -> [LogEntry] {
        let entries = snapshot()
        let kw = keyword.lowercased()
        return entries.filter { entry in
            let levelOK = level == .all || entry.level >= level
            let keywordOK = kw.isEmpty
                || entry.message.lowercased().contains(kw)
                || entry.category.lowercased().contains(kw)
            return levelOK && keywordOK
        }
    }
}

/// 线程安全双文件滚动日志 sink：
/// - 全部格式化与磁盘写入串行落在专用 `writeQueue`（保护非线程安全的 `ISO8601DateFormatter` 与 `FileHandle`）；
/// - 单文件达到 `maxFileBytes`（默认 1.5 MiB）时滚动至 `<name>.prev` 并重建主文件；
/// - 设置 `isExcludedFromBackup = true` 与 iOS `.completeUntilFirstUserAuthentication` / macOS `0o600`。
final class FileSink: @unchecked Sendable {
    private let url: URL
    private let backupURL: URL
    private let maxFileBytes: Int
    private let writeQueue = DispatchQueue(label: "com.sbraveyoung.qingzhou.logger.filesink", qos: .utility)
    private var handle: FileHandle?
    private var currentBytes: Int = 0
    private let formatter: ISO8601DateFormatter

    init(url: URL, maxFileBytes: Int = 1_572_864) throws {
        self.url = url
        self.backupURL = url.appendingPathExtension("prev")
        self.maxFileBytes = max(4096, maxFileBytes)
        self.formatter = ISO8601DateFormatter()
        self.formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        try Self.ensureFileExists(at: url)
        let fh = try FileHandle(forWritingTo: url)
        let endOffset = try fh.seekToEnd()
        self.handle = fh
        self.currentBytes = Int(min(endOffset, UInt64(Int.max)))
    }

    deinit {
        let fh = handle
        handle = nil
        try? fh?.close()
    }

    func write(_ entry: LogEntry) {
        writeQueue.async { [self] in
            let line = "\(formatter.string(from: entry.timestamp)) [\(entry.level.rawValue)] [\(entry.category)] \(LogSanitizer.redact(entry.message))\n"
            guard let data = line.data(using: .utf8) else { return }
            if currentBytes + data.count > maxFileBytes {
                rotateLocked()
            }
            if handle == nil {
                try? Self.ensureFileExists(at: url)
                handle = try? FileHandle(forWritingTo: url)
                _ = try? handle?.seekToEnd()
            }
            if let handle {
                try? handle.write(contentsOf: data)
                currentBytes += data.count
            }
        }
    }

    func flush() {
        writeQueue.sync {
            try? handle?.synchronize()
        }
    }

    private func rotateLocked() {
        try? handle?.close()
        handle = nil
        let fm = FileManager.default
        try? fm.removeItem(at: backupURL)
        if fm.fileExists(atPath: url.path) {
            try? fm.moveItem(at: url, to: backupURL)
            Self.applyProtection(at: backupURL)
        }
        try? Self.ensureFileExists(at: url)
        handle = try? FileHandle(forWritingTo: url)
        currentBytes = 0
    }

    private static func ensureFileExists(at url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) {
            #if os(iOS)
            try Data().write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try Data().write(to: url, options: [.atomic])
            #endif
        }
        applyProtection(at: url)
    }

    private static func applyProtection(at url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
        #if os(iOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        #else
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #endif
    }
}
