// First-ever cells: decided against coverage loaded ahead of the car (FreshCells.swift).
import Testing
@testable import HexHoundKit

@Suite("fresh cells")
struct FreshCellsTests {
    let lat = 48.2082, lon = 16.3738

    @Test func loadsAheadAndAgainOnlyAfterLeavingTheInnerHalf() {
        var f = FreshCells()
        let a = f.areaToLoad(lat: lat, lon: lon)!
        #expect(abs((a.maxLat - a.minLat) * 111_320 - 6000) < 1)
        f.loaded(area: a, cells: [])
        #expect(f.areaToLoad(lat: lat + 0.01, lon: lon) == nil)            // ~1.1 km: inside
        #expect(f.areaToLoad(lat: lat + 0.02, lon: lon) != nil)            // ~2.2 km: reload
    }

    @Test func aCellIsFreshOnlyWhenCoreScopeDidNotKnowIt() {
        var f = FreshCells()
        let known = ScreenHexGrid.cellAt(lat: lat, lon: lon, res: FreshCells.res)
        do { let v = f.reception(lat: lat, lon: lon); #expect(!v) }                          // nothing loaded: undecided
        f.loaded(area: f.areaToLoad(lat: lat, lon: lon)!, cells: [known])
        do { let v = f.reception(lat: lat, lon: lon); #expect(!v) }
        do { let v = f.reception(lat: lat + 0.01, lon: lon); #expect(v) }                    // ~1.1 km north: new
        do { let v = f.reception(lat: lat + 0.01, lon: lon); #expect(!v) }                   // same cell again
        do { let v = f.reception(lat: lat + 0.2, lon: lon); #expect(!v) }                    // outside the loaded area
        #expect(f.count == 1)
    }

    @Test func aReloadKeepsWhatWasDecided() {
        var f = FreshCells()
        f.loaded(area: f.areaToLoad(lat: lat, lon: lon)!, cells: [])
        do { let v = f.reception(lat: lat, lon: lon); #expect(v) }
        // Our own upload is in CoreScope by now: the new area knows the cell. Still counted once.
        let mine = ScreenHexGrid.cellAt(lat: lat, lon: lon, res: FreshCells.res)
        f.loaded(area: FreshCells.box(lat: lat + 0.02, lon: lon, halfM: FreshCells.halfSpanM), cells: [mine])
        do { let v = f.reception(lat: lat, lon: lon); #expect(!v) }
        #expect(f.count == 1)
    }
}
