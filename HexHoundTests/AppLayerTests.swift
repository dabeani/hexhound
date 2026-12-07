// Tests for the app layer (what HexHoundKit does not cover): the map layers, the
// hexhound:// URLs and the widget state. Run hosted in the app: npm run test:app
import Foundation
import CoreLocation
import MapKit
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
@Suite("OSM map and switching")
struct LiveMapTests {
    /// Lets the coalesced live redraw (DispatchQueue.main.async) run.
    func settle() async { try? await Task.sleep(nanoseconds: 50_000_000) }

    /// Both maps the size of a phone screen; the flat one zoomed to a town (res ~12).
    func phoneMap() -> LiveMap {
        let m = LiveMap()
        m.osm.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        m.apple.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        m.osm.view.setCenter(CLLocationCoordinate2D(latitude: 51.2, longitude: 3.9), zoomLevel: 11, animated: false)
        m.osm.regionChanged()
        return m
    }

    @Test func zoomCountsOn256PixelTiles() {
        #expect(phoneMap().zoom() == 12)   // MapLibre's 11 on 512 px tiles
    }

    @Test func liveHexesKeepTheirBestBand() async {
        let m = phoneMap()
        m.addPoint(lat: 51.0, lon: 3.7, snr: 6)       // band 1
        m.addPoint(lat: 51.0, lon: 3.7, snr: -20)     // same cell, worse: no change
        m.addPoint(lat: 51.2, lon: 3.9, snr: -5)      // band 3
        m.addPoint(lat: 51.4, lon: 4.1, snr: nil)     // band 0
        await settle()
        #expect(m.osm.summary.live == 3)
        #expect(m.osm.liveBands == [0: 1, 1: 1, 3: 1])
        m.addPoint(lat: 51.2, lon: 3.9, snr: 7)       // better: moves to band 1
        #expect(m.osm.liveBands == [0: 1, 1: 2])
        m.clearLive()
        #expect(m.osm.summary.live == 0 && m.trailPointCount == 0)
    }

    @Test func bothMapsGetEverything() async {
        let m = phoneMap()
        m.addPoint(lat: 51.0, lon: 3.7, snr: 6)
        for i in 0..<5 { m.addTrail(lat: 51.0 + Double(i) * 0.0002, lon: 3.7) }
        await settle()
        #expect(m.osm.summary.live == 1 && m.apple.summary.live == 1)
        #expect(m.osm.trailPointCount == 5 && m.apple.trailPointCount == 5)
        let id = ScreenHexGrid.cellAt(lat: 51.05, lon: 3.72, res: 12)
        let cell = CoverageCell(cell: id, ring: ScreenHexGrid.boundary(id)!, count: 3, bestSnr: 2, hasSig: true, nodes: [], nodesTruncated: false)
        m.setServerCoverage(CoverageAnswer(cells: [cell], gaps: [], truncated: false))
        #expect(m.osm.serverBands == [2: 1] && m.apple.summary.server == 1)
    }

    @Test func threeDHandsTheCameraToApplesMapTilted() {
        let m = phoneMap()
        var regions = 0
        m.onRegionChange = { _, _ in regions += 1 }
        m.setLook(Map3D(on: true), animated: false)
        #expect(m.osm.view.isHidden && !m.apple.view.isHidden)
        #expect(m.apple.view.camera.pitch > 20)   // MapKit allows less tilt from far out
        let c = m.apple.view.centerCoordinate
        #expect(abs(c.latitude - 51.2) < 0.01 && abs(c.longitude - 3.9) < 0.01)
        #expect(regions >= 1)   // the map on screen asks for coverage (debounced there)
        m.setLook(Map3D(on: false), animated: false)
        #expect(!m.osm.view.isHidden && m.apple.view.isHidden)
        #expect(abs(m.osm.view.centerCoordinate.latitude - 51.2) < 0.01)
    }

    @Test func lightAndDark() {
        let m = phoneMap()
        m.setLook(Map3D(dark: false), animated: false)
        #expect(m.apple.view.overrideUserInterfaceStyle == .light && !m.osm.dark)
        #expect(OSMMap.styleURL(dark: false).absoluteString.hasSuffix("/liberty"))
        m.setLook(Map3D(dark: true), animated: false)
        #expect(m.apple.view.overrideUserInterfaceStyle == .dark && m.osm.dark)
    }
}

@MainActor
@Suite("Apple 3D map")
struct AppleMapTests {
    func overlays<T>(_ m: AppleMap, _ t: T.Type) -> [T] { m.view.overlays.compactMap { $0 as? T } }

    /// Lets the coalesced band redraw (DispatchQueue.main.async) run.
    func settle() async { try? await Task.sleep(nanoseconds: 50_000_000) }

    /// A map the size of a phone screen, zoomed to a town (res ~12), as on screen.
    func phoneMap() -> AppleMap {
        let m = AppleMap()
        m.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        m.view.setRegion(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 51.2, longitude: 3.9),
                                            span: MKCoordinateSpan(latitudeDelta: 0.1, longitudeDelta: 0.1)), animated: false)
        m.mapView(m.view, regionDidChangeAnimated: false)
        return m
    }

    @Test func liveHexesAreOneOverlayPerBand() async {
        let m = phoneMap()
        m.addPoint(lat: 51.0, lon: 3.7, snr: 6)       // band 1
        m.addPoint(lat: 51.0, lon: 3.7, snr: -20)     // same cell, worse: no change
        m.addPoint(lat: 51.2, lon: 3.9, snr: -5)      // band 3
        m.addPoint(lat: 51.4, lon: 4.1, snr: nil)     // band 0
        await settle()
        #expect(m.summary.live == 3)
        let bands = overlays(m, LiveBandOverlay.self)
        #expect(Set(bands.map(\.band)) == [0, 1, 3])
        #expect(bands.allSatisfy { $0.polygons.count == 1 })
        // A better SNR moves the cell to another band: still one overlay per band.
        m.addPoint(lat: 51.2, lon: 3.9, snr: 7)
        await settle()
        let after = overlays(m, LiveBandOverlay.self)
        #expect(Set(after.map(\.band)) == [0, 1])
        #expect(after.first { $0.band == 1 }?.polygons.count == 2)
    }

    @Test func trailIsCutIntoPiecesAndCleared() {
        let m = AppleMap()
        m.addTrail(lat: 51.0, lon: 3.7)
        #expect(overlays(m, TrailOverlay.self).isEmpty)   // one point is no line yet
        for i in 1..<450 { m.addTrail(lat: 51.0 + Double(i) * 0.0002, lon: 3.7) }
        #expect(m.trailPointCount == 450)
        // two finished pieces of 200 points + the open one
        #expect(overlays(m, TrailOverlay.self).count == 3)
        m.clearTrail()
        #expect(overlays(m, TrailOverlay.self).isEmpty && m.trailPointCount == 0)
    }

    @Test func coverageTapsFindTheCellByGrid() {
        let m = AppleMap()
        let id = ScreenHexGrid.cellAt(lat: 51.05, lon: 3.72, res: 12)
        let ring = ScreenHexGrid.boundary(id)!
        let cell = CoverageCell(cell: id, ring: ring, count: 3, bestSnr: 2, hasSig: true, nodes: [], nodesTruncated: false)
        m.setServerCoverage(CoverageAnswer(cells: [cell], gaps: [], truncated: false))
        #expect(m.summary.server == 1)
        #expect(overlays(m, ServerBandOverlay.self).map(\.band) == [2])
        m.setServerCoverage(nil)
        #expect(m.summary.server == 0 && overlays(m, ServerBandOverlay.self).isEmpty)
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
