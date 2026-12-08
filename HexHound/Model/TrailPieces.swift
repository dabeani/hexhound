// The driven trail as both maps draw it, kept small however long the drive.
//   - A point on the straight line from the one before last replaces the last one instead
//     of adding to it (within 3 m): a straight road stays two points.
//   - Points go in pieces of `pieceSize`. Only the last piece still changes; the maps draw
//     the finished pieces once and redraw only the last one, so a new fix costs the same
//     after two hours as after two minutes. Each piece starts at the one before's last point,
//     so the line has no gaps.
import HexHoundKit
import Foundation

struct TrailPieces: Equatable {
    static let pieceSize = 200
    /// How far (metres) a point may be off the straight line and still be merged into it.
    static let tolerance = 3.0

    private(set) var pieces: [[LatLon]] = []

    /// What a new point changed.
    enum Change: Equatable {
        /// only the last piece (redraw that one)
        case last
        /// a new piece started; the ones before are finished
        case newPiece
    }

    /// Points kept (the joints between pieces counted once).
    var count: Int { pieces.reduce(0) { $0 + $1.count } - max(0, pieces.count - 1) }

    var isEmpty: Bool { pieces.isEmpty }

    @discardableResult
    mutating func add(_ p: LatLon) -> Change {
        guard var last = pieces.popLast() else { pieces = [[p]]; return .newPiece }
        if last.count >= 2, Self.onLine(last[last.count - 2], last[last.count - 1], p) {
            last[last.count - 1] = p
            pieces.append(last)
            return .last
        }
        if last.count >= Self.pieceSize {
            let joint = last[last.count - 1]
            pieces.append(last)
            pieces.append([joint, p])
            return .newPiece
        }
        last.append(p)
        pieces.append(last)
        return .last
    }

    mutating func clear() { pieces = [] }

    /// `b` lies on the way from `a` to `c`: between them and within `tolerance` of the line.
    static func onLine(_ a: LatLon, _ b: LatLon, _ c: LatLon) -> Bool {
        // metres on a local flat plane around a
        let k = cos(a.lat * .pi / 180) * 111_320.0
        let bx = (b.lon - a.lon) * k, by = (b.lat - a.lat) * 110_540.0
        let cx = (c.lon - a.lon) * k, cy = (c.lat - a.lat) * 110_540.0
        let l2 = cx * cx + cy * cy
        guard l2 > 0 else { return true }
        let t = (bx * cx + by * cy) / l2
        guard t >= 0, t <= 1 else { return false }
        return abs(bx * cy - by * cx) / sqrt(l2) <= tolerance
    }
}
