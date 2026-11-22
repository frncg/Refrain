import Accelerate
import AppKit
import Metal
import MetalKit
import SwiftUI

/// What a background shader is drawn from. `frame` gives the inputs that change over time, from
/// the seconds since the view appeared (so the shader's float time stays precise); it's called on
/// each frame outside SwiftUI, so reading observed state in it doesn't invalidate any view.
struct ShaderInputs {
    /// The fragment function (each background's `.metal` file has one wrapping its shader).
    var function: String
    var dominant: Color
    var accents: [Color] = []
    var images: [CGImage] = []
    /// Drawn over the background in order, blended, each from a vertex function that places
    /// `vertexCount` vertices.
    var meshes: [ShaderMesh] = []
    var frame: (Float) -> ShaderFrame
}

struct ShaderMesh {
    enum Blend { case alpha, additive }

    var vertex: String
    var fragment: String
    var vertexCount: Int
    var primitive: MTLPrimitiveType = .triangle
    var blend = Blend.alpha
    /// Meshes are multisampled, so their edges don't stair-step.
    static let samples = 4
}

struct ShaderFrame {
    var time: Float
    var pulse: Float = 0
    /// A slow phase the swirl drifts by (not the song's progress: no background follows that).
    var drift: Float = 0
    var saturation: Float = 1
}

/// Fills the view with a background shader redrawn at 30fps, in a `CAMetalLayer` driven by its own
/// display link. As a SwiftUI `TimelineView` with a `colorEffect`, each frame rebuilt the window's
/// display list, which kept the main thread busy. On big views it renders at a lower resolution,
/// within `pixelBudget`, and the layer scales the result up: the backgrounds are soft, and a
/// full-screen player window is about 7 million pixels a frame.
struct ShaderCanvas: NSViewRepresentable {
    /// The most pixels a frame renders.
    var pixelBudget: CGFloat = Self.defaultPixelBudget
    let inputs: ShaderInputs

    static let defaultPixelBudget: CGFloat = 2_000_000

    func makeNSView(context: Context) -> ShaderView {
        ShaderView()
    }

    func updateNSView(_ view: ShaderView, context: Context) {
        view.update(inputs: inputs, pixelBudget: pixelBudget, paused: !context.environment.isWindowVisible)
    }

    static func dismantleNSView(_ view: ShaderView, coordinator: ()) {
        view.stop()
    }

    static func renderScale(for size: CGSize, displayScale: CGFloat, pixelBudget: CGFloat = defaultPixelBudget) -> CGFloat {
        let pixels = size.width * size.height * displayScale * displayScale
        return pixels > pixelBudget ? (pixelBudget / pixels).squareRoot() : 1
    }
}

