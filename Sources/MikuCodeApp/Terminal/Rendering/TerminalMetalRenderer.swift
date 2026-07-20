import AppKit
import CoreGraphics
import Metal
import MetalKit

@MainActor
final class TerminalMetalRenderer: NSObject, TerminalOutputRendering, MTKViewDelegate {
    let backend: TerminalRenderingBackend = .metal
    var onPermanentFailure: (() -> Void)?
    var view: NSView { metalView }
    private(set) var textureLayout: TerminalTextureLayout?

    private let metalView: MTKView
    private let device: any MTLDevice
    private let commandQueue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState
    private var texture: (any MTLTexture)?
    private var context: CGContext?
    private var renderedText: NSAttributedString?

    /// Exposed for tests to assert the texture is reused across content-only
    /// updates and only reallocated when the layout changes.
    var textureForTesting: (any MTLTexture)? { texture }

    static func makeDefault() -> TerminalMetalRenderer? {
        guard let device = TerminalMetalCapability.defaultDevice() else { return nil }
        return TerminalMetalRenderer(device: device)
    }

    init?(device: any MTLDevice) {
        let metalView = MTKView(frame: .zero, device: device)
        guard metalView.device != nil,
              let commandQueue = device.makeCommandQueue(),
              let pipeline = Self.makePipeline(device: device)
        else { return nil }

        self.metalView = metalView
        self.device = device
        self.commandQueue = commandQueue
        self.pipeline = pipeline
        super.init()

        metalView.delegate = self
        metalView.colorPixelFormat = .bgra8Unorm
        metalView.clearColor = MTLClearColorMake(0, 0, 0, 0)
        metalView.framebufferOnly = true
        metalView.autoResizeDrawable = false
        metalView.enableSetNeedsDisplay = true
        metalView.isPaused = true
        metalView.wantsLayer = true
        metalView.layer?.isOpaque = false
    }

    func render(
        attributedText: NSAttributedString,
        viewportSize: CGSize,
        backingScale: CGFloat
    ) -> Bool {
        guard let layout = TerminalMetalCapability.textureLayout(
            for: viewportSize,
            backingScale: backingScale
        ) else {
            return viewportSize.width <= 0 || viewportSize.height <= 0
        }
        // The host (`TerminalOutputHostView.update`) already dedupes content via
        // `isEqual` and, on any content change, forwards a freshly built immutable
        // `NSAttributedString(attributedString:)` snapshot. Because that instance is
        // immutable and never reused for different content, object identity is a
        // sufficient (and cheaper) skip check — no second content comparison or
        // defensive copy is needed here.
        if textureLayout == layout, renderedText === attributedText {
            return true
        }

        // Reallocate the CGContext + MTLTexture only when the layout (dimensions or
        // rasterScale/backing scale) changes; otherwise reuse them and update via
        // `texture.replace`.
        if textureLayout != layout || context == nil || texture == nil {
            guard let context = makeContext(layout: layout),
                  let texture = makeTexture(layout: layout)
            else { return false }
            self.context = context
            self.texture = texture
        }
        guard let context, let texture else { return false }

        rasterize(
            attributedText: attributedText,
            viewportSize: viewportSize,
            layout: layout,
            into: context
        )
        guard let bytes = context.data else { return false }
        texture.replace(
            region: MTLRegionMake2D(0, 0, layout.width, layout.height),
            mipmapLevel: 0,
            withBytes: bytes,
            bytesPerRow: layout.width * 4
        )

        textureLayout = layout
        renderedText = attributedText
        metalView.drawableSize = CGSize(width: layout.width, height: layout.height)
        metalView.setNeedsDisplay(metalView.bounds)
        return true
    }

    func draw(in view: MTKView) {
        guard let texture,
              let renderPass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable
        else { return }
        guard let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPass)
        else {
            onPermanentFailure?()
            return
        }

        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    private func makeContext(layout: TerminalTextureLayout) -> CGContext? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(
            data: nil,
            width: layout.width,
            height: layout.height,
            bitsPerComponent: 8,
            bytesPerRow: layout.width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue
        )
    }

    private func makeTexture(layout: TerminalTextureLayout) -> (any MTLTexture)? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: layout.width,
            height: layout.height,
            mipmapped: false
        )
        descriptor.storageMode = .managed
        descriptor.usage = .shaderRead
        return device.makeTexture(descriptor: descriptor)
    }

    private func rasterize(
        attributedText: NSAttributedString,
        viewportSize: CGSize,
        layout: TerminalTextureLayout,
        into context: CGContext
    ) {
        // Bracket the CTM mutations with save/restore so a reused context never
        // accumulates transforms across frames.
        context.saveGState()
        context.clear(CGRect(x: 0, y: 0, width: layout.width, height: layout.height))
        context.translateBy(x: 0, y: CGFloat(layout.height))
        context.scaleBy(x: layout.rasterScale, y: -layout.rasterScale)
        let graphicsContext = NSGraphicsContext(cgContext: context, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphicsContext
        attributedText.draw(
            with: NSRect(
                x: MikuVisualTokens.terminalPaddingX,
                y: MikuVisualTokens.terminalPaddingY,
                width: max(0, viewportSize.width - MikuVisualTokens.terminalPaddingX * 2),
                height: max(0, viewportSize.height - MikuVisualTokens.terminalPaddingY * 2)
            ),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        NSGraphicsContext.restoreGraphicsState()
        context.restoreGState()
    }

    private static func makePipeline(device: any MTLDevice) -> (any MTLRenderPipelineState)? {
        guard let library = try? device.makeLibrary(source: shaderSource, options: nil),
              let vertex = library.makeFunction(name: "terminalVertex"),
              let fragment = library.makeFunction(name: "terminalFragment")
        else { return nil }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        let colorAttachment = descriptor.colorAttachments[0]
        colorAttachment?.isBlendingEnabled = true
        colorAttachment?.sourceRGBBlendFactor = .one
        colorAttachment?.destinationRGBBlendFactor = .oneMinusSourceAlpha
        colorAttachment?.sourceAlphaBlendFactor = .one
        colorAttachment?.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct TerminalVertexOutput {
        float4 position [[position]];
        float2 textureCoordinate;
    };

    vertex TerminalVertexOutput terminalVertex(uint vertexID [[vertex_id]]) {
        constexpr float2 positions[] = {
            {-1.0, -1.0}, {1.0, -1.0}, {-1.0, 1.0}, {1.0, 1.0}
        };
        constexpr float2 textureCoordinates[] = {
            {0.0, 1.0}, {1.0, 1.0}, {0.0, 0.0}, {1.0, 0.0}
        };
        TerminalVertexOutput output;
        output.position = float4(positions[vertexID], 0.0, 1.0);
        output.textureCoordinate = textureCoordinates[vertexID];
        return output;
    }

    fragment float4 terminalFragment(
        TerminalVertexOutput input [[stage_in]],
        texture2d<float> terminalTexture [[texture(0)]]
    ) {
        constexpr sampler textureSampler(filter::linear, address::clamp_to_edge);
        return terminalTexture.sample(textureSampler, input.textureCoordinate);
    }
    """
}
