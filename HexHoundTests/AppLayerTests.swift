// Tests for the app layer (what HexHoundKit does not cover): the map layers, the
// hexhound:// URLs and the widget state. Run hosted in the app: npm run test:app
import Foundation
import CoreLocation
import Testing
@testable import HexHound
import HexHoundKit

@Suite("URLs")
struct CaptureURLTests {
    @Test func parsesActionsAndScreens() {
        #expect(CaptureURL.parse(URL(string: "hexhound://start")!) == .start)
        #expect(CaptureURL.parse(URL(string: "HEXHOUND://Stop")!) == .stop)
        #expect(CaptureURL.parse(URL(string: "hexhound://toggle")!) == .toggle)
        #expect(CaptureURL.parse(URL(string: "hexhound://history")!) == .open("history"))
        #expect(CaptureURL.parse(URL(string: "hexhound://delete-everything")!) == nil)
        #expect(CaptureURL.parse(URL(string: "https://start")!) == nil)
        for c in [CaptureURL.start, .stop, .toggle, .open("map")] { #expect(CaptureURL.parse(c.url) == c) }
    }
}

@Suite("widget state")
struct WidgetStateTests {
    @Test func roundTripsThroughDefaults() throws {
        let d = try #require(UserDefaults(suiteName: "hexhound.tests.\(UUID().uuidString)"))
        #expect(WidgetState.load(d) == WidgetState())   // nothing written yet
        var s = WidgetState()
        s.capturing = true; s.companion = "Probe"; s.receptions = 7; s.pending = 3
        s.last = .init(startedAt: Date(timeIntervalSince1970: 1_700_000_000), durationS: 600, receptions: 9, hexCells: 4, distanceM: 1234)
        s.save(d)
        #expect(WidgetState.load(d) == s)
    }
}

@Suite("SNR bands")
struct SnrBandTests {
    @Test func thresholdsMatchTheWebMap() {
        #expect(snrBand(nil) == 0)
        #expect(snrBand(5) == 1 && snrBand(12) == 1)
        #expect(snrBand(4.99) == 2 && snrBand(-3) == 2)
        #expect(snrBand(-3.01) == 3 && snrBand(-10) == 3)
        #expect(snrBand(-10.5) == 4)
        #expect(snrBandColor(99) == snrBandColor(4) && snrBandColor(-5) == snrBandColor(0))
    }
}

@MainActor
@Suite("live map")
struct LiveMapTests {
    /// Lets the coalesced live redraw (DispatchQueue.main.async) run.
    func settle() async { try? await Task.sleep(nanoseconds: 50_000_000) }

    /// A map the size of a phone screen, zoomed to a town (res ~12), as on screen.
    func phoneMap() -> LiveMap {
        let m = LiveMap()
        m.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        m.view.setCenter(CLLocationCoordinate2D(latitude: 51.2, longitude: 3.9), zoomLevel: 11, animated: false)
        m.regionChanged()
        return m
    }

    @Test func zoomCountsOn256PixelTiles() {
        let m = phoneMap()
        #expect(m.zoom() == 12)   // MapLibre's 11 on 512 px tiles
    }

    @Test func liveHexesKeepTheirBestBand() async {
        let m = phoneMap()
        m.addPoint(lat: 51.0, lon: 3.7, snr: 6)       // band 1
        m.addPoint(lat: 51.0, lon: 3.7, snr: -20)     // same cell, worse: no change
        m.addPoint(lat: 51.2, lon: 3.9, snr: -5)      // band 3
        m.addPoint(lat: 51.4, lon: 4.1, snr: nil)     // band 0
        await settle()
        #expect(m.summary.live == 3)
        #expect(m.liveBands == [0: 1, 1: 1, 3: 1])
        m.addPoint(lat: 51.2, lon: 3.9, snr: 7)       // better: moves to band 1
        #expect(m.liveBands == [0: 1, 1: 2])
        m.clearLive()
        #expect(m.summary.live == 0 && m.trailPointCount == 0)
    }

    @Test func trailGrowsAndIsCleared() {
        let m = LiveMap()
        for i in 0..<450 { m.addTrail(lat: 51.0 + Double(i) * 0.0002, lon: 3.7) }
        #expect(m.trailPointCount == 450)
        m.clearTrail()
        #expect(m.trailPointCount == 0)
    }

