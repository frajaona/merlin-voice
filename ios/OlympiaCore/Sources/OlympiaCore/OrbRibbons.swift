import Foundation

// The orb's shape and motion, without any drawing: a sphere of ribbons of
// light, and one more ribbon in gold for the workshop. Design: the "Sphere
// study" canvas of 2026-12-24 (ribbon artboard, Sphere palette, Strand cue).
// Everything here is plain numbers, so `swift test` covers it on the Mac.

/// A colour as plain numbers (0…1), so two looks can be blended per frame.
public struct OrbColor: Equatable, Sendable {
    public var r, g, b: Double

    public init(_ hex: UInt32) {
        r = Double((hex >> 16) & 0xFF) / 255
        g = Double((hex >> 8) & 0xFF) / 255
        b = Double(hex & 0xFF) / 255
    }

    public init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    public static let white = OrbColor(r: 1, g: 1, b: 1)

    public func mixed(with other: OrbColor, _ t: Double) -> OrbColor {
        OrbColor(r: r + (other.r - r) * t, g: g + (other.g - g) * t, b: b + (other.b - b) * t)
    }
}

/// The colours of the ribbon orb.
public enum OrbPalette: String, CaseIterable, Sendable {
    /// Violet, blue and peach: the colours of the design canvas.
    case sphere
    /// The app's first colours: green listens, blue works, red speaks.
    case olympia
}

/// Everything about the orb that depends on the state.
public struct OrbLook: Equatable, Sendable {
    /// How fast the ribbons turn and their light runs along them.
    public var speed: Double
    /// How far the ribbons tilt away from one another: 0 is a single band,
    /// 1 a full sphere.
    public var spread: Double
    /// How much each ribbon ripples and drifts off-centre.
    public var wobble: Double
    public var glow: Double
    /// Gold embers rising inside, 0…1: the orb is working.
    public var embers: Double
    /// How much the sound level moves the orb, 0…1.
    public var voice: Double
    public var ribbonA, ribbonB: OrbColor
    /// The hot edge of the warm ribbons.
    public var highlight: OrbColor
    /// The light pooled at the bottom of the sphere.
    public var pool: OrbColor

    public static func of(_ state: OrbState, palette: OrbPalette = .sphere) -> OrbLook {
        // Speed, spread, wobble, glow, embers, voice: the motion is the same
        // in every palette.
        let m: [Double]
        // Ribbon A, ribbon B, highlight, pool.
        let c: [UInt32]
        switch (state, palette) {
        case (.offline, _): m = [0, 0.05, 0.15, 0.3, 0, 0]
        case (.opening, _): m = [2.4, 0.85, 1.0, 0.85, 0, 0]
        case (.idle, _): m = [0.35, 0.42, 0.6, 0.75, 0, 0]
        // The same wide sweep as opening, and it follows the voice.
        case (.listening, _): m = [1.8, 0.7, 0.95, 0.95, 0, 1]
        // The ribbons pull into one tight, bright band; embers rise.
        case (.thinking, _): m = [2.0, 0.14, 0.5, 1.1, 1, 0]
        case (.speaking, _): m = [1.1, 0.58, 1.0, 1.0, 0.6, 1]
        case (.privacy, _): m = [0.1, 0.12, 0.25, 0.42, 0, 0]
        case (.error, _): m = [0, 0.16, 0.2, 0.85, 0, 0]
        }
        switch (state, palette) {
        case (.offline, .sphere): c = [0x30343E, 0x424A5A, 0x8C97AB, 0x141A28]
        case (.opening, .sphere): c = [0x6E809C, 0x7A52FF, 0xDCE4FF, 0x1C2CA8]
        case (.idle, .sphere): c = [0x7446FF, 0x3432FF, 0xFF9A6A, 0x0A1CF0]
        case (.listening, .sphere): c = [0x5560FF, 0x35D6D0, 0xD8FFF4, 0x0850F0]
        case (.thinking, .sphere): c = [0x8256FF, 0xA878FF, 0xFFD2C0, 0x0C28FF]
        case (.speaking, .sphere): c = [0x8A4CFF, 0x3A36FF, 0xFF9460, 0x1024FF]
        case (.privacy, .sphere): c = [0x38296B, 0x5A44A0, 0xB9A2E8, 0x140E38]
        case (.error, .sphere): c = [0xB3261E, 0xFF5A4D, 0xFFC2B0, 0x4A0B08]
        case (.offline, .olympia): c = [0x363A42, 0x4A5262, 0x6E809C, 0x161A22]
        case (.opening, .olympia): c = [0x6E809C, 0x8FA0BA, 0xDCE4F2, 0x1C2A44]
        case (.idle, .olympia): c = [0x4A5060, 0x6E809C, 0xA9B6CC, 0x1C2230]
        case (.listening, .olympia): c = [0x1FAF5A, 0x57ED7D, 0xE2FFE9, 0x0C6B3A]
        case (.thinking, .olympia): c = [0x05AEFF, 0x57ED7D, 0xDDF4FF, 0x0646C8]
        case (.speaking, .olympia): c = [0xA5121C, 0xE0424C, 0xD6CEC8, 0x5A0A10]
        case (.privacy, .olympia): c = [0x4A3A6B, 0x8E6BBF, 0xCDBBEA, 0x241A3D]
        case (.error, .olympia): c = [0xB3382F, 0xE0584D, 0xFFC9C2, 0x4A0F0B]
        }
        return OrbLook(speed: m[0], spread: m[1], wobble: m[2], glow: m[3], embers: m[4], voice: m[5],
                       ribbonA: OrbColor(c[0]), ribbonB: OrbColor(c[1]),
                       highlight: OrbColor(c[2]), pool: OrbColor(c[3]))
    }

