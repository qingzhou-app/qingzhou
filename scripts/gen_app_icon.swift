#!/usr/bin/env swift
// 轻舟统一品牌图标生成器 · 深海航图「折帆轻舟」
//
// 单一矢量源：
//   - docs/icon/qingzhou-jinghai-blue.svg  -> iOS 1024 无透明方图 + macOS HIG 圆角方标 (10 尺寸)
//   - docs/icon/qingzhou-launch-logo.svg   -> iOS LaunchLogo.imageset (@1x/@2x/@3x)
//
// 用法（在仓库根目录执行）：
//   swift scripts/gen_app_icon.swift

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let repoRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconSVGURL = repoRoot.appendingPathComponent("docs/icon/qingzhou-jinghai-blue.svg")
let launchSVGURL = repoRoot.appendingPathComponent("docs/icon/qingzhou-launch-logo.svg")

let iosIconDir = repoRoot.appendingPathComponent("Apps/iOS/Resources/Assets.xcassets/AppIcon.appiconset")
let macIconDir = repoRoot.appendingPathComponent("Apps/macOS/Resources/Assets.xcassets/AppIcon.appiconset")
let launchDir = repoRoot.appendingPathComponent("Apps/iOS/Resources/Assets.xcassets/LaunchLogo.imageset")

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

/// Continuous Apple-style squircle approximation path (superellipse n ≈ 5) inside `rect`.
func squirclePath(in rect: CGRect, radius: CGFloat) -> CGPath {
    let x0 = rect.minX
    let y0 = rect.minY
    let x1 = rect.maxX
    let y1 = rect.maxY
    let r = min(radius, min(rect.width, rect.height) * 0.5)
    let c = r * 0.24 // tighter continuous curve handle

    let p = CGMutablePath()
    p.move(to: CGPoint(x: x0 + r, y: y0))
    p.addLine(to: CGPoint(x: x1 - r, y: y0))
    p.addCurve(to: CGPoint(x: x1, y: y0 + r),
               control1: CGPoint(x: x1 - c, y: y0),
               control2: CGPoint(x: x1, y: y0 + c))
    p.addLine(to: CGPoint(x: x1, y: y1 - r))
    p.addCurve(to: CGPoint(x: x1 - r, y: y1),
               control1: CGPoint(x: x1, y: y1 - c),
               control2: CGPoint(x: x1 - c, y: y1))
    p.addLine(to: CGPoint(x: x0 + r, y: y1))
    p.addCurve(to: CGPoint(x: x0, y: y1 - r),
               control1: CGPoint(x: x0 + c, y: y1),
               control2: CGPoint(x: x0, y: y1 - c))
    p.addLine(to: CGPoint(x: x0, y: y0 + r))
    p.addCurve(to: CGPoint(x: x0 + r, y: y0),
               control1: CGPoint(x: x0, y: y0 + c),
               control2: CGPoint(x: x0 + c, y: y0))
    p.closeSubpath()
    return p
}

/// Renders an SVG via AppKit's NSImage vector engine, falling back to high-res bitmap precision.
func rasterizeSVG(at url: URL, width: Int, height: Int, opaque: Bool) -> CGImage {
    guard let image = NSImage(contentsOf: url) else {
        fatalError("Failed to load SVG at \(url.path)")
    }
    let bitmapInfo: UInt32 = opaque
        ? CGImageAlphaInfo.noneSkipLast.rawValue
        : CGImageAlphaInfo.premultipliedLast.rawValue
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: srgb,
        bitmapInfo: bitmapInfo
    ) else {
        fatalError("Failed to allocate CGContext \(width)x\(height)")
    }
    ctx.interpolationQuality = .high
    if opaque {
        ctx.setFillColor(CGColor(srgbRed: 0.02, green: 0.09, blue: 0.165, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    } else {
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
    }

    let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx
    image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.restoreGraphicsState()

    guard let result = ctx.makeImage() else {
        fatalError("Failed to snapshot CGImage from \(url.lastPathComponent)")
    }
    return result
}

func renderMacOSSquircle(source: CGImage, size: Int) -> CGImage {
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: srgb,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("Failed to allocate macOS CGContext \(size)")
    }
    ctx.interpolationQuality = .high
    ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))

    let s = CGFloat(size)
    let tileSize = s * (824.0 / 1024.0)
    let inset = (s - tileSize) * 0.5
    let tileRect = CGRect(x: inset, y: inset, width: tileSize, height: tileSize)
    let tilePath = squirclePath(in: tileRect, radius: tileSize * 0.2237)

    // Subtle Apple HIG ambient shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * (12.0 / 1024.0)),
        blur: s * (22.0 / 1024.0),
        color: CGColor(srgbRed: 0.01, green: 0.05, blue: 0.11, alpha: 0.30)
    )
    ctx.setFillColor(CGColor(srgbRed: 0.047, green: 0.227, blue: 0.388, alpha: 1.0))
    ctx.addPath(tilePath)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip icon image cleanly inside continuous squircle
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    ctx.draw(source, in: tileRect)

    // Crisp hairline inner rim highlight
    ctx.setStrokeColor(CGColor(srgbRed: 0.85, green: 0.94, blue: 1.0, alpha: 0.22))
    ctx.setLineWidth(max(0.75, s * (2.0 / 1024.0)))
    ctx.addPath(tilePath)
    ctx.strokePath()
    ctx.restoreGState()

    guard let result = ctx.makeImage() else {
        fatalError("Failed to make macOS icon image \(size)")
    }
    return result
}

func writePNG(_ image: CGImage, to url: URL) {
    guard let dest = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        fatalError("Failed to create PNG destination \(url.path)")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        fatalError("Failed to write PNG \(url.path)")
    }
    print("✓ \(image.width)×\(image.height) → \(url.path.replacingOccurrences(of: repoRoot.path + "/", with: ""))")
}

// 1. iOS full-bleed opaque 1024×1024 master
let iosMaster = rasterizeSVG(at: iconSVGURL, width: 1024, height: 1024, opaque: true)
writePNG(iosMaster, to: iosIconDir.appendingPathComponent("icon_1024.png"))

// 2. macOS HIG squircle icon set (10 sizes)
let macMasterSource = rasterizeSVG(at: iconSVGURL, width: 1024, height: 1024, opaque: true)
let macTargets: [(String, Int)] = [
    ("icon_16.png", 16), ("icon_16@2x.png", 32),
    ("icon_32.png", 32), ("icon_32@2x.png", 64),
    ("icon_128.png", 128), ("icon_128@2x.png", 256),
    ("icon_256.png", 256), ("icon_256@2x.png", 512),
    ("icon_512.png", 512), ("icon_512@2x.png", 1024),
]
for (name, dim) in macTargets {
    let img = renderMacOSSquircle(source: macMasterSource, size: dim)
    writePNG(img, to: macIconDir.appendingPathComponent(name))
}

// 3. iOS LaunchLogo transparent sprites (@1x/@2x/@3x)
let launchTargets: [(String, Int, Int)] = [
    ("launch-logo.png", 220, 280),
    ("launch-logo@2x.png", 440, 560),
    ("launch-logo@3x.png", 660, 840),
]
for (name, w, h) in launchTargets {
    let img = rasterizeSVG(at: launchSVGURL, width: w, height: h, opaque: false)
    writePNG(img, to: launchDir.appendingPathComponent(name))
}
