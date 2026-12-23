import Foundation

/// The orb's fixed shape: points placed once in a sphere and links between
/// neighbours, like a small neural net. The draw is seeded, so the orb has
/// the same shape on every launch and every device.
public struct OrbGeometry: Sendable {
    public struct Point: Sendable {
        /// Position in the unit sphere.
        public var x, y, z: Double
        /// Own rhythm of the audio-driven displacement (rad/s, rad).
        public var rate, phase: Double
        /// Relative dot size, 0.6…1.4.
        public var size: Double
    }

    public struct Link: Sendable, Hashable {
        public var a, b: Int
    }

    /// A light travelling along one link.
    public struct Signal: Sendable {
        public var link: Int
        /// Link traversals per second at orb speed 1.
        public var rate: Double
        public var phase: Double
    }

    public let points: [Point]
    public let links: [Link]
    public let signals: [Signal]

    public static let standard = OrbGeometry(seed: 0x4F4C_594D_5049_41, pointCount: 150, signalCount: 16)

    public init(seed: UInt64, pointCount: Int, signalCount: Int, neighbours: Int = 3) {
        var rng = SplitMix64(state: seed)

        var points: [Point] = []
        points.reserveCapacity(pointCount)
        while points.count < pointCount {
            // Uniform direction, radius biased outwards: a shell with a
            // sparse core reads as a sphere when it turns; a uniform ball
            // reads as a disc.
            let u = rng.unit() * 2 - 1
            let theta = rng.unit() * 2 * .pi
            let radius = 0.45 + 0.55 * pow(rng.unit(), 0.45)
            let ring = (1 - u * u).squareRoot()
            points.append(Point(
                x: radius * ring * cos(theta),
                y: radius * u,
                z: radius * ring * sin(theta),
                rate: 4.5 + rng.unit() * 7,
                phase: rng.unit() * 2 * .pi,
                size: 0.6 + rng.unit() * 0.8))
        }

        // Each point links to its nearest neighbours; a pair is kept once.
        var seen = Set<Link>()
        var links: [Link] = []
        for i in points.indices {
            let nearest = points.indices
                .filter { $0 != i }
                .map { (index: $0, distance: Self.distance(points[i], points[$0])) }
                .sorted { $0.distance < $1.distance }
                .prefix(neighbours)
            for candidate in nearest where candidate.distance < 0.62 {
                let link = Link(a: min(i, candidate.index), b: max(i, candidate.index))
                if seen.insert(link).inserted { links.append(link) }
            }
        }

        var signals: [Signal] = []
        if !links.isEmpty {
            for _ in 0..<signalCount {
                signals.append(Signal(
                    link: Int(rng.unit() * Double(links.count)) % links.count,
                    rate: 0.35 + rng.unit() * 0.5,
                    phase: rng.unit()))
            }
        }

        self.points = points
        self.links = links
        self.signals = signals
    }

    private static func distance(_ p: Point, _ q: Point) -> Double {
        let dx = p.x - q.x, dy = p.y - q.y, dz = p.z - q.z
        return (dx * dx + dy * dy + dz * dz).squareRoot()
    }
}

/// Small, fast, well-distributed generator; identical output everywhere
/// (unlike SystemRandomNumberGenerator, which cannot be seeded).
struct SplitMix64 {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in [0, 1).
    mutating func unit() -> Double {
        Double(next() >> 11) / Double(1 << 53)
    }
}
