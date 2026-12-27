import OlympiaCore
import os
import QuartzCore
import SwiftUI

// The orb: a sphere of ribbons of light around a pool of blue, drawn frame by
// frame in a Canvas — no image, no asset. Design: the "Sphere study" canvas of
// 2026-12-24 (ribbon artboard, Sphere palette); the shape and the motion are
// in OlympiaCore (`OrbRibbons.swift`), this file only paints. The privacy look
// and the gold workshop strand are Olympia's own.

/// The rest of the interface names its colours this way.
typealias RGB = OrbColor

extension OrbLook {
    // Interface accents (thread markers, captions, buttons). The orb itself
    // no longer uses them: green says "you can speak", blue "I am working".
    static let green = OrbColor(0x57ED7D)
    static let blue = OrbColor(0x05AEFF)
}

extension OrbColor {
    func color(_ opacity: Double = 1) -> Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: min(1, max(0, opacity)))
    }

    /// A colour for additive drawing. Light that adds up can exceed what one
    /// fill can carry: past full opacity, the colour itself gets brighter.
    func light(_ amount: Double) -> Color {
        if amount <= 1 {
            return Color(.sRGB, red: r, green: g, blue: b, opacity: max(0, amount))
        }
        return Color(.sRGB, red: min(1, r * amount), green: min(1, g * amount), blue: min(1, b * amount), opacity: 1)
    }
}

/// Paints one orb. Keeps the animation memory and the buffers between frames.
final class OrbPainter {
    let animator = OrbAnimator()
    private let shape = OrbShape.standard
    private var strip = OrbStrip()
    private var strandStrip = OrbStrip()
    private var points = OrbPoints()
    private var glow: [GlowPatch] = []

    /// The design draws the picture, then lays three blurred copies of it
    /// back over itself. Here the finest copy is folded into the sharp
    /// drawing and the two wider ones are drawn as blurred layers of a
    /// simpler shape, so the ribbons are only drawn in full once.
    private static let sharpGain = 1.3
    private static let smoothGain = 2.0
    private static let glowLayers: [(radius: Double, weight: Double)] = [(0.012, 0.36), (0.03, 0.36)]

    private static let gold = OrbColor(0xFFD479)
    private static let amber = OrbColor(0xFFB040)

    /// A piece of ribbon for the glow layers.
    private struct GlowPatch {
        var path: Path
        var color: OrbColor
        var amount: Double
    }

    /// A strip in canvas points.
    private struct OrbPoints {
        var x = [Double](repeating: 0, count: OrbShape.segments)
        var y = [Double](repeating: 0, count: OrbShape.segments)
        var w = [Double](repeating: 0, count: OrbShape.segments)

        mutating func place(_ strip: OrbStrip, center: CGPoint, radius: Double) {
            for k in 0..<OrbShape.segments {
                x[k] = center.x + strip.x[k] * radius
                y[k] = center.y + strip.y[k] * radius
                w[k] = strip.width[k] * radius
            }
        }
    }

    /// The piece of ribbon between two points, from `lo` to `hi` across its
    /// width (-0.5 … 0.5, the hot edge on the positive side).
    private func quad(_ strip: OrbStrip, _ k: Int, _ q: Int, _ lo: Double, _ hi: Double) -> Path {
        let (ax, ay) = (strip.nx[k] * points.w[k], strip.ny[k] * points.w[k])
        let (bx, by) = (strip.nx[q] * points.w[q], strip.ny[q] * points.w[q])
        var path = Path()
        path.move(to: CGPoint(x: points.x[k] + ax * lo, y: points.y[k] + ay * lo))
        path.addLine(to: CGPoint(x: points.x[k] + ax * hi, y: points.y[k] + ay * hi))
        path.addLine(to: CGPoint(x: points.x[q] + bx * hi, y: points.y[q] + by * hi))
        path.addLine(to: CGPoint(x: points.x[q] + bx * lo, y: points.y[q] + by * lo))
        path.closeSubpath()
        return path
    }

