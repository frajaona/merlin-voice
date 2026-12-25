import Foundation
import OlympiaCore

/// Paints the iridescent bubble: a shell of soft crescents of colour that
/// slide over each other, a warm cloud and a bright core inside, sparks
/// while Olympia thinks or speaks, and a gold band in orbit for the
/// workshop. Keeps its animation memory between frames; the picture itself
/// is a Metal shader (OrbBubbleShader.swift), drawn by OrbShaderView.swift.
final class BubblePainter: ShaderOrbPainter {
    static let shader = (source: BubbleShader.source, vertex: "bubbleVertex", fragment: "bubbleFragment")

    /// The design draws the bubble at 0.35 of its canvas; here its radius
    /// takes this share of the orb's frame.
    static let share = 0.38

    var palette = OrbPalette.sphere

    private var last: TimeInterval?
    private var time = 0.0
    private var flow = 7.0
    private var sparkTime = 0.0
    private var breath = 0.0
    private var level = 0.0
    private var look: [Double] = []
    private var presence = 0.0
    private var settle = 0.0
    private var head = 0.0
    private var flash = 0.0
    private var flare = 0.0
    private var sinceState = 0.0
    private var lastCue = WorkshopCue.none
    private var lastState: OrbState?
    private var numbers = [Double](repeating: 0, count: 26)

    /// Sparks, and the numbers the shader reads for each: where it is (2),
    /// which way it flies (2), its tail's length, how much of a tail it has,
    /// its size, its colour times its brightness (3).
    private static let sparkCount = 96
    private static let sparkNumbers = 10
    private var sparks = [Double](repeating: 0, count: sparkCount * sparkNumbers)

    /// Four fixed random numbers per spark, the design's own (worked out in
    /// 32 bits, as the design's shader does).
    private static let seeds: [[Double]] = (0..<sparkCount).map { index in
        let scale: [Float] = [12.9898, 78.233, 39.425, 27.17]
        let shift: [Float] = [1.7, 9.2, 4.4, 7.7]
        return (0..<4).map { k in
            let x = sinf(Float(index) * scale[k] + shift[k]) * 43758.5453
            return Double(x - x.rounded(.down))
        }
    }

    /// Turn speed, brightness, sparks, voice response and colour fringing,
    /// then four colours: the cool shell, its accent, the warm cloud, and
    /// the bright core.
    private static func target(_ state: OrbState, _ palette: OrbPalette) -> [Double] {
        let motion: [Double]
        let sphere: [UInt32]
        let olympia: [UInt32]
        switch state {
        case .offline:
            motion = [0, 0.4, 0, 0, 0.01]
            sphere = [0x4A5060, 0x5A6070, 0x504A44, 0x8C94A4]
            olympia = [0x4A5262, 0x5A6070, 0x555C6C, 0x8C97AB]
        case .opening:
            motion = [3.0, 0.85, 0.3, 0, 0.026]
            sphere = [0x3050B8, 0x8890D0, 0x9C7848, 0xDCE8FF]
            olympia = [0x6E809C, 0x8FA0BA, 0x7C86A0, 0xDCE4F2]
        case .idle:
            motion = [1.6, 1, 0, 0, 0.022]
            sphere = [0x0A24E0, 0xB04CE8, 0xE08A2A, 0xA8E4FF]
            olympia = [0x6E809C, 0x8A94A8, 0x7C86A0, 0xC4CCDA]
        case .listening:
            motion = [1.9, 1, 0, 1, 0.022]
            sphere = [0x1E6CE0, 0x38D8C8, 0x2FA890, 0xC8FFF4]
            olympia = [0x1FAF5A, 0x57ED7D, 0x2FC98A, 0xD4FFE0]
        case .thinking:
            motion = [2.2, 1.05, 1, 0, 0.026]
            sphere = [0x1020E8, 0xE040C0, 0xE8801E, 0xB0DCFF]
            olympia = [0x05AEFF, 0x3F7CFF, 0x57ED7D, 0xBFEFFF]
        case .speaking:
            motion = [2.0, 1.05, 0.7, 1, 0.022]
            sphere = [0x4838D8, 0xF060A0, 0xFF9838, 0xFFE8D0]
            olympia = [0xA5121C, 0xE0424C, 0xD06A70, 0xF6E6E0]
        case .privacy:
            motion = [0.15, 0.5, 0, 0, 0.025]
            sphere = [0x4A3C88, 0x8E6BBF, 0x6A5078, 0xC8B8E8]
            olympia = [0x6A54A0, 0x8E6BBF, 0x7A5CB0, 0xCDBBEA]
        case .error:
            motion = [0, 0.85, 0, 0, 0.02]
            sphere = [0xA02828, 0xE0584D, 0xD06030, 0xFFC8C0]
            olympia = [0xC0382F, 0xE0584D, 0xE07A60, 0xFFC9C2]
        }
        var out = motion
        for hex in palette == .olympia ? olympia : sphere {
            out.append(Double((hex >> 16) & 255) / 255)
            out.append(Double((hex >> 8) & 255) / 255)
            out.append(Double(hex & 255) / 255)
        }
        return out
    }

