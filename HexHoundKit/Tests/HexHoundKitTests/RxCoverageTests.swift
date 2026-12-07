// CoreScope's coverage grid (ScreenHexGrid) and the /api/rx-coverage client (RxCoverage).
import Foundation
import Testing
@testable import HexHoundKit

@Suite("screen hex grid")
struct ScreenHexGridTests {
    @Test func sizeHalvesPerZoomAndMatchesCoreScope() {
        // (28/2) * 156543.03392 / 2^13
        #expect(abs(ScreenHexGrid.sizeForRes(13) - 267.52965) < 0.001)
        #expect(abs(ScreenHexGrid.sizeForRes(12) / ScreenHexGrid.sizeForRes(13) - 2) < 1e-12)
        #expect(ScreenHexGrid.resForZoom(1) == 3)
        #expect(ScreenHexGrid.resForZoom(20) == 18)
        #expect(ScreenHexGrid.resForZoom(14) == 14)
    }

    @Test func everyPointLiesInItsOwnCell() {
        let pts: [(Double, Double)] = [(51.05, 3.72), (48.2082, 16.3738), (-33.87, 151.21), (0.0001, -0.0001), (64.1, -21.9)]
        for (lat, lon) in pts {
            for res in [8, 11, 14, 17] {
                let id = ScreenHexGrid.cellAt(lat: lat, lon: lon, res: res)
                let ring = ScreenHexGrid.boundary(id)!
                #expect(ring.count == 7 && ring.first == ring.last)
                // The ring's centre maps back to the same cell, and the point is inside
                // the cell's circumcircle (in Mercator metres).
                let c = LatLon(lat: ring.dropLast().map(\.lat).reduce(0, +) / 6, lon: ring.dropLast().map(\.lon).reduce(0, +) / 6)
                #expect(ScreenHexGrid.cellAt(lat: c.lat, lon: c.lon, res: res) == id, "\(lat),\(lon) res \(res)")
                let (px, py) = ScreenHexGrid.mercator(lat, lon)
                let (cx, cy) = ScreenHexGrid.mercator(c.lat, c.lon)
                #expect(hypot(px - cx, py - cy) <= ScreenHexGrid.sizeForRes(res) * 1.0001)
            }
        }
    }

    /// A cell exactly as a live CoreScope (/api/rx-coverage z=12) drew it:
    /// the app's grid must produce the same corners, so live hexes sit on CoreScope's hexes.
    @Test func matchesARealCoreScopeCell() {
        let ring = ScreenHexGrid.boundary("12:-3558:8220")!
        let want: [(Double, Double)] = [(4.599636724957041, 50.862527619063144), (4.599636724957041, 50.865561314219356),
                                        (4.595474157785135, 50.8670780877732), (4.591311590613228, 50.865561314219356),
                                        (4.591311590613228, 50.862527619063144), (4.595474157785135, 50.861010697459676)]
        for (i, (lon, lat)) in want.enumerated() {
            #expect(abs(ring[i].lon - lon) < 1e-9 && abs(ring[i].lat - lat) < 1e-9, "corner \(i)")
        }
        let c = LatLon(lat: want.map(\.1).reduce(0, +) / 6, lon: want.map(\.0).reduce(0, +) / 6)
        #expect(ScreenHexGrid.cellAt(lat: c.lat, lon: c.lon, res: 12) == "12:-3558:8220")
    }

    @Test func polesClampAndBadIdsAreRefused() {
        #expect(ScreenHexGrid.cellAt(lat: 89.9, lon: 3, res: 9) == ScreenHexGrid.cellAt(lat: ScreenHexGrid.maxLat, lon: 3, res: 9))
        #expect(ScreenHexGrid.boundary("9:1") == nil)
        #expect(ScreenHexGrid.boundary("x:1:2") == nil)
    }
}

@Suite("rx coverage")
struct RxCoverageTests {
    let bbox = CoverageBBox(minLat: 51.0, minLon: 3.6, maxLat: 51.1, maxLon: 3.8)

    @Test func paddedAreaCoversSmallPansAndClamps() {
        let p = bbox.padded(0.5)
        #expect(abs(p.minLat - 50.95) < 1e-9 && abs(p.maxLon - 3.9) < 1e-9)
        #expect(p.contains(bbox))
        #expect(p.contains(CoverageBBox(minLat: 51.03, minLon: 3.65, maxLat: 51.13, maxLon: 3.85)))   // a small pan
        #expect(!p.contains(CoverageBBox(minLat: 51.1, minLon: 3.6, maxLat: 51.2, maxLon: 3.8)))      // a full screen away
        let world = CoverageBBox(minLat: -80, minLon: -170, maxLat: 80, maxLon: 170).padded(1)
        #expect(world.minLon == -180 && world.maxLat == ScreenHexGrid.maxLat)
    }