    private func edge(_ strip: OrbStrip, _ k: Int, _ q: Int, _ at: Double) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: points.x[k] + strip.nx[k] * points.w[k] * at,
                              y: points.y[k] + strip.ny[k] * points.w[k] * at))
        path.addLine(to: CGPoint(x: points.x[q] + strip.nx[q] * points.w[q] * at,
                                 y: points.y[q] + strip.ny[q] * points.w[q] * at))
        return path
    }

    private static func near(_ strip: OrbStrip, _ k: Int, _ q: Int) -> Double {
        0.5 + 0.5 * max(-1, min(1, (strip.z[k] + strip.z[q]) * 1.5))
    }

    /// `hairline`: the thinnest line and the smallest ember, in points. A
    /// small orb (the Mac's floating ball) would lose them otherwise.
    func draw(_ context: inout GraphicsContext, _ size: CGSize, large: Bool, hairline: Double = 0) {
        let side = Double(min(size.width, size.height)) / (1 + 2 * Orb.overflow)
        guard side > 8 else { return }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let whole = Path(CGRect(origin: .zero, size: size))
        let look = animator.look
        let glowLevel = animator.glow
        let spread = animator.spread
        // A small orb keeps its proportions instead of saturating.
        // The sphere's radius as a share of the frame: 0.33 leaves room for
        // the glow inside the frame, 0.40 puts the settled strand on its edge.
        let share = large ? 0.40 : 0.33
        let scale = side / 680 * share / 0.33
        let radius = side * share * animator.swell
        let n = OrbShape.segments
        let tau = 2 * Double.pi

        // Light adds up, as it does in the design.
        context.blendMode = .plusLighter

        // Light pooled inside the sphere, hugging the lower rim.
        let lip = look.pool.mixed(with: .white, 0.42)
        let pool = min(1.2, glowLevel * glowLevel * 0.85 + 0.7 * animator.poolFlash) * Self.smoothGain
        context.drawLayer { layer in
            layer.clipToLayer { mask in
                mask.fill(whole, with: .radialGradient(
                    Gradient(colors: [.white, .white.opacity(0)]),
                    center: center, startRadius: radius * 0.8, endRadius: radius * 0.99))
            }
            let low = CGPoint(x: center.x, y: center.y + radius)
            layer.fill(whole, with: .radialGradient(
                Gradient(stops: [
                    .init(color: lip.light(0.9 * pool), location: 0),
                    .init(color: look.pool.light(0.85 * pool), location: 0.16),
                    .init(color: look.pool.light(0.3 * pool), location: 0.5),
                    .init(color: look.pool.light(0.07 * pool), location: 0.8),
                    .init(color: look.pool.light(0), location: 1),
                ]),
                center: low, startRadius: 0, endRadius: radius * 1.35))
        }

        // Ambient light under and around the silhouette.
        let under = CGPoint(x: center.x, y: center.y + 0.75 * radius)
        context.fill(whole, with: .radialGradient(
            Gradient(colors: [look.pool.light(0.2 * glowLevel * Self.smoothGain), look.pool.light(0)]),
            center: under, startRadius: 0, endRadius: radius * 0.85))
        context.fill(whole, with: .radialGradient(
            Gradient(stops: [
                .init(color: look.ribbonA.light(0), location: 0),
                .init(color: look.ribbonA.light(0.1 * glowLevel * Self.smoothGain), location: 0.25),
                .init(color: look.ribbonA.light(0), location: 1),
            ]),
            center: center, startRadius: radius * 0.8, endRadius: radius * 1.5))

        // The ribbons: wide, soft bands of light on tilted rings. Each swells
        // into a bright head and thins into a tail, with a hot line on one edge.
        glow.removeAll(keepingCapacity: true)
        let ghostAmount = min(1, max(0, (spread - 0.2) / 0.3))
        for ribbon in shape.ribbons + shape.ghosts {
            if ribbon.ghost, ghostAmount < 0.02 { continue }
            animator.shape(ribbon, into: &strip)
            points.place(strip, center: center, radius: radius)
            // Ghosts are faint and wide: half the pieces are enough.
            let step = ribbon.ghost ? 2 : 1
            for k in stride(from: 0, to: n, by: step) {
                let q = (k + step) % n
                let light = (strip.light[k] + strip.light[q]) / 2
                let b = light * (0.7 + 0.3 * Self.near(strip, k, q)) * glowLevel
                let m = 0.5 + 0.5 * sin((Double(k) + 0.5) / Double(n) * tau + ribbon.cph + animator.flow * 0.2)
                let body = look.ribbonA.mixed(with: look.ribbonB, max(0, min(1, 0.5 + (m - 0.5) * 0.7 + ribbon.tone)))
                if ribbon.ghost {
                    let color = ribbon.warm ? body.mixed(with: look.highlight, 0.6) : body
                    let amount = 0.06 * b * ghostAmount
                    context.fill(quad(strip, k, q, -0.5, 0.5), with: .color(color.light(amount * Self.sharpGain)))
                    if k.isMultiple(of: 4) {
                        glow.append(GlowPatch(path: quad(strip, k, (k + 4) % n, -0.5, 0.5), color: color, amount: amount))
                    }
                    continue
                }
                let warmth = ribbon.warm ? 0.55 : 0.2
                context.fill(quad(strip, k, q, -0.5, 0.5), with: .color(body.light(0.17 * b * Self.sharpGain)))
                context.fill(quad(strip, k, q, -0.08, 0.46),
                             with: .color(body.mixed(with: look.highlight, warmth).light(0.2 * b * Self.sharpGain)))
                context.fill(quad(strip, k, q, 0.2, 0.42),
                             with: .color(body.mixed(with: look.highlight, ribbon.warm ? 0.7 : 0.4)
                                 .mixed(with: .white, 0.15 * light).light(0.32 * b * light * Self.sharpGain)))
                let line = ribbon.warm ? look.highlight : body.mixed(with: .white, 0.4)
                context.stroke(edge(strip, k, q, 0.47),
                               with: .color(line.light((ribbon.warm ? 0.8 : 0.35) * b * Self.sharpGain)),
                               lineWidth: max(1.1 * scale, hairline, (ribbon.warm ? 0.04 : 0.025) * (points.w[k] + points.w[q])))
                if k.isMultiple(of: 4) {
                    // About the light the four pieces above carry, spread over the width.
                    glow.append(GlowPatch(
                        path: quad(strip, k, (k + 4) % n, -0.5, 0.5),
                        color: body.mixed(with: look.highlight, ribbon.warm ? 0.4 : 0.15),
                        amount: b * ((ribbon.warm ? 0.34 : 0.3) + 0.07 * light)))
                }
            }
        }

        // The workshop strand: one more ribbon, in gold, drawn the way the
        // others are. Building, it rises from the pool and sweeps a tilted
        // orbit as an open arc with a bright head. Ready, it settles into a
        // band just outside the sphere, and a soft ring of light spreads out
        // once to mark the moment.
        let strand = animator.shapeStrand(into: &strandStrip)
        if let strand {
            points.place(strandStrip, center: center, radius: radius)
            let band = Self.amber.mixed(with: Self.gold, 0.6)
            for k in 0..<n {
                let q = (k + 1) % n
                let light = (strandStrip.light[k] + strandStrip.light[q]) / 2
                let b = light * (0.7 + 0.3 * Self.near(strandStrip, k, q)) * strand.bright
                if b < 0.004 { continue }
                context.fill(quad(strandStrip, k, q, -0.5, 0.5), with: .color(Self.amber.light(0.2 * b * Self.sharpGain)))
                context.fill(quad(strandStrip, k, q, -0.08, 0.46), with: .color(band.light(0.24 * b * Self.sharpGain)))
                context.fill(quad(strandStrip, k, q, 0.2, 0.42),
                             with: .color(Self.gold.mixed(with: .white, 0.25 * light).light(0.36 * b * light * Self.sharpGain)))
                context.stroke(edge(strandStrip, k, q, 0.47), with: .color(Self.gold.light(0.6 * b * Self.sharpGain)),
                               lineWidth: max(1.1 * scale, hairline, 0.04 * (points.w[k] + points.w[q])))
                if k.isMultiple(of: 4) {
                    glow.append(GlowPatch(path: quad(strandStrip, k, (k + 4) % n, -0.5, 0.5),
                                          color: band, amount: b * (0.38 + 0.08 * light)))
                }
            }
            if strand.readyPulse > 0.02 {
                // One soft ring, widening as it fades: no hard edge.
                let out = 1 - strand.readyPulse
                let ringRadius = radius * strand.radius * (1 + 0.32 * out)
                let half = radius * (0.1 + 0.22 * out) / 2
                let amount = strand.readyPulse * strand.ease * Self.smoothGain
                context.fill(whole, with: .radialGradient(
                    Gradient(stops: [
                        .init(color: Self.amber.light(0), location: 0),
                        .init(color: Self.amber.light(0.07 * amount), location: 0.25),
                        .init(color: Self.amber.light(0.22 * amount), location: 0.5),
                        .init(color: Self.amber.light(0.07 * amount), location: 0.75),
                        .init(color: Self.amber.light(0), location: 1),
                    ]),
                    center: center, startRadius: ringRadius - half, endRadius: ringRadius + half))
            }
        }

        // The glow: the same ribbons, simpler and blurred, laid over the picture.
        for (blur, weight) in Self.glowLayers {
            context.drawLayer { layer in
                layer.addFilter(.blur(radius: radius * blur))
                for patch in glow {
                    layer.fill(patch.path, with: .color(patch.color.light(patch.amount * weight)))
                }
            }
        }

        // From here on, things are drawn over the light instead of added to
        // it, so they stay gold instead of washing out against the blue.
        context.blendMode = .normal

        // Embers drifting up inside, while it works.
        if look.embers > 0.02 {
            let swirl = 0.4 + 0.6 * min(look.speed, 2.5)
            for ember in shape.embers {
                let fall = (0.6 - ember.y + animator.time * ember.rise).truncatingRemainder(dividingBy: 0.8)
                let y = 0.6 - (fall < 0 ? fall + 0.8 : fall)
                let fade = sin(.pi * (y + 0.2) / 0.8)
                let reach = ember.r * max(0, 1 - y * y).squareRoot() * 0.9
                let phi = ember.phi + animator.time * ember.w * swirl
                let z = reach * sin(phi)
                let near = 0.5 + 0.5 * z
                let twinkle = 0.55 + 0.45 * sin(animator.time * ember.f + ember.p)
                let alpha = min(1, look.embers) * fade * twinkle * (0.35 + 0.65 * near)
                if alpha < 0.01 { continue }
                let x = center.x + reach * cos(phi) * radius * (1 + 0.1 * z)
                let top = center.y + y * radius * (1 + 0.1 * z)
                let r = max(hairline, ember.size * scale * 1.25 * (0.7 + 0.6 * near))
                let color = OrbColor(r: 1, g: (120 + 100 * ember.warm) / 255, b: (50 + 80 * ember.warm) / 255)
                context.fill(Path(ellipseIn: CGRect(x: x - r * 2.1, y: top - r * 2.1, width: r * 4.2, height: r * 4.2)),
                             with: .color(color.light(0.1 * alpha)))
                context.fill(Path(ellipseIn: CGRect(x: x - r, y: top - r, width: r * 2, height: r * 2)),
                             with: .color(color.light(0.95 * alpha)))
            }
        }

        // The strand's gold filament, so it stays gold where it crosses the
        // bright ribbons.
        if let strand, strand.bright > 0.01 {
            points.place(strandStrip, center: center, radius: radius)
            for k in 0..<n {
                let q = (k + 1) % n
                let light = (strandStrip.light[k] + strandStrip.light[q]) / 2
                let alpha = strand.crisp * light * light * (0.6 + 0.4 * Self.near(strandStrip, k, q)) * min(1.2, strand.bright)
                if alpha < 0.01 { continue }
                context.fill(quad(strandStrip, k, q, 0.17, 0.44),
                             with: .color(Self.amber.mixed(with: Self.gold, light).light(min(0.85, alpha))))
            }
        }
    }
}

