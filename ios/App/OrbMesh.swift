import OlympiaCore
import SwiftUI

// The wave-mesh orb: a dark sphere with a rippling sheet of fine dots inside
// and a hatched rim of coloured light, drawn frame by frame in a Canvas.
// Design: the "wave mesh" artboard (orb study 06, Reference palette, density
// 72) of the orb design canvas. The numbers below are the artboard's; only
// the way the light is laid down differs (see `MeshPainter.draw`).

/// Everything about the mesh orb that depends on the state.
private struct MeshLook {
    /// Wave speed.
    var speed: Double
    /// Wave height.
    var height: Double
    /// How far the mesh tips back.
    var tilt: Double
    /// Mesh brightness.
    var mesh: Double
    /// Rim brightness.
    var rim: Double
    /// How fast the hot spot runs round the rim.
    var chase: Double
    /// How domed the mesh is.
    var dome: Double
    /// How much the voice moves it.
    var voice: Double
    /// Ridges and a bright peak crossing the mesh.
    var ridges: Double
    /// Ripples: positive, out from the centre; negative, in toward it.
    var ripples: Double
    /// Mesh, left and right.
    var left: OrbColor
    var right: OrbColor
    /// Rim, warm and cool sides.
    var warm: OrbColor
    var cool: OrbColor

    private init(_ m: [Double], _ c: [UInt32]) {
        speed = m[0]
        height = m[1]
        tilt = m[2]
        mesh = m[3]
        rim = m[4]
        chase = m[5]
        dome = m[6]
        voice = m[7]
        ridges = m[8]
        ripples = m[9]
        left = OrbColor(c[0])
        right = OrbColor(c[1])
        warm = OrbColor(c[2])
        cool = OrbColor(c[3])
    }

    private static let offline = MeshLook([0, 0.06, 0.6, 0.3, 0.22, 0, 0.8, 0, 0, 0], [0x6A7080, 0x505868, 0x8C97AB, 0x4A5262])
    private static let opening = MeshLook([1.4, 0.1, 0.6, 0.6, 0.95, 3.4, 0.7, 0, 0.2, 0], [0x9AA8FF, 0x5E7BFF, 0xD8DEFF, 0x4D5BFF])
    private static let idle = MeshLook([0.45, 0.13, 0.85, 0.8, 0.85, 0.35, 0.45, 0, 0.35, 0], [0xE040D8, 0x4A7BFF, 0xFF9A7A, 0x5A48FF])
    private static let listening = MeshLook([1.0, 0.05, 0.8, 1, 1.05, 0.7, 0.45, 1, 0, -1], [0x58D8FF, 0x4A6BFF, 0xA8F0FF, 0x3A58FF])
    private static let thinking = MeshLook([1.7, 0.15, 1.08, 1, 1, 1.6, 0.1, 0, 1, 0], [0xE23BD8, 0x6A8CFF, 0xFFB08A, 0x7A3DFF])
    private static let speaking = MeshLook([1.1, 0.05, 0.78, 1, 1.1, 0.8, 0.45, 1, 0, 1], [0xFF5AB8, 0xFF9A6A, 0xFFC09A, 0xC04DFF])
    private static let privacy = MeshLook([0.12, 0.08, 0.7, 0.4, 0.4, 0.1, 0.6, 0, 0, 0], [0x8E6BBF, 0x5E4E9A, 0xB49AE0, 0x4A3A80])
    private static let error = MeshLook([0, 0.1, 0.9, 0.7, 0.85, 0, 0.3, 0, 0.6, 0], [0xFF5A4D, 0xC0382F, 0xFFB0A0, 0xA02020])

    static func of(_ state: OrbState) -> MeshLook {
        switch state {
        case .offline: return offline
        case .opening: return opening
        case .idle: return idle
        case .listening: return listening
        case .thinking: return thinking
        case .speaking: return speaking
        case .privacy: return privacy
        case .error: return error
        }
    }

    mutating func ease(toward t: MeshLook, _ k: Double) {
        speed += (t.speed - speed) * k
        height += (t.height - height) * k
        tilt += (t.tilt - tilt) * k
        mesh += (t.mesh - mesh) * k
        rim += (t.rim - rim) * k
        chase += (t.chase - chase) * k
        dome += (t.dome - dome) * k
        voice += (t.voice - voice) * k
        ridges += (t.ridges - ridges) * k
        ripples += (t.ripples - ripples) * k
        left = left.mixed(with: t.left, k)
        right = right.mixed(with: t.right, k)
        warm = warm.mixed(with: t.warm, k)
        cool = cool.mixed(with: t.cool, k)
    }
}

