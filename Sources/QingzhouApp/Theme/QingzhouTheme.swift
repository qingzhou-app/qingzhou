import Foundation
import SwiftUI
import QingzhouCore

extension Color {
    /// Parses a 24-bit RGB hex value (e.g. `0x0C3A63`) into a SwiftUI `Color`.
    public init(hex: UInt32, opacity: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

/// Design tokens for Style A「静海玻璃」(Jinghai Maritime Glass).
/// Extends `docs/icon/qingzhou-jinghai-blue.svg` into Dark (night sea glass) and Light (sea mist + ocean hero) palettes.
public struct JinghaiPalette: Sendable {
    public static let cardCornerRadius: CGFloat = 18
    public static let innerCornerRadius: CGFloat = 12
    public static let heroCornerRadius: CGFloat = 20
    public static let stripCornerRadius: CGFloat = 14
    public static let iconBadgeCornerRadius: CGFloat = 7
    public static let badgeCornerRadius: CGFloat = 6
    public static let microCornerRadius: CGFloat = 4

    public let colorScheme: ColorScheme

    public init(colorScheme: ColorScheme) {
        self.colorScheme = colorScheme
    }

    private var isDark: Bool { colorScheme == .dark }

    // MARK: - Canvas & Ambient Glow

    public var canvasBase: Color {
        isDark ? Color(hex: 0x061321) : Color(hex: 0xECF4FB)
    }

    public var canvasGlowTop: Color {
        isDark ? Color(hex: 0x155485, opacity: 0.36) : Color(hex: 0xBAE2FF, opacity: 0.50)
    }

    public var canvasGlowBottom: Color {
        isDark ? Color(hex: 0x0C3A63, opacity: 0.42) : Color(hex: 0xD6ECFC, opacity: 0.42)
    }

    // MARK: - Glass Surfaces & Strokes

    public var cardFill: Color {
        isDark ? Color(hex: 0x0E2640, opacity: 0.72) : Color(hex: 0xFFFFFF, opacity: 0.84)
    }

    public var cardElevated: Color {
        isDark ? Color(hex: 0x133254, opacity: 0.78) : Color(hex: 0xF4F9FE, opacity: 0.96)
    }

    public var cardBorderTop: Color {
        isDark ? Color(hex: 0xBAE0FF, opacity: 0.28) : Color(hex: 0x0C3A63, opacity: 0.20)
    }

    public var cardBorderBottom: Color {
        isDark ? Color(hex: 0xBAE0FF, opacity: 0.12) : Color(hex: 0x0C3A63, opacity: 0.09)
    }

    // MARK: - Hero Banner (Signature Ocean Gradient)

    public var heroGradientStart: Color {
        Color(hex: 0x0C3A63)
    }

    public var heroGradientEnd: Color {
        isDark ? Color(hex: 0x185C92) : Color(hex: 0x1C6CA8)
    }

    public var heroText: Color {
        isDark ? Color(hex: 0xF4F9FF) : Color(hex: 0xFFFFFF)
    }

    public var heroSubtext: Color {
        isDark ? Color(hex: 0xCBE3F7) : Color(hex: 0xD6ECFC)
    }

    public var heroMoonGold: Color {
        Color(hex: 0xF4E7C2)
    }

    public var heroStatusConnected: Color {
        Color(hex: 0x4ADE80)
    }

    public var heroStatusSwitching: Color {
        Color(hex: 0xFBBF24)
    }

    public var heroStatusOffline: Color {
        Color(hex: 0xCBD5E1)
    }

    public var toggleTrackOn: Color {
        Color(hex: 0x22C55E)
    }

    public var toggleTrackSwitching: Color {
        Color(hex: 0xF59E0B, opacity: 0.85)
    }

    // MARK: - Brand & Semantic Accents

    public var accent: Color {
        isDark ? Color(hex: 0x38BDF8) : Color(hex: 0x0F5C99)
    }

    public var accentSoft: Color {
        isDark ? Color(hex: 0x38BDF8, opacity: 0.16) : Color(hex: 0x0F5C99, opacity: 0.11)
    }

    public var moonAccent: Color {
        isDark ? Color(hex: 0xF4E7C2) : Color(hex: 0xA86D10)
    }

    public var connected: Color {
        isDark ? Color(hex: 0x22C55E) : Color(hex: 0x15803D)
    }

    public var connectedSoft: Color {
        isDark ? Color(hex: 0x22C55E, opacity: 0.17) : Color(hex: 0x15803D, opacity: 0.12)
    }

    public var warning: Color {
        isDark ? Color(hex: 0xF59E0B) : Color(hex: 0xB45309)
    }

    public var warningSoft: Color {
        isDark ? Color(hex: 0xF59E0B, opacity: 0.18) : Color(hex: 0xB45309, opacity: 0.13)
    }

    public var danger: Color {
        isDark ? Color(hex: 0xF87171) : Color(hex: 0xDC2626)
    }

    public var dangerSoft: Color {
        isDark ? Color(hex: 0xF87171, opacity: 0.17) : Color(hex: 0xDC2626, opacity: 0.12)
    }

    public var trackerAccent: Color {
        isDark ? Color(hex: 0xA5B4FC) : Color(hex: 0x4338CA)
    }

    public var trackerSoft: Color {
        isDark ? Color(hex: 0xA5B4FC, opacity: 0.16) : Color(hex: 0x4338CA, opacity: 0.11)
    }

    public var offline: Color {
        isDark ? Color(hex: 0x94A3B8) : Color(hex: 0x475569)
    }

    public var offlineSoft: Color {
        isDark ? Color(hex: 0x94A3B8, opacity: 0.16) : Color(hex: 0x475569, opacity: 0.12)
    }

    // MARK: - Waveform & Typography

    public var waveDown: Color {
        isDark ? Color(hex: 0x38BDF8) : Color(hex: 0x0F6DB8)
    }

    public var waveUp: Color {
        isDark ? Color(hex: 0xF4E7C2) : Color(hex: 0xB87B14)
    }

    public var boatPrimary: Color {
        isDark ? Color.white : Color(hex: 0x0C3A63)
    }

    public var boatSecondary: Color {
        isDark ? Color(hex: 0xF4E7C2) : Color(hex: 0x1C6CA8)
    }

    public var boatWake: Color {
        isDark ? Color(hex: 0xCFE6F5, opacity: 0.58) : Color(hex: 0x0F6DB8, opacity: 0.42)
    }

    public var primaryText: Color {
        isDark ? Color(hex: 0xF0F7FF) : Color(hex: 0x0D253D)
    }

    public var secondaryText: Color {
        isDark ? Color(hex: 0x9AC0E2) : Color(hex: 0x43627D)
    }

    public var shadowColor: Color {
        isDark ? Color(hex: 0x020A16, opacity: 0.36) : Color(hex: 0x0C3A63, opacity: 0.08)
    }

    /// Maps node / target RTT milliseconds to accessible semantic status colors.
    public func latencyColor(for ms: Int) -> Color {
        if ms < 200 { return connected }
        if ms < 500 { return warning }
        return danger
    }

    /// Direct TCP handshake latency thresholds aligned with `AppState.directGreenThresholdMs`.
    public func directLatencyColor(for ms: Int) -> Color {
        if ms < AppState.directGreenThresholdMs { return connected }
        if ms < 500 { return warning }
        return danger
    }

    /// End-to-end proxied latency thresholds (cold TLS + HTTP roundtrip).
    public func proxiedLatencyColor(for ms: Int) -> Color {
        if ms < 900 { return connected }
        if ms < 2200 { return warning }
        return danger
    }

    public func routeColor(for target: RuleTarget) -> Color {
        switch target {
        case .proxy:  return accent
        case .direct: return connected
        case .reject: return danger
        }
    }

    public func routeColor(for route: DomainRoute) -> Color {
        switch route {
        case .proxy:  return accent
        case .direct: return connected
        case .reject: return danger
        case .mixed:  return warning
        }
    }
}

/// Atmospheric deep-sea (Dark) or morning-mist (Light) backdrop matching the Jinghai brand mark.
public struct JinghaiCanvasBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    public var body: some View {
        let palette = JinghaiPalette(colorScheme: colorScheme)
        ZStack {
            palette.canvasBase
            RadialGradient(
                colors: [palette.canvasGlowTop, .clear],
                center: UnitPoint(x: 0.16, y: 0.08),
                startRadius: 20,
                endRadius: 560
            )
            RadialGradient(
                colors: [palette.canvasGlowBottom, .clear],
                center: UnitPoint(x: 0.86, y: 0.88),
                startRadius: 20,
                endRadius: 520
            )
        }
        .ignoresSafeArea()
    }
}

/// Vector emblem matching `docs/icon/qingzhou-jinghai-blue.svg` rendered natively in SwiftUI `Canvas`.
struct JinghaiSailboatEmblem: View {
    var size: CGFloat = 44