    public func eased(toward t: OrbLook, _ k: Double) -> OrbLook {
        OrbLook(
            speed: speed + (t.speed - speed) * k,
            spread: spread + (t.spread - spread) * k,
            wobble: wobble + (t.wobble - wobble) * k,
            glow: glow + (t.glow - glow) * k,
            embers: embers + (t.embers - embers) * k,
            voice: voice + (t.voice - voice) * k,
            ribbonA: ribbonA.mixed(with: t.ribbonA, k),
            ribbonB: ribbonB.mixed(with: t.ribbonB, k),
            highlight: highlight.mixed(with: t.highlight, k),
            pool: pool.mixed(with: t.pool, k))
    }
}

/// The orb's fixed shape, drawn once from a seed, so the orb is the same on
/// every launch and every device — and the same as on the design canvas,
/// which uses the same generator and the same order of draws.
public struct OrbShape: Sendable {
    public struct Ribbon: Sendable {
        /// Its share of the spread: 0 stays flat, 1 tilts the most.
        public var u: Double
        /// Where the ring is turned to at rest, and how fast it turns.
        public var beta0, pv: Double
        /// Where its bright head starts, and how fast it runs.
        public var psi, v: Double
        /// Radius and width, in sphere radii.
        public var rad, wide: Double
        /// Which side its hot edge is on: 1 or -1.
        public var side: Double
        /// Leans its colour towards ribbon A or ribbon B.
        public var tone: Double
        public var warm: Bool
        /// A faint echo outside the sphere, seen when the ribbons open wide.
        public var ghost: Bool
        public var p1, p2, p3, cph: Double
    }

    public struct Ember: Sendable {
        public var y, r, phi, w, rise, f, p, size, warm: Double
    }

    /// The ribbons that are drawn.
    public let ribbons: [Ribbon]
    public let ghosts: [Ribbon]
    public let embers: [Ember]

    /// Points along each ribbon.
    public static let segments = 160

    public static let standard = OrbShape(seed: 0x4F4C_594D, ribbonCount: 6)