/// One thing to draw: a path, filled or stroked. Kept in a list so the glow
/// layers can draw the same things again, blurred.
private struct MeshItem {
    var path: Path
    var shading: GraphicsContext.Shading
    /// Stroke width; nil fills the path.
    var lineWidth: Double?
    var evenOdd = false
    var opacity = 1.0
    /// Also drawn into the blurred glow. Fine dust adds almost no glow and
    /// costs the most there (measured on an iPad mini: with it, the orb
    /// fell to 30 frames a second at full voice).
    var glows = true
}

/// The values that never change: the grid, and the waves' share that only
/// depends on where a dot sits. One set for every painter.
private final class MeshTables: @unchecked Sendable {
    static let shared = MeshTables()
    static let density = 72
    static let rimTicks = 420
    static let auraDots = 110

    /// Grid coordinate of a row or a column, -1.18 … 1.18.
    let axis: UnsafeMutablePointer<Double>
    /// Sines and cosines of the three waves' column phases.
    let wave: UnsafeMutablePointer<Double>
    /// Per dot: the dome's height (negative outside the sheet), then the two
    /// halves of the ripple.
    let cap: UnsafeMutablePointer<Double>
    let rippleSin: UnsafeMutablePointer<Double>
    let rippleCos: UnsafeMutablePointer<Double>
    /// Unit circles.
    let rimCos: UnsafeMutablePointer<Double>
    let rimSin: UnsafeMutablePointer<Double>
    let auraCos: UnsafeMutablePointer<Double>
    let auraSin: UnsafeMutablePointer<Double>

    init() {
        let n = Self.density
        axis = .allocate(capacity: n)
        wave = .allocate(capacity: 6 * n)
        cap = .allocate(capacity: n * n)
        rippleSin = .allocate(capacity: n * n)
        rippleCos = .allocate(capacity: n * n)
        rimCos = .allocate(capacity: Self.rimTicks)
        rimSin = .allocate(capacity: Self.rimTicks)
        auraCos = .allocate(capacity: Self.auraDots)
        auraSin = .allocate(capacity: Self.auraDots)
        for i in 0..<n {
            let u = (Double(i) / Double(n - 1) * 2 - 1) * 1.18
            axis[i] = u
            wave[i] = sin(2.3 * u)
            wave[n + i] = cos(2.3 * u)
            wave[2 * n + i] = sin(-1.2 * u)
            wave[3 * n + i] = cos(-1.2 * u)
            wave[4 * n + i] = sin(4.1 * u)
            wave[5 * n + i] = cos(4.1 * u)
        }
        for j in 0..<n {
            for i in 0..<n {
                let r2 = axis[i] * axis[i] + axis[j] * axis[j]
                let r = r2.squareRoot()
                cap[j * n + i] = r2 > 1.5 ? -1 : 0.5 * max(0, 1 - r2 / 1.5).squareRoot()
                rippleSin[j * n + i] = sin(r * 10) * exp(-r * 1.1)
                rippleCos[j * n + i] = cos(r * 10) * exp(-r * 1.1)
            }
        }
        for k in 0..<Self.rimTicks {
            let th = Double(k) / Double(Self.rimTicks) * 2 * .pi
            rimCos[k] = cos(th)
            rimSin[k] = sin(th)
        }
        for k in 0..<Self.auraDots {
            let th = Double(k) / Double(Self.auraDots) * 2 * .pi
            auraCos[k] = cos(th)
            auraSin[k] = sin(th)
        }
    }

    deinit {
        axis.deallocate()
        wave.deallocate()
        cap.deallocate()
        rippleSin.deallocate()
        rippleCos.deallocate()
        rimCos.deallocate()
        rimSin.deallocate()
        auraCos.deallocate()
        auraSin.deallocate()
    }
}

/// Paints the wave-mesh orb. Keeps its animation memory between frames.
final class MeshPainter {
    // Animation memory: nothing jumps, every value glides to its target.
    private var started = false
    private var last = 0.0
    private var time = 0.0
    private var flow = 3.0
    private var hot = -1.9
    private var yaw = 0.4
    private var breath = 0.0
    private var drift = 0.0
    private var level = 0.0
    private var look = MeshLook.of(.idle)

    // The tool cue: presence, how settled it is (0 building, 1 ready), the
    // phase of its sweep, and a one-time pulse when the tool becomes ready.
    private var presence = 0.0
    private var settle = 0.0
    private var sweep = 0.0
    private var flash = 0.0
    private var previousCue = WorkshopCue.none

