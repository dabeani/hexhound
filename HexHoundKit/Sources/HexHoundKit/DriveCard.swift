// The shareable drive card's route: the track and the receptions fitted into a unit
// square, north up, keeping the true proportions. Only the shape goes on the card — no
// map, no place names, no coordinates.
import Foundation

public enum DriveCard {
    public struct Point: Equatable, Sendable {
        public let x: Double   // 0…1, west → east
        public let y: Double   // 0…1, north → south
        public init(x: Double, y: Double) { self.x = x; self.y = y }
    }

    /// Fits lat/lon points into 0…1 with `pad` margin, the longer side filling it and the
    /// shorter centred. Longitude is scaled by cos(latitude) so the shape is not stretched.
    public static func fit(_ pts: [(lat: Double, lon: Double)], pad: Double = 0.06) -> [Point] {
        guard let first = pts.first else { return [] }
        let k = cos(first.lat * .pi / 180)
        let xs = pts.map { $0.lon * k }, ys = pts.map { -$0.lat }
        let minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!
        let w = maxX - minX, h = maxY - minY
        let span = max(w, h)
        guard span > 0 else { return pts.map { _ in Point(x: 0.5, y: 0.5) } }
        let scale = (1 - 2 * pad) / span
        let ox = pad + ((1 - 2 * pad) - w * scale) / 2
        let oy = pad + ((1 - 2 * pad) - h * scale) / 2
        return zip(xs, ys).map { Point(x: ox + ($0 - minX) * scale, y: oy + ($1 - minY) * scale) }
    }

    /// Track and receptions fitted into the same frame (so dots sit on the line).
    public static func layout(_ s: DriveSession, pad: Double = 0.06) -> (track: [Point], heard: [(Point, Double?)]) {
        let all = s.track.map { ($0.lat, $0.lon) } + s.heard.map { ($0.lat, $0.lon) }
        let f = fit(all, pad: pad)
        let t = Array(f.prefix(s.track.count))
        let h = Array(f.dropFirst(s.track.count))
        return (t, zip(h, s.heard).map { ($0, $1.snr) })
    }
}