final class ShaderView: NSView {
    static let frameRate = CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30)

    private var inputs: ShaderInputs?
    private var pixelBudget = ShaderCanvas.defaultPixelBudget
    private var paused = false
    private var link: CADisplayLink?
    private let start = CACurrentMediaTime()
    private var lastFrame: CFTimeInterval = 0

    private var multisample: MTLTexture?
    private var textures: [MTLTexture] = []
    private var images: [CGImage] = []
    private var dominant = SIMD4<Float>(0, 0, 0, 1)
    private var accentColors: [Color] = []
    private var accents: MTLBuffer?
    private var accentCount: Int32 = 0

    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    required init?(coder: NSCoder) { fatalError() }

    override func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.device = ShaderRenderer.shared?.device
        layer.pixelFormat = .bgra8Unorm
        // The shaders work in gamma-encoded sRGB, as SwiftUI's did.
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.contentsGravity = .resize
        layer.magnificationFilter = .linear
        layer.allowsNextDrawableTimeout = true
        return layer
    }

    func update(inputs: ShaderInputs, pixelBudget: CGFloat, paused: Bool) {
        if inputs.images.count != images.count || zip(inputs.images, images).contains(where: { $0 !== $1 }) {
            images = inputs.images
            textures = images.compactMap { ShaderRenderer.shared?.texture(for: $0) }
        }
        if inputs.accents != accentColors || accents == nil {
            accentColors = inputs.accents
            accents = ShaderRenderer.shared?.halfColorBuffer(inputs.accents)
            accentCount = Int32(inputs.accents.count)
        }
        dominant = ShaderRenderer.components(inputs.dominant)
        self.inputs = inputs
        self.pixelBudget = pixelBudget
        if paused != self.paused {
            self.paused = paused
            updateLink()
        }
        if link == nil { render() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        if let window {
            // A closed window keeps its views, and the link with them: it would go on drawing.
            NotificationCenter.default.addObserver(self, selector: #selector(windowChanged), name: NSWindow.willCloseNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(windowChanged), name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        updateLink()
    }

    @objc private func windowChanged(_ notification: Notification) {
        if notification.name == NSWindow.willCloseNotification {
            stop()
        } else if link == nil, window?.isVisible == true {
            updateLink()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        render()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        render()
    }

    /// The link retains this view, so it's invalidated whenever the view leaves its window.
    func stop() {
        link?.invalidate()
        link = nil
    }

    private func updateLink() {
        stop()
        guard let window, window.isVisible, !paused else { return }
        let link = displayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = Self.frameRate
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        // The link may still run faster on some displays.
        guard link.targetTimestamp - lastFrame >= 1.0 / 30 - 0.004 else { return }
        lastFrame = link.targetTimestamp
        render()
    }

    private func render() {
        guard let renderer = ShaderRenderer.shared, let inputs, let window,
              bounds.width > 0, bounds.height > 0 else { return }
        let displayScale = window.backingScaleFactor
        let scale = ShaderCanvas.renderScale(for: bounds.size, displayScale: displayScale, pixelBudget: pixelBudget)
        // The size the shader sees, in points of the scaled-down view, as SwiftUI's `colorEffect` did.
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        let pixels = CGSize(width: max((size.width * displayScale).rounded(), 1), height: max((size.height * displayScale).rounded(), 1))
        if metalLayer.drawableSize != pixels { metalLayer.drawableSize = pixels }

        if !inputs.meshes.isEmpty {
            multisample = renderer.multisampleTexture(width: Int(pixels.width), height: Int(pixels.height), reusing: multisample)
        }
        let frame = inputs.frame(Float(CACurrentMediaTime() - start))
        renderer.draw(
            inputs,
            in: metalLayer,
            size: SIMD2(Float(size.width), Float(size.height)),
            pixels: SIMD2(Float(pixels.width), Float(pixels.height)),
            frame: frame,
            dominant: dominant,
            textures: textures,
            accents: accents,
            accentCount: accentCount,
            multisample: multisample,
            pixelsPerPoint: Float(scale * displayScale)
        )
    }
}

/// The Metal device, queue and pipelines the backgrounds share.
@MainActor
final class ShaderRenderer {
    static let shared = ShaderRenderer()

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let library: MTLLibrary
    private let loader: MTKTextureLoader
    private var pipelines: [String: MTLRenderPipelineState] = [:]

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else { return nil }
        self.device = device
        self.queue = queue
        self.library = library
        loader = MTKTextureLoader(device: device)
    }

    /// A colour's gamma-encoded sRGB components, as SwiftUI hands them to a shader.
    static func components(_ color: Color) -> SIMD4<Float> {
        let resolved = color.resolve(in: EnvironmentValues())
        return SIMD4(resolved.red, resolved.green, resolved.blue, resolved.opacity)
    }

    /// The image's stored values, not decoded from sRGB, as SwiftUI hands them to a shader.
    func texture(for image: CGImage) -> MTLTexture? {
        try? loader.newTexture(cgImage: image, options: [
            .SRGB: false,
            .textureUsage: MTLTextureUsage.shaderRead.rawValue,
            .textureStorageMode: MTLStorageMode.private.rawValue,
        ])
    }

    /// Colours as `half4`s, for a shader's colour array; never empty.
    func halfColorBuffer(_ colors: [Color]) -> MTLBuffer? {
        var floats = (colors.isEmpty ? [Color.black] : colors).flatMap { color -> [Float] in
            let c = Self.components(color)
            return [c.x, c.y, c.z, c.w]
        }
        var halves = [UInt16](repeating: 0, count: floats.count)
        floats.withUnsafeMutableBytes { source in
            halves.withUnsafeMutableBytes { destination in
                var src = vImage_Buffer(data: source.baseAddress, height: 1, width: vImagePixelCount(source.count / 4), rowBytes: source.count)
                var dst = vImage_Buffer(data: destination.baseAddress, height: 1, width: vImagePixelCount(destination.count / 2), rowBytes: destination.count)
                _ = vImageConvert_PlanarFtoPlanar16F(&src, &dst, vImage_Flags(kvImageNoFlags))
            }
        }
        return device.makeBuffer(bytes: halves, length: halves.count * 2)
    }

    private func pipeline(vertex: String, fragment: String, samples: Int, blend: ShaderMesh.Blend?) -> MTLRenderPipelineState? {
        let key = "\(vertex) \(fragment) \(samples) \(String(describing: blend))"
        if let pipeline = pipelines[key] { return pipeline }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: vertex)
        descriptor.fragmentFunction = library.makeFunction(name: fragment)
        descriptor.rasterSampleCount = samples
        let color = descriptor.colorAttachments[0]!
        color.pixelFormat = .bgra8Unorm
        switch blend {
        case .alpha:
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .sourceAlpha
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.sourceAlphaBlendFactor = .one
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        case .additive:
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .one
            color.destinationRGBBlendFactor = .one
            color.sourceAlphaBlendFactor = .zero
            color.destinationAlphaBlendFactor = .one
        case nil:
            break
        }
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        pipelines[key] = pipeline
        return pipeline
    }

    /// A multisampled target for a mesh, kept while the drawable's size stays the same.
    func multisampleTexture(width: Int, height: Int, reusing texture: MTLTexture?) -> MTLTexture? {
        if let texture, texture.width == width, texture.height == height { return texture }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.textureType = .type2DMultisample
        descriptor.sampleCount = ShaderMesh.samples
        descriptor.usage = .renderTarget
        descriptor.storageMode = device.supportsFamily(.apple1) ? .memoryless : .private
        return device.makeTexture(descriptor: descriptor)
    }

    func draw(
        _ inputs: ShaderInputs, in layer: CAMetalLayer, size: SIMD2<Float>, pixels: SIMD2<Float>,
        frame: ShaderFrame, dominant: SIMD4<Float>, textures: [MTLTexture], accents: MTLBuffer?, accentCount: Int32,
        multisample: MTLTexture?, pixelsPerPoint: Float
    ) {
        let samples = inputs.meshes.isEmpty ? 1 : ShaderMesh.samples
        guard let background = pipeline(vertex: "backgroundVertex", fragment: inputs.function, samples: samples, blend: nil),
              samples == 1 || multisample != nil,
              let drawable = layer.nextDrawable(),
              let commands = queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        if let multisample, samples > 1 {
            pass.colorAttachments[0].texture = multisample
            pass.colorAttachments[0].resolveTexture = drawable.texture
            pass.colorAttachments[0].storeAction = .multisampleResolve
        } else {
            pass.colorAttachments[0].texture = drawable.texture
            pass.colorAttachments[0].storeAction = .store
        }
        pass.colorAttachments[0].loadAction = .dontCare
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        // Layout shared with the shaders: (size, position per pixel), (time, pulse, drift,
        // saturation), the dominant colour, then the accents and their count.
        var geometry = SIMD4(size.x, size.y, size.x / pixels.x, size.y / pixels.y)
        var parameters = SIMD4(frame.time, frame.pulse, frame.drift, frame.saturation)
        var dominant = dominant
        var count = accentCount
        encoder.setRenderPipelineState(background)
        encoder.setFragmentBytes(&geometry, length: MemoryLayout.size(ofValue: geometry), index: 0)
        encoder.setFragmentBytes(&parameters, length: MemoryLayout.size(ofValue: parameters), index: 1)
        encoder.setFragmentBytes(&dominant, length: MemoryLayout.size(ofValue: dominant), index: 2)
        encoder.setFragmentBuffer(accents, offset: 0, index: 3)
        encoder.setFragmentBytes(&count, length: MemoryLayout.size(ofValue: count), index: 4)
        for (index, texture) in textures.enumerated() {
            encoder.setFragmentTexture(texture, index: index)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        // Meshes also get the drawable's pixels per point (of the view), for point sizes.
        var pointScale = pixelsPerPoint
        for mesh in inputs.meshes {
            guard let pipeline = pipeline(vertex: mesh.vertex, fragment: mesh.fragment, samples: samples, blend: mesh.blend) else { continue }
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBytes(&geometry, length: MemoryLayout.size(ofValue: geometry), index: 0)
            encoder.setVertexBytes(&parameters, length: MemoryLayout.size(ofValue: parameters), index: 1)
            encoder.setVertexBytes(&pointScale, length: MemoryLayout.size(ofValue: pointScale), index: 2)
            encoder.setFragmentBytes(&parameters, length: MemoryLayout.size(ofValue: parameters), index: 1)
            encoder.setFragmentBytes(&dominant, length: MemoryLayout.size(ofValue: dominant), index: 2)
            encoder.drawPrimitives(type: mesh.primitive, vertexStart: 0, vertexCount: mesh.vertexCount)
        }
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }
}