    public init(seed: UInt32, ribbonCount: Int) {
        var rng = Mulberry32(state: seed)
        let tau = 2 * Double.pi
        func sign(_ rng: inout Mulberry32) -> Double { rng.unit() < 0.5 ? -1 : 1 }

        // Twelve are always drawn from the seed, so the ghosts and embers do
        // not change when fewer ribbons are shown.
        var ribbons: [Ribbon] = []
        for i in 0..<12 {
            let u = i == 0 ? 0.1 : 0.2 + 0.8 * rng.unit()
            let beta0 = rng.unit() * tau
            let pv = (0.3 + 0.7 * rng.unit()) * sign(&rng)
            let psi = rng.unit() * tau
            let v = (0.5 + 0.9 * rng.unit()) * sign(&rng)
            let rad = 0.93 + 0.11 * rng.unit()
            let wide = 0.055 + 0.065 * rng.unit()
            let side = sign(&rng)
            let p1 = rng.unit() * tau, p2 = rng.unit() * tau, p3 = rng.unit() * tau, cph = rng.unit() * tau
            ribbons.append(Ribbon(u: u, beta0: beta0, pv: pv, psi: psi, v: v, rad: rad, wide: wide, side: side,
                                  tone: Double(i % 3 - 1) * 0.38, warm: i.isMultiple(of: 2), ghost: false,
                                  p1: p1, p2: p2, p3: p3, cph: cph))
        }
        var ghosts: [Ribbon] = []
        for g in 0..<3 {
            let u = 1.2 + 0.4 * rng.unit()
            let beta0 = rng.unit() * tau
            let pv = (0.3 + 0.5 * rng.unit()) * sign(&rng)
            let psi = rng.unit() * tau
            let v = (0.4 + 0.5 * rng.unit()) * sign(&rng)
            let rad = 1.08 + 0.1 * rng.unit()
            let wide = 0.12 + 0.06 * rng.unit()
            let side = sign(&rng)
            let p1 = rng.unit() * tau, p2 = rng.unit() * tau, p3 = rng.unit() * tau, cph = rng.unit() * tau
            ghosts.append(Ribbon(u: u, beta0: beta0, pv: pv, psi: psi, v: v, rad: rad, wide: wide, side: side,
                                 tone: 0, warm: g == 1, ghost: true, p1: p1, p2: p2, p3: p3, cph: cph))
        }
        var embers: [Ember] = []
        for _ in 0..<60 {
            let big = rng.unit()
            let y = -0.2 + 0.8 * rng.unit()
            let r = 0.1 + 0.8 * rng.unit()
            let phi = rng.unit() * tau
            let w = (0.12 + 0.4 * rng.unit()) * sign(&rng)
            let rise = 0.015 + 0.04 * rng.unit()
            let f = 1.2 + 3.5 * rng.unit()
            let p = rng.unit() * tau
            embers.append(Ember(y: y, r: r, phi: phi, w: w, rise: rise, f: f, p: p,
                                size: 0.7 + 2.6 * big * big, warm: rng.unit()))
        }

        self.ribbons = Array(ribbons.prefix(max(3, min(12, ribbonCount))))
        self.ghosts = ghosts
        self.embers = embers
    }

    static let cosTable: [Double] = (0..<segments).map { cos(Double($0) / Double(segments) * 2 * .pi) }
    static let sinTable: [Double] = (0..<segments).map { sin(Double($0) / Double(segments) * 2 * .pi) }
}

/// One ribbon for one frame: a closed line of points around the sphere, in
/// sphere radii from the centre, with what the painter needs at each point.
public struct OrbStrip: Sendable {
    public var x, y: [Double]
    /// Depth: negative is behind the sphere's centre.
    public var z: [Double]
    /// Brightness along the ribbon: a bright head, a dim tail.
    public var light: [Double]
    /// Width across the ribbon.
    public var width: [Double]
    /// Unit direction across the ribbon, towards its hot edge.
    public var nx, ny: [Double]

    public init() {
        let zero = [Double](repeating: 0, count: OrbShape.segments)
        x = zero
        y = zero
        z = zero
        light = zero
        width = zero
        nx = zero
        ny = zero
    }

    mutating func setNormals(side: Double) {
        let n = OrbShape.segments
        for k in 0..<n {
            let p = (k + n - 1) % n, q = (k + 1) % n
            let tx = x[q] - x[p], ty = y[q] - y[p]
            let length = max((tx * tx + ty * ty).squareRoot(), 1e-9)
            nx[k] = -ty / length * side
            ny[k] = tx / length * side
        }
    }
}

/// What the painter needs to know about the gold strand for one frame.
public struct OrbStrand: Equatable, Sendable {
    /// Overall brightness of the strand.
    public var bright: Double
    /// Strength of the gold filament drawn over the glow.
    public var crisp: Double
    /// Radius of the strand, in sphere radii.
    public var radius: Double
    /// Presence, eased: 0 absent … 1 fully there.
    public var ease: Double
    /// 1 at the moment a tool becomes ready, fading out.
    public var readyPulse: Double
}

/// Per-orb animation memory. Nothing ever jumps: colours and motion glide to
/// the new state, and every rotation is an integral of the eased speed, so a
/// speed change bends the motion instead of teleporting it.
public final class OrbAnimator {
    private var last: TimeInterval?
    public private(set) var look = OrbLook.of(.offline)
    public private(set) var time = 0.0
    public private(set) var spin = 0.9
    public private(set) var flow = 2.0
    public private(set) var breath = 0.0
    public private(set) var level = 0.0