    @Test func urlCarriesTheViewAndTheFilters() {
        let u = RxCoverage.url(base: "https://cs.example", bbox: bbox, zoom: 21, days: 99, rx: "AB".padding(toLength: 64, withPad: "ab", startingAt: 0), gaps: true)
        #expect(u.hasPrefix("https://cs.example/api/rx-coverage?bbox=51.00000,3.60000,51.10000,3.80000&z=18&days=30&rx="))
        #expect(u.hasSuffix("&gaps=1"))
        #expect(u.contains("&rx=abab"))
        let all = RxCoverage.url(base: "https://cs.example", bbox: bbox, zoom: 12, days: 7, rx: nil, gaps: false)
        #expect(all == "https://cs.example/api/rx-coverage?bbox=51.00000,3.60000,51.10000,3.80000&z=12&days=7")
        #expect(!RxCoverage.url(base: "x", bbox: bbox, zoom: 12, days: 7, rx: "not-a-key", gaps: false).contains("rx="))
    }

    static let answer = #"""
    {"type":"FeatureCollection","features":[
      {"type":"Feature","geometry":{"type":"Polygon","coordinates":[[[3.70,51.04],[3.71,51.04],[3.71,51.05],[3.70,51.05],[3.70,51.04]]]},
       "properties":{"cell":"13:1:2","count":12,"best_snr":4.25,"has_sig":true,"nodes":[
         {"prefix":"a1b2","name":"Gent-Noord","snr":4.25,"count":9},{"prefix":"c3d4","snr":null,"count":3}],"nodes_truncated":true}},
      {"type":"Feature","geometry":{"type":"Polygon","coordinates":[[[3.72,51.04],[3.73,51.04],[3.73,51.05],[3.72,51.04]]]},
       "properties":{"cell":"13:3:2","count":2,"best_snr":null,"has_sig":false,"nodes":[]}}],
     "truncated":true,
     "gaps":[{"type":"Feature","geometry":{"type":"Polygon","coordinates":[[[3.74,51.04],[3.75,51.04],[3.75,51.05],[3.74,51.04]]]},"properties":{"cell":"13:5:2","samples":7}}]}
    """#

    @Test func aCellRowFindsItsNode() {
        func n(_ pk: String, _ name: String) -> MeshNode { MeshNode(pubkey: pk + String(repeating: "0", count: 64 - pk.count), name: name, role: "", lat: 50, lon: 4) }
        let all = [n("a1b2", "Gent-Noord"), n("a1b3", "Other"), n("c3d4", "Gent-Noord"), n("ee", "Solo")]
        #expect(CoverageNodeInfo(label: "", snr: nil, count: 1, prefix: "a1b2").match(in: all) == all[0])
        #expect(CoverageNodeInfo(label: "", snr: nil, count: 1, prefix: "a1").match(in: all) == nil)          // two keys fit
        #expect(CoverageNodeInfo(label: "", snr: nil, count: 1, prefix: "a1", name: "Other").match(in: all) == all[1])
        #expect(CoverageNodeInfo(label: "", snr: nil, count: 1, name: "Solo").match(in: all) == all[3])
        #expect(CoverageNodeInfo(label: "", snr: nil, count: 1, name: "Gent-Noord").match(in: all) == nil)    // two names fit
    }

    @Test func parsesCellsNodesAndGaps() throws {
        let a = try RxCoverage.parse(try JSONValue.parse(Self.answer))
        #expect(a.truncated)
        #expect(a.cells.count == 2)
        let c = a.cells[0]
        #expect(c.cell == "13:1:2" && c.count == 12 && c.bestSnr == 4.25 && c.hasSig && c.nodesTruncated)
        #expect(c.ring.first == LatLon(lat: 51.04, lon: 3.70)) // GeoJSON is [lon, lat]
        #expect(c.nodes == [CoverageNodeInfo(label: "Gent-Noord", snr: 4.25, count: 9, prefix: "a1b2", name: "Gent-Noord"),
                            CoverageNodeInfo(label: "c3d4", snr: nil, count: 3, prefix: "c3d4")])
        #expect(a.cells[1].bestSnr == nil && !a.cells[1].hasSig)
        #expect(a.gaps == [CoverageGapCell(cell: "13:5:2", ring: a.gaps[0].ring, samples: 7)])
    }

    @Test func refusesWhatIsNotACoverageAnswer() {
        #expect(throws: CoverageError.self) { try RxCoverage.parse(try JSONValue.parse(#"{"nodes":[]}"#)) }
    }

    @Test func fetchMaps404ToNotEnabled() async {
        let http = FakeHTTP()
        http.on("GET", RxCoverage.url(base: "https://cs.example", bbox: bbox, zoom: 12, days: 7, rx: nil, gaps: false), .json(404, "404 page not found"))
        do {
            _ = try await RxCoverage.fetch(http: http, base: "https://cs.example", bbox: bbox, zoom: 12, days: 7, rx: nil, gaps: false)
            Issue.record("expected an error")
        } catch let e as CoverageError {
            #expect(e.kind == .notEnabled)
        } catch {
            Issue.record("wrong error \(error)")
        }
    }

    @Test func fetchParsesA200() async throws {
        let http = FakeHTTP()
        http.on("GET", RxCoverage.url(base: "https://cs.example", bbox: bbox, zoom: 13, days: 7, rx: nil, gaps: true), .json(200, Self.answer))
        let a = try await RxCoverage.fetch(http: http, base: "https://cs.example", bbox: bbox, zoom: 13, days: 7, rx: nil, gaps: true)
        #expect(a.cells.count == 2 && a.gaps.count == 1)
    }
}
