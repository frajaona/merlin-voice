import Foundation
import OlympiaCore

/// What the fluid-glass orb's shader needs for one frame (OrbFluidShader.swift).
struct FluidFrame {
    var flow = 4.0
    var radius = 0.27
    var turbulence = 0.9
    var brightness = 1.0
    var level = 0.0
    var cue = 0.0
    var settle = 0.0
    var head = 2.2
    var flash = 0.0
    var roll = 0.3
    var flatness = 0.24
    /// Four colours, r g b each, 0…1.
    var colours = [Double](repeating: 0, count: 12)
}

/// Paints the fluid-glass orb: a ball of frosted glass with sheets of colour
/// folding inside it, and a gold band in orbit for the workshop. Keeps its
/// animation memory between frames; the picture itself is a Metal shader,
/// drawn by OrbShaderView.swift.
final class FluidPainter: ShaderOrbPainter {
    static let shader = (source: FluidShader.source, vertex: "fluidVertex", fragment: "fluidFragment")

    /// One palette only: the design's own.
    var palette = OrbPalette.sphere

    private(set) var frame = FluidFrame()

    /// The design draws the ball at 0.27 of its canvas; here it takes this
    /// share of the orb's frame, so the orbiting band stays on the canvas.
    static let share = 0.40

    private var last: TimeInterval?
    private var time = 0.0
    private var flow = 4.0
    private var breath = 0.0
    private var level = 0.0
    private var look: [Double] = []
    private var presence = 0.0
    private var settle = 0.0
    private var head = 2.2
    private var flash = 0.0
    private var lastCue = WorkshopCue.none
    private var lastState = OrbState.offline

    /// Flow speed, turbulence, brightness, voice response, then four colours.
    private static func target(_ state: OrbState) -> [Double] {
        let motion: [Double]
        let colours: [UInt32]
        switch state {
        case .offline:
            motion = [0, 0.6, 0.4, 0]
            colours = [0x9A9CAA, 0x8A90A0, 0xB8BCC8, 0x9494A8]
        case .opening:
            motion = [1.8, 1.2, 0.85, 0]
            colours = [0xA8D8F0, 0xB8F0E0, 0xF4FFD8, 0xB8C0F8]
        case .idle:
            motion = [0.35, 0.9, 1, 0]
            colours = [0x5CC8F0, 0x7CEFD0, 0xF0FFB0, 0x8C9CFF]
        case .listening:
            motion = [0.7, 1.0, 1, 1]
            colours = [0x4FD890, 0xB0F070, 0xF8FFA0, 0x48D8C0]
        case .thinking:
            motion = [1.6, 1.3, 1, 0]
            colours = [0xA080FF, 0xD890FF, 0xFFB8E8, 0x7890FF]
        case .speaking:
            motion = [0.9, 1.1, 1, 1]
            colours = [0xFF8A70, 0xFFB45C, 0xFFEC98, 0xFF7FA8]
        case .privacy:
            motion = [0.08, 0.7, 0.55, 0]
            colours = [0x4A6088, 0x5C7C98, 0xB0C8D8, 0x58588C]
        case .error:
            motion = [0, 0.8, 0.95, 0]
            colours = [0xFF4D5E, 0xFF7A59, 0xFFD0C0, 0xE0407A]
        }
        var out = motion
        for hex in colours {
            out.append(Double((hex >> 16) & 255) / 255)
            out.append(Double((hex >> 8) & 255) / 255)
            out.append(Double(hex & 255) / 255)
        }
        return out
    }

    /// Nothing jumps: every value glides to its target.
    func advance(to now: TimeInterval, state: OrbState, rawLevel: Double, cue: WorkshopCue) {
        let goal = Self.target(state)
        let dt: Double
        if let last {
            dt = min(0.1, max(0, now - last))
        } else {
            dt = 0
            look = goal
            lastCue = cue
        }
        last = now

        let ease = 1 - exp(-dt / 0.3)
        for index in goal.indices { look[index] += (goal[index] - look[index]) * ease }
        time += dt
        let voiced = state == .listening || state == .speaking
        let want = voiced ? min(1, max(0, rawLevel)) : 0
        level += (want - level) * (1 - exp(-dt / (want > level ? 0.035 : 0.28)))

        let speed = look[0]
        let loud = level * look[3]
        let live = min(1, speed * 5)
        flow += dt * (0.1 * live + speed) * (1 + 0.9 * loud)
        // The shader counts in 32-bit floats: left to grow for a day, the
        // flow would move in visible steps. Fold it back while the colours
        // are changing anyway, or at the latest after a few hours.
        if flow > 8192 || (flow > 2048 && state != lastState) { flow = 4 + flow.truncatingRemainder(dividingBy: 64) }
        lastState = state
        breath += dt * live * (2 * .pi) / (state == .speaking ? 1.1 : 3.6)

        // The workshop cue, timed like the strand on the ribbon orb: an arc
        // with a bright head while the tool is built, a full band once it is
        // ready (one ring of light marks the moment), gone when the tool is.
        let wanted = cue == .none ? 0.0 : 1.0
        let ready = cue == .ready ? 1.0 : 0.0
        presence += (wanted - presence) * (1 - exp(-dt / 0.7))
        if abs(wanted - presence) < 0.002 { presence = wanted }
        settle += (ready - settle) * (1 - exp(-dt / 0.8))
        head += dt * (2.4 - 1.9 * settle)
        if cue == .ready, lastCue != .ready { flash = 1 }
        lastCue = cue
        flash *= exp(-dt / 0.9)

        let open = 1 - settle
        frame.flow = flow
        frame.radius = 0.27 * (1 + 0.015 * sin(breath)) * (1 + 0.05 * loud)
        frame.turbulence = look[1] * (1 + 0.5 * loud)
        frame.brightness = look[2]
        frame.level = loud
        frame.cue = presence * presence * (3 - 2 * presence)
        frame.settle = settle
        frame.head = head.truncatingRemainder(dividingBy: 2 * .pi)
        frame.flash = flash
        frame.roll = 0.3 + open * (0.22 + 0.12 * sin(time * 0.5))
        frame.flatness = 0.24 + open * (0.14 + 0.07 * sin(time * 0.7))
        frame.colours = Array(look[4..<16])
    }

    /// The 28 numbers the shader reads, for a view of this many pixels.
    /// `overflow` is the share of the orb's frame the view adds on each edge.
    func values(width: Double, height: Double, overflow: Double) -> [Float] {
        let side = min(width, height) / (1 + 2 * overflow)
        let unit = side * Self.share / 0.27
        let numbers: [Double] = [
            width / 2, height / 2, unit, 1.5 / unit, time.truncatingRemainder(dividingBy: 1),
            frame.flow, frame.radius, frame.turbulence, frame.brightness, frame.level,
            frame.cue, frame.settle, frame.head, frame.flash, frame.roll, frame.flatness,
        ] + frame.colours
        return numbers.map { Float($0) }
    }
}