    var body: some View {
        let corner = size * 0.23
        Canvas { ctx, canvasSize in
            let s = min(canvasSize.width, canvasSize.height) / 1024.0
            let scaleTransform = CGAffineTransform(scaleX: s, y: s)

            // Crescent moon (#F4E7C2) optically balanced in upper-right negative space
            var moon = Path()
            moon.addArc(
                center: CGPoint(x: 730, y: 278),
                radius: 74,
                startAngle: .degrees(-76),
                endAngle: .degrees(57),
                clockwise: true
            )
            moon.addCurve(
                to: CGPoint(x: 748, y: 206),
                control1: CGPoint(x: 706, y: 318),
                control2: CGPoint(x: 696, y: 244)
            )
            moon.closeSubpath()
            ctx.fill(moon.applying(scaleTransform), with: .color(Color(hex: 0xF4E7C2)))

            // Foresail / jib (cool moonlight mist)
            var jibSail = Path()
            jibSail.move(to: CGPoint(x: 468, y: 308))
            jibSail.addCurve(
                to: CGPoint(x: 310, y: 612),
                control1: CGPoint(x: 422, y: 410),
                control2: CGPoint(x: 368, y: 518)
            )
            jibSail.addCurve(
                to: CGPoint(x: 464, y: 607),
                control1: CGPoint(x: 368, y: 602),
                control2: CGPoint(x: 422, y: 601)
            )
            jibSail.addCurve(
                to: CGPoint(x: 468, y: 308),
                control1: CGPoint(x: 464, y: 510),
                control2: CGPoint(x: 466, y: 408)
            )
            jibSail.closeSubpath()
            ctx.fill(
                jibSail.applying(scaleTransform),
                with: .linearGradient(
                    Gradient(colors: [Color(hex: 0xC9E5FA), Color(hex: 0x91C4EB)]),
                    startPoint: CGPoint(x: 330 * s, y: 320 * s),
                    endPoint: CGPoint(x: 476 * s, y: 616 * s)
                )
            )

            // Main billowing sail (separated by negative-space mast channel)
            var mainSail = Path()
            mainSail.move(to: CGPoint(x: 500, y: 226))
            mainSail.addCurve(
                to: CGPoint(x: 732, y: 600),
                control1: CGPoint(x: 576, y: 300),
                control2: CGPoint(x: 668, y: 442)
            )
            mainSail.addCurve(
                to: CGPoint(x: 498, y: 607),
                control1: CGPoint(x: 650, y: 595),
                control2: CGPoint(x: 568, y: 597)
            )
            mainSail.addCurve(
                to: CGPoint(x: 500, y: 226),
                control1: CGPoint(x: 498, y: 480),
                control2: CGPoint(x: 499, y: 354)
            )
            mainSail.closeSubpath()
            ctx.fill(
                mainSail.applying(scaleTransform),
                with: .linearGradient(
                    Gradient(colors: [Color.white, Color(hex: 0xE1F0FC)]),
                    startPoint: CGPoint(x: 504 * s, y: 226 * s),
                    endPoint: CGPoint(x: 700 * s, y: 616 * s)
                )
            )

            // Swept hydro-streamlined skiff hull
            var hull = Path()
            hull.move(to: CGPoint(x: 254, y: 644))
            hull.addCurve(
                to: CGPoint(x: 774, y: 630),
                control1: CGPoint(x: 394, y: 666),
                control2: CGPoint(x: 568, y: 666)
            )
            hull.addCurve(
                to: CGPoint(x: 634, y: 722),
                control1: CGPoint(x: 744, y: 684),
                control2: CGPoint(x: 700, y: 718)
            )
            hull.addLine(to: CGPoint(x: 346, y: 722))
            hull.addCurve(
                to: CGPoint(x: 254, y: 644),
                control1: CGPoint(x: 298, y: 718),
                control2: CGPoint(x: 268, y: 690)
            )
            hull.closeSubpath()
            ctx.fill(
                hull.applying(scaleTransform),
                with: .linearGradient(
                    Gradient(colors: [Color.white, Color(hex: 0xD4E8F8)]),
                    startPoint: CGPoint(x: 268 * s, y: 642 * s),
                    endPoint: CGPoint(x: 764 * s, y: 728 * s)
                )
            )

            // Tapered waterline reflection
            var wake = Path()
            wake.move(to: CGPoint(x: 262, y: 762))
            wake.addCurve(
                to: CGPoint(x: 558, y: 758),
                control1: CGPoint(x: 364, y: 748),
                control2: CGPoint(x: 456, y: 769)
            )
            wake.addCurve(
                to: CGPoint(x: 762, y: 762),
                control1: CGPoint(x: 638, y: 749),
                control2: CGPoint(x: 702, y: 754)
            )
            wake.addCurve(
                to: CGPoint(x: 556, y: 774),
                control1: CGPoint(x: 700, y: 770),
                control2: CGPoint(x: 636, y: 765)
            )
            wake.addCurve(
                to: CGPoint(x: 262, y: 762),
                control1: CGPoint(x: 454, y: 785),
                control2: CGPoint(x: 362, y: 764)
            )
            wake.closeSubpath()
            ctx.fill(wake.applying(scaleTransform), with: .color(Color(hex: 0xCFE6F5, opacity: 0.56)))
        }
        .frame(width: size, height: size)
        .background(
            LinearGradient(
                colors: [Color(hex: 0x05172A), Color(hex: 0x0C3A63), Color(hex: 0x17619A)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .stroke(Color.white.opacity(0.24), lineWidth: 1)
        )
        .accessibilityHidden(true)
    }
}

/// Subtle translucent wave watermark rendered inside the ocean-blue Hero banner.
struct JinghaiWaveWatermark: View {
    var body: some View {
        Canvas { ctx, size in
            guard size.width > 20, size.height > 20 else { return }
            let w = size.width
            let h = size.height

            func drawWave(yBase: CGFloat, amp: CGFloat, color: Color, lineWidth: CGFloat) {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: yBase))
                let segments = 4
                let segW = w / CGFloat(segments)
                for idx in 0..<segments {
                    let startX = CGFloat(idx) * segW
                    let midX = startX + segW * 0.5
                    let endX = startX + segW
                    let ctrlY = idx.isMultiple(of: 2) ? yBase - amp : yBase + amp
                    path.addQuadCurve(to: CGPoint(x: endX, y: yBase), control: CGPoint(x: midX, y: ctrlY))
                }
                ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            }

            drawWave(yBase: h * 0.56, amp: 18, color: Color(hex: 0xCFE6F5, opacity: 0.16), lineWidth: 2.5)
            drawWave(yBase: h * 0.78, amp: 14, color: Color(hex: 0xF4E7C2, opacity: 0.12), lineWidth: 2.0)
        }
        .frame(width: 240, height: 84)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Applies Jinghai frosted glass material, translucent tint fill, gradient inner border, and ambient shadow.
struct JinghaiGlassModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let palette = JinghaiPalette(colorScheme: colorScheme)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(.ultraThinMaterial, in: shape)
            .background(palette.cardFill, in: shape)
            .overlay(
                shape.stroke(
                    LinearGradient(
                        colors: [palette.cardBorderTop, palette.cardBorderBottom],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
            )
            .shadow(color: palette.shadowColor, radius: 14, y: 6)
    }
}

extension View {
    /// Styles any container view with Jinghai Maritime frosted glass card chrome.
    func jinghaiGlassCard(cornerRadius: CGFloat = JinghaiPalette.cardCornerRadius) -> some View {
        modifier(JinghaiGlassModifier(cornerRadius: cornerRadius))
    }
}

/// Compact pill badge used consistently across Hero, Route Pipeline, and Card headers.
struct JinghaiPillBadge: View {
    let text: String
    var systemImage: String?
    var foreground: Color
    var background: Color
    var monospaced: Bool = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
            }
            Text(text)
                .font(monospaced ? .caption2.monospaced().weight(.semibold) : .caption2.weight(.semibold))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(0.85)
        }
        .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: false)
        .foregroundStyle(foreground)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(background, in: Capsule())
    }
}

