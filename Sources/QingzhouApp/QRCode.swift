import Foundation
import SwiftUI

#if canImport(CoreImage)
import CoreImage
import CoreImage.CIFilterBuiltins
#endif

#if canImport(UIKit)
import UIKit
public typealias PlatformImage = UIImage
#elseif canImport(AppKit)
import AppKit
public typealias PlatformImage = NSImage
#endif

/// 生成二维码图片。失败时返回 nil（极少发生，仅当输入超过 QR 容量或尺寸非正）。
public enum QRCode {
    #if canImport(CoreImage)
    /// Apple 文档明确 `CIContext` 为线程安全不可变对象；Xcode 16.4 / macOS 15.5 SDK 尚未标注 Sendable。
    private nonisolated(unsafe) static let sharedContext = CIContext()
    #endif

    public static func generate(from text: String, size: CGFloat = 240) -> PlatformImage? {
        #if canImport(CoreImage)
        guard size > 0, size.isFinite else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage, output.extent.width > 0 else { return nil }
        let scale = size / output.extent.width
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = sharedContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        #if canImport(UIKit)
        return UIImage(cgImage: cg)
        #elseif canImport(AppKit)
        return NSImage(cgImage: cg, size: NSSize(width: size, height: size))
        #endif
        #else
        return nil
        #endif
    }
}

/// SwiftUI 友好的二维码视图。
public struct QRCodeView: View {
    public let text: String
    public let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    public init(text: String, size: CGFloat = 240) {
        self.text = text
        self.size = size
    }

    public var body: some View {
        let palette = JinghaiPalette(colorScheme: colorScheme)
        if let image = QRCode.generate(from: text, size: size) {
            #if canImport(UIKit)
            Image(uiImage: image)
                .interpolation(.none)
                .resizable()
                .frame(width: size, height: size)
            #elseif canImport(AppKit)
            Image(nsImage: image)
                .interpolation(.none)
                .resizable()
                .frame(width: size, height: size)
            #endif
        } else {
            Text("二维码生成失败").foregroundStyle(palette.danger)
        }
    }
}
