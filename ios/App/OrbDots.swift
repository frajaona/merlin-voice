import OlympiaCore
import SwiftUI

// The dot sphere: a globe of halftone dots inside a rim of coloured light,
// with a gold band outside the rim as the workshop cue. Design: the "Orb
// study 05 — dot sphere" artboard (Reference palette, 60 rows of dots). The
// constants, the easing and the order of the drawing follow the artboard;
// what differs is how the light is softened (see `draw`).

/// What a state asks of the dot sphere: spin, flow of the light, how much of
/// the surface is lit, dot size, rim brightness, voice response, the winding
/// arms of the thinking state. Then five colours: two for the dots, their
/// highlight, and the cool and warm ends of the rim.
private struct DotsLook {
    var spin, flow, fill, size, rim, voice, think: Double
    var dotA, dotB, hot, rimCool, rimWarm: OrbColor

    init(_ spin: Double, _ flow: Double, _ fill: Double, _ size: Double, _ rim: Double, _ voice: Double,
         _ think: Double, _ dotA: UInt32, _ dotB: UInt32, _ hot: UInt32, _ rimCool: UInt32, _ rimWarm: UInt32) {
        self.spin = spin
        self.flow = flow
        self.fill = fill
        self.size = size
        self.rim = rim
        self.voice = voice
        self.think = think
        self.dotA = OrbColor(dotA)
        self.dotB = OrbColor(dotB)
        self.hot = OrbColor(hot)
        self.rimCool = OrbColor(rimCool)
        self.rimWarm = OrbColor(rimWarm)
    }

    static func of(_ state: OrbState) -> DotsLook {
        switch state {
        case .offline: return DotsLook(0, 0, 0.32, 0.7, 0.22, 0, 0, 0x5A6070, 0x6E7486, 0xA8B0C0, 0x7C8698, 0x6A6E7C)
        case .opening: return DotsLook(1.6, 1.5, 0.4, 0.85, 0.8, 0, 0, 0x5C7CC8, 0x9A8CE0, 0xDCE4FF, 0x8CC8F0, 0xB0A0E0)
        case .idle: return DotsLook(0.24, 0.35, 1, 1, 0.95, 0, 0, 0x2F7BFF, 0xFF4FA0, 0xFFD0E4, 0x38E8FF, 0xFF8A2A)
        case .listening: return DotsLook(0.35, 0.6, 0.62, 1, 1, 1, 0, 0x2F9BFF, 0x7C6CFF, 0xD0F4FF, 0x40F0E0, 0xFF6AD0)
        case .thinking: return DotsLook(0.5, 1.0, 0.3, 0.95, 1.1, 0, 1, 0x3A5CFF, 0xB04CFF, 0xE0D0FF, 0x50C8FF, 0xFF5AC8)
        case .speaking: return DotsLook(0.4, 0.8, 0.6, 1.1, 1.1, 1, 0, 0xFF4F8A, 0xFF7A3A, 0xFFE0C8, 0xFF5AE0, 0xFFA02A)
        case .privacy: return DotsLook(0.05, 0.08, 0.45, 0.8, 0.42, 0, 0, 0x6A5A9A, 0x8E6BBF, 0xCDBBEA, 0x7A70B0, 0x9A6AA8)
        case .error: return DotsLook(0, 0, 0.55, 0.9, 0.85, 0, 0, 0xE0584D, 0xC0382F, 0xFFC9C2, 0xFF7A60, 0xE04A3A)
        }
    }

    /// Nothing jumps: every value glides to its target.
    mutating func ease(toward target: DotsLook, _ k: Double) {
        spin += (target.spin - spin) * k
        flow += (target.flow - flow) * k
        fill += (target.fill - fill) * k
        size += (target.size - size) * k
        rim += (target.rim - rim) * k
        voice += (target.voice - voice) * k
        think += (target.think - think) * k
        dotA = dotA.mixed(with: target.dotA, k)
        dotB = dotB.mixed(with: target.dotB, k)
        hot = hot.mixed(with: target.hot, k)
        rimCool = rimCool.mixed(with: target.rimCool, k)
        rimWarm = rimWarm.mixed(with: target.rimWarm, k)
    }
}