/// Pure Catmull-Rom spline and wave-sampling helpers for smooth traffic waveforms.
enum TrafficWaveMath {
    private static func catmullControlPoints(
        p0: CGPoint,
        p1: CGPoint,
        p2: CGPoint,
        p3: CGPoint,
        minY: CGFloat,
        maxY: CGFloat
    ) -> (cp1: CGPoint, cp2: CGPoint) {
        let lowerY = min(minY, maxY)
        let upperY = max(minY, maxY)
        let minX = min(p1.x, p2.x)
        let maxX = max(p1.x, p2.x)

        let cp1x = min(max(minX, p1.x + (p2.x - p0.x) / 6.0), maxX)
        let cp1y = min(max(lowerY, p1.y + (p2.y - p0.y) / 6.0), upperY)
        let cp2x = min(max(minX, p2.x - (p3.x - p1.x) / 6.0), maxX)
        let cp2y = min(max(lowerY, p2.y - (p3.y - p1.y) / 6.0), upperY)
        return (CGPoint(x: cp1x, y: cp1y), CGPoint(x: cp2x, y: cp2y))
    }

    static func smoothSplinePath(points: [CGPoint], minY: CGFloat, maxY: CGFloat) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        let lowerY = min(minY, maxY)
        let upperY = max(minY, maxY)
        func clampY(_ y: CGFloat) -> CGFloat { min(max(lowerY, y), upperY) }

