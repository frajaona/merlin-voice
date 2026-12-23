import OlympiaCore
import SwiftUI

// The orb: a turning cloud of linked points, three dashed rings and a glow,
// drawn frame by frame in a Canvas — no image, no asset. Design and values
// from Toké's Atlas Studio write-up (2026-12-23), §3; the privacy look is
// Olympia's own.

/// A colour as plain numbers, so two looks can be blended per frame.
struct RGB: Equatable {
    var r, g, b: Double

    init(_ hex: UInt32) {
        r = Double((hex >> 16) & 0xFF) / 255
        g = Double((hex >> 8) & 0xFF) / 255
        b = Double(hex & 0xFF) / 255
    }

    init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    func mixed(with other: RGB, _ t: Double) -> RGB {
        RGB(r: r + (other.r - r) * t, g: g + (other.g - g) * t, b: b + (other.b - b) * t)
    }

    func color(_ opacity: Double = 1) -> Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: min(1, max(0, opacity)))
    }
}

/// Everything about the orb that depends on the state.
struct OrbLook: Equatable {
    var dots: RGB
    var links: RGB
    var rings: RGB
    /// Rotation speed factor (cloud, rings, signals).
    var speed: Double
    /// Overall brightness, 1 except offline.
    var glow: Double

    static let green = RGB(0x57ED7D)
    static let blue = RGB(0x05AEFF)
    static let slate = RGB(0x363A42)
    static let steel = RGB(0x6E809C)

    static func of(_ state: OrbState) -> OrbLook {
        switch state {
        case .offline:
            return OrbLook(dots: slate, links: slate, rings: steel, speed: 0, glow: 0.7)
        case .opening:
            return OrbLook(dots: steel, links: steel, rings: steel, speed: 2, glow: 1)
        case .idle:
            return OrbLook(dots: slate, links: slate, rings: steel, speed: 0.3, glow: 1)
        case .listening:
            return OrbLook(dots: green, links: green, rings: green, speed: 1, glow: 1)
        case .thinking:
            // Green always says "you can speak", blue says "I am working".
            return OrbLook(dots: green, links: blue, rings: blue, speed: 3, glow: 1)
        case .speaking:
            return OrbLook(dots: RGB(0xA5121C), links: RGB(0xA5121C), rings: RGB(0xD6CEC8), speed: 1, glow: 1)
        case .privacy:
            return OrbLook(dots: slate, links: slate, rings: RGB(0x8E6BBF), speed: 0.12, glow: 0.85)
        case .error:
            return OrbLook(dots: RGB(0xE0584D), links: RGB(0xE0584D), rings: RGB(0xE0584D), speed: 0, glow: 1)
        }
    }

    func eased(toward target: OrbLook, _ t: Double) -> OrbLook {
        OrbLook(
            dots: dots.mixed(with: target.dots, t),
            links: links.mixed(with: target.links, t),
            rings: rings.mixed(with: target.rings, t),
            speed: speed + (target.speed - speed) * t,
            glow: glow + (target.glow - glow) * t)
    }
}

/// Per-orb animation memory. Nothing ever jumps: colours and speed glide to
/// the new state in about half a second, and every rotation is an integral
/// of the eased speed, so a speed change bends the motion instead of
/// teleporting it.
final class OrbAnimator {
    private var last: TimeInterval?
    private(set) var look = OrbLook.of(.offline)
    private(set) var time = 0.0
    private(set) var spin = 0.0
    private(set) var ringTurn = 0.0
    private(set) var travel = 0.0
    private(set) var breath = 0.0
    private(set) var level = 0.0

    func advance(to now: TimeInterval, target: OrbLook, rawLevel: Double, speaking: Bool) {
        let dt = min(0.1, max(0, now - (last ?? now)))
        if last == nil { look = target }
        last = now

        look = look.eased(toward: target, 1 - exp(-dt / 0.16))
        time += dt
        spin += dt * 0.22 * look.speed
        ringTurn += dt * look.speed
        travel += dt * (0.25 + 0.75 * min(look.speed, 3))
        // The breath: 3.6 s at rest, 1.1 s while the voice speaks.
        breath += dt * 2 * .pi / (speaking ? 1.1 : 3.6)
        // Fast attack, slow release.
        let wanted = min(1, max(0, rawLevel))
        level += (wanted - level) * (1 - exp(-dt / (wanted > level ? 0.035 : 0.28)))
    }
}

struct Orb: View {
    var state: OrbState

    @State private var animator = OrbAnimator()
    private let geometry = OrbGeometry.standard

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas(rendersAsynchronously: false) { context, size in
                let now = timeline.date.timeIntervalSinceReferenceDate
                animator.advance(
                    to: now,
                    target: .of(state),
                    rawLevel: SoundLevel.shared.level(for: state, at: now),
                    speaking: state == .speaking)
                draw(&context, size)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("Olympia")
        .accessibilityAddTraits(.isButton)
    }

    private struct Ring {
        var radius, width, dash, gap, opacity, speed: Double
        var round: Bool
    }