    private var items: [MeshItem] = []

    // The design draws the picture, then lays three blurred copies of it
    // back over itself (weights 0.4, 0.42, 0.36). Here the finest copy is
    // folded into the sharp drawing, and the two wider ones are the same
    // drawing again in two blurred layers, the dots merged into a few paths.
    private static let sharpGain = 1.3
    private static let glowLayers: [(radius: Double, weight: Double)] = [(0.012, 0.42), (0.03, 0.36)]

    // Thousands of dots, each with its own colour, would be thousands of
    // fills. Dots of nearly the same colour and brightness share one path:
    // 8 steps from the left colour to the right one, 4 steps toward white,
    // 20 steps of brightness (each dot within about 10% of its own). Dots in
    // one path do not add up where they overlap, so large dots are also
    // split four ways by row and column parity, which keeps neighbours apart.
    private static let tones = 8
    private static let whites = 4
    private static let levels = 20
    private static let classes = 4
    private static let buckets = tones * whites * levels * classes
    private static let levelRatio = pow(50.0, 1 / Double(levels - 1))
    // (Filled on the first frame: a painter that never draws costs nothing.)
    private var sharp: [Path] = []
    private var sharpUsed: [Bool] = []
    private var sharpOrder: [Int] = []

    // For the glow, a dot is only an amount of light: a square whose area
    // carries it, in one of a few colours.
    private static let glowTones = 6
    private static let glowWhites = 3
    private var soft: [Path] = []

    private static let gold = OrbColor(0xFFD479)
    private static let amber = OrbColor(0xFFB040)
    private static let stops = 48

    init() {}

    /// Called once per frame before draw. `now` is seconds (monotonic),
    /// `rawLevel` the live sound level 0…1.
    func advance(to now: TimeInterval, state: OrbState, rawLevel: Double, cue: WorkshopCue) {
        let target = MeshLook.of(state)
        if !started {
            started = true
            last = now
            look = target
            presence = cue == .none ? 0 : 1
            settle = cue == .ready ? 1 : 0
            previousCue = cue
        }
        let dt = min(0.1, max(0, now - last))
        last = now
        look.ease(toward: target, 1 - exp(-dt / 0.25))
        time += dt

        // The voice: quick to rise, slow to fall.
        let voiced = state == .listening || state == .speaking
        let want = voiced ? min(1, max(0, rawLevel)) : 0
        level += (want - level) * (1 - exp(-dt / (want > level ? 0.035 : 0.28)))

        let wanted = cue == .none ? 0.0 : 1.0
        presence += (wanted - presence) * (1 - exp(-dt / 0.6))
        if abs(wanted - presence) < 0.002 { presence = wanted }
        settle += ((cue == .ready ? 1 : 0) - settle) * (1 - exp(-dt / 0.8))
        sweep += dt * (2.4 - 1.9 * settle)
        if cue == .ready, previousCue != .ready { flash = 1 }
        previousCue = cue
        flash *= exp(-dt / 0.9)

        // Every motion is an integral of an eased speed, so a change of
        // state bends it instead of making it jump.
        let lv = level * look.voice
        let live = min(1, look.speed * 5)
        flow += dt * look.speed * (1 + 0.6 * lv)
        hot += dt * look.chase * (1 + 0.4 * lv)
        yaw += dt * 0.2 * live
        breath += dt * live * 2 * .pi / (state == .speaking ? 1.1 : 3.6)
        // The design multiplies the clock by `live` here. Summed up instead,
        // it is the same at rest and does not race when `live` changes.
        drift += dt * 0.37 * live
    }