/// The animations the orb can wear, to compare them on the device.
enum OrbStyle: String, CaseIterable, Identifiable {
    /// A sphere of ribbons of light, with a gold strand for the workshop.
    case ribbons
    /// A ball of frosted glass with colour folding inside, a gold band in
    /// orbit for the workshop.
    case fluid
    /// A sphere drawn in dots inside an iridescent rim.
    case dots
    /// A dome of lines and dots that ripples.
    case mesh
    /// A soft iridescent bubble with a bright core, sparks while thinking
    /// and speaking, a gold band in orbit for the workshop.
    case bubble
    /// The first orb: a cloud of linked points, with a star for the workshop.
    case atlas

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ribbons: return "Rubans de lumière"
        case .fluid: return "Verre fluide"
        case .dots: return "Sphère de points"
        case .mesh: return "Maillage d'ondes"
        case .bubble: return "Bulle irisée"
        case .atlas: return "Nuée de points"
        }
    }

    /// Drawn by a Metal shader (OrbShaderView.swift), not on a canvas.
    var isShader: Bool { self == .fluid || self == .bubble }

    /// Has the Olympia colours as well as its own.
    var hasPalettes: Bool { self == .ribbons || self == .bubble }
}

struct Orb: View {
    var state: OrbState
    /// What the workshop is doing: a gold strand around the ribbons, a star
    /// around the cloud of points.
    var cue: WorkshopCue = .none
    var style = OrbStyle.ribbons
    /// Ribbons and bubble only.
    var palette = OrbPalette.sphere
    /// Ribbons only: the sphere fills the frame the way the first orb's rings do.
    var large = false
    /// Ribbons only: the thinnest line, in points, for a very small orb.
    var hairline = 0.0