        path.move(to: CGPoint(x: first.x, y: clampY(first.y)))
        guard points.count > 1 else { return path }
        if points.count == 2 {
            path.addLine(to: CGPoint(x: points[1].x, y: clampY(points[1].y)))
            return path
        }

        for i in 0..<(points.count - 1) {
            let p0 = i > 0 ? points[i - 1] : points[0]
            let p1 = points[i]
            let p2 = points[i + 1]
            let p3 = (i + 2 < points.count) ? points[i + 2] : points[points.count - 1]
            let (cp1, cp2) = catmullControlPoints(p0: p0, p1: p1, p2: p2, p3: p3, minY: lowerY, maxY: upperY)
            path.addCurve(
                to: CGPoint(x: p2.x, y: clampY(p2.y)),
                control1: cp1,
                control2: cp2
            )
        }
        return path
    }

    static func interpolateWave(
        points: [CGPoint],
        atX targetX: CGFloat,
        minY: CGFloat,
        maxY: CGFloat
    ) -> (y: CGFloat, slope: Double)? {
        guard !points.isEmpty else { return nil }
        let lowerY = min(minY, maxY)
        let upperY = max(minY, maxY)
        func clampY(_ y: CGFloat) -> CGFloat { min(max(lowerY, y), upperY) }

        if points.count == 1 {
            return (clampY(points[0].y), 0)
        }
        if targetX <= points[0].x {
            let p0 = points[0], p1 = points[1]
            let dx = p1.x - p0.x
            let slope = dx > 0.5 ? Double((clampY(p1.y) - clampY(p0.y)) / dx) : 0
            return (clampY(p0.y), slope)
        }
        if targetX >= points[points.count - 1].x {
            let pPrev = points[points.count - 2], pLast = points[points.count - 1]
            let dx = pLast.x - pPrev.x
            let slope = dx > 0.5 ? Double((clampY(pLast.y) - clampY(pPrev.y)) / dx) : 0
            return (clampY(pLast.y), slope)
        }

        for i in 0..<(points.count - 1) {
            let p1 = points[i]
            let p2 = points[i + 1]
            if targetX >= p1.x && targetX <= p2.x {
                let p0 = i > 0 ? points[i - 1] : points[0]
                let p3 = (i + 2 < points.count) ? points[i + 2] : points[points.count - 1]
                let p1Clamped = CGPoint(x: p1.x, y: clampY(p1.y))
                let p2Clamped = CGPoint(x: p2.x, y: clampY(p2.y))
                let (cp1, cp2) = catmullControlPoints(
                    p0: CGPoint(x: p0.x, y: clampY(p0.y)),
                    p1: p1Clamped,
                    p2: p2Clamped,
                    p3: CGPoint(x: p3.x, y: clampY(p3.y)),
                    minY: lowerY,
                    maxY: upperY
                )

                // Solve t iteratively on monotonic cubic x(t) for sub-pixel horizontal accuracy.
                var lo: CGFloat = 0
                var hi: CGFloat = 1
                var t: CGFloat = (targetX - p1.x) / max(0.001, p2.x - p1.x)
                for _ in 0..<8 {
                    let u = 1 - t
                    let xAtT = u * u * u * p1Clamped.x
                        + 3 * u * u * t * cp1.x
                        + 3 * u * t * t * cp2.x
                        + t * t * t * p2Clamped.x
                    if abs(xAtT - targetX) < 0.05 { break }
                    if xAtT < targetX { lo = t } else { hi = t }
                    t = (lo + hi) * 0.5
                }

                let u = 1 - t
                let y = u * u * u * p1Clamped.y
                    + 3 * u * u * t * cp1.y
                    + 3 * u * t * t * cp2.y
                    + t * t * t * p2Clamped.y
                let dyDt = 3 * u * u * (cp1.y - p1Clamped.y)
                    + 6 * u * t * (cp2.y - cp1.y)
                    + 3 * t * t * (p2Clamped.y - cp2.y)
                let dxDt = 3 * u * u * (cp1.x - p1Clamped.x)
                    + 6 * u * t * (cp2.x - cp1.x)
                    + 3 * t * t * (p2Clamped.x - cp2.x)
                let slope = dxDt > 0.25 ? Double(dyDt / dxDt) : 0
                return (clampY(y), slope)
            }
        }
        return (clampY(points[points.count - 1].y), 0)
    }

    /// Applies symmetric boundary-clamped binomial smoothing (`[0.22, 0.56, 0.22]`)
    /// to round narrow 1-second burst spikes into natural rolling ocean swells while
    /// preserving steady baselines and clamping inside `[minY, maxY]`.
    static func softenWavePoints(
        _ points: [CGPoint],
        minY: CGFloat,
        maxY: CGFloat,
        passes: Int = 2
    ) -> [CGPoint] {
        guard points.count >= 3, passes > 0 else { return points }
        let lowerY = min(minY, maxY)
        let upperY = max(minY, maxY)
        func clampY(_ y: CGFloat) -> CGFloat { min(max(lowerY, y), upperY) }

        var current = points.map { CGPoint(x: $0.x, y: clampY($0.y)) }
        for _ in 0..<passes {
            var next = current
            for i in 0..<current.count {
                let prevY = i > 0 ? current[i - 1].y : current[0].y
                let midY = current[i].y
                let nextY = (i + 1 < current.count) ? current[i + 1].y : current[current.count - 1].y
                let smoothed = prevY * 0.22 + midY * 0.56 + nextY * 0.22
                next[i] = CGPoint(x: current[i].x, y: clampY(smoothed))
            }
            current = next
        }
        return current
    }
}