    private static func disc(_ x: Double, _ y: Double, _ r: Double) -> CGRect {
        CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)
    }

    /// A gradient that turns round a point: `color` gives the colour at an
    /// angle (radians, clockwise from the right, as the rim is drawn).
    private static func conic(_ cx: Double, _ cy: Double, _ color: (Double) -> Color) -> GraphicsContext.Shading {
        var list: [Gradient.Stop] = []
        list.reserveCapacity(stops + 1)
        for s in 0...stops {
            let at = Double(s) / Double(stops)
            list.append(Gradient.Stop(color: color(at * 2 * .pi), location: at))
        }
        return .conicGradient(Gradient(stops: list), center: CGPoint(x: cx, y: cy))
    }

    /// A closed band round a circle whose width changes with the angle.
    private static func band(_ cx: Double, _ cy: Double, _ r: Double, samples: Int,
                             _ width: (Double) -> Double) -> Path {
        var outer = Path()
        var inner = Path()
        for k in 0..<samples {
            let th = Double(k) / Double(samples) * 2 * .pi
            let (c, s) = (cos(th), sin(th))
            let half = width(th) / 2
            let a = CGPoint(x: cx + c * (r + half), y: cy + s * (r + half))
            let b = CGPoint(x: cx + c * (r - half), y: cy + s * (r - half))
            if k == 0 {
                outer.move(to: a)
                inner.move(to: b)
            } else {
                outer.addLine(to: a)
                inner.addLine(to: b)
            }
        }
        outer.closeSubpath()
        inner.closeSubpath()
        outer.addPath(inner)
        return outer
    }

    private static func paint(_ items: [MeshItem], in context: inout GraphicsContext, opacity: Double,
                              glowOnly: Bool = false) {
        for item in items where item.glows || !glowOnly {
            context.opacity = item.opacity * opacity
            if let width = item.lineWidth {
                context.stroke(item.path, with: item.shading, lineWidth: width)
            } else {
                context.fill(item.path, with: item.shading, style: FillStyle(eoFill: item.evenOdd))
            }
        }
        context.opacity = 1
    }

    func draw(_ context: inout GraphicsContext, _ size: CGSize) {
        let side = Double(min(size.width, size.height)) / (1 + 2 * Orb.overflow)
        guard side > 8 else { return }
        let cx = Double(size.width) / 2
        let cy = Double(size.height) / 2
        let center = CGPoint(x: cx, y: cy)
        let tau = 2 * Double.pi
        let gain = Self.sharpGain

        let lv = level * look.voice
        let live = min(1, look.speed * 5)
        let amp = look.height * (1 + 2.2 * lv)
        let pitch = look.tilt + 0.22 * live * sin(flow * 0.31)
        let meshLight = look.mesh * (1 + 0.3 * lv)
        let rimLight = look.rim * (1 + 0.35 * lv) * (1 + 0.04 * sin(breath))
        let ridges = look.ridges
        let ripples = abs(look.ripples)
        let rippleWay = look.ripples < 0 ? -1.0 : 1.0
        let (left, right, warm, cool) = (look.left, look.right, look.warm, look.cool)

        // The sphere's outline at rest is 0.42 of the frame. `unit` is one
        // pixel of the design's 680-pixel canvas, where that outline is 204.
        let rest = 0.42 * side
        let unit = rest / 204
        let radius = rest * (1 + 0.012 * sin(breath)) * (1 + 0.035 * lv)

        let tables = MeshTables.shared
        if sharp.isEmpty {
            sharp = [Path](repeating: Path(), count: Self.buckets)
            sharpUsed = [Bool](repeating: false, count: Self.buckets)
            soft = [Path](repeating: Path(), count: Self.glowTones * Self.glowWhites)
        }
        items.removeAll(keepingCapacity: true)

        // Light behind the sphere, and a faint tint just inside its edge so
        // the dark ball reads as a ball.
        let reach = min(radius * 1.65, 0.695 * side)
        var halo = Path(ellipseIn: Self.disc(cx, cy, reach))
        halo.addEllipse(in: Self.disc(cx, cy, radius))
        items.append(MeshItem(
            path: halo,
            shading: .radialGradient(
                Gradient(stops: [
                    .init(color: cool.light(0.2 * rimLight * gain), location: 0),
                    .init(color: cool.light(0.08 * rimLight * gain), location: 0.4),
                    .init(color: cool.light(0), location: 1),
                ]),
                center: center, startRadius: radius * 0.98, endRadius: reach),
            evenOdd: true))
        items.append(MeshItem(
            path: Path(ellipseIn: Self.disc(cx, cy, radius)),
            shading: .radialGradient(
                Gradient(colors: [cool.light(0), cool.light(0.1 * rimLight * gain)]),
                center: center, startRadius: radius * 0.72, endRadius: radius)))

        // The mesh: a sheet of fine dots inside the sphere. Waves lift it,
        // the state tips it back, and the dots brighten on the crests.
        let n = MeshTables.density
        let t = flow
        let (cyw, syw) = (cos(yaw), sin(yaw))
        let (cp, sp) = (cos(pitch), sin(pitch))
        let ra = 0.6 + 0.3 * sin(t * 0.21)
        let (rcx, rsx) = (cos(ra), sin(ra))
        let rpos = 0.7 * sin(t * 0.6)
        let pu = 0.45 * cos(t * 0.5)
        let pv = 0.4 * sin(t * 0.37)
        let ridgePhase = t * 1.3
        let ripplePhase = rippleWay * t * 4.5
        let (ripC, ripS) = (cos(ripplePhase), sin(ripplePhase))
        let sheet = radius * 0.84
        let axis = tables.axis
        let wave = tables.wave
        let cap = tables.cap
        let rippleSin = tables.rippleSin
        let rippleCos = tables.rippleCos
        let withRidges = ridges > 0.01
        let withRipples = ripples > 0.01
        let rippleLift = ripples * (0.05 + 0.16 * lv)
        let rippleGlow = ripples * (0.25 + 0.9 * lv)
        let dome = look.dome
        // Dots smaller than the gap between two rows cannot touch.
        let apart = 0.85 * (2 * 1.18 / Double(n - 1)) * sheet * abs(cp)
        let square = 1.43 * unit
        let levelStep = 1 / log(Self.levelRatio)
        let limit = 0.965 * radius

        for j in 0..<n {
            let v0 = axis[j]
            let b1 = 1.1 * v0 + t
            let b2 = 2.9 * v0 - 0.7 * t + 1.3
            let b3 = -3.3 * v0 + 1.6 * t
            let (s1, c1) = (sin(b1), cos(b1))
            let (s2, c2) = (sin(b2), cos(b2))
            let (s3, c3) = (sin(b3), cos(b3))
            let row = j * n
            for i in 0..<n {
                let rise = cap[row + i]
                if rise < 0 { continue }
                let u0 = axis[i]
                let base = 0.5 * (wave[i] * c1 + wave[n + i] * s1)
                    + 0.35 * (wave[2 * n + i] * c2 + wave[3 * n + i] * s2)
                    + 0.15 * (wave[4 * n + i] * c3 + wave[5 * n + i] * s3)
                var h = amp * base + dome * rise
                let up = max(0, base)
                var e = 0.07 + 1.5 * up * up.squareRoot()
                if withRidges {
                    let s = u0 * rcx + v0 * rsx - rpos
                    let du = u0 - pu
                    let dv = v0 - pv
                    let d2 = du * du + dv * dv
                    // Far from the ridge and the peak, both are nothing.
                    let rh = s * s < 0.4 ? exp(-s * s / 0.035) * (0.65 + 0.35 * sin(3 * (v0 * rcx - u0 * rsx) + ridgePhase)) : 0
                    let sh = d2 < 0.16 ? exp(-d2 / 0.014) : 0
                    h += ridges * (0.2 * rh + 0.3 * sh)
                    e += ridges * (0.7 * rh + 1.6 * sh)
                }
                if withRipples {
                    let rip = rippleSin[row + i] * ripC - rippleCos[row + i] * ripS
                    h += rippleLift * rip
                    e += rippleGlow * max(0, rip)
                }
                let ur = u0 * cyw - v0 * syw
                let vr = u0 * syw + v0 * cyw
                let y3 = vr * cp - h * sp
                let z3 = vr * sp + h * cp
                let pers = 1 / (1 - 0.24 * z3)
                let dx = ur * pers * sheet
                let dy = (y3 * pers + 0.1 * sp) * sheet
                let far = (dx * dx + dy * dy).squareRoot()
                if far > limit { continue }
                let edge = min(1, (limit - far) / (0.12 * radius))
                let depth = max(0.2, min(1.25, 0.7 + 0.5 * z3))
                let al = min(1, 1.25 * meshLight * e * edge * depth)
                if al < 0.02 { continue }
                let cm = max(0, min(1, 0.5 + 0.55 * ur + 0.25 * base))
                let wh = max(0, min(0.7, (e - 1.0) * 0.6))
                let dot = unit * (1.15 + 1.7 * min(1.6, e)) * pers
                let box = CGRect(x: cx + dx - dot / 2, y: cy + dy - dot / 2, width: dot, height: dot)

                let tone = min(Self.tones - 1, Int(cm * Double(Self.tones)))
                let white = Int(wh / 0.7 * Double(Self.whites - 1) + 0.5)
                let step = al >= 0.999 ? Self.levels - 1 : min(Self.levels - 2, Int(log(al / 0.02) * levelStep))
                let group = dot > apart * pers ? (i & 1) | ((j & 1) << 1) : 0
                let bucket = ((step * Self.whites + white) * Self.tones + tone) * Self.classes + group
                if !sharpUsed[bucket] {
                    sharpUsed[bucket] = true
                    sharpOrder.append(bucket)
                }
                if dot < square {
                    sharp[bucket].addRect(box)
                } else {
                    sharp[bucket].addEllipse(in: box)
                }

                if al >= 0.1, (i | j) & 1 == 0 {
                    // The glow takes one dot in four, as a square carrying
                    // the light of all four: a disc is 0.785 of its box.
                    let area = 2 * dot * (al * (dot < square ? 1 : 0.785)).squareRoot()
                    let softTone = min(Self.glowTones - 1, Int(cm * Double(Self.glowTones)))
                    let softWhite = Int(wh / 0.7 * Double(Self.glowWhites - 1) + 0.5)
                    soft[softWhite * Self.glowTones + softTone].addRect(
                        CGRect(x: cx + dx - area / 2, y: cy + dy - area / 2, width: area, height: area))
                }
            }
        }

        // The rim. Fine radial strokes all the way round give it a hatched
        // edge, long and bright where the light is. The strokes share one
        // path; their colours come from a gradient that turns with them.
        let ticks = MeshTables.rimTicks
        let dth = tau / Double(ticks)
        let phi = hot
        let phi2 = phi + 2.6 + 0.4 * sin(time * 0.3)
        let (cPhi, sPhi) = (cos(phi), sin(phi))
        let (cPhi2, sPhi2) = (cos(phi2), sin(phi2))
        let (cFlare, sFlare) = (cos(0.07), sin(0.07))
        let tickWidth = dth * radius * 0.5
        let rimCos = tables.rimCos
        let rimSin = tables.rimSin
        var hatch = Path()
        var flares = Path()
        for k in 0..<ticks {
            let (c, s) = (rimCos[k], rimSin[k])
            let h1 = pow(0.5 + 0.5 * (c * cPhi + s * sPhi), 3.2)
            let u2 = 0.5 + 0.5 * (c * cPhi2 + s * sPhi2)
            let h2 = 0.6 * u2 * u2 * u2
            let length = radius * (0.03 + 0.07 * h1 + 0.045 * h2) * (1 + 0.9 * lv)
            let tip = radius + length
            hatch.move(to: CGPoint(x: cx + c * (radius - 0.3 * length), y: cy + s * (radius - 0.3 * length)))
            hatch.addLine(to: CGPoint(x: cx + c * tip, y: cy + s * tip))
            let far = tip + radius * (0.02 + 0.12 * (h1 + 0.6 * h2))
            flares.move(to: CGPoint(x: cx + c * tip, y: cy + s * tip))
            flares.addLine(to: CGPoint(x: cx + (c * cFlare - s * sFlare) * far, y: cy + (s * cFlare + c * sFlare) * far))
        }
        func rim(_ th: Double) -> (color: OrbColor, light: Double) {
            let h1 = pow(0.5 + 0.5 * cos(th - phi), 3.2)
            let u2 = 0.5 + 0.5 * cos(th - phi2)
            let h2 = 0.6 * u2 * u2 * u2
            let cw = 0.5 + 0.5 * cos(th - phi * 0.5 + 1.0)
            let cv = 0.5 + 0.5 * cos(2 * th + phi * 0.7)
            let color = cool.mixed(with: warm, cw).mixed(with: left, 0.45 * cv)
                .mixed(with: .white, min(0.7, 0.6 * h1 * h1 + 0.25 * h2 * h2))
            return (color, (0.22 + h1 + h2) * rimLight)
        }
        items.append(MeshItem(
            path: hatch,
            shading: Self.conic(cx, cy) { th in
                let (color, light) = rim(th)
                return color.light(0.42 * light * gain)
            },
            lineWidth: tickWidth))
        items.append(MeshItem(
            path: flares,
            shading: Self.conic(cx, cy) { th in
                let (color, light) = rim(th)
                return color.mixed(with: cool, 0.5).light(0.16 * light * gain)
            },
            lineWidth: 0.9 * unit))

        // Three soft rings of light, each pushed a little off centre in its
        // own direction. The directions turn at different speeds, so the
        // rings slide over each other and open into crescents.
        let ringColors = [warm, left, cool]
        let ringRates = [1, -0.62, 0.41]
        for q in 0..<3 {
            let way = phi * ringRates[q] + Double(q) * 2.1
            let off = radius * (0.03 + 0.028 * Double(q)) * (1 + 0.6 * lv)
                * (0.6 + 0.4 * sin(drift + Double(q) * 1.7))
            let rx = cx + off * cos(way)
            let ry = cy + off * sin(way)
            let tint = ringColors[q]
            let path = Self.band(rx, ry, radius * (1 - 0.012 * Double(q)), samples: 90) { th in
                let u = 0.5 + 0.5 * cos(th - way)
                return radius * (0.012 + 0.05 * u * u) * (1 + 0.6 * lv)
            }
            items.append(MeshItem(
                path: path,
                shading: Self.conic(rx, ry) { th in
                    let u = 0.5 + 0.5 * cos(th - way)
                    let u3 = u * u * u
                    return tint.mixed(with: .white, min(0.85, u3 * u3)).light(0.5 * (0.14 + 0.86 * u3) * rimLight * gain)
                },
                evenOdd: true))
        }

        // An aura of fine dots round the sphere. It swells out and settles
        // back like a slow breath, and a voice pushes it out further. While
        // it is out, a sparse grid of faint points shows inside the sphere.
        let swell = 0.5 + 0.5 * sin(time * 0.45 - 1.2)
        let aura = min(1, live * (0.2 + 0.8 * swell * swell) + 0.7 * lv)
        let shell = radius * (1.1 + 0.36 * aura)
        let grain = 1.3 * unit
        if aura * rimLight > 0.03 {
            let auraShading = Self.conic(cx, cy) { th in
                let u = 0.5 + 0.5 * cos(th - phi)
                let h1 = u * u * u
                return cool.mixed(with: warm, 0.6 * h1).light(0.55 * aura * (0.3 + 0.7 * h1) * rimLight * gain)
            }
            let auraCos = tables.auraCos
            let auraSin = tables.auraSin
            for m in 0..<12 {
                let rm = shell * sin((0.5 + 0.5 * Double(m) / 11) * .pi / 2)
                if rm < radius * 1.05 { continue }
                let turn = Double(m) * 0.21 + yaw * (1 - 0.12 * Double(m))
                let (ct, st) = (cos(turn), sin(turn))
                var path = Path()
                for k in 0..<MeshTables.auraDots {
                    let c = auraCos[k] * ct - auraSin[k] * st
                    let s = auraSin[k] * ct + auraCos[k] * st
                    path.addRect(CGRect(x: cx + c * rm - grain / 2, y: cy + s * rm - grain / 2, width: grain, height: grain))
                }
                items.append(MeshItem(path: path, shading: auraShading, opacity: 0.35 + 0.65 * Double(m) / 11, glows: false))
            }
        }
        if aura > 0.08 {
            var path = Path()
            for gy in -6...6 {
                for gx in -6...6 where gx * gx + gy * gy <= 34 {
                    path.addRect(CGRect(x: cx + Double(gx) * radius * 0.15 - grain / 2,
                                        y: cy + Double(gy) * radius * 0.15 - grain / 2, width: grain, height: grain))
                }
            }
            items.append(MeshItem(path: path, shading: .color(cool.mixed(with: .white, 0.35).light(0.3 * aura * rimLight * gain)),
                                  glows: false))
        }

        // The tool cue: a band of gold strokes outside the rim, in the rim's
        // own hatching. Building, it is an open arc that sweeps round. Ready,
        // it closes into a full ring, and one soft swell of light marks the
        // moment.
        let cueOn = presence > 0.01
        let ce = presence * presence * (3 - 2 * presence)
        let cueRadius = radius * (1.17 + 0.03 * (1 - ce))
        let cueBase = 0.04 + 0.5 * settle
        let turnAt = sweep
        func cueLight(_ th: Double) -> Double {
            cueBase + (1 - cueBase) * pow(0.5 + 0.5 * cos(th - turnAt), 2.2)
        }
        if cueOn {
            let pulse = 0.5 + 0.5 * sin(time * 1.6)
            let beat = (1 + 0.9 * flash) * (1 - 0.15 * settle * (1 - pulse))
            let (cTurn, sTurn) = (cos(turnAt), sin(turnAt))
            var strokes = Path()
            for k in 0..<ticks {
                let (c, s) = (rimCos[k], rimSin[k])
                let it = cueBase + (1 - cueBase) * pow(0.5 + 0.5 * (c * cTurn + s * sTurn), 2.2)
                if it * ce * beat < 0.012 { continue }
                let tip = cueRadius + radius * (0.014 + 0.055 * it * (1 - 0.35 * settle)) * (1 + 0.5 * lv)
                strokes.move(to: CGPoint(x: cx + c * cueRadius, y: cy + s * cueRadius))
                strokes.addLine(to: CGPoint(x: cx + c * tip, y: cy + s * tip))
            }
            items.append(MeshItem(
                path: strokes,
                shading: Self.conic(cx, cy) { th in
                    let it = cueLight(th)
                    return Self.amber.mixed(with: Self.gold, it).light(0.5 * it * ce * beat * gain)
                },
                lineWidth: tickWidth))
            items.append(MeshItem(
                path: Self.band(cx, cy, cueRadius, samples: 120) { th in
                    max(1.2 * unit, radius * 0.012 * (0.6 + cueLight(th)))
                },
                shading: Self.conic(cx, cy) { th in
                    Self.amber.light(0.3 * cueLight(th) * ce * beat * gain)
                },
                evenOdd: true))
            if flash > 0.02 {
                // The design strokes two flat rings, one inside the other,
                // and lets the glow soften them. Here: the same light as one
                // ring with soft edges.
                let out = 1 - flash
                let ring = cueRadius * (1 + 0.16 * out)
                let wide = radius * (0.08 + 0.18 * out) / 2
                let narrow = radius * (0.03 + 0.08 * out) / 2
                let amount = flash * ce * gain
                let span = 2.6 * wide
                func at(_ offset: Double) -> Double { 0.5 + offset / span }
                items.append(MeshItem(
                    path: Path(ellipseIn: Self.disc(cx, cy, ring + 1.3 * wide)),
                    shading: .radialGradient(
                        Gradient(stops: [
                            .init(color: Self.amber.light(0), location: 0),
                            .init(color: Self.amber.light(0.1 * amount), location: at(-0.75 * wide)),
                            .init(color: Self.amber.light(0.12 * amount), location: at(-1.2 * narrow)),
                            .init(color: Self.amber.light(0.22 * amount), location: at(-0.5 * narrow)),
                            .init(color: Self.amber.light(0.22 * amount), location: at(0.5 * narrow)),
                            .init(color: Self.amber.light(0.12 * amount), location: at(1.2 * narrow)),
                            .init(color: Self.amber.light(0.1 * amount), location: at(0.75 * wide)),
                            .init(color: Self.amber.light(0), location: 1),
                        ]),
                        center: center, startRadius: ring - 1.3 * wide, endRadius: ring + 1.3 * wide)))
            }
        }

        // Light adds up, as it does in the design.
        context.blendMode = .plusLighter
        Self.paint(items, in: &context, opacity: 1)
        for bucket in sharpOrder {
            var rest = bucket / Self.classes
            let tone = rest % Self.tones
            rest /= Self.tones
            let white = rest % Self.whites
            let step = rest / Self.whites
            let amount = step == Self.levels - 1 ? 1 : 0.02 * pow(Self.levelRatio, Double(step) + 0.5)
            let color = left.mixed(with: right, (Double(tone) + 0.5) / Double(Self.tones))
                .mixed(with: .white, 0.7 * Double(white) / Double(Self.whites - 1))
            context.fill(sharp[bucket], with: .color(color.light(amount * gain)))
            sharp[bucket] = Path()
            sharpUsed[bucket] = false
        }
        sharpOrder.removeAll(keepingCapacity: true)

        // The glow: the same picture at the design's own brightness, blurred,
        // laid back over itself. Inside a layer light stops adding up at
        // white, as it does in the design before the glow is taken.
        for (blur, weight) in Self.glowLayers {
            context.opacity = weight
            context.drawLayer { layer in
                layer.addFilter(.blur(radius: radius * blur))
                // A layer starts with normal blending, whatever its parent has.
                layer.blendMode = .plusLighter
                Self.paint(items, in: &layer, opacity: 1 / gain, glowOnly: true)
                for index in 0..<soft.count where !soft[index].isEmpty {
                    let color = left.mixed(with: right, (Double(index % Self.glowTones) + 0.5) / Double(Self.glowTones))
                        .mixed(with: .white, 0.7 * Double(index / Self.glowTones) / Double(Self.glowWhites - 1))
                    layer.fill(soft[index], with: .color(color.color()))
                }
            }
        }
        context.opacity = 1
        for index in 0..<soft.count {
            soft[index] = Path()
        }

        // The cue's gold line, over the light instead of added to it, so it
        // stays gold next to a white-hot rim.
        context.blendMode = .normal
        if cueOn {
            context.fill(
                Self.band(cx, cy, cueRadius, samples: 120) { th in
                    max(1.2 * unit, radius * 0.007 * (0.7 + cueLight(th)))
                },
                with: Self.conic(cx, cy) { th in
                    let it = cueLight(th)
                    return Self.amber.mixed(with: Self.gold, it).color(0.75 * it * it * ce)
                },
                style: FillStyle(eoFill: true))
        }
    }
}