/// The dots sit on a globe's grid: rows of latitude, each with the same
/// number of dots, so they crowd together toward the poles (where every
/// second, fourth… dot is left out).
private final class DotsGrid {
    let rows: Int
    let perRow: Int
    /// x, y, z of every dot on the unit sphere.
    let points: UnsafeMutablePointer<Double>
    /// Per row: latitude, how much the row counts, pow(cos(latitude), 0.6).
    let latitude: UnsafeMutablePointer<Double>
    let weight: UnsafeMutablePointer<Double>
    let fade: UnsafeMutablePointer<Double>
    let stride: UnsafeMutablePointer<Int>

    init(rows n: Int) {
        rows = n
        perRow = n * 2
        points = .allocate(capacity: n * perRow * 3)
        latitude = .allocate(capacity: n)
        weight = .allocate(capacity: n)
        fade = .allocate(capacity: n)
        stride = .allocate(capacity: n)
        var o = 0
        for i in 0..<n {
            let lat = -Double.pi / 2 + (Double(i) + 0.5) * Double.pi / Double(n)
            let cl = cos(lat), sl = sin(lat)
            var step = 1
            while cl * Double(step) < 0.3, step < perRow / 8 { step *= 2 }
            latitude[i] = lat
            stride[i] = step
            weight[i] = min(1, 0.1 + cl * Double(step))
            fade[i] = pow(cl, 0.6)
            for j in 0..<perRow {
                let lon = Double(j) / Double(perRow) * 2 * Double.pi
                points[o] = cl * cos(lon)
                points[o + 1] = sl
                points[o + 2] = cl * sin(lon)
                o += 3
            }
        }
    }

    deinit {
        points.deallocate()
        latitude.deallocate()
        weight.deallocate()
        fade.deallocate()
        stride.deallocate()
    }
}

/// One band of light round the sphere: a ring whose width, colour and
/// brightness change with the angle.
private struct DotsBand {
    var path: Path
    var shading: GraphicsContext.Shading
}

/// Paints the dot-sphere orb. Keeps its animation memory between frames.
final class DotsPainter {
    /// The rim's radius as a share of the orb's frame.
    static let rimShare = 0.42

    // The design draws the picture, then lays three shrunken, softened
    // copies of it back over itself. Here the finest copy is folded into the
    // sharp drawing as a gain, and the two wider ones are one blurred layer
    // of simpler shapes: the rim's bands again, and one soft disc for every
    // four dots.
    private static let dotGain = 1.27
    private static let bandGain = 1.25
    private static let smoothGain = 1.76
    /// The bands' share in the wide glow, relative to `bandGain`.
    private static let wideShare = 0.4
    /// The dots' light that goes to the wide glow.
    private static let glowWeight = 0.54
    /// Blur radii, as shares of the sphere's radius. The rim is painted
    /// soft in the design: that is the first one.
    private static let softBlur = 0.008
    private static let wideBlur = 0.018

    private static let gold = OrbColor(0xFFD479)
    private static let amber = OrbColor(0xFFB040)

    private static let tau = 2 * Double.pi
    private static let grid = DotsGrid(rows: 60)
    /// Points round a band.
    private static let steps = 96
    private static let stepCos: [Double] = (0..<steps).map { cos(Double($0) / Double(steps) * tau) }
    private static let stepSin: [Double] = (0..<steps).map { sin(Double($0) / Double(steps) * tau) }

    // Animation memory.
    private var last: TimeInterval?
    private var time = 0.0
    private var spin = 0.6
    private var flow = 3.0
    private var rim = 0.8
    private var breath = 0.0
    private var cycle = 2.3
    private var level = 0.0
    private var look = DotsLook.of(.idle)
    // The tool cue: presence, how settled it is, its own phase, and a single
    // pulse at the moment a tool becomes ready.
    private var cuePresence = 0.0
    private var cueSettle = 0.0
    private var cuePhase = 0.0
    private var readyPulse = 0.0
    private var previousCue = WorkshopCue.none

    // Buffers kept between frames.
    private var soft: [DotsBand] = []
    private var crisp: [DotsBand] = []
    private var bandRadius = [Double](repeating: 0, count: DotsPainter.steps)
    private var bandHalf = [Double](repeating: 0, count: DotsPainter.steps)
    /// The six colours that run round the rim (r, g, b each).
    private let stops: UnsafeMutablePointer<Double>
    /// The dots' light gathered four dots at a time: amount, r, g, b, x, y.
    private let blocks: UnsafeMutablePointer<Double>
    private let blockCount: Int

    init() {
        stops = .allocate(capacity: 18)
        stops.initialize(repeating: 0, count: 18)
        blockCount = (Self.grid.rows / 2) * (Self.grid.perRow / 2)
        blocks = .allocate(capacity: blockCount * 6)
        blocks.initialize(repeating: 0, count: blockCount * 6)
    }