    @State private var ribbons = OrbPainter()
    @State private var dots = DotsPainter()
    @State private var mesh = MeshPainter()
    @State private var atlas = AtlasPainter()

    /// The canvas is larger than the orb's frame by this share of its side
    /// on each edge, so the glow, the strand's ring of light and the
    /// arriving star are not cut.
    static let overflow = 0.2

    var body: some View {
        GeometryReader { proxy in
            Group {
                if style.isShader {
                    // A shader, not a drawing: its own view, one per shader.
                    ShaderOrbView(style: style, state: state, cue: cue, palette: palette)
                        .id(style)
                        .allowsHitTesting(false)
                } else {
                    drawing
                }
            }
            .padding(-min(proxy.size.width, proxy.size.height) * Self.overflow)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("Olympia")
        .accessibilityValue(cueDescription)
        .accessibilityAddTraits(.isButton)
    }

    private var drawing: some View {
        TimelineView(.animation) { timeline in
            Canvas(rendersAsynchronously: false) { context, size in
                let now = timeline.date.timeIntervalSinceReferenceDate
                let level = SoundLevel.shared.level(for: state, at: now)
                #if DEBUG
                let started = CACurrentMediaTime()
                #endif
                switch style {
                case .ribbons:
                    ribbons.animator.advance(to: now, state: state, rawLevel: level, cue: cue, palette: palette)
                    ribbons.draw(&context, size, large: large, hairline: hairline)
                case .fluid, .bubble:
                    break  // Drawn by ShaderOrbView, not here.
                case .dots:
                    dots.advance(to: now, state: state, rawLevel: level, cue: cue)
                    dots.draw(&context, size)
                case .mesh:
                    mesh.advance(to: now, state: state, rawLevel: level, cue: cue)
                    mesh.draw(&context, size)
                case .atlas:
                    atlas.animator.advance(to: now, target: .of(state), rawLevel: level,
                                           speaking: state == .speaking, cue: cue)
                    atlas.draw(&context, size)
                }
                #if DEBUG
                FrameMeter.shared.frame(at: now, drawing: CACurrentMediaTime() - started)
                #endif
            }
        }
    }

    private var cueDescription: String {
        switch cue {
        case .none: return ""
        case .building: return "un outil est en construction"
        case .ready: return "un outil attend ton feu vert"
        }
    }
}

#if DEBUG
/// `OLYMPIA_TEST_FPS=1` writes the orb's frame rate to the device log once a
/// second (lines `OLYMPIA orb …`): frames drawn, the time spent building one
/// frame, and the longest wait between two frames. For the orbs drawn by a
/// shader, `draw` is mostly the wait for the next image, and `gpu` is the
/// time the graphics chip spent on one frame.
final class FrameMeter {
    static let shared = FrameMeter()

