// "Try it without a radio": a scripted drive that shows what HexHound does. Made-up nodes
// are heard along a loop around a starting point; the app shows them on the radar, the
// counters and the map. Demo receptions never enter the queue and are never uploaded —
// the app feeds them only to the screen (AppModel+Demo).
import Foundation

public struct DemoDrive: Sendable {
    public struct Event: Equatable, Sendable {
        public let key: String
        public let snr: Double
        public let lat: Double
        public let lon: Double
    }

    /// Fourteen made-up repeaters (8-byte keys; "de" + "mo" so nobody mistakes them).
    public static let nodes: [String] = (0..<14).map { String(format: "de%02xd0c0ffee%04x", $0 * 17, 0xa000 + $0 * 291) }
    public static let stepMs: Millis = 1_500
    /// The loop's radius in metres.
    public static let radiusM = 1_200.0
    /// Steps per lap (≈ 2 minutes at stepMs).
    public static let lap = 80

    public let baseLat: Double
    public let baseLon: Double
    /// This demo's loop radius, and how far out the nodes stand (1 = as usual; screenshots
    /// on a mountain use a small loop around the summit and neighbours far out in the valleys).
    public let loopM: Double
    public let nodeScale: Double

    public init(baseLat: Double, baseLon: Double, loopM: Double = DemoDrive.radiusM, nodeScale: Double = 1) {
        self.baseLat = baseLat
        self.baseLon = baseLon
        self.loopM = loopM
        self.nodeScale = nodeScale
    }

    /// The position after `step` steps: around a circle starting north of the base.
    public func position(_ step: Int) -> (lat: Double, lon: Double) {
        let a = Double(step % Self.lap) / Double(Self.lap) * 2 * .pi
        let dLat = loopM * cos(a) / 111_195
        let dLon = loopM * sin(a) / (111_195 * cos(baseLat * .pi / 180))
        return (baseLat + dLat, baseLon + dLon)
    }

    /// Where made-up node `i` stands: off the loop at its home bearing, 0.4–2.6 km beyond
    /// it, so the demo radar shows real bearings and distances.
    public func nodePosition(_ i: Int) -> LatLon {
        let n = Self.nodes.count
        let a = Double(i % n) / Double(n) * 2 * .pi
        let r = (loopM + 400 + Double((i * 7) % 12) * 200) * nodeScale
        return LatLon(lat: baseLat + r * cos(a) / 111_195,
                      lon: baseLon + r * sin(a) / (111_195 * cos(baseLat * .pi / 180)))
    }

    /// What is heard at `step`: nothing on some steps, otherwise one node. Each node has a
    /// home bearing on the loop; it is heard best there and fades with distance along it.
    /// Deterministic, so a demo looks the same every time.
    public func event(_ step: Int) -> Event? {
        var h = UInt32(truncatingIfNeeded: step) &* 2_654_435_761 // the same low 32 bits, and fits a 32-bit Int (Apple Watch)
        h ^= h >> 13
        guard h % 5 != 0 else { return nil }   // ~1 in 5 steps hears nothing
        let n = Self.nodes.count
        let lapPos = Double(step % Self.lap) / Double(Self.lap)
        // Prefer nodes whose home bearing is near the current position.
        let near = Int((lapPos * Double(n)).rounded()) % n
        let offset = Int(h % 5) - 2                     // -2…2 around the nearest
        let i = (near + offset + n) % n
        let home = Double(i) / Double(n)
        var d = abs(home - lapPos)
        d = min(d, 1 - d)                                // 0…0.5 of a lap
        let jitter = Double(Int(h >> 8 % 9) - 4) * 0.5   // ±2 dB
        let snr = (9 - d * 70 + jitter).rounded(toPlaces: 1)
        let p = position(step)
        return Event(key: Self.nodes[i], snr: max(-19, snr), lat: p.lat, lon: p.lon)
    }
}

extension Double {
    func rounded(toPlaces n: Int) -> Double {
        let f = pow(10, Double(n))
        return (self * f).rounded() / f
    }
}
