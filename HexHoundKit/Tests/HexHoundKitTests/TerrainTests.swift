import Foundation
import Testing
@testable import HexHoundKit

@Suite struct RadioLinkTests {
    @Test func sensitivityAndBudget() {
        let r = RadioSetup()
        // SF11 at 250 kHz: −174 + 54 + 6 − 17.5 = −131.5 dBm
        #expect(abs(LinkBudget.sensitivityDbm(r) - (-131.52)) < 0.05)
        // 22 + 2 + 2 − 1 + 131.5
        #expect(abs(LinkBudget.budgetDb(r) - 156.52) < 0.05)
        #expect(LinkBudget.snrLimitDb(sf: 7) == -7.5)
        #expect(LinkBudget.snrLimitDb(sf: 12) == -20)
    }

    @Test func radioLineFromTheCompanion() {
        let r = RadioSetup().withRadio("869.618,62.5,8,8")
        #expect(r.freqMHz == 869.618 && r.bwKHz == 62.5 && r.sf == 8 && r.cr == 8)
        #expect(r.radioText == "SF8 · CR4/8 · 62.5 kHz · 869.618 MHz")
        #expect(!r.sameRadio(RadioSetup()))
        // SF8 at 62.5 kHz: −174 + 48 + 6 − 10 = −130 dBm; SF7 at 250 kHz is 7.5 dB less sensitive
        #expect(abs(LinkBudget.sensitivityDbm(r) - (-130.04)) < 0.05)
        let sf7 = RadioSetup().withRadio("869.525,250,7,5")
        #expect(LinkBudget.sensitivityDbm(sf7) > LinkBudget.sensitivityDbm(r) + 7)
        #expect(LinkBudget.flatRangeM(sf7) < LinkBudget.flatRangeM(r))
        #expect(r.txHeightM == 10) // the rest stays
        #expect(RadioSetup().withRadio("garbage") == RadioSetup())
        #expect(RadioSetup().withRadio(nil) == RadioSetup())
    }

    @Test func flatRangeGrowsWithGainAndHeight() {
        var r = RadioSetup()
        let base = LinkBudget.flatRangeM(r)
        #expect(base > 20_000 && base < 45_000) // about 31 km on flat ground
        r.txGainDbi = 5
        #expect(LinkBudget.flatRangeM(r) > base * 1.15)
        var h = RadioSetup(); h.txHeightM = 30
        #expect(LinkBudget.flatRangeM(h) > base * 1.6)
    }

    @Test func knifeEdge() {
        #expect(LinkBudget.knifeEdgeDb(-1) == 0)
        #expect(abs(LinkBudget.knifeEdgeDb(0) - 6.03) < 0.05) // grazing: 6 dB
        #expect(LinkBudget.knifeEdgeDb(2) > 18.5 && LinkBudget.knifeEdgeDb(2) < 19.5)
    }

    @Test func flatGroundIsLineOfSight() {
        let g = [Double](repeating: 200, count: 101)
        let l = PathProfile.analyse(ground: g, step: 50, radio: RadioSetup())
        #expect(l.lineOfSight)
        #expect(l.distanceM == 5000)
        #expect(l.marginDb > 10)
    }

    @Test func aHillInTheWayBlocks() {
        var g = [Double](repeating: 200, count: 101)
        for i in 45...55 { g[i] = 400 } // a 200 m ridge halfway
        let l = PathProfile.analyse(ground: g, step: 50, radio: RadioSetup())
        #expect(!l.lineOfSight)
        #expect(l.diffractionDb > 20)
        #expect(abs((l.obstacleAtM ?? 0) - 2500) < 400)
        #expect(l.fresnelClearance < 0)
        let flat = PathProfile.analyse(ground: [Double](repeating: 200, count: 101), step: 50, radio: RadioSetup())
        #expect(l.marginDb < flat.marginDb - 10)
    }

    @Test func aHilltopReachesFarther() {
        // the same 25 km over a valley: from a 600 m summit it works, from the valley floor not
        var valley = [Double](repeating: 200, count: 251)
        valley[0] = 200
        let low = PathProfile.analyse(ground: valley, step: 100, radio: RadioSetup())
        valley[0] = 800
        let high = PathProfile.analyse(ground: valley, step: 100, radio: RadioSetup())
        #expect(high.marginDb > low.marginDb + 15)
    }