/// Position and expressive-yet-restrained wave-slope pitch angle for the miniature「轻舟」boat riding `TrafficWaveform`.
struct TrafficWaveBoatPose: Equatable, Sendable {
    /// ~12.6° cap: clearly conveys upward climbs and downward dives without comical flipping.
    static let maxTiltRadians: Double = 0.22
    static let boatWidth: CGFloat = 22
    static let boatHeight: CGFloat = 19

    let position: CGPoint
    let angleRadians: Double
    let isIdle: Bool

    /// Computes point-wise upper envelope (`min(down.y, up.y)`) so the boat always rides above whichever wave is higher.
    static func upperEnvelopePoints(down: [CGPoint], up: [CGPoint]) -> [CGPoint] {
        let count = min(down.count, up.count)
        guard count > 0 else { return down.isEmpty ? up : down }
        return (0..<count).map { idx in
            CGPoint(x: down[idx].x, y: min(down[idx].y, up[idx].y))
        }
    }

    static func compute(
        points: [CGPoint],
        canvasSize: CGSize,
        topPad: CGFloat,
        bottomPad: CGFloat,
        hasActiveTraffic: Bool,
        reduceMotion: Bool
    ) -> TrafficWaveBoatPose? {
        guard canvasSize.width >= 40, canvasSize.height >= 40 else { return nil }

        guard hasActiveTraffic, points.count >= 2 else {
            let idleY = min(
                max(topPad + boatHeight * 0.95, canvasSize.height - bottomPad - 10),
                canvasSize.height - bottomPad - 2
            )
            return TrafficWaveBoatPose(
                position: CGPoint(x: canvasSize.width * 0.72, y: idleY),
                angleRadians: 0,
                isIdle: true
            )
        }

        let targetX = max(24, canvasSize.width - 30)
        let anchorX = min(max(targetX, points[0].x), points[points.count - 1].x)
        let curveMaxY = max(topPad + 2, canvasSize.height - bottomPad)
        let minBoatY = min(topPad + boatHeight * 0.95, canvasSize.height - bottomPad - 2)
        let maxBoatY = canvasSize.height - bottomPad - 2

        let sampled = TrafficWaveMath.interpolateWave(
            points: points,
            atX: anchorX,
            minY: topPad,
            maxY: curveMaxY
        ) ?? (y: points[points.count - 1].y, slope: 0.0)

        // Blend buoyancy smoothly across hull length so crests lift naturally without detaching from waves.
        let hullOffsets: [CGFloat] = [-10, -5, 0, 5, 10]
        let hullWeights: [CGFloat] = [0.10, 0.22, 0.36, 0.22, 0.10]
        var weightedY: CGFloat = 0
        var totalWeight: CGFloat = 0
        for (offset, weight) in zip(hullOffsets, hullWeights) {
            let probeX = min(max(points[0].x, anchorX + offset), points[points.count - 1].x)
            if let sample = TrafficWaveMath.interpolateWave(
                points: points,
                atX: probeX,
                minY: topPad,
                maxY: curveMaxY
            ) {
                weightedY += sample.y * weight
                totalWeight += weight
            }
        }
        let smoothedY = totalWeight > 0 ? weightedY / totalWeight : sampled.y

        let clampedX = min(max(16, anchorX), canvasSize.width - 18)
        let clampedY = min(max(minBoatY, smoothedY), maxBoatY)

        let angle: Double
        if reduceMotion {
            angle = 0
        } else {
            let halfSpan: CGFloat = 12
            let leftX = max(points[0].x, anchorX - halfSpan)
            let rightX = min(points[points.count - 1].x, anchorX + halfSpan)
            let spanDX = rightX - leftX
            let smoothSlope: Double
            if spanDX >= 4,
               let leftSample = TrafficWaveMath.interpolateWave(points: points, atX: leftX, minY: topPad, maxY: curveMaxY),
               let rightSample = TrafficWaveMath.interpolateWave(points: points, atX: rightX, minY: topPad, maxY: curveMaxY) {
                smoothSlope = Double((rightSample.y - leftSample.y) / spanDX)
            } else {
                smoothSlope = sampled.slope
            }
            // Soft tanh saturation gives responsive bow-up/bow-down cues while preventing excessive tilt.
            let targetAngle = maxTiltRadians * Foundation.tanh(smoothSlope * 1.05)
            angle = min(max(targetAngle, -maxTiltRadians), maxTiltRadians)
        }

        return TrafficWaveBoatPose(
            position: CGPoint(x: clampedX, y: clampedY),
            angleRadians: angle,
            isIdle: false
        )
    }
}