    @Test func coverageTapsFindTheCellByGrid() {
        let m = LiveMap()
        let id = ScreenHexGrid.cellAt(lat: 51.05, lon: 3.72, res: 12)
        let ring = ScreenHexGrid.boundary(id)!
        let cell = CoverageCell(cell: id, ring: ring, count: 3, bestSnr: 2, hasSig: true, nodes: [], nodesTruncated: false)
        m.setServerCoverage(CoverageAnswer(cells: [cell], gaps: [], truncated: false))
        #expect(m.summary.server == 1)
        #expect(m.serverBands == [2: 1])
        m.setServerCoverage(nil)
        #expect(m.summary.server == 0 && m.serverBands.isEmpty)
    }

    @Test func tiltedViewLoadsOnlyAroundTheCentre() {
        let m = phoneMap()
        let flat = m.visibleBBox()
        m.set3D(Map3D(on: true), animated: false)
        #expect(m.view.camera.pitch > 50)
        #expect(abs(m.view.zoomLevel - 11) < 0.01)   // tilting does not zoom out
        let tilted = m.visibleBBox()
        #expect(tilted.maxLat - tilted.minLat <= 3 * (flat.maxLon - flat.minLon) + 1e-9, "\(flat) \(tilted)")
        m.set3D(Map3D(on: false), animated: false)
        #expect(m.view.camera.pitch < 1)
    }
}

@Suite("live activity state")
struct ActivityStateTests {
    /// A Live Activity started by the previous build carries no battery: it must still decode.
    @Test func decodesWithoutBattery() throws {
        let old = #"{"receptions":1,"nodes":1,"hexCells":1,"pending":0,"linkUp":true,"brokerUp":true,"paused":false,"gpsOk":true}"#
        let s = try JSONDecoder().decode(CaptureActivityAttributes.ContentState.self, from: Data(old.utf8))
        #expect(s.battery == nil && s.receptions == 1)
    }
}

@Suite("diagnostics report")
@MainActor
struct DiagnosticsReportTests {
    @Test func reportCarriesTheDeviceBlockAndNoPassword() {
        let m = AppModel.shared
        m.settings.mqttPassword = "s3cret-pass"
        m.dbg("broker mqtts://user:s3cret-pass@mq.example:8883")
        let r = m.buildShareText()
        #expect(r.contains("--- phone, companion, session ---"))
        #expect(!r.contains("s3cret-pass") && r.contains("mqtts://•••@mq.example:8883"))
    }
}

@Suite("discover settings")
@MainActor
struct DiscoverSettingsTests {
    @Test func onByDefaultAndRangesChecked() {
        var s = ConnectionSettings()
        s.mqttUrl = "mqtts://mq.example:8883"
        #expect(s.autoDiscover && s.discoverEveryM == 100 && s.discoverGapS == 60)
        #expect(s.problem() == nil)
        s.discoverGapS = 14
        #expect(s.problem() != nil)
        s.discoverGapS = 15
        #expect(s.problem() == nil)
        s.discoverEveryM = 99
        #expect(s.problem() != nil)
    }

    @Test func savedAndLoadedOutsideTheConfig() throws {
        let suite = "hexhound.test.discover"
        let d = try #require(UserDefaults(suiteName: suite))
        d.removePersistentDomain(forName: suite)
        let store = AppStore(defaults: d)
        var s = ConnectionSettings()
        s.autoDiscover = false; s.discoverEveryM = 750; s.discoverGapS = 20   // a user's Off is kept
        s.save(store)
        let back = ConnectionSettings.load(store)
        #expect(!back.autoDiscover && back.discoverEveryM == 750 && back.discoverGapS == 20)
        #expect(s.asConfigObject()["autoDiscover"] == nil)   // not part of the config contract
        // a stored value out of range loads as the default
        store.setItem(ConnectionSettings.storeKey, #"{"mqttUrl":"x","autoDiscover":true,"discoverEveryM":7,"discoverGapS":2}"#)
        let fixed = ConnectionSettings.load(store)
        #expect(fixed.autoDiscover && fixed.discoverEveryM == 100 && fixed.discoverGapS == 60)
        // settings saved before Discover existed load as On
        store.setItem(ConnectionSettings.storeKey, #"{"mqttUrl":"x"}"#)
        #expect(ConnectionSettings.load(store).autoDiscover)
        d.removePersistentDomain(forName: suite)
    }

    @Test func offSendsNothingAndSaysSo() {
        let m = AppModel.shared
        m.settings.autoDiscover = false
        let before = m.discover.sent
        m.discoverTick(nowMs(), linkUp: true)
        #expect(m.discover.sent == before)
        #expect(m.discStatus == tr("disc.off"))
    }
}