    private let enabled = ProcessInfo.processInfo.environment["OLYMPIA_TEST_FPS"] == "1"
    private let log = Logger(subsystem: "com.merlin.olympia", category: "test")
    private var windowStart = 0.0
    private var last = 0.0
    private var frames = 0
    private var drawing = 0.0
    private var worstDrawing = 0.0
    private var worstGap = 0.0
    private var gpuTime = 0.0
    private var gpuFrames = 0

    /// The graphics chip's time for one frame of a shader orb.
    func gpu(_ seconds: Double) {
        guard enabled else { return }
        gpuTime += seconds
        gpuFrames += 1
    }

    func frame(at now: TimeInterval, drawing seconds: Double) {
        guard enabled else { return }
        if frames == 0 { windowStart = now } else { worstGap = max(worstGap, now - last) }
        last = now
        frames += 1
        drawing += seconds
        worstDrawing = max(worstDrawing, seconds)
        guard now - windowStart >= 1 else { return }
        let fps = Double(frames - 1) / (now - windowStart)
        var line = String(format: "OLYMPIA orb fps=%.1f draw=%.2fms worst-draw=%.2fms worst-gap=%.1fms",
                          fps, drawing / Double(frames) * 1000, worstDrawing * 1000, worstGap * 1000)
        if gpuFrames > 0 { line += String(format: " gpu=%.2fms", gpuTime / Double(gpuFrames) * 1000) }
        gpuTime = 0
        gpuFrames = 0
        log.notice("\(line, privacy: .public)")
        #if os(macOS)
        fputs(line + "\n", stderr)  // The Mac's test runs read the app's own output.
        #endif
        frames = 0
        drawing = 0
        worstDrawing = 0
        worstGap = 0
    }
}
#endif

/// Live audio levels for the orb, 0…1. Written by the link ten times a
/// second from the WebRTC statistics, read by the orb on every frame.
final class SoundLevel: @unchecked Sendable {
    static let shared = SoundLevel()