/// Frame-rate-independent exponential damper for silky 60fps boat glide and pitch transitions.
struct TrafficWaveBoatSmoother: Equatable, Sendable {
    private(set) var smoothedY: CGFloat?
    private(set) var smoothedAngle: Double?

    mutating func step(
        towards target: TrafficWaveBoatPose,
        dt: TimeInterval,
        reduceMotion: Bool
    ) -> TrafficWaveBoatPose {
        guard !reduceMotion, dt > 0, let currentY = smoothedY, let currentAngle = smoothedAngle else {
            smoothedY = target.position.y
            smoothedAngle = target.angleRadians
            return target
        }

        let clampedDt = min(max(dt, 0), 0.10)
        let alphaY = CGFloat(1.0 - Foundation.exp(-clampedDt / 0.11))
        let alphaAngle = 1.0 - Foundation.exp(-clampedDt / 0.12)

        let nextY = currentY + (target.position.y - currentY) * alphaY
        let rawAngle = currentAngle + (target.angleRadians - currentAngle) * alphaAngle
        let nextAngle = min(max(rawAngle, -TrafficWaveBoatPose.maxTiltRadians), TrafficWaveBoatPose.maxTiltRadians)

        smoothedY = nextY
        smoothedAngle = nextAngle
        return TrafficWaveBoatPose(
            position: CGPoint(x: target.position.x, y: nextY),
            angleRadians: nextAngle,
            isIdle: target.isIdle
        )
    }

