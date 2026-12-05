// The hex grid CoreScope's coverage map draws today (cmd/server/hexgrid.go): pointy-top
// hexes over Web Mercator whose size halves with every zoom level, so a hex is ~28 px on
// screen at any zoom. Resolution = map zoom, clamped 3…18 (zoomToHexRes). Cell id "res:q:r".
//
// The app draws its live hexes in this grid so they line up cell for cell with the
// coverage it loads from CoreScope (RxCoverage). HexGrid (the older fixed-size grid) stays
// for the uplink skip cells and the Home hex counter, whose meaning must not change.
import Foundation

public enum ScreenHexGrid {
    static let earthRadius = 6378137.0
    static let targetPx = 28.0
    static let mercUPPZ0 = 156543.03392
    public static let maxLat = 85.05112878

    /// zoomToHexRes: the map zoom clamped to 3…18.
    public static func resForZoom(_ z: Int) -> Int { min(18, max(3, z)) }

    /// Circumradius in Web Mercator metres.
    public static func sizeForRes(_ res: Int) -> Double { (targetPx / 2) * mercUPPZ0 / pow(2, Double(res)) }

    static func mercator(_ lat: Double, _ lon: Double) -> (Double, Double) {
        (earthRadius * lon * .pi / 180, earthRadius * log(tan(.pi / 4 + lat * .pi / 360)))
    }

    static func invMercator(_ x: Double, _ y: Double) -> LatLon {
        LatLon(lat: (2 * atan(exp(y / earthRadius)) - .pi / 2) * 180 / .pi, lon: x / earthRadius * 180 / .pi)
    }

    /// Cube rounding with Go's math.Round (half away from zero) — Swift's .rounded().
    static func round(_ q: Double, _ r: Double) -> (Int, Int) {
        let x = q, z = r, y = -x - z
        var rx = x.rounded(), ry = y.rounded(), rz = z.rounded()
        let dx = abs(rx - x), dy = abs(ry - y), dz = abs(rz - z)
        if dx > dy && dx > dz { rx = -ry - rz } else if dy > dz { ry = -rx - rz } else { rz = -rx - ry }
        _ = ry
        return (Int(rx), Int(rz))
    }

    public static func cellAt(lat: Double, lon: Double, res: Int) -> String {
        let la = min(maxLat, max(-maxLat, lat))
        let size = sizeForRes(res)
        let (x, y) = mercator(la, lon)
        let q = (sqrt(3) / 3 * x - 1.0 / 3 * y) / size
        let r = (2.0 / 3 * y) / size
        let (qi, ri) = round(q, r)
        return "\(res):\(qi):\(ri)"
    }

    /// The 6 corners as a closed ring (7 points), nil for a malformed id.
    public static func boundary(_ id: String) -> [LatLon]? {
        let p = id.split(separator: ":")
        guard p.count == 3, let res = Int(p[0]), let q = Int(p[1]), let r = Int(p[2]) else { return nil }
        let size = sizeForRes(res)
        let cx = size * (sqrt(3) * Double(q) + sqrt(3) / 2 * Double(r))
        let cy = size * (1.5 * Double(r))
        var ring: [LatLon] = []
        for i in 0..<6 {
            let a = Double.pi / 180 * Double(60 * i - 30)
            ring.append(invMercator(cx + size * cos(a), cy + size * sin(a)))
        }
        ring.append(ring[0])
        return ring
    }
}