    private let lock = NSLock()
    private var mic = 0.0
    private var voice = 0.0
    private var peakMic = 0.0
    private var peakVoice = 0.0
    /// Simulated speech, for looking at the orb without a server.
    private var simulated: Double?

    func set(mic: Double? = nil, voice: Double? = nil) {
        lock.lock()
        if let mic {
            self.mic = mic
            peakMic = max(peakMic, mic)
        }
        if let voice {
            self.voice = voice
            peakVoice = max(peakVoice, voice)
        }
        lock.unlock()
    }

    /// The two levels as they are now, 0…1 (debug remote).
    func current() -> (mic: Double, voice: Double) {
        lock.lock()
        defer { lock.unlock() }
        return (mic, voice)
    }

    /// Loudest levels since the last call (test logging).
    func drainPeaks() -> (mic: Double, voice: Double) {
        lock.lock()
        defer {
            peakMic = 0
            peakVoice = 0
            lock.unlock()
        }
        return (peakMic, peakVoice)
    }

    func simulate(_ amplitude: Double?) {
        lock.lock()
        simulated = amplitude
        lock.unlock()
    }

    /// Listening follows the user's voice at the microphone; speaking
    /// follows Olympia's voice as it leaves the loudspeaker.
    func level(for state: OrbState, at time: TimeInterval) -> Double {
        lock.lock()
        defer { lock.unlock() }
        guard state == .listening || state == .speaking else { return 0 }
        if let simulated {
            // Syllables: a fast flutter under a slower phrase envelope.
            let syllables = 0.5 + 0.5 * sin(time * 17.3) * sin(time * 5.1)
            let phrase = 0.55 + 0.45 * sin(time * 1.9)
            return simulated * syllables * phrase
        }
        return state == .listening ? mic : voice
    }

    /// WebRTC reports linear audio levels. A square root spreads speech over
    /// the orb's travel. The gain differs by direction: the microphone sits
    /// around 0.02–0.3, while the synthesized voice arrives close to full
    /// scale (measured on an iPad mini, 2026-12-23: with a gain of 1.7 it
    /// stayed pinned at 1 for the whole sentence).
    static func shaped(_ linear: Double, gain: Double) -> Double {
        min(1, max(0, linear).squareRoot() * gain)
    }
}