    mutating func reset() {
        smoothedY = nil
        smoothedAngle = nil
    }
}

/// Renders the miniature「轻舟」sailboat silhouette riding on top of `TrafficWaveform`.
enum JinghaiMiniBoatDrawer {
    static func draw(in ctx: inout GraphicsContext, pose: TrafficWaveBoatPose, palette: JinghaiPalette) {
        let s = TrafficWaveBoatPose.boatHeight / 350.0
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: (x - 512) * s, y: (y - 748) * s)
        }

        ctx.drawLayer { layer in
            layer.translateBy(x: pose.position.x, y: pose.position.y)
            layer.rotate(by: .radians(pose.angleRadians))

            // Subtle wake under the keel
            var wake = Path()
            wake.move(to: pt(318, 774))
            wake.addQuadCurve(to: pt(512, 780), control: pt(415, 760))
            wake.addQuadCurve(to: pt(706, 774), control: pt(609, 796))
            layer.stroke(
                wake,
                with: .color(palette.boatWake),
                style: StrokeStyle(lineWidth: 1.4, lineCap: .round)
            )

            // Mast
            var mast = Path()
            mast.move(to: pt(500, 398))
            mast.addLine(to: pt(500, 668))
            layer.stroke(
                mast,
                with: .color(palette.boatPrimary),
                style: StrokeStyle(lineWidth: 1.3, lineCap: .round)
            )

            // Main right sail
            var mainSail = Path()
            mainSail.move(to: pt(500, 408))
            mainSail.addLine(to: pt(500, 650))
            mainSail.addLine(to: pt(668, 650))
            mainSail.closeSubpath()
            layer.fill(mainSail, with: .color(palette.boatPrimary))

            // Secondary left jib sail
            var jibSail = Path()
            jibSail.move(to: pt(500, 430))
            jibSail.addLine(to: pt(500, 650))
            jibSail.addLine(to: pt(392, 650))
            jibSail.closeSubpath()
            layer.fill(jibSail, with: .color(palette.boatSecondary))

            // Hull
            var hull = Path()
            hull.move(to: pt(348, 662))
            hull.addQuadCurve(to: pt(676, 662), control: pt(512, 712))
            hull.addLine(to: pt(620, 752))
            hull.addQuadCurve(to: pt(404, 752), control: pt(512, 784))
            hull.closeSubpath()
            layer.fill(hull, with: .color(palette.boatPrimary))
        }
    }
}
