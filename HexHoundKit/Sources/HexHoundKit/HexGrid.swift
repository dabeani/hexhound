// Port of CoreScope's server hex grid (cmd/server/hexgrid.go, via src/hexgrid.js) so the
// app's live map uses the SAME cells as the analyzer coverage map. Pointy-top hexes over
// Web Mercator; cell id "res:q:r".
import Foundation

public enum HexGrid {
    static let R = 6378137.0

    static func mercator(_ lat: Double, _ lon: Double) -> (Double, Double) {
        (R * lon * .pi / 180, R * log(tan(.pi / 4 + lat * .pi / 360)))
    }

    static func invMercator(_ x: Double, _ y: Double) -> LatLon {
        LatLon(lat: (2 * atan(exp(y / R)) - .pi / 2) * 180 / .pi, lon: x / R * 180 / .pi)
    }

    public static func hexSizeForRes(_ res: Int) -> Double {
        switch res {
        case 11...: return 40
        case 10: return 90
        case 9: return 180
        case 8: return 360
        case 7: return 720
        default: return 1500
        }
    }

    /// Mirrors the server's zoomToHexRes.
    public static func hexResForZoom(_ z: Double) -> Int {
        if z >= 15 { return 11 }
        if z >= 13 { return 10 }
        if z >= 11 { return 9 }
        if z >= 9 { return 8 }
        if z >= 7 { return 7 }
        return 6
    }

    /// JS Math.round: halves go toward +∞ (Swift's .rounded() goes away from zero).
    static func jsRound(_ x: Double) -> Double { floor(x + 0.5) }

    static func hexRound(_ q: Double, _ r: Double) -> (Int, Int) {
        let x = q, z = r, y = -x - z
        var rx = jsRound(x), ry = jsRound(y), rz = jsRound(z)
        let dx = abs(rx - x), dy = abs(ry - y), dz = abs(rz - z)
        if dx > dy && dx > dz { rx = -ry - rz } else if dy > dz { ry = -rx - rz } else { rz = -rx - ry }
        _ = ry
        // + 0 turns -0 into 0, which is how JS prints it in the id.
        return (Int(rx + 0), Int(rz + 0))
    }

    public static func hexCellAt(lat: Double, lon: Double, res: Int) -> String {
        let size = hexSizeForRes(res)
        let (x, y) = mercator(lat, lon)
        let q = (sqrt(3) / 3 * x - 1.0 / 3 * y) / size
        let r = (2.0 / 3 * y) / size
        let (qi, ri) = hexRound(q, r)
        return "\(res):\(qi):\(ri)"
    }

    /// The cell's 6 corners as a closed ring (7 points), or nil on a malformed id.
    public static func hexBoundary(_ cellId: String) -> [LatLon]? {
        let p = cellId.split(separator: ":", omittingEmptySubsequences: false)
        guard p.count == 3, let res = Int(p[0]), let q = Double(p[1]), let r = Double(p[2]) else { return nil }
        let size = hexSizeForRes(res)
        let cx = size * (sqrt(3) * q + sqrt(3) / 2 * r)
        let cy = size * (1.5 * r)
        var ring: [LatLon] = []
        for i in 0..<6 {
            let a = Double.pi / 180 * (60 * Double(i) - 30)
            ring.append(invMercator(cx + size * cos(a), cy + size * sin(a)))
        }
        ring.append(ring[0])
        return ring
    }
}