    // The workshop strand (Olympia's own addition to the orb).
    /// 0 absent … 1 in place.
    public private(set) var cuePresence = 0.0
    /// Sinking back into the pool, as opposed to rising.
    public private(set) var cueLeaving = false
    /// 0 sweeping (a tool is being built) … 1 settled (it is ready).
    public private(set) var cueSettle = 0.0
    /// Where the strand's bright head is.
    public private(set) var cuePhase = 0.0
    /// 1 when a tool becomes ready, then fades: one soft ring of light.
    public private(set) var readyPulse = 0.0
    /// 1 when the strand has sunk into the pool, then fades: the pool flares.
    public private(set) var poolFlash = 0.0
    private var landed = true
    private var previousCue = WorkshopCue.none

    public init() {}

    public func advance(to now: TimeInterval, state: OrbState, rawLevel: Double, cue: WorkshopCue,
                        palette: OrbPalette = .sphere) {
        let dt = min(0.1, max(0, now - (last ?? now)))
        let target = OrbLook.of(state, palette: palette)
        if last == nil {
            look = target
            previousCue = cue
        }
        last = now

        look = look.eased(toward: target, 1 - exp(-dt / 0.22))
        time += dt
        // Fast attack, slow release.
        let wanted = min(1, max(0, rawLevel))
        level += (wanted - level) * (1 - exp(-dt / (wanted > level ? 0.035 : 0.28)))
        advanceCue(dt, cue)

        let lv = voiceLevel
        // A stopped orb does not breathe either.
        let live = min(1, look.speed * 5)
        spin += dt * 0.5 * look.speed * (1 + 0.6 * lv)
        flow += dt * (0.2 * live + 0.8 * look.speed) * (1 + 0.8 * lv)
        // The breath: 3.6 s at rest, 1.1 s while the voice speaks.
        breath += dt * live * 2 * .pi / (state == .speaking ? 1.1 : 3.6)
    }

    /// Building: the strand rises from the pool and sweeps. Ready: it settles
    /// into a band, and a ring of light marks the moment. Gone: it sinks back.
    private func advanceCue(_ dt: Double, _ cue: WorkshopCue) {
        let wanted = cue == .none ? 0.0 : 1.0
        if wanted > cuePresence {
            cueLeaving = false
        } else if wanted < cuePresence {
            if !cueLeaving { landed = false }
            cueLeaving = true
        }
        cuePresence += (wanted - cuePresence) * (1 - exp(-dt / 0.7))
        if abs(wanted - cuePresence) < 0.002 { cuePresence = wanted }
        cueSettle += ((cue == .ready ? 1 : 0) - cueSettle) * (1 - exp(-dt / 0.8))
        if cueLeaving, cuePresence < 0.08, !landed {
            landed = true
            poolFlash = 1
        }
        poolFlash *= exp(-dt / 0.45)
        // The head runs fast while building, slowly once ready.
        cuePhase += dt * (2.4 - 1.9 * cueSettle)
        if cue == .ready, previousCue != .ready { readyPulse = 1 }
        previousCue = cue
        readyPulse *= exp(-dt / 0.9)
    }

    // MARK: This frame

    /// The sound level as the orb feels it: nothing outside listening and speaking.
    public var voiceLevel: Double { level * look.voice }
    public var spread: Double { look.spread + 0.38 * voiceLevel }
    public var wobble: Double { look.wobble * (1 + 1.6 * voiceLevel) }
    public var glow: Double { look.glow * (1 + 0.35 * voiceLevel) * (1 + 0.05 * sin(breath)) }
    /// The sphere's radius relative to its size at rest.
    public var swell: Double { (1 + 0.02 * sin(breath)) * (1 + 0.05 * voiceLevel) }

    /// Places one ribbon for this frame.
    public func shape(_ ribbon: OrbShape.Ribbon, into strip: inout OrbStrip) {
        let n = OrbShape.segments
        let tau = 2 * Double.pi
        let wob = wobble
        let tilt = spread * (0.25 + 0.75 * ribbon.u) * (1 + 0.3 * sin(flow * 0.5 + ribbon.p3))
        let beta = ribbon.beta0 + spin * ribbon.pv
        let (cb, sb) = (cos(beta), sin(beta))
        let (ca, sa) = (cos(tilt), sin(tilt))
        let head = ribbon.psi + flow * ribbon.v
        let ox = (0.03 + 0.05 * wob) * sin(flow * 0.4 + ribbon.p1)
        let oy = (0.03 + 0.05 * wob) * cos(flow * 0.33 + ribbon.p2)
        let wide = ribbon.wide * (1 + 0.5 * voiceLevel)
        for k in 0..<n {
            let th = Double(k) / Double(n) * tau
            let ripple = 1 + wob * (0.03 * sin(2 * th + ribbon.p1 + flow * 0.9 * ribbon.v)
                + 0.018 * sin(3 * th - flow * 1.3 + ribbon.p2))
            let rr = ribbon.rad * ripple
            let c = OrbShape.cosTable[k] * rr, sn = OrbShape.sinTable[k] * rr
            let z = sn * sa
            let perspective = 1 + 0.2 * z
            strip.x[k] = (c * cb - sn * sb * ca + ox) * perspective
            strip.y[k] = (c * sb + sn * cb * ca + oy) * perspective
            strip.z[k] = z
            let u = 0.5 + 0.5 * cos(th - head)
            strip.light[k] = 0.25 + 0.75 * pow(u, 1.6)
            strip.width[k] = wide * (0.2 + 0.8 * pow(u, 1.2))
        }
        strip.setNormals(side: ribbon.side)
    }

