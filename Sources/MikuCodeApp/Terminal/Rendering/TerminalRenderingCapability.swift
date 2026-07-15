import AppKit
import Metal

enum TerminalRenderingBackend: Equatable {
    case metal
    case appKitFallback
}

struct TerminalTextureLayout: Equatable {
    let width: Int
    let height: Int
    let rasterScale: CGFloat
}

enum TerminalMetalCapability {
    static let maximumTextureDimension = 4_096

    static func defaultDevice() -> (any MTLDevice)? {
        MTLCreateSystemDefaultDevice()
    }

    static func textureLayout(
        for viewportSize: CGSize,
        backingScale: CGFloat,
        maximumDimension: Int = maximumTextureDimension
    ) -> TerminalTextureLayout? {
        guard viewportSize.width.isFinite,
              viewportSize.height.isFinite,
              viewportSize.width > 0,
              viewportSize.height > 0,
              maximumDimension > 0
        else { return nil }

        let preferredScale = backingScale.isFinite && backingScale > 0 ? backingScale : 1
        let boundedScale = min(
            preferredScale,
            CGFloat(maximumDimension) / viewportSize.width,
            CGFloat(maximumDimension) / viewportSize.height
        )
        let width = min(maximumDimension, max(1, Int(ceil(viewportSize.width * boundedScale))))
        let height = min(maximumDimension, max(1, Int(ceil(viewportSize.height * boundedScale))))
        return TerminalTextureLayout(width: width, height: height, rasterScale: boundedScale)
    }
}

@MainActor
protocol TerminalOutputRendering: AnyObject {
    var view: NSView { get }
    var backend: TerminalRenderingBackend { get }
    var onPermanentFailure: (() -> Void)? { get set }

    func render(
        attributedText: NSAttributedString,
        viewportSize: CGSize,
        backingScale: CGFloat
    ) -> Bool
}