    /// Nothing jumps: every value glides to its target.
    func advance(to now: TimeInterval, state: OrbState, rawLevel: Double, cue: WorkshopCue) {
        let goal = Self.target(state, palette)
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

        // Sparks come in bursts while thinking (a few seconds on, a pause,
        // again) and follow the voice while speaking. The orb flares with them.
        let changed = state != lastState
        if changed { sinceState = 0 }
        lastState = state
        sinceState += dt
        var envelope = 1.0
        var burst = 1.0
        if state == .thinking {
            let cycle = sinceState.truncatingRemainder(dividingBy: 6.5)
            let phase = cycle / 6.5
            let up = min(1, phase / 0.08)
            let down = 1 - min(1, max(0, (phase - 0.52) / 0.2))
            envelope = up * up * (3 - 2 * up) * down * down * (3 - 2 * down)
            // Each burst starts packed at its origin and flies apart.
            let packed = 1 - min(1, cycle / 0.9)
            burst = 1 - packed * packed
        } else if state == .speaking {
            envelope = 0.3 + 0.7 * min(1, level * 1.6)
        }
        let spark = look[2] * envelope
        let flareWanted = min(1, spark * 0.9 + level * look[3] * 0.5)
        flare += (flareWanted - flare) * (1 - exp(-dt / 0.35))

        let speed = look[0]
        let loud = level * look[3]
        let live = min(1, speed * 3)
        flow += dt * speed * (1 + 0.9 * loud)
        // The shader counts in 32-bit floats: left to grow for a day, the
        // flow would move in visible steps. Fold it back while the colours
        // are changing anyway, or at the latest after an hour or so.
        if flow > 8192 || (flow > 2048 && changed) { flow = 7 + flow.truncatingRemainder(dividingBy: 64) }
        sparkTime += dt * (0.5 + 0.35 * speed)
        // The sparks' clock is folded back while no spark shows.
        if spark < 0.01, sparkTime > 512 { sparkTime = sparkTime.truncatingRemainder(dividingBy: 64) }
        breath += dt * live * (2 * .pi) / (state == .speaking ? 1.1 : 3.6)

        placeSparks(strength: spark, burst: burst)

        let open = 1 - settle
        numbers = [
            flow, sparkTime,
            0.35 * (1 + 0.022 * sin(breath)) * (1 + 0.05 * loud),
            look[1] * (1 + 0.12 * loud),
            loud, spark, look[4], flare,
        ] + look[5..<17] + [
            presence * presence * (3 - 2 * presence), settle,
            head.truncatingRemainder(dividingBy: 2 * .pi), flash,
            1.08 + open * 0.1 * sin(time * 0.7),
            -0.38 + open * 0.3 * sin(time * 0.45),
        ]
    }

    /// Sparks: a dense cluster of small soft dots drifting out of one point,
    /// plus faster ones that grow, blur and trail a comet tail near the
    /// shell. The design works all of this out again for every pixel; here
    /// it is done once a frame, and the shader only measures distances
    /// (on an iPad mini 6 the sparks took 13 ms of graphics time a frame
    /// the design's way).
    private func placeSparks(strength: Double, burst: Double) {
        func fraction(_ x: Double) -> Double { x - x.rounded(.down) }
        func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
            let t = min(1, max(0, (x - a) / (b - a)))
            return t * t * (3 - 2 * t)
        }
        for index in sparks.indices { sparks[index] = 0 }
        guard strength > 0.01 else { return }
        for (index, seed) in Self.seeds.enumerated() {
            let (hx, hy, hz, hw) = (seed[0], seed[1], seed[2], seed[3])
            let h5 = fraction(hx * 17.3 + hw * 5.1)
            let fast = hw >= 0.62
            let phase = fraction(sparkTime * (fast ? 0.55 + 0.4 * hy : 0.3 + 0.22 * hy) + hx)
            let angle = 6.2832 * hz
            let travel = fast ? phase * (0.3 + 0.7 * phase) : phase.squareRoot()
            let distance = (0.02 + (fast ? 0.62 + 0.3 * h5 : 0.14 + 0.5 * h5) * travel) * (0.3 + 0.7 * burst)
            let outer = smooth(0.3, 0.75, distance)
            let tail = max(fast ? 0.26 * outer * strength * (0.4 + 0.6 * h5) : 0, 0.0005)
            let life = smooth(0, 0.1, phase) * (1 - smooth(0.6, 1, phase))
            let twinkle = 0.7 + 0.3 * sin(sparkTime * (5 + 9 * h5) + 40 * hx)
            let weight = life * twinkle * (0.6 + 0.4 * hy) / (1 + 1.1 * outer)
            // Left at zero, a spark is skipped by the shader.
            guard weight > 0.0005 else { continue }
            let at = index * Self.sparkNumbers
            sparks[at] = -0.1 + cos(angle) * distance
            sparks[at + 1] = 0.16 + sin(angle) * distance
            sparks[at + 2] = cos(angle)
            sparks[at + 3] = sin(angle)
            sparks[at + 4] = tail
            sparks[at + 5] = smooth(0.005, 0.04, tail)
            sparks[at + 6] = (0.010 + 0.016 * hy * hy) * (1 + 1.5 * outer)
            for (channel, offset) in [0.0, 0.33, 0.67].enumerated() {
                let tint = 0.6 + 0.4 * cos(6.2832 * (hz * 1.3 + h5 * 0.4 + offset))
                sparks[at + 7 + channel] = (0.25 + 0.75 * tint) * weight
            }
        }
    }

    /// The numbers the shader reads, for a view of this many pixels: 29 for
    /// the bubble, then ten a spark. `overflow` is the share of the orb's
    /// frame the view adds on each edge.
    func values(width: Double, height: Double, overflow: Double) -> [Float] {
        let side = min(width, height) / (1 + 2 * overflow)
        let unit = side * Self.share / 0.35
        return ([width / 2, height / 2, unit] + numbers + sparks).map { Float($0) }
    }
}