    /// Places the gold strand for this frame; nil when there is none.
    ///
    /// When the ribbons pull into one tight, bright band (thinking), gold
    /// laid along that band washes out to white. So there the strand swings
    /// steeply through the dark middle of the sphere, lights a longer arc,
    /// and the painter draws a gold filament over the glow. When the ribbons
    /// open wide (listening), it moves outside them instead.
    public func shapeStrand(into strip: inout OrbStrip) -> OrbStrand? {
        guard cuePresence > 0.01 else { return nil }
        let n = OrbShape.segments
        let tau = 2 * Double.pi
        func unit(_ value: Double) -> Double { min(1, max(0, value)) }

        let ease = cuePresence * cuePresence * (3 - 2 * cuePresence)
        let settle = cueSettle
        let open = 1 - settle
        let lv = voiceLevel
        let tight = unit((0.3 - spread) / 0.14)
        let hot = tight * unit((glow - 0.6) / 0.5)
        let wideOpen = unit((spread - 0.3) / 0.3)
        let pulse = 0.5 + 0.5 * sin(time * 1.6)

        let tilt = open * (0.55 + 0.2 * sin(time * 0.7)) * (1 - 0.45 * wideOpen) * (1 + 0.7 * tight) + settle * 0.28
        let beta = cuePhase * 0.19
        let head = cuePhase
        let radius = (1.05 + 0.15 * settle + 0.13 * open * wideOpen + 0.05 * open * tight + 0.05 * settle * hot)
            * (0.4 + 0.6 * ease)
        // It rises from the pool, and sinks back into it.
        let rise = (1 - ease) * 0.5
        let base = 0.05 + 0.1 * open * wideOpen + 0.12 * open * tight + 0.45 * settle
        let sharp = 2.2 - 0.9 * tight * open
        let wide = (0.1 - 0.02 * settle) * (1 + 0.5 * lv) * (1 + 0.3 * hot)
        let (cb, sb) = (cos(beta), sin(beta))
        let (ca, sa) = (cos(tilt), sin(tilt))
        for k in 0..<n {
            let th = Double(k) / Double(n) * tau
            let rr = radius * (1 + 0.02 * open * sin(2 * th + cuePhase * 0.5))
            let c = OrbShape.cosTable[k] * rr, sn = OrbShape.sinTable[k] * rr
            let z = sn * sa
            let perspective = 1 + 0.2 * z
            strip.x[k] = (c * cb - sn * sb * ca) * perspective
            strip.y[k] = (c * sb + sn * cb * ca + rise) * perspective
            strip.z[k] = z
            let u = 0.5 + 0.5 * cos(th - head)
            strip.light[k] = base + (1 - base) * pow(u, sharp)
            strip.width[k] = wide * (0.25 + 0.75 * (settle * (0.4 + 0.6 * u) + open * pow(u, 1.2)))
        }
        strip.setNormals(side: 1)

        return OrbStrand(
            bright: ease * (1 + 0.9 * readyPulse) * (1 - 0.15 * settle * (1 - pulse)) * (1 + 0.4 * hot),
            crisp: 0.3 + 0.45 * hot,
            radius: radius,
            ease: ease,
            readyPulse: readyPulse)
    }
}

/// Small seeded generator; identical output everywhere (unlike
/// SystemRandomNumberGenerator, which cannot be seeded). The same one as the
/// design canvas, so both draw the same orb.
struct Mulberry32 {
    var state: UInt32

    /// Uniform in [0, 1).
    mutating func unit() -> Double {
        state &+= 0x6D2B_79F5
        var t = (state ^ (state >> 15)) &* (1 | state)
        t = (t &+ ((t ^ (t >> 7)) &* (61 | t))) ^ t
        return Double(t ^ (t >> 14)) / 4_294_967_296
    }
}