    deinit {
        stops.deallocate()
        blocks.deallocate()
    }

    // MARK: Motion

    /// Called once per frame before draw. `now` is seconds (monotonic), `rawLevel` the live sound level 0…1.
    func advance(to now: TimeInterval, state: OrbState, rawLevel: Double, cue: WorkshopCue) {
        let dt = min(0.1, max(0, now - (last ?? now)))
        let target = DotsLook.of(state)
        if last == nil {
            look = target
            previousCue = cue
        }
        last = now

        look.ease(toward: target, 1 - exp(-dt / 0.25))
        time += dt
        // The voice: fast attack, slow release, and only while listening or speaking.
        let voiced = state == .listening || state == .speaking
        let wanted = voiced ? min(1, max(0, rawLevel)) : 0
        level += (wanted - level) * (1 - exp(-dt / (wanted > level ? 0.035 : 0.28)))
        advanceCue(dt, cue)

        let lv = level * look.voice
        // A stopped sphere does not breathe either.
        let live = min(1, (look.spin + look.flow) * 4)
        spin += dt * 0.5 * look.spin * (1 + 0.4 * lv)
        flow += dt * (0.15 * live + 0.85 * look.flow) * (1 + 0.6 * lv)
        rim += dt * (0.3 * live + 0.6 * look.spin + 0.4 * look.flow)
        cycle += dt * live * (Self.tau / 15) * min(1.6, 0.5 + 1.4 * look.flow)
        breath += dt * live * Self.tau / (state == .speaking ? 1.1 : 3.6)
    }

    private func advanceCue(_ dt: Double, _ cue: WorkshopCue) {
        let wanted = cue == .none ? 0.0 : 1.0
        cuePresence += (wanted - cuePresence) * (1 - exp(-dt / 0.7))
        if abs(wanted - cuePresence) < 0.002 { cuePresence = wanted }
        cueSettle += ((cue == .ready ? 1 : 0) - cueSettle) * (1 - exp(-dt / 0.8))
        // The head runs fast while building, slowly once ready.
        cuePhase += dt * (2.4 - 1.9 * cueSettle)
        if cue == .ready, previousCue != .ready { readyPulse = 1 }
        previousCue = cue
        readyPulse *= exp(-dt / 0.9)
    }

    // MARK: Small maths

    @inline(__always) private static func step(_ lo: Double, _ hi: Double, _ v: Double) -> Double {
        var t = (v - lo) / (hi - lo)
        if t < 0 { t = 0 } else if t > 1 { t = 1 }
        return t * t * (3 - 2 * t)
    }

    /// The rim's colour at an angle: six colours run round the circle.
    @inline(__always) private func rimColor(_ angle: Double, _ shift: Double) -> (r: Double, g: Double, b: Double) {
        var u = (angle - shift) / Self.tau
        u -= u.rounded(.down)
        u *= 6
        let whole = u.rounded(.down)
        let f = u - whole
        let i = (Int(whole) % 6) * 3
        let q = (i + 3) % 18
        return (stops[i] + (stops[q] - stops[i]) * f,
                stops[i + 1] + (stops[q + 1] - stops[i + 1]) * f,
                stops[i + 2] + (stops[q + 2] - stops[i + 2]) * f)
    }

    private func setStop(_ index: Int, _ color: OrbColor) {
        stops[index * 3] = color.r
        stops[index * 3 + 1] = color.g
        stops[index * 3 + 2] = color.b
    }

    // MARK: Bands

