import SwiftUI
import QingzhouLogging
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

public struct LogsView: View {
    @Bindable var state: AppState
    @State private var keyword: String = ""
    @State private var level: LogLevel = .all
    @State private var entries: [LogEntry] = []
    /// 底层日志总条数（未过滤）。用来区分「一条日志都没有」和「过滤后没有匹配」两种空态。
    @State private var totalCount: Int = 0
    @State private var showClearConfirm = false
    @State private var streamDirty = false
    @State private var isExportingBundle = false
    @Environment(\.colorScheme) private var colorScheme

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    public init(state: AppState) { self.state = state }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("级别", selection: $level) {
                    ForEach(LogLevel.allCases, id: \.self) { l in
                        Text(l.rawValue).tag(l)
                    }
                }
                .pickerStyle(.segmented)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)

            if entries.isEmpty {
                emptyState
            } else {
                List(entries) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(entry.level.rawValue)
                                .font(.caption2.monospaced().weight(.semibold))
                                .foregroundStyle(color(for: entry.level))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(
                                    color(for: entry.level).opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: JinghaiPalette.microCornerRadius, style: .continuous)
                                )
                            Text(entry.category)
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.secondaryText)
                            Spacer()
                            Text(entry.timestamp, style: .time)
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.secondaryText)
                        }
                        Text(entry.message)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(palette.primaryText)
                    }
                }
                .jinghaiListSurface()
            }
        }
        .background(JinghaiCanvasBackground())
        .navigationTitle(AppSection.logs.localizedTitle(language: state.effectiveLanguage))
        .searchable(text: $keyword)
        .toolbar {
            ToolbarItem {
                exportButton
                    .help("导出完整诊断包（含主进程与隧道扩展日志）")
            }
            ToolbarItem {
                Button(role: .destructive) {
                    showClearConfirm = true
                } label: {
                    Label("清空", systemImage: "trash")
                }
                .disabled(totalCount == 0)
                .help("清空全部日志")
            }
        }
        .confirmationDialog(
            "确定清空全部日志？",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button("清空", role: .destructive) {
                state.logger.clear()
                refresh()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除全部 \(totalCount) 条日志记录，此操作不可撤销。")
        }
        // 搜索 150ms 防抖；级别变化或首次进入时立即刷新。
        .task(id: "\(level.rawValue)|\(keyword)") {
            if !keyword.isEmpty {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
            }
            refresh()
        }
        // 停留在日志页时订阅实时日志流，250ms 批次节流刷新，兼顾实时性与帧率。
        .task {
            let dirtyFlag = DirtyFlagBox()
            let token = state.logger.subscribe { _ in
                dirtyFlag.markDirty()
            }
            defer { state.logger.unsubscribe(token) }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { break }
                if dirtyFlag.consumeIfDirty() {
                    refresh()
                }
            }
        }
    }

    private final class DirtyFlagBox: @unchecked Sendable {
        private let lock = NSLock()
        private var dirty = false

        func markDirty() {
            lock.lock()
            dirty = true
            lock.unlock()
        }

        func consumeIfDirty() -> Bool {
            lock.lock()
            let was = dirty
            dirty = false
            lock.unlock()
            return was
        }
    }

    // MARK: - 空态

    @ViewBuilder
    private var emptyState: some View {
        if totalCount == 0 {
            ContentUnavailableView {
                Label("暂无日志", systemImage: "doc.text")
            } description: {
                Text("应用运行时的事件（连接 VPN、刷新订阅、测速、报错等）会记录在这里。")
            }
        } else if !keyword.isEmpty {
            // 有日志但搜索无命中 —— 用系统标准的「无结果」样式
            ContentUnavailableView.search(text: keyword)
        } else {
            ContentUnavailableView {
                Label("没有匹配的日志", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("当前级别下没有日志，试试切换回 ALL。")
            }
        }
    }

    // MARK: - 导出

    /// 导出完整跨进程诊断包（主进程日志 + 隧道扩展日志 + lastDisconnectError + 内存水位 + 脱敏配置 + MetricKit 摘要）。
    @ViewBuilder
    private var exportButton: some View {
        #if os(iOS)
        ShareLink(
            item: DiagnosticBundleFileExport(state: state),
            preview: SharePreview("轻舟完整诊断包", image: Image(systemName: "doc.text"))
        ) {
            Label("导出诊断包", systemImage: "square.and.arrow.up")
        }
        #else
        Button {
            Task { await exportViaSavePanel() }
        } label: {
            Label("导出诊断包", systemImage: "square.and.arrow.up")
        }
        .disabled(isExportingBundle)
        #endif
    }

    #if os(macOS)
    @MainActor
    private func exportViaSavePanel() async {
        guard !isExportingBundle else { return }
        isExportingBundle = true
        state.logger.debug("打开诊断包导出保存面板", category: "app")
        let text = await DiagnosticBundleBuilder.collectAndRender(state: state)
        isExportingBundle = false

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText, UTType(filenameExtension: "log") ?? .plainText]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = DiagnosticBundleBuilder.suggestedFileName()

        let handleResponse: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                state.showToast(L("诊断包已导出：\(url.lastPathComponent)"))
            } catch {
                state.logger.error("导出诊断包失败: \(error)", category: "app")
                state.showToast(L("导出失败，详见日志"))
            }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            handleResponse(panel.runModal())
        }
    }
    #endif

    private func refresh() {
        entries = state.logger.search(level: level, keyword: keyword).reversed()
        totalCount = state.logger.count
    }

    private func color(for level: LogLevel) -> Color {
        switch level {
        case .error: return palette.danger
        case .warn:  return palette.warning
        case .info:  return palette.accent
        case .debug: return palette.secondaryText
        case .all:   return palette.secondaryText
        }
    }
}

/// 日志导出的文本渲染，行格式与 `Logger.FileSink` 保持一致（ISO8601 [LEVEL] [category] message）。
enum LogExportText {
    static func render(_ entries: [LogEntry]) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return entries
            .map { "\(f.string(from: $0.timestamp)) [\($0.level.rawValue)] [\($0.category)] \(LogSanitizer.redact($0.message))" }
            .joined(separator: "\n") + "\n"
    }

    static func suggestedFileName(now: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return "Qingzhou-logs-\(f.string(from: now)).log"
    }
}

#if os(iOS)
/// ShareLink 的惰性完整诊断包导出：仅在用户点击分享目标时收集跨进程日志与诊断快照并落临时文件。
struct DiagnosticBundleFileExport: Transferable {
    let state: AppState

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { export in
            let text = await DiagnosticBundleBuilder.collectAndRender(state: export.state)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(DiagnosticBundleBuilder.suggestedFileName())
            try text.write(to: url, atomically: true, encoding: .utf8)
            return SentTransferredFile(url)
        }
    }
}
#endif
