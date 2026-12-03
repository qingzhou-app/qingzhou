import SwiftUI
import QingzhouCore

/// 静海玻璃通用卡片容器：磨砂材质 + 1pt 微光描边 + 小图标徽章标题。
struct Card<Content: View>: View {
    var title: LocalizedStringKey?
    var systemImage: String?
    @ViewBuilder var content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    init(title: LocalizedStringKey? = nil, systemImage: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.content = content
    }

    var body: some View {
        let palette = JinghaiPalette(colorScheme: colorScheme)
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                HStack(spacing: 8) {
                    if let systemImage {
                        ZStack {
                            RoundedRectangle(cornerRadius: JinghaiPalette.iconBadgeCornerRadius, style: .continuous)
                                .fill(palette.accentSoft)
                                .frame(width: 24, height: 24)
                            Image(systemName: systemImage)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.accent)
                        }
                        .accessibilityHidden(true)
                    }
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                }
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jinghaiGlassCard()
    }
}

/// 统一列表/表单底布：隐藏系统裸底并叠加「静海玻璃」海洋光晕画布。
private struct JinghaiListSurfaceModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(JinghaiCanvasBackground())
    }
}

extension View {
    /// 为 `List` / `Form` 注入统一的「静海玻璃」画布底色。
    func jinghaiListSurface() -> some View {
        modifier(JinghaiListSurfaceModifier())
    }
}

/// 统一路由语义胶囊（代理 / 直连 / 拒绝 / 混合），保证浅/深色 WCAG 对比度。
struct JinghaiRouteBadge: View {
    let title: String
    private let route: DomainRoute?
    private let explicitColor: Color?
    private let overrideColorScheme: ColorScheme?

    @Environment(\.colorScheme) private var colorScheme

    init(route: DomainRoute, colorScheme: ColorScheme? = nil) {
        switch route {
        case .proxy:  self.title = L("代理")
        case .direct: self.title = L("直连")
        case .reject: self.title = L("拒绝")
        case .mixed:  self.title = L("混合")
        }
        self.route = route
        self.explicitColor = nil
        self.overrideColorScheme = colorScheme
    }

    init(title: String, color: Color) {
        self.title = title
        self.route = nil
        self.explicitColor = color
        self.overrideColorScheme = nil
    }

    var body: some View {
        let resolvedColor: Color = {
            if let explicitColor {
                return explicitColor
            }
            if let route {
                return JinghaiPalette(colorScheme: overrideColorScheme ?? colorScheme).routeColor(for: route)
            }
            return JinghaiPalette(colorScheme: colorScheme).accent
        }()
        Text(title)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(resolvedColor.opacity(0.16), in: Capsule())
            .foregroundStyle(resolvedColor)
    }
}

/// 统一设置列表与分组表单头部标题（图标 + 语义文字），兼容深浅色。
struct JinghaiSectionHeader: View {
    let title: LocalizedStringKey
    let systemImage: String
    let color: Color
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = JinghaiPalette(colorScheme: colorScheme)
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.secondaryText)
        }
    }
}

/// 统一设置页分类徽章：连续圆角底托 + 语义柔色填充 + 系统 SF Symbol。
struct JinghaiSettingsIconBadge: View {
    let systemImage: String
    let color: Color
    var size: CGFloat = 28

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: JinghaiPalette.iconBadgeCornerRadius, style: .continuous)
                .fill(color.opacity(0.15))
                .overlay(
                    RoundedRectangle(cornerRadius: JinghaiPalette.iconBadgeCornerRadius, style: .continuous)
                        .stroke(color.opacity(0.28), lineWidth: 0.5)
                )
                .frame(width: size, height: size)
            Image(systemName: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
        }
        .accessibilityHidden(true)
    }
}

/// 订阅链接脱敏格式化工具：隐藏查询参数中的 token/secret 等凭据。
public enum SubscriptionURLFormatter {
    public static func redactedDisplay(_ url: URL) -> String {
        guard let host = url.host, !host.isEmpty else {
            return url.scheme ?? url.absoluteString
        }
        let portSuffix = url.port.map { ":\($0)" } ?? ""
        let rawPath = url.path
        let cleanPath = rawPath == "/" ? "" : rawPath
        let hasQuery = (url.query?.isEmpty == false)
        return "\(host)\(portSuffix)\(cleanPath)\(hasQuery ? "?…" : "")"
    }
}
