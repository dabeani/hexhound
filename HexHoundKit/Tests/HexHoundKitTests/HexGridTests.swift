import Testing
@testable import HexHoundKit

@Suite("HexGrid")
struct HexGridTests {
    @Test func cellContainsItsOwnCentre() {
        let id = HexGrid.hexCellAt(lat: 50.85, lon: 4.35, res: 10)
        let ring = HexGrid.hexBoundary(id)!
        #expect(ring.count == 7 && ring.first == ring.last)
        let lat = ring.dropLast().map(\.lat).reduce(0, +) / 6
        let lon = ring.dropLast().map(\.lon).reduce(0, +) / 6
        #expect(HexGrid.hexCellAt(lat: lat, lon: lon, res: 10) == id)
    }

    @Test func originIsZeroNotNegativeZero() {
        #expect(HexGrid.hexCellAt(lat: 0, lon: 0, res: 9) == "9:0:0")
    }

    @Test func malformedIds() {
        #expect(HexGrid.hexBoundary("9:0") == nil)
        #expect(HexGrid.hexBoundary("a:b:c") == nil)
    }
}

@Suite("HexGrid rounding")
struct HexGridRoundingTests {
    @Test func halvesRoundTowardPlusInfinityLikeMathRound() {
        #expect(HexGrid.jsRound(0.5) == 1)
        #expect(HexGrid.jsRound(-0.5) == 0)
        #expect(HexGrid.jsRound(-1.5) == -1)
        #expect(HexGrid.jsRound(2.4999) == 2)
    }
}