    private static let rings = [
        Ring(radius: 0.490, width: 1.3, dash: 7, gap: 9, opacity: 0.38, speed: 6, round: false),
        Ring(radius: 0.435, width: 1.9, dash: 10, gap: 8, opacity: 0.60, speed: -9.5, round: false),
        Ring(radius: 0.380, width: 2.6, dash: 0.1, gap: 7, opacity: 0.90, speed: 16.4, round: true),
    ]

    private func draw(_ context: inout GraphicsContext, _ size: CGSize) {
        let side = Double(min(size.width, size.height))
        guard side > 8 else { return }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let look = animator.look
        let level = animator.level
        // A small orb keeps its proportions instead of saturating.
        let scale = max(0.35, side / 290)

        // Glow behind the cloud, in the core colour.
        let glowRadius = side * 0.47
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - glowRadius, y: center.y - glowRadius,
                                   width: glowRadius * 2, height: glowRadius * 2)),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: look.dots.color((0.20 + 0.30 * level) * look.glow), location: 0),
                    .init(color: look.dots.color(0.07 * look.glow), location: 0.55),
                    .init(color: look.dots.color(0), location: 1),
                ]),
                center: center, startRadius: 0, endRadius: glowRadius))

        // The cloud.
        let radius = side * 0.30 * (1 + 0.028 * sin(animator.breath)) * (1 + 0.12 * level)
        let tilt = 0.38 + 0.12 * sin(animator.time * 0.23)
        let (sinSpin, cosSpin) = (sin(animator.spin), cos(animator.spin))
        let (sinTilt, cosTilt) = (sin(tilt), cos(tilt))

        var screen = [CGPoint](repeating: .zero, count: geometry.points.count)
        var depth = [Double](repeating: 0, count: geometry.points.count)
        for (index, point) in geometry.points.enumerated() {
            // Each point leaves the centre at its own rhythm with the sound,
            // up to 13 % of the radius at the loudest.
            let push = 1 + 0.13 * level * (0.5 + 0.5 * sin(animator.time * point.rate + point.phase))
            let x = (point.x * cosSpin + point.z * sinSpin) * push
            let zSpin = (-point.x * sinSpin + point.z * cosSpin) * push
            let y = point.y * push * cosTilt - zSpin * sinTilt
            let z = point.y * push * sinTilt + zSpin * cosTilt
            let perspective = 1 + z * 0.22
            screen[index] = CGPoint(x: center.x + x * radius * perspective,
                                    y: center.y + y * radius * perspective)
            depth[index] = min(1, max(0, (z + 1) / 2))
        }

        for link in geometry.links {
            let near = (depth[link.a] + depth[link.b]) / 2
            var path = Path()
            path.move(to: screen[link.a])
            path.addLine(to: screen[link.b])
            context.stroke(path, with: .color(look.links.color((0.08 + 0.34 * near) * look.glow)),
                           lineWidth: 0.7 * scale)
        }

        for (index, point) in geometry.points.enumerated() {
            let near = depth[index]
            let dot = (0.9 + 1.2 * near) * point.size * scale
            context.fill(
                Path(ellipseIn: CGRect(x: screen[index].x - dot, y: screen[index].y - dot,
                                       width: dot * 2, height: dot * 2)),
                with: .color(look.dots.color((0.28 + 0.72 * near) * look.glow)))
        }

        // Signals: small lights running along some links. None when stopped.
        let signalStrength = min(1, look.speed * 2)
        if signalStrength > 0.02 {
            let bright = look.links.mixed(with: RGB(0xFFFFFF), 0.55)
            for signal in geometry.signals {
                let link = geometry.links[signal.link]
                let t = (animator.travel * signal.rate + signal.phase).truncatingRemainder(dividingBy: 1)
                let a = screen[link.a], b = screen[link.b]
                let position = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                let near = depth[link.a] + (depth[link.b] - depth[link.a]) * t
                // Fade in and out at the ends so a light never pops.
                let fade = sin(t * .pi) * (0.35 + 0.65 * near) * signalStrength * look.glow
                let halo = 4.2 * scale
                context.fill(
                    Path(ellipseIn: CGRect(x: position.x - halo, y: position.y - halo, width: halo * 2, height: halo * 2)),
                    with: .color(look.links.color(0.22 * fade)))
                let core = 1.5 * scale
                context.fill(
                    Path(ellipseIn: CGRect(x: position.x - core, y: position.y - core, width: core * 2, height: core * 2)),
                    with: .color(bright.color(0.95 * fade)))
            }
        }

        // Three dashed rings, alternating directions, tighter and stronger
        // towards the inside.
        for ring in Self.rings {
            let r = side * ring.radius
            var layer = context
            layer.translateBy(x: center.x, y: center.y)
            layer.rotate(by: .degrees(animator.ringTurn * ring.speed))
            layer.stroke(
                Path(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2)),
                with: .color(look.rings.color(ring.opacity * look.glow)),
                style: StrokeStyle(lineWidth: ring.width * scale,
                                   lineCap: ring.round ? .round : .butt,
                                   dash: [ring.dash * scale, ring.gap * scale]))
        }
    }
}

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