    @Test func olderSavedSettingsStillLoad() throws {
        // saved before the coding rate existed: it takes the default, the rest is kept
        let old = #"{"freqMHz":869.525,"bwKHz":250,"sf":11,"txDbm":20,"txGainDbi":5,"rxGainDbi":2,"cableLossDb":1,"txHeightM":10,"rxHeightM":1.5,"maxRangeKm":40}"#
        let r = try JSONDecoder().decode(RadioSetup.self, from: Data(old.utf8))
        #expect(r.cr == 5 && r.txDbm == 20 && r.txGainDbi == 5)
        let partial = try JSONDecoder().decode(RadioSetup.self, from: Data(#"{"txDbm":14}"#.utf8))
        #expect(partial.txDbm == 14 && partial.sf == 11)
    }

    @Test func clampKeepsSaneValues() {
        var r = RadioSetup(); r.txHeightM = -3; r.maxRangeKm = 9999; r.txDbm = 99
        let c = r.clamped()
        #expect(c.txHeightM == 0.5 && c.maxRangeKm == 150 && c.txDbm == 36)
    }
}

@Suite struct TerrainTests {
    @Test func terrariumDecoding() {
        #expect(DEMTiles.terrarium(r: 128, g: 0, b: 0) == 0)
        #expect(DEMTiles.terrarium(r: 136, g: 28, b: 128) == 2076.5) // 8·256 + 28 + 0.5
    }

    @Test func tileMath() {
        // Schneeberg (Lower Austria) at zoom 12, 512 px tiles: tile x 2227, y 1427
        let p = DEMTiles.worldPixel(LatLon(lat: 47.7676, lon: 15.8072), z: 12)
        #expect(Int(p.x / 512) == 2227)
        #expect(Int(p.y / 512) == 1427)
        #expect(DEMTiles.zoom(forRadiusM: 5_000, lat: 47.7) == 12)
        #expect(DEMTiles.zoom(forRadiusM: 40_000, lat: 47.7) <= 10)
        let t = DEMTiles.tiles(center: LatLon(lat: 47.7676, lon: 15.8072), radiusM: 40_000, z: DEMTiles.zoom(forRadiusM: 40_000, lat: 47.7))
        #expect(t.count <= 25 && t.count >= 4)
    }

    @Test func gridBilinear() {
        let z = 12
        let k = DEMTiles.Key(z: z, x: 2227, y: 1427)
        let heights = (0..<(512 * 512)).map { Float($0 % 512) } // rises 1 m a pixel eastwards
        let g = ElevationGrid(z: z, tiles: [DEMTile(key: k, heights: heights)])
        let p = LatLon(lat: 47.7676, lon: 15.8072)
        let w = DEMTiles.worldPixel(p, z: z)
        let h = g.elevation(p)
        #expect(h != nil)
        #expect(abs((h ?? -1) - (w.x - 0.5 - Double(2227 * 512))) < 0.01)
        #expect(g.elevation(LatLon(lat: 0, lon: 0)) == nil)
    }

    @Test func profileOverARidge() {
        let a = LatLon(lat: 47.70, lon: 15.80), b = LatLon(lat: 47.70, lon: 15.90)
        let ridge: (LatLon) -> Double? = { p in abs(p.lon - 15.85) < 0.003 ? 600 : 300 }
        let prof = TerrainProfile.make(from: a, to: b, radio: RadioSetup(), elevation: ridge)
        #expect(prof != nil)
        #expect(prof!.samples.first?.distanceM == 0)
        #expect(!prof!.link.lineOfSight)
        #expect(TerrainProfile.make(from: a, to: a, radio: RadioSetup(), elevation: ridge) == nil)
    }

    @Test func predictionShadowBehindARidge() async {
        let c = LatLon(lat: 47.70, lon: 15.80)
        // flat at 300 m, a 1200 m high wall 3 km east of the repeater
        let wall: @Sendable (LatLon) -> Double? = { p in
            let east = (p.lon - 15.80) * 111_195 * cos(47.7 * .pi / 180)
            return east > 2900 && east < 3200 ? 1500 : 300
        }
        var r = RadioSetup(); r.maxRangeKm = 12
        let pred = await CoveragePrediction.compute(center: c, radio: r, radials: 72, maxSteps: 120, elevation: wall)
        let east6 = CoveragePrediction.destination(c, bearing: 90, distanceM: 6000)
        let west6 = CoveragePrediction.destination(c, bearing: 270, distanceM: 6000)
        #expect((pred.margin(at: west6) ?? -99) > 10)       // open to the west
        #expect((pred.margin(at: east6) ?? 99) < (pred.margin(at: west6) ?? 0) - 20) // shadowed east
        #expect(pred.margin(at: CoveragePrediction.destination(c, bearing: 0, distanceM: 13_000)) == nil) // outside
        #expect(pred.stats.strongPct > 30)
        let ras = pred.raster(size: 64)
        #expect(ras.rgba.count == 64 * 64 * 4)
        // only covered pixels are drawn, all in the one colour: no shadow, no border
        var drawn = 0
        for i in stride(from: 0, to: ras.rgba.count, by: 4) where ras.rgba[i + 3] > 0 {
            drawn += 1
            let a = Double(ras.rgba[i + 3]) / 255
            #expect(abs(Double(ras.rgba[i]) / a - 255) < 3) // red on the dark map, unpremultiplied
            #expect(a <= 0.4) // see-through: the map stays readable
        }
        #expect(drawn > 64 * 64 / 10)
        let light = pred.raster(size: 64, palette: .lightMap)
        #expect(light.rgba != ras.rgba)
        if let i = stride(from: 0, to: light.rgba.count, by: 4).first(where: { light.rgba[$0 + 3] > 0 }) {
            #expect(light.rgba[i + 2] > light.rgba[i] && light.rgba[i + 2] > light.rgba[i + 1]) // blue on the light map
        }
        #expect(ras.corners.count == 4)
        // compare: a measured point where it is open is confirmed, one behind the wall a surprise
        let cmp = pred.compare(measured: [west6, east6], res: 8, near: nil, maxTargets: 10)
        #expect(cmp.confirmed.count == 1)
        #expect(cmp.surprise.count == 1)
        #expect(cmp.targets.count == 10)
        #expect(!cmp.targets.contains(cmp.confirmed[0]))
    }
}

@Suite("elevation tiles in memory")
struct DEMMemoryTests {
    /// iOS short of memory: the tiles in memory go; the next prediction reads the disk cache.
    @Test func dropMemoryEmptiesTheCache() async {
        let store = DEMStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("dem-test-\(UUID().uuidString)"))
        await store.dropMemory()
        #expect(await store.inMemory == 0)
    }
}