    /// The ring between `radius - half * share` and `radius + half * share`.
    private func annulus(_ ox: Double, _ oy: Double, _ share: Double) -> Path {
        var path = Path()
        for side in 0..<2 {
            let s = side == 0 ? share : -share
            for k in 0..<Self.steps {
                let r = bandRadius[k] + s * bandHalf[k]
                let point = CGPoint(x: ox + Self.stepCos[k] * r, y: oy + Self.stepSin[k] * r)
                if k == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            path.closeSubpath()
        }
        return path
    }

    private func append(_ band: DotsBand, crisp isCrisp: Bool) {
        if isCrisp { crisp.append(band) } else { soft.append(band) }
    }

    /// One arc of the rim: thick and bright at its head, thin behind, its
    /// outline swelling with the surface. Where it is thickest its middle
    /// burns white.
    private func addRing(crisp isCrisp: Bool, ox: Double, oy: Double, radius: Double, thin: Double, thick: Double,
                         head: Double, shift: Double, bright: Double, sharp: Double, tint: OrbColor?,
                         core: Double, phase: Double, wobble: Double, t: Double) {
        let n = Self.steps
        var outer: [Gradient.Stop] = []
        var middle: [Gradient.Stop] = []
        var center: [Gradient.Stop] = []
        outer.reserveCapacity(n + 1)
        middle.reserveCapacity(n + 1)
        if core > 0 { center.reserveCapacity(n + 1) }
        for k in 0..<n {
            let angle = Double(k) / Double(n) * Self.tau
            let up = pow(0.5 + 0.5 * cos(angle - head), sharp)
            let amount = (0.25 + 0.75 * up) * bright * Self.bandGain
            bandHalf[k] = (thin + (thick - thin) * up) / 2
            bandRadius[k] = radius * (1 + wobble * (0.6 * sin(2 * angle + t * 1.3 + phase)
                    + 0.4 * sin(3 * angle - t * 1.7 + 1.0 + phase * 2)))
            let color: OrbColor
            if let tint {
                color = tint
            } else {
                let c = rimColor(angle, shift)
                color = OrbColor(r: c.r, g: c.g, b: c.b)
            }
            let at = Double(k) / Double(n)
            outer.append(.init(color: color.light(0.3 * amount), location: at))
            middle.append(.init(color: color.light(0.4 * amount), location: at))
            if core > 0 {
                center.append(.init(color: color.mixed(with: .white, 0.8).light(core * amount * up), location: at))
            }
        }
        outer.append(.init(color: outer[0].color, location: 1))
        middle.append(.init(color: middle[0].color, location: 1))
        let at = CGPoint(x: ox, y: oy)
        append(DotsBand(path: annulus(ox, oy, 1), shading: .conicGradient(Gradient(stops: outer), center: at)),
               crisp: isCrisp)
        append(DotsBand(path: annulus(ox, oy, 0.6), shading: .conicGradient(Gradient(stops: middle), center: at)),
               crisp: isCrisp)
        if core > 0 {
            center.append(.init(color: center[0].color, location: 1))
            append(DotsBand(path: annulus(ox, oy, 0.3), shading: .conicGradient(Gradient(stops: center), center: at)),
                   crisp: isCrisp)
        }
    }

    /// The tool cue: one more band, in gold, outside the rim. Building, it
    /// is an open arc that sweeps round. Ready, it closes into a full ring.
    private func addCue(ox: Double, oy: Double, radius: Double, sphere: Double, ease: Double) {
        let n = Self.steps
        let settle = cueSettle
        let open = 1 - settle
        let pulse = 0.5 + 0.5 * sin(time * 1.6)
        let base = 0.03 + 0.5 * settle
        let bright = ease * (1 + 0.9 * readyPulse) * (1 - 0.15 * settle * (1 - pulse)) * Self.bandGain
        let blend = Self.amber.mixed(with: Self.gold, 0.6)
        var outer: [Gradient.Stop] = []
        var middle: [Gradient.Stop] = []
        var center: [Gradient.Stop] = []
        outer.reserveCapacity(n + 1)
        middle.reserveCapacity(n + 1)
        center.reserveCapacity(n + 1)
        for k in 0..<n {
            let angle = Double(k) / Double(n) * Self.tau
            let u = 0.5 + 0.5 * cos(angle - cuePhase)
            let amount = (base + (1 - base) * pow(u, 2.2)) * bright
            bandHalf[k] = sphere * (0.012 + 0.055 * (settle * (0.35 + 0.3 * u) + open * pow(u, 1.2))) / 2
            bandRadius[k] = radius
            let at = Double(k) / Double(n)
            outer.append(.init(color: Self.amber.light(0.22 * amount), location: at))
            middle.append(.init(color: blend.light(0.3 * amount), location: at))
            center.append(.init(color: Self.gold.mixed(with: .white, 0.3 * u).light(0.5 * amount), location: at))
        }
        outer.append(.init(color: outer[0].color, location: 1))
        middle.append(.init(color: middle[0].color, location: 1))
        center.append(.init(color: center[0].color, location: 1))
        let at = CGPoint(x: ox, y: oy)
        crisp.append(DotsBand(path: annulus(ox, oy, 1), shading: .conicGradient(Gradient(stops: outer), center: at)))
        crisp.append(DotsBand(path: annulus(ox, oy, 0.55), shading: .conicGradient(Gradient(stops: middle), center: at)))
        crisp.append(DotsBand(path: annulus(ox, oy, 0.2), shading: .conicGradient(Gradient(stops: center), center: at)))
    }

    // MARK: Drawing

    func draw(_ context: inout GraphicsContext, _ size: CGSize) {
        let side = Double(min(size.width, size.height)) / (1 + 2 * Orb.overflow)
        guard side > 8 else { return }
        let cx = Double(size.width) / 2
        let cy = Double(size.height) / 2
        let whole = Path(CGRect(origin: .zero, size: size))
        let tau = Self.tau
        let L = look
        let lv = level * L.voice
        let fill = L.fill
        let rimB = L.rim * (1 + 0.3 * lv)
        let think = L.think
        let live = min(1, (L.spin + L.flow) * 4)
        let cA = L.dotA, cB = L.dotB, hot = L.hot, rc = L.rimCool, rw = L.rimWarm

        // The rim's colours run round the circle: cool, near white, the
        // second dot colour, warm, a blend of the two dot colours, the first.
        setStop(0, rc)
        setStop(1, rc.mixed(with: .white, 0.75))
        setStop(2, cB)
        setStop(3, rw)
        setStop(4, cB.mixed(with: cA, 0.5))
        setStop(5, cA)

        // The artboard's sphere has radius R and its rim sits at 1.03 R.
        let R = side * Self.rimShare / 1.03 * (1 + 0.012 * sin(breath)) * (1 + 0.04 * lv)
        // The artboard measures a few things in its own pixels (1240 across).
        let pixel = R / (0.29 * 1240)

        // Light adds up, as it does in the design.
        context.blendMode = .plusLighter

        // A tight halo of light around the sphere. Inside the outline the
        // design's dark body covers most of it, so the dots read as light on
        // black: here the halo is simply dimmed there.
        let halo = OrbColor(r: cA.r * 0.45, g: cA.g * 0.5, b: cA.b)
        let haloPeak = 0.15 * rimB * Self.smoothGain
        let edge = (1 - 0.85) / (1.42 - 0.85)
        context.fill(whole, with: .radialGradient(
            Gradient(stops: [
                .init(color: halo.light(0), location: 0),
                .init(color: halo.light(haloPeak * edge / 0.3 * 0.18), location: edge - 0.012),
                .init(color: halo.light(haloPeak * edge / 0.3), location: edge + 0.012),
                .init(color: halo.light(haloPeak), location: 0.3),
                .init(color: halo.light(0), location: 1),
            ]),
            center: CGPoint(x: cx, y: cy), startRadius: R * 0.85, endRadius: R * 1.42))

        // The dots. The globe stays upright, tipped a little toward you, and
        // turns slowly. Three things move over it: a light that travels
        // across the surface and decides which dots are lit; a swell that
        // pushes the surface in and out, so the rows of dots ripple; and a
        // slow tide that takes the sphere from a lit sliver to fully lit and
        // back.
        let grid = Self.grid
        let points = grid.points
        let perRow = grid.perRow
        let t = flow
        let tide = 0.5 - 0.5 * cos(cycle) * live
        let energy = tide + (0.6 - tide) * max(L.voice, think)
        let armT = t * 1.7
        let cov = min(1, fill * (0.46 + 0.54 * pow(energy, 0.7)) + 0.45 * lv)
        let nod = 0.13 + 0.05 * sin(t * 0.23)
        let roll = 0.1 * sin(t * 0.17 + 1.0)
        let cyw = cos(spin), syw = sin(spin)
        let cnd = cos(nod), snd = sin(nod)
        let crl = cos(roll), srl = sin(roll)
        let la = t * 1.1
        let lx = cos(la) * 0.8, ly = sin(la * 0.83 + 0.6) * 0.8, lz = 0.35
        let h1x = cos(t * 0.71 + 2.0) * 0.55, h1y = sin(t * 0.83 + 2.0) * 0.5
        let h1z = max(0, 1 - h1x * h1x - h1y * h1y).squareRoot()
        let h2x = cos(-t * 0.59 + 4.4) * 0.6, h2y = sin(-t * 0.47 + 4.4) * 0.55
        let h2z = max(0, 1 - h2x * h2x - h2y * h2y).squareRoot()
        let thr = 1.02 - 1.1 * cov
        let amp = 0.028 + 0.034 * energy * live + 0.05 * lv
        let bendA = 0.03 + 0.012 * energy * live + 0.02 * lv
        let dotMax = R * Double.pi / Double(grid.rows) * 0.31 * L.size
        // Dots facing you are drawn smaller than the grid allows, so black
        // shows between them; toward the edge they keep their size and crowd
        // into lines.
        let inner = 0.56
        let swell = 0.07 * lv * L.voice
        let rimLit = 0.4 + 0.6 * L.rim
        let smallest = 0.3 * pixel
        let rimShift = rim * 0.6
        let thinking = think > 0.01
        let blocks = self.blocks
        let blockRow = perRow / 2
        let gain = Self.dotGain
        let (ar, ag, ab) = (cA.r, cA.g, cA.b)
        let (br, bg, bb) = (cB.r, cB.g, cB.b)
        let (wr, wg, wb) = (rw.r, rw.g, rw.b)
        let (hr, hg, hb) = (hot.r, hot.g, hot.b)
        for row in 0..<grid.rows {
            let pf = grid.weight[row]
            let lat = grid.latitude[row]
            let latFade = grid.fade[row]
            let stride = grid.stride[row]
            let rowArm = armT - 3.8 * lat + 0.5 * sin(3 * lat + t * 0.9)
            let rowLight = rimLit * (0.4 + 0.6 * pf)
            let rowSize = dotMax * pf
            let blockBase = (row >> 1) * blockRow
            var j = 0
            while j < perRow {
                defer { j += stride }
                let o = (row * perRow + j) * 3
                let ox = points[o], oy = points[o + 1], oz = points[o + 2]
                let x1 = ox * cyw + oz * syw
                let z1 = -ox * syw + oz * cyw
                let y2 = oy * cnd - z1 * snd
                let z = oy * snd + z1 * cnd
                if z < 0.02 { continue }
                var x = x1 * crl - y2 * srl
                var y = x1 * srl + y2 * crl
                // Which dots the travelling light reaches.
                var d = 0.5 + 0.5 * (x * lx + y * ly + z * lz)
                if d < 0 { d = 0 } else if d > 1 { d = 1 }
                let w1 = sin(2.1 * x + 1.3 * z + t * 0.31)
                var noise = sin(3.1 * x + 1.8 * y + t * 0.45 + 1.2 * w1)
                    + sin(2.6 * y - 2.9 * z + t * 0.37 + 1.1 * sin(2.3 * x - t * 0.23))
                    + sin(3.6 * z + 2.2 * x - 1.6 * y - t * 0.41)
                noise = noise / 6 + 0.5
                var v = Self.step(thr, thr + 0.3, 0.62 * d + 0.38 * noise)
                v *= 0.3 + 0.7 * Self.step(0.25, 0.75, noise)
                // Thinking: two arms of light wind round the globe from pole
                // to pole and turn steadily, each a bright head with a tail
                // fading behind it.
                var arm = 0.0
                if thinking {
                    var u = (rowArm + 2 * (Double(j) / Double(perRow)) * tau) / tau
                    u -= u.rounded(.down)
                    arm = Self.step(0, 0.16, u) * pow(1 - u, 1.7) * latFade * think
                    v = v * (1 - 0.7 * think) + arm
                    if v > 1 { v = 1 }
                }
                // Two soft highlights wander over the lit surface.
                var p1 = x * h1x + y * h1y + z * h1z
                if p1 < 0 { p1 = 0 }
                var p2 = x * h2x + y * h2y + z * h2z
                if p2 < 0 { p2 = 0 }
                let p1s = p1 * p1, p2s = p2 * p2
                let p1q = p1s * p1s, p2q = p2s * p2s
                let spec = 0.6 * (p1q * p1q * p1s + p2q * p2q * p2s) * v * energy
                // The swell: the surface breathes in and out, and the rows ripple.
                let w = 0.6 * sin(4.4 * y + 1.9 * x + t * 1.8) + 0.4 * sin(3.2 * x - 2.6 * z - t * 1.4 + 1.3 * y)
                let pr = R * (1 + amp * w + swell * v)
                x += bendA * z * sin(4.1 * y + 1.6 * x + t * 1.5)
                y += bendA * z * sin(3.7 * x - 1.5 * y - t * 1.2)
                let limb = (1 - z) * (1 - z) * (1 - z)
                let rd = rowSize * ((0.3 + 0.7 * v) * (0.45 + 0.55 * z) * (1 - (1 - inner) * z)
                    * (1 + 0.35 * spec + 0.3 * lv * v + 1.0 * arm) + 0.18 * limb)
                var al = ((0.07 + 0.93 * v) * (0.3 + 0.7 * z) + 0.3 * limb * (0.25 + 0.75 * v)) * rowLight + 0.25 * spec
                if rd < smallest || al < 0.02 { continue }
                let m = Self.step(-0.5, 0.5, sin(1.5 * x - 1.0 * y + t * 0.27 + 1.4 * sin(1.1 * z + 0.9 * y + t * 0.19)))
                let m2 = 0.3 * m * Self.step(0.1, 0.9, sin(1.3 * y + 1.7 * x - t * 0.22 + 2.0))
                var cr = ar + (br - ar) * m, cg = ag + (bg - ag) * m, cb = ab + (bb - ab) * m
                cr += (wr - cr) * m2
                cg += (wg - cg) * m2
                cb += (wb - cb) * m2
                var hv = 0.1 * v * v + 0.7 * spec + 0.55 * arm * arm
                if hv > 0.75 { hv = 0.75 }
                cr += (hr - cr) * hv
                cg += (hg - cg) * hv
                cb += (hb - cb) * hv
                if limb > 0.08 {
                    let e = rimColor(atan2(-y, x), rimShift)
                    let lm = limb > 0.6 ? 0.6 : limb
                    cr += (e.r - cr) * lm
                    cg += (e.g - cg) * lm
                    cb += (e.b - cb) * lm
                }
                if al > 0.9 { al = 0.9 }
                let px = cx + x * pr, py = cy - y * pr
                // The dot's light, for the wide glow.
                let b = (blockBase + (j >> 1)) * 6
                let light = al * rd * rd
                blocks[b] += light
                blocks[b + 1] += cr * light
                blocks[b + 2] += cg * light
                blocks[b + 3] += cb * light
                blocks[b + 4] += px * light
                blocks[b + 5] += py * light
                var amount = al * gain
                if amount > 1 {
                    cr = cr * amount > 1 ? 1 : cr * amount
                    cg = cg * amount > 1 ? 1 : cg * amount
                    cb = cb * amount > 1 ? 1 : cb * amount
                    amount = 1
                }
                context.fill(Path(ellipseIn: CGRect(x: px - rd, y: py - rd, width: rd * 2, height: rd * 2)),
                             with: .color(Color(.sRGB, red: cr, green: cg, blue: cb, opacity: amount)))
            }
        }

        // The rim: thick, soft arcs of light that hug the silhouette and
        // swirl round it at their own speeds, each a little off-centre, so
        // the outline is never a clean circle. The outline swells with the
        // surface.
        soft.removeAll(keepingCapacity: true)
        crisp.removeAll(keepingCapacity: true)
        let headA = rim
        let wobble = amp * 0.7
        let voiceW = 1 + 0.6 * lv
        // A louder voice widens the glow; it must not also burn it to white.
        let rimTide = 1 - live * (1 - L.voice) * (0.22 + 0.22 * cos(cycle * 2 + 2.9))
        let rimG = min(1, rimB) / voiceW.squareRoot() * rimTide
        let hB = -rim * 0.7 + 2.1
        let gather = 1 - 0.6 * think
        let oxB = cx + cos(hB) * R * 0.07 * gather, oyB = cy + sin(hB) * R * 0.07 * gather
        let hD = rim * 0.37 + 4.0
        let oxD = cx + cos(hD) * R * 0.05 * gather, oyD = cy + sin(hD) * R * 0.05 * gather
        let oxC = cx + cos(headA) * R * 0.025, oyC = cy + sin(headA) * R * 0.025
        addRing(crisp: false, ox: oxC, oy: oyC, radius: R * 1.075, thin: R * 0.01, thick: R * 0.1,
                head: headA + 0.3, shift: 0, bright: rimG * 0.85, sharp: 1.6, tint: rw, core: 0, phase: 0.4,
                wobble: wobble, t: t)
        addRing(crisp: false, ox: cx, oy: cy, radius: R * 1.03, thin: R * (0.03 - 0.016 * think),
                thick: R * 0.2 * voiceW, head: headA, shift: rimShift, bright: rimG, sharp: 1.5 + 1.6 * think,
                tint: nil, core: 0.7, phase: 0, wobble: wobble, t: t)
        addRing(crisp: false, ox: oxB, oy: oyB, radius: R * 0.995, thin: R * 0.015, thick: R * 0.13 * voiceW,
                head: hB + Double.pi, shift: rimShift + 1.9, bright: rimG * 0.85 * (1 - 0.45 * think), sharp: 1.4,
                tint: nil, core: 0.35, phase: 1.7, wobble: wobble, t: t)
        addRing(crisp: false, ox: oxD, oy: oyD, radius: R * 1.02, thin: R * 0.012, thick: R * 0.07,
                head: hD, shift: rimShift + 3.3, bright: rimG * 0.6 * (1 - 0.6 * think), sharp: 1.2,
                tint: nil, core: 0.2, phase: 3.1, wobble: wobble, t: t)
        // A fine bright line on the outline itself.
        addRing(crisp: true, ox: cx, oy: cy, radius: R * 1.03, thin: R * 0.003, thick: R * 0.026 * voiceW,
                head: headA, shift: rimShift, bright: rimB * rimTide * 0.45, sharp: 2.2,
                tint: nil, core: 0.5, phase: 0, wobble: wobble, t: t)

        // The tool cue, outside the rim.
        let cueEase = cuePresence * cuePresence * (3 - 2 * cuePresence)
        let cueRadius = R * (1.06 + 0.22 * cueEase)
        if cuePresence > 0.01 {
            addCue(ox: cx, oy: cy, radius: cueRadius, sphere: R, ease: cueEase)
        }

        let ring = FillStyle(eoFill: true)
        // (A layer starts with the normal blend mode, whatever its parent's:
        // without the line below the bands would cover each other instead
        // of adding up.)
        context.drawLayer { layer in
            layer.blendMode = .plusLighter
            layer.addFilter(.blur(radius: R * Self.softBlur))
            for band in soft {
                layer.fill(band.path, with: band.shading, style: ring)
            }
        }
        for band in crisp {
            context.fill(band.path, with: band.shading, style: ring)
        }

        // The wide glow: the bands again, and the dots' light as soft discs.
        let disc = R * 0.055
        let discGain = Self.glowWeight / (disc * disc)
        context.drawLayer { layer in
            layer.blendMode = .plusLighter
            layer.addFilter(.blur(radius: R * Self.wideBlur))
            layer.opacity = Self.wideShare
            for band in soft {
                layer.fill(band.path, with: band.shading, style: ring)
            }
            for band in crisp {
                layer.fill(band.path, with: band.shading, style: ring)
            }
            layer.opacity = 1
            for index in 0..<blockCount {
                let b = index * 6
                let light = blocks[b]
                if light <= 0 { continue }
                let amount = light * discGain
                if amount >= 0.004 {
                    let x = blocks[b + 4] / light, y = blocks[b + 5] / light
                    layer.fill(Path(ellipseIn: CGRect(x: x - disc, y: y - disc, width: disc * 2, height: disc * 2)),
                               with: .color(Color(.sRGB, red: blocks[b + 1] / light, green: blocks[b + 2] / light,
                                                  blue: blocks[b + 3] / light, opacity: min(1, amount))))
                }
                blocks[b] = 0
                blocks[b + 1] = 0
                blocks[b + 2] = 0
                blocks[b + 3] = 0
                blocks[b + 4] = 0
                blocks[b + 5] = 0
            }
        }

        // The moment a tool becomes ready: a soft swell of light spreads out
        // once from the gold band. No hard edge.
        if cuePresence > 0.01, readyPulse > 0.02 {
            let out = 1 - readyPulse
            let radius = cueRadius * (1 + 0.22 * out)
            let half = R * (0.1 + 0.2 * out) / 2 * 1.25
            let amount = readyPulse * cueEase * Self.smoothGain
            context.fill(whole, with: .radialGradient(
                Gradient(stops: [
                    .init(color: Self.amber.light(0), location: 0),
                    .init(color: Self.amber.light(0.05 * amount), location: 0.1),
                    .init(color: Self.amber.light(0.1 * amount), location: 0.22),
                    .init(color: Self.amber.light(0.14 * amount), location: 0.32),
                    .init(color: Self.amber.light(0.22 * amount), location: 0.5),
                    .init(color: Self.amber.light(0.14 * amount), location: 0.68),
                    .init(color: Self.amber.light(0.1 * amount), location: 0.78),
                    .init(color: Self.amber.light(0.05 * amount), location: 0.9),
                    .init(color: Self.amber.light(0), location: 1),
                ]),
                center: CGPoint(x: cx, y: cy), startRadius: radius - half, endRadius: radius + half))
        }
    }
}
