import ImageIO
import MetalKit
import OlympiaCore
import SwiftUI
import os

/// An orb whose picture is a Metal shader: its painter keeps the animation
/// and hands the shader its numbers for each frame.
protocol ShaderOrbPainter: AnyObject {
    /// The shader's text and the names of its vertex and fragment functions.
    static var shader: (source: String, vertex: String, fragment: String) { get }
    var palette: OrbPalette { get set }
    func advance(to now: TimeInterval, state: OrbState, rawLevel: Double, cue: WorkshopCue)
    /// The numbers the fragment function reads, for a view of this many
    /// pixels. `overflow` is the share of the orb's frame the view adds on
    /// each edge.
    func values(width: Double, height: Double, overflow: Double) -> [Float]
}

/// Draws the fluid-glass orb and the iridescent bubble with Metal: the
/// other orbs are SwiftUI drawings, these are computed pixel by pixel on
/// the graphics chip.
final class ShaderOrbRenderer: NSObject, MTKViewDelegate {
    var state = OrbState.offline
    var cue = WorkshopCue.none
    var palette: OrbPalette {
        get { painter.palette }
        set { painter.palette = newValue }
    }

    private let painter: any ShaderOrbPainter

    init(_ painter: any ShaderOrbPainter) {
        self.painter = painter
    }

    private var pipeline: MTLRenderPipelineState?
    private var queue: MTLCommandQueue?
    #if DEBUG
    private var snapshotStart = 0.0
    private var snapshotTaken = false
    private var snapshotTimer: Timer?
    #endif
    private static let log = Logger(subsystem: "com.merlin.olympia", category: "orb")

    /// Prepares the view and compiles the shader in the background; until
    /// that is done (a fraction of a second) the view stays empty.
    func attach(to view: MTKView) {
        guard let device = MTLCreateSystemDefaultDevice() else {
            Self.log.error("OLYMPIA shader orb: no Metal device")
            return
        }
        view.device = device
        view.delegate = self
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.framebufferOnly = true
        #if DEBUG
        if Self.snapshotPath != nil {
            view.framebufferOnly = false
            // A Metal view stops drawing while its window is hidden or the
            // display sleeps: a test run draws its frames itself.
            view.isPaused = true
            snapshotTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak view] _ in
                view?.draw()
            }
        }
        #endif
        view.preferredFramesPerSecond = 60
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        queue = device.makeCommandQueue()
        let shader = type(of: painter).shader
        device.makeLibrary(source: shader.source, options: nil) { [weak self] library, error in
            guard let library else {
                Self.log.error("OLYMPIA shader orb shader: \(error?.localizedDescription ?? "unknown error", privacy: .public)")
                return
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: shader.vertex)
            descriptor.fragmentFunction = library.makeFunction(name: shader.fragment)
            // The shader gives colour already multiplied by its opacity.
            let colour = descriptor.colorAttachments[0]!
            colour.pixelFormat = .bgra8Unorm
            colour.isBlendingEnabled = true
            colour.sourceRGBBlendFactor = .one
            colour.destinationRGBBlendFactor = .oneMinusSourceAlpha
            colour.sourceAlphaBlendFactor = .one
            colour.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            do {
                let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
                DispatchQueue.main.async { self?.pipeline = pipeline }
            } catch {
                Self.log.error("OLYMPIA shader orb pipeline: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = Date.timeIntervalSinceReferenceDate
        #if DEBUG
        let started = CACurrentMediaTime()
        #endif
        painter.advance(to: now, state: state, rawLevel: SoundLevel.shared.level(for: state, at: now), cue: cue)
        guard let pipeline, let queue,
              view.drawableSize.width > 0, view.drawableSize.height > 0,
              let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass)
        else { return }
        let values = painter.values(width: view.drawableSize.width, height: view.drawableSize.height,
                                    overflow: Orb.overflow)
        encoder.setRenderPipelineState(pipeline)
        values.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        #if DEBUG
        let copy = snapshotCopy(of: drawable.texture, with: commands, at: now)
        commands.addCompletedHandler { buffer in
            let seconds = buffer.gpuEndTime - buffer.gpuStartTime
            DispatchQueue.main.async { FrameMeter.shared.gpu(seconds) }
        }
        #endif
        commands.present(drawable)
        commands.commit()
        #if DEBUG
        if let copy {
            commands.waitUntilCompleted()
            Self.write(copy)
        }
        #endif
        #if DEBUG
        FrameMeter.shared.frame(at: now, drawing: CACurrentMediaTime() - started)
        #endif
    }
}

#if DEBUG
// `OLYMPIA_TEST_SNAPSHOT=/path/to.png` also writes what this view drew, six
// seconds in (`OLYMPIA_TEST_SNAPSHOT_AFTER`), next to it as `to-metal.png`:
// a picture of a window does not include what Metal draws.
extension ShaderOrbRenderer {
    static let snapshotPath = ProcessInfo.processInfo.environment["OLYMPIA_TEST_SNAPSHOT"]
        .map { $0.replacingOccurrences(of: ".png", with: "-metal.png") }
    private static let snapshotDelay = ProcessInfo.processInfo.environment["OLYMPIA_TEST_SNAPSHOT_AFTER"]
        .flatMap(Double.init) ?? 6

    private func snapshotCopy(of texture: MTLTexture, with commands: MTLCommandBuffer, at now: TimeInterval) -> MTLTexture? {
        guard Self.snapshotPath != nil, !snapshotTaken else { return nil }
        if snapshotStart == 0 { snapshotStart = now }
        guard now - snapshotStart > Self.snapshotDelay else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: texture.pixelFormat, width: texture.width, height: texture.height, mipmapped: false)
        descriptor.storageMode = .shared
        guard let copy = texture.device.makeTexture(descriptor: descriptor),
              let blit = commands.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: texture, to: copy)
        blit.endEncoding()
        snapshotTaken = true
        return copy
    }

    private static func write(_ texture: MTLTexture) {
        guard let path = snapshotPath else { return }
        let (width, height) = (texture.width, texture.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space, bitmapInfo: info),
              let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
    }
}
#endif

#if os(iOS)
struct ShaderOrbView: UIViewRepresentable {
    /// `.fluid` or `.bubble`. A view keeps the shader it started with: give
    /// it a new identity (`.id(style)`) when the style changes.
    var style: OrbStyle
    var state: OrbState
    var cue: WorkshopCue
    var palette = OrbPalette.sphere

    func makeCoordinator() -> ShaderOrbRenderer {
        ShaderOrbRenderer(style == .bubble ? BubblePainter() : FluidPainter())
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.isOpaque = false
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        context.coordinator.palette = palette
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        context.coordinator.state = state
        context.coordinator.cue = cue
        context.coordinator.palette = palette
    }
}
#else
struct ShaderOrbView: NSViewRepresentable {
    /// `.fluid` or `.bubble`. A view keeps the shader it started with: give
    /// it a new identity (`.id(style)`) when the style changes.
    var style: OrbStyle
    var state: OrbState
    var cue: WorkshopCue
    var palette = OrbPalette.sphere

    func makeCoordinator() -> ShaderOrbRenderer {
        ShaderOrbRenderer(style == .bubble ? BubblePainter() : FluidPainter())
    }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView()
        view.layer?.isOpaque = false
        context.coordinator.palette = palette
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        context.coordinator.state = state
        context.coordinator.cue = cue
        context.coordinator.palette = palette
    }
}
#endif
