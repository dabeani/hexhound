// "First-ever cells": hex cells where this drive heard something and CoreScope had no
// reception from anyone in the last 30 days (the longest /api/rx-coverage looks back).
//
// The known cells are loaded AHEAD of the car: ±3 km around the position, at a fixed
// resolution (ScreenHexGrid res 13, ~270 m cells), loaded again once the car leaves the
// inner half of that area. A cell is decided at its first reception of the session:
// fresh when it lies in a loaded area and CoreScope did not know it. Loading ahead means
// the answer cannot already contain this drive's own uploads for the cell. A reception
// before any area is loaded leaves its cell undecided; the next one there decides it,
// which can only undercount, never claim a cell someone else covered.
import Foundation

public struct FreshCells: Equatable, Sendable {
    public static let res = 13
    public static let days = 30
    public static let halfSpanM = 3000.0

    public private(set) var area: CoverageBBox?
    private var inner: CoverageBBox?
    private var known = Set<String>()
    private var decided = Set<String>()
    public private(set) var fresh = Set<String>()
    public init() {}

    public var count: Int { fresh.count }
    public var active: Bool { area != nil }

    static func box(lat: Double, lon: Double, halfM: Double) -> CoverageBBox {
        let dLat = halfM / 111_320
        let dLon = halfM / (111_320 * max(0.01, cos(lat * .pi / 180)))
        return CoverageBBox(minLat: lat - dLat, minLon: lon - dLon, maxLat: lat + dLat, maxLon: lon + dLon)
    }

    static func inside(_ b: CoverageBBox, _ lat: Double, _ lon: Double) -> Bool {
        lat >= b.minLat && lat <= b.maxLat && lon >= b.minLon && lon <= b.maxLon
    }

    /// The area to load now, nil while the position is still well inside the last one.
    public func areaToLoad(lat: Double, lon: Double) -> CoverageBBox? {
        if let i = inner, Self.inside(i, lat, lon) { return nil }
        return Self.box(lat: lat, lon: lon, halfM: Self.halfSpanM)
    }

    /// An answer for `area`: the cells CoreScope knows there.
    public mutating func loaded(area a: CoverageBBox, cells: [String]) {
        area = a
        let c = LatLon(lat: (a.minLat + a.maxLat) / 2, lon: (a.minLon + a.maxLon) / 2)
        inner = Self.box(lat: c.lat, lon: c.lon, halfM: Self.halfSpanM / 2)
        known = Set(cells)
    }

    /// A reception at lat/lon. Returns true when it made a new first-ever cell.
    public mutating func reception(lat: Double, lon: Double) -> Bool {
        guard let a = area, Self.inside(a, lat, lon) else { return false }
        let cell = ScreenHexGrid.cellAt(lat: lat, lon: lon, res: Self.res)
        guard decided.insert(cell).inserted else { return false }
        if known.contains(cell) { return false }
        fresh.insert(cell)
        return true
    }
}
