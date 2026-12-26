// Tests for the app layer (what HexHoundKit does not cover): the map layers, the
// hexhound:// URLs and the widget state. Run hosted in the app: npm run test:app
import Combine
import Foundation
import JavaScriptCore
import CoreLocation
import Testing
import UIKit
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
        // a zig-zag: no point lies on the line of its neighbours, so all five are kept
        for i in 0..<5 { m.addTrail(lat: 51.0 + Double(i) * 0.0002, lon: 3.7 + Double(i % 2) * 0.0003) }
        await settle()
        #expect(m.osm.summary.live == 1 && m.web.summary.live == 1)
        #expect(m.osm.trailPointCount == 5 && m.web.trailPointCount == 5)
        let id = ScreenHexGrid.cellAt(lat: 51.05, lon: 3.72, res: 12)
        let cell = CoverageCell(cell: id, ring: ScreenHexGrid.boundary(id)!, count: 3, bestSnr: 2, hasSig: true, nodes: [], nodesTruncated: false)
        m.setServerCoverage(CoverageAnswer(cells: [cell], gaps: [], truncated: false))
        #expect(m.osm.serverBands == [2: 1] && m.web.summary.server == 1)
    }

    @Test func threeDHandsTheCameraToTheWebMap() {
        let m = phoneMap()
        var regions = 0
        m.onRegionChange = { _, _ in regions += 1 }
        m.setLook(Map3D(on: true), animated: false)
        #expect(m.osm.view.isHidden && m.web.active)
        #expect(abs(m.web.center.latitude - 51.2) < 0.01 && abs(m.web.zoomGL - 11) < 0.01)
        #expect(m.zoom() == 12)
        #expect(regions >= 1)   // the map on screen asks for coverage
        m.setLook(Map3D(on: false), animated: false)
        #expect(!m.osm.view.isHidden && !m.web.active)
        #expect(abs(m.osm.view.centerCoordinate.latitude - 51.2) < 0.01 && abs(m.osm.view.zoomLevel - 11) < 0.01)
    }

    /// The 3D page only counts as shown in 3D on the Map tab: hidden under the 2D map, and
    /// let go when off screen (after a while, or at once when iOS is short of memory). On
    /// screen it is never let go, and it comes back where it was.
    @Test func the3DPageGoesWhenNotShown() {
        let m = phoneMap()
        m.setLook(Map3D(on: true), animated: false)
        #expect(!m.web.view.isHidden && m.web.active)
        m.web.memoryWarning()
        #expect(m.web.unloadCount == 0)                      // on screen: kept
        m.offScreen = true                                   // another tab
        #expect(!m.web.active)
        m.web.memoryWarning()
        #expect(m.web.unloadCount == 1)
        m.web.memoryWarning()
        #expect(m.web.unloadCount == 1)                      // nothing left to let go
        let c = m.web.center
        m.offScreen = false                                  // back: it loads again, same spot
        #expect(m.web.active && abs(m.web.center.latitude - c.latitude) < 1e-9)
        m.setLook(Map3D(on: false), animated: false)
        #expect(m.web.view.isHidden && !m.web.active)        // 2D: the page is hidden too
        m.web.memoryWarning()
        #expect(m.web.unloadCount == 2)
    }

    /// iOS ended the page's process: it loads again at once while on screen.
    @Test func the3DPageComesBackAfterItsProcessEnded() {
        let m = phoneMap()
        m.setLook(Map3D(on: true), animated: false)
        m.web.received(["t": "ready"])
        #expect(m.web.ready)
        m.web.pageProcessEnded()
        #expect(!m.web.ready && m.web.active)                // loading again, waits for "ready"
    }

    /// Moved away from "you" by hand, a switch to 3D (and back) stays where the map is
    /// instead of jumping back to the GPS position; following, it keeps following.
    @Test func switching3DKeepsTheSpotWhenNotFollowing() {
        let m = phoneMap()
        m.setPosition(lat: 48.2, lon: 16.4)                         // the first fix: both maps there
        m.osm.view.setCenter(CLLocationCoordinate2D(latitude: 47.3, longitude: 11.4), zoomLevel: 11, animated: false)
        m.osm.pointerPan(CGPoint(x: 40, y: 0), animated: false)    // moved away by hand: following stops
        #expect(!m.follow)
        let here = m.osm.view.centerCoordinate
        m.setPosition(lat: 48.21, lon: 16.41)                       // GPS moves on, far away
        m.setLook(Map3D(on: true), animated: false)
        #expect(!m.follow && !m.web.follow)
        #expect(abs(m.web.center.latitude - here.latitude) < 0.01 && abs(m.web.center.longitude - here.longitude) < 0.01)
        m.setLook(Map3D(on: false), animated: false)
        #expect(!m.follow)
        #expect(abs(m.osm.view.centerCoordinate.latitude - here.latitude) < 0.01)
        // following again: the switch keeps following on the other map
        m.followNow()
        m.setLook(Map3D(on: true), animated: false)
        #expect(m.follow && m.web.follow)
    }

    /// Turned in 3D, the flat map keeps that turn (it snapped back to north).
    @Test func switchingBackFrom3DKeepsTheTurn() {
        let m = phoneMap()
        m.setLook(Map3D(on: true), animated: false)
        m.web.jump(to: m.web.center, zoomGL: 11, bearing: 40)
        m.setLook(Map3D(on: false), animated: false)
        #expect(abs(m.osm.view.direction - 40) < 0.5)
    }

    /// A node, its selection, stays selected on the other map after the switch.
    @Test func theSelectionSurvivesTheSwitch() {
        let m = phoneMap()
        let n = MeshNode(pubkey: "ab" + String(repeating: "0", count: 62), name: "Gent", role: "repeater", lat: 51.05, lon: 3.72)
        m.setSelected(n)
        m.setLook(Map3D(on: true), animated: false)
        #expect(m.web.selectedNode?.pubkey == n.pubkey && m.osm.selectedNode?.pubkey == n.pubkey)
    }

    /// Opened where it was left: not following, and GPS fixes do not move the map.
    @Test func aHeldViewStaysWhereItWasLeft() {
        let m = phoneMap()
        m.holdView(lat: 47.3, lon: 11.4, zoom: 12)
        m.setPosition(lat: 48.2, lon: 16.4)                         // the first fix comes in
        #expect(!m.follow)
        #expect(abs(m.osm.view.centerCoordinate.latitude - 47.3) < 0.01 && abs(m.web.center.latitude - 47.3) < 0.01)
    }

    /// No base map (no network): the map on screen says so, and the state follows the switch.
    @Test func aMissingBaseMapIsReported() {
        let m = phoneMap()
        var said: [Bool] = []
        m.onOffline = { said.append($0) }
        m.osm.mapViewDidFailLoadingMap(m.osm.view, withError: NSError(domain: "test", code: -1009))
        #expect(m.offline && said.last == true)
        m.setLook(Map3D(on: true), animated: false)                  // the 3D map has its base map
        #expect(!m.offline && said.last == false)
    }

    /// The topographic map stops at zoom 17, where its pictures end; the others do not.
    @Test func theTopographicMapStopsAtItsLastZoom() {
        let m = phoneMap()
        m.setLook(Map3D(style: .topo), animated: false)
        #expect(m.osm.view.maximumZoomLevel == 17)
        m.setLook(Map3D(style: .light), animated: false)
        #expect(m.osm.view.maximumZoomLevel == 22)
    }

    /// The old "stop after the companion is gone" minutes carry over; its 0 ("never") cannot.
    @MainActor @Test func theOldLinkLossMinutesCarryOver() {
        #expect(AppModel.storedLinkLossStop(new: "5", old: "10") == 5)
        #expect(AppModel.storedLinkLossStop(new: nil, old: "10") == 10)
        #expect(AppModel.storedLinkLossStop(new: nil, old: "0") == nil)
        #expect(AppModel.storedLinkLossStop(new: nil, old: nil) == nil)
    }

    @Test func darkLightAndTopographic() {
        let m = phoneMap()
        m.setLook(Map3D(style: .light), animated: false)
        #expect(!m.osm.dark && m.osm.mapStyle == .light)
        #expect(MapStyle.light.url?.absoluteString.hasSuffix("/liberty") == true)
        m.setLook(Map3D(style: .topo), animated: false)
        #expect(m.osm.mapStyle == .topo && !m.osm.dark && MapStyle.topo.url == nil)
        m.setLook(Map3D(style: .dark), animated: false)
        #expect(m.osm.dark)
    }

    /// The topographic style is valid JSON with OpenTopoMap's tiles, its credit and glyphs
    /// (the node names need them).
    @Test func topographicStyle() throws {
        let j = try JSONSerialization.jsonObject(with: Data(MapStyle.topoStyleJSON.utf8)) as? [String: Any]
        let src = (j?["sources"] as? [String: Any])?["otm"] as? [String: Any]
        #expect((src?["tiles"] as? [String])?.first == "https://a.tile.opentopomap.org/{z}/{x}/{y}.png")
        #expect((src?["attribution"] as? String)?.contains("OpenTopoMap") == true)
        #expect((j?["glyphs"] as? String)?.contains("{fontstack}") == true)
        // a coarser picture under the map from zoom 11 on; the brown-red ones end at 10
        let order = (j?["layers"] as? [[String: Any]])?.compactMap { $0["id"] as? String }
        #expect(order == ["bg", "otm-low", "otm-far", "otm"])
        #expect(((j?["sources"] as? [String: Any])?["otm-low"] as? [String: Any])?["maxzoom"] as? Int == 10)
    }

    /// Lost topographic pictures are asked for again, with a longer wait each round.
    @Test func lostTopographicPicturesAreAskedForAgain() {
        #expect([0, 1, 2, 9].map(MapStyle.topoRetryWait) == [4, 8, 16, 120])
        var r = TopoRetry()
        let t = Date()
        let other = r.failed("openmaptiles", now: t), first = r.failed("otm", now: t), second = r.failed("otm-far", now: t)
        #expect(!other && first && !second)                // one wait for all of them
        let lost = r.next(now: t)
        #expect(lost == ["otm", "otm-far"] && r.round == 1)
        r.live["otm"] = "otm~1-1"
        let replaced = r.failed("otm", now: t), current = r.failed("otm~1-1", now: t)
        #expect(!replaced && current && r.round == 1)
        _ = r.next(now: t)
        let later = r.failed("otm~1-1", now: t.addingTimeInterval(200))   // went well for a while
        #expect(later && r.round == 0)
    }

    /// A stored position from earlier never stamps a reception.
    @Test func aStoredPositionIsNotCurrent() {
        let now = Date()
        #expect(LocationService.isCurrent(now.addingTimeInterval(-2), now: now))
        #expect(!LocationService.isCurrent(now.addingTimeInterval(-60), now: now))
        #expect(LocationService().captureFix == nil)
    }

    /// An update keeps the map's look: the old dark/light switch becomes the style.
    @Test func anUpdateKeepsTheMapLook() {
        #expect(MapStyle.stored(nil, oldDark: nil) == .dark)       // never chosen: dark, as before
        #expect(MapStyle.stored(nil, oldDark: "0") == .light)      // light chosen before the update
        #expect(MapStyle.stored(nil, oldDark: "1") == .dark)
        #expect(MapStyle.stored("topo", oldDark: "1") == .topo)    // the new setting wins once made
    }
}

@Suite("map show switches")
struct MapShowTests {
    @Test func baseMapLayersBelongToTheirSwitch() {
        #expect(MapShow.group(sourceLayer: "transportation") == \MapShow.roads)
        #expect(MapShow.group(sourceLayer: "transportation_name") == \MapShow.roads)
        #expect(MapShow.group(sourceLayer: "place") == \MapShow.places)
        #expect(MapShow.group(sourceLayer: "boundary") == \MapShow.borders)
        #expect(MapShow.group(sourceLayer: "mountain_peak") == \MapShow.peaks)
        #expect(MapShow.group(sourceLayer: "water") == nil && MapShow.group(sourceLayer: nil) == nil)
        var s = MapShow()
        s[keyPath: MapShow.group(sourceLayer: "boundary")!] = false
        #expect(!s.borders && s.json == "{peaks:true,places:true,roads:true,borders:false}")
    }

    @MainActor @Test func bothMapsGetTheSwitches() {
        let m = LiveMap()
        m.setShow(MapShow(peaks: false, places: true, roads: false, borders: true))
        #expect(m.osm.show == MapShow(peaks: false, places: true, roads: false, borders: true))
    }
}

@MainActor
@Suite("3D web map")
struct WebMapTests {
    func json(_ s: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any])
    }

    @Test func hexesGoToThePageAsClosedRingsWithTheirBand() throws {
        let w = WebMap()
        w.addPoint(lat: 51.0, lon: 3.7, snr: 6)
        w.addPoint(lat: 51.0, lon: 3.7, snr: -20)   // same cell, worse: no change
        w.addPoint(lat: 51.2, lon: 3.9, snr: -5)
        #expect(w.liveBands == [1: 1, 3: 1])
        let fc = try json(w.geoJSON("live"))
        let feats = try #require(fc["features"] as? [[String: Any]])
        #expect(feats.count == 2)
        // (features come in no set order: find the first point's cell)
        let rings = feats.compactMap { (($0["geometry"] as? [String: Any])?["coordinates"] as? [[[Double]]])?.first }
        #expect(rings.count == 2 && rings.allSatisfy { $0.count == 7 && $0.first == $0.last })   // hexagons, closed
        #expect(rings.contains { abs($0[0][0] - 3.7) < 0.1 && abs($0[0][1] - 51.0) < 0.1 })      // [lon, lat]
    }

    @Test func trailAndPositionAndServerCells() throws {
        let w = WebMap()
        #expect((try json(w.geoJSON("trail"))["features"] as? [Any])?.isEmpty == true)
        w.addTrail(lat: 51.0, lon: 3.7); w.addTrail(lat: 51.001, lon: 3.7)
        let line = try #require((try json(w.geoJSON("trail"))["features"] as? [[String: Any]])?.first?["geometry"] as? [String: Any])
        #expect(line["type"] as? String == "LineString")
        w.setPosition(lat: 51.0, lon: 3.7)
        #expect((try json(w.geoJSON("me"))["features"] as? [Any])?.count == 1)
        let id = ScreenHexGrid.cellAt(lat: 51.05, lon: 3.72, res: 12)
        let cell = CoverageCell(cell: id, ring: ScreenHexGrid.boundary(id)!, count: 3, bestSnr: 2, hasSig: true, nodes: [], nodesTruncated: false)
        w.setServerCoverage(CoverageAnswer(cells: [cell], gaps: [], truncated: false))
        let f = try #require((try json(w.geoJSON("server"))["features"] as? [[String: Any]])?.first)
        #expect((f["properties"] as? [String: Any])?["band"] as? Int == 2)
        w.clearLive()
        #expect(w.summary.live == 0 && w.trailPointCount == 0)
    }

    @Test func coreScopeNodesGoToBothMapsAsPoints() throws {
        let m = LiveMap()
        let pk = String(repeating: "ab", count: 32)
        m.setNodes([MeshNode(pubkey: pk, name: "BE-Test", role: "repeater", lat: 50.85, lon: 4.35),
                    MeshNode(pubkey: String(repeating: "cd", count: 32), name: "", role: "", lat: 50.9, lon: 4.4)])
        #expect(m.osm.nodeCount == 2)
        let feats = try #require(try json(m.web.geoJSON("nodes"))["features"] as? [[String: Any]])
        #expect(feats.count == 2)
        let p = try #require(feats.first?["properties"] as? [String: Any])
        #expect(p["pk"] as? String == pk && p["role"] as? String == "repeater" && p["label"] as? String == "BE-Test")
        m.setNodeLabel(.both)
        let p2 = try #require((try json(m.web.geoJSON("nodes"))["features"] as? [[String: Any]])?.first?["properties"] as? [String: Any])
        #expect(p2["label"] as? String == "BE-Test\nAB")
        #expect((feats.first?["geometry"] as? [String: Any])?["coordinates"] as? [Double] == [4.35, 50.85])   // [lon, lat]
        m.setNodes([])
        #expect(m.osm.nodeCount == 0)
        #expect((try json(m.web.geoJSON("nodes"))["features"] as? [Any])?.isEmpty == true)
    }

    @Test func nodeColoursAreCoreScopes() {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        NodeLayer.uiColor(role: "repeater").getRed(&r, green: &g, blue: &b, alpha: &a)
        #expect(Int((r * 255).rounded()) == 0xD5 && Int((g * 255).rounded()) == 0x5E && Int((b * 255).rounded()) == 0x00)
        NodeLayer.uiColor(role: "type-13").getRed(&r, green: &g, blue: &b, alpha: &a)
        #expect(Int((r * 255).rounded()) == 0x9E)
    }

    @Test func coverageAreaStaysAroundTheCentre() {
        let w = WebMap()
        w.jump(to: CLLocationCoordinate2D(latitude: 47.27, longitude: 11.4), zoomGL: 13, bearing: 0)
        let b = w.visibleBBox()
        #expect(b.minLat < 47.27 && b.maxLat > 47.27 && b.maxLon - b.minLon < 0.2)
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

    /// Settings save switches as they change; a field being typed waits, and an invalid
    /// value never replaces the last good one (a half-typed ping channel never reaches the
    /// companion). The connection is saved only by its own button.
    @Test func featuresSaveAsTheyChangeConnectionWaits() {
        let saved = ConnectionSettings()
        var form = saved
        form.uplinkPing = true
        form.uplinkChannel = "#"            // half typed
        form.discoverEveryM = 7             // half typed
        form.mqttUrl = "mqtts://b.example.org:8883"
        var next = saved
        next.takeFeatures(from: form, typing: true)
        #expect(next.uplinkPing && next.uplinkChannel == "#hexhound" && next.discoverEveryM == saved.discoverEveryM)
        #expect(next.mqttUrl.isEmpty)       // the connection is not taken
        next.takeFeatures(from: form, typing: false)
        #expect(next.uplinkChannel == "#hexhound")   // still invalid: the last good one stays
        form.uplinkChannel = " #drive "
        form.discoverEveryM = 750
        next.takeFeatures(from: form, typing: false)
        #expect(next.uplinkChannel == "#drive" && next.discoverEveryM == 750)
        // a stored channel that is not valid never turns the ping on
        var bad = saved
        bad.uplinkChannel = "nohash"
        bad.takeFeatures(from: form, typing: true)
        #expect(!bad.uplinkPing)
        #expect(!form.sameConnection(saved))
        var c = saved
        c.takeConnection(from: form)
        #expect(c.sameConnection(form) && c.uplinkChannel == saved.uplinkChannel)
    }

    /// The SF choice: main unless chosen (also after an update), saved at once, never in the config.
    @Test func sfChoiceSavedOutsideTheConfig() throws {
        let suite = "hexhound.test.sf"
        let d = try #require(UserDefaults(suiteName: suite))
        d.removePersistentDomain(forName: suite)
        let store = AppStore(defaults: d)
        store.setItem(ConnectionSettings.storeKey, #"{"mqttUrl":"mqtts://mq.example:8883"}"#)   // before this version
        var s = ConnectionSettings.load(store)
        #expect(s.mqttSF == .main)
        var form = s
        form.mqttSF = .only(9)
        #expect(form.sameConnection(s))
        s.takeFeatures(from: form, typing: true)
        s.save(store)
        #expect(ConnectionSettings.load(store).mqttSF == .only(9))
        #expect(s.asConfigObject()["mqttSF"] == nil)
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

@Suite("Live packets")
struct LivePacketPaceTests {
    @MainActor @Test func aFlightIsSlowEnoughToFollowAndNeverLong() {
        #expect(OSMMap.hopSeconds(hops: 1) == 0.8)          // one hop: followable pace
        #expect(OSMMap.hopSeconds(hops: 4) == 0.8)          // 3.2 s in all
        #expect(OSMMap.hopSeconds(hops: 8) == 0.4)          // longer routes go faster…
        #expect(OSMMap.hopSeconds(hops: 20) == 0.35)        // …but never a blur
        #expect(OSMMap.maxAnims <= 12)
    }

    @MainActor @Test func theLineFadesOutBehindTheHead() {
        #expect(OSMMap.tailOpacity(age: 0) == 0.9)                                      // bright right behind it
        #expect(OSMMap.tailOpacity(age: OSMMap.tailS / 2) < 0.25)                       // a quarter by half-way
        #expect(OSMMap.tailOpacity(age: OSMMap.tailS) == 0 && OSMMap.tailOpacity(age: -1) == 0)
    }
}

private struct NoHTTP: HTTPClient {
    func send(method: String, url: String, headers: [String: String], body: Data?, timeout: TimeInterval) async throws -> HTTPResponse {
        throw URLError(.notConnectedToInternet)
    }
}

@Suite("Map switches that build on the nodes")
@MainActor
struct NodeSwitchTests {
    func layer(_ store: MemoryStore) -> CoverageLayer {
        CoverageLayer(map: LiveMap(), store: store, http: NoHTTP(), base: { "" }, companion: { nil })
    }

    @Test func liveNeighboursAndLinksNeedTheNodes() {
        let c = layer(MemoryStore())
        c.live = true; c.neighbors = true; c.links = true
        #expect(!c.live && !c.neighbors && !c.links)          // nodes off: they stay off
        c.nodes = true
        c.live = true; c.neighbors = true; c.links = true
        #expect(c.live && c.neighbors && c.links)
        c.nodes = false
        #expect(!c.live && !c.neighbors && !c.links)          // nodes off: they go off too
        c.nodes = true
        #expect(c.live && c.neighbors && c.links)             // ...and come back as they were
    }

    /// Nodes off keeps the choices stored: the next start (nodes on) has them again.
    @Test func nodesOffKeepsTheStoredChoices() {
        let s = MemoryStore()
        let c = layer(s)
        c.nodes = true; c.live = true; c.links = true
        c.nodes = false
        #expect(s.getItem("hexhound.map.live") == "1" && s.getItem("hexhound.map.links") == "1")
        #expect(s.getItem("hexhound.map.neighbors") != "1")
    }

    /// An update loads a stored setup exactly as it was (the map layer's settings).
    @Test func aStoredSetupLoadsUnchanged() {
        let s = MemoryStore()
        for (k, v) in ["hexhound.map.nodes": "1", "hexhound.map.live": "1", "hexhound.map.neighbors": "0",
                       "hexhound.map.links": "1", "hexhound.map.links.rank": "bridge", "hexhound.map.links.top": "50",
                       "hexhound.map.nodes.label": "both", "hexhound.map.cluster": "0", "hexhound.cov.days": "30",
                       "hexhound.cov.gaps": "0", "hexhound.map.infoBar": "1"] { s.setItem(k, v) }
        let c = layer(s)
        #expect(c.nodes && c.live && !c.neighbors && c.links && c.linkRank == .bridge && c.linkTop == 50)
        #expect(c.nodeLabel == .both && !c.cluster && c.days == 30 && !c.gaps && c.infoBar)
    }

    @Test func aStoredSwitchWithoutNodesStartsOff() {
        let s = MemoryStore()
        s.setItem("hexhound.map.live", "1"); s.setItem("hexhound.map.links", "1"); s.setItem("hexhound.map.links.top", "999")
        let c = layer(s)
        #expect(!c.live && !c.links && c.linkTop == 200 && c.linkRank == .usefulness)
    }

    /// The map stays usable under a sheet: a tap that opens another sheet closes the open
    /// one first, and the new one waits until it has gone (two at once crashed UIKit).
    @Test func oneSheetAtATime() async throws {
        let c = layer(MemoryStore())
        let n = MeshNode(pubkey: String(repeating: "a", count: 64), name: "A", role: "repeater", lat: 50.85, lon: 4.35)
        let id = ScreenHexGrid.cellAt(lat: 50.85, lon: 4.35, res: 7)
        c.selected = CoverageCell(cell: id, ring: ScreenHexGrid.boundary(id)!, count: 3, bestSnr: 2, hasSig: true, nodes: [], nodesTruncated: false)
        var profileOpen = true
        c.closeOtherSheet = { defer { profileOpen = false }; return profileOpen }
        let wait = c.closeSheets(keepNode: true)
        #expect(wait && c.selected == nil && !profileOpen)
        c.open(n, afterSheet: wait)
        #expect(c.selectedNode == nil)                     // not while the cell sheet is closing
        try await Task.sleep(nanoseconds: 700_000_000)
        #expect(c.selectedNode == n)
        #expect(!c.closeSheets(keepNode: true))            // the node's own sheet stays: nothing to wait for
        #expect(c.closeSheets() && c.selectedNode == nil)  // another kind closes it
    }

    /// A tap on empty map while a sheet waits to open: nothing opens.
    @Test func theEmptyMapCancelsAWaitingSheet() async throws {
        let c = layer(MemoryStore())
        let n = MeshNode(pubkey: String(repeating: "a", count: 64), name: "A", role: "repeater", lat: 50.85, lon: 4.35)
        c.open(n, afterSheet: true)
        c.clearSelection()
        try await Task.sleep(nanoseconds: 700_000_000)
        #expect(c.selectedNode == nil)
    }

    /// No recognizer on the flat map holds a finished touch back (that crashed UIKit on iOS 26).
    @Test func noRecognizerOnTheMapHoldsTouchesBack() {
        let all = OSMMap().view.gestureRecognizers ?? []
        #expect(all.count > 5)
        #expect(all.allSatisfy { !$0.delaysTouchesEnded })
    }

    /// Several nodes on one spot: a list A to Z, and the chosen one opens after the list has gone.
    @Test func nodesOnOneSpotAreListedAndTheChosenOneOpens() async throws {
        let c = layer(MemoryStore())
        func n(_ k: String, _ name: String) -> MeshNode { MeshNode(pubkey: String(repeating: k, count: 64), name: name, role: "repeater", lat: 50.85, lon: 4.35) }
        let a = n("a", "Beta"), b = n("b", "Alpha")
        c.nodesTapped([a, b])
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(c.choices?.nodes.map(\.name) == ["Alpha", "Beta"] && c.selectedNode == nil)
        c.choose(a)
        #expect(c.choices == nil && c.selectedNode == nil)     // not while the list is closing
        c.choicesClosed()
        try await Task.sleep(nanoseconds: 700_000_000)
        #expect(c.selectedNode == a)
        c.nodesTapped([b, a])                                  // again, under the open card: that closes first
        #expect(c.selectedNode == nil && c.choices == nil)
        try await Task.sleep(nanoseconds: 700_000_000)
        #expect(c.choices?.nodes.count == 2)
        c.nodesTapped([b])                                     // one clear node: no list
        #expect(c.choices == nil)
        try await Task.sleep(nanoseconds: 700_000_000)
        #expect(c.selectedNode == b)
    }

    @Test func aLineTappedTwiceKeepsItsPickAndTheEmptyMapClearsIt() {
        let c = layer(MemoryStore())
        let a = MeshNode(pubkey: String(repeating: "a", count: 64), name: "A", role: "repeater", lat: 50.85, lon: 4.35)
        let b = MeshNode(pubkey: String(repeating: "b", count: 64), name: "B", role: "repeater", lat: 51.05, lon: 3.72)
        c.setNodeList([a, b])
        c.linkTapped(b.pubkey, a.pubkey)
        #expect(c.selectedLink?.joins(a.pubkey, b.pubkey) == true)
        #expect(abs((c.selectedLink?.distanceKm ?? 0) - 49) < 2)
        c.linkTapped(a.pubkey, b.pubkey)                 // the same line again: still that pick (and the map fits it)
        #expect(c.selectedLink?.a == b)
        c.linkTapped(a.pubkey, String(repeating: "f", count: 64))   // an unknown node: nothing changes
        #expect(c.selectedLink?.a == b)
        c.clearSelection()
        #expect(c.selectedLink == nil)
    }

    @Test func searchFindsByNameOrHashAndListsAToZ() {
        let c = layer(MemoryStore())
        c.setNodeList([MeshNode(pubkey: "a1" + String(repeating: "0", count: 62), name: "Gent-Zuid", role: "", lat: 51, lon: 3.7),
                       MeshNode(pubkey: "b2" + String(repeating: "0", count: 62), name: "Antwerpen", role: "", lat: 51.2, lon: 4.4),
                       MeshNode(pubkey: "c3" + String(repeating: "0", count: 62), name: "gent-noord", role: "", lat: 51.1, lon: 3.7)])
        #expect(c.search("GENT").map(\.name) == ["gent-noord", "Gent-Zuid"])
        #expect(c.search("b2").map(\.name) == ["Antwerpen"])
        #expect(c.search("  ").isEmpty && c.search("xyz").isEmpty)
    }

    @Test func favouritesAndGroupingAreRemembered() {
        let store = MemoryStore()
        let c = layer(store)
        #expect(c.cluster)                                       // grouping on by default
        let a = MeshNode(pubkey: String(repeating: "a", count: 64), name: "Zulu", role: "", lat: 50, lon: 4)
        let b = MeshNode(pubkey: String(repeating: "b", count: 64), name: "Alpha", role: "", lat: 50.1, lon: 4.1)
        c.setNodeList([a, b])
        c.toggleFavorite(a); c.toggleFavorite(b); c.cluster = false
        #expect(c.favoriteNodes.map(\.name) == ["Alpha", "Zulu"])
        let again = layer(store)
        again.setNodeList([a, b])
        #expect(again.isFavorite(a) && again.isFavorite(b) && !again.cluster)
        again.toggleFavorite(a)
        #expect(!again.isFavorite(a) && again.favoriteNodes.count == 1)
    }

    @Test func lineOfSightIsClearOnlyWhenKnownAndAboveGround() {
        #expect(!LinkLos.pending.clear)
        #expect(LinkLos(pending: false, clearanceM: 0).clear)
        #expect(!LinkLos(pending: false, clearanceM: -12, atKm: 1.2).clear)
    }
}

@Suite("Mac viewer")
struct ViewerTests {
    @Test func cameraRoundTripsAndRejectsNonsense() {
        let c = Viewer.parseCamera("50.84660,4.35280,9.50")
        #expect(c?.lat == 50.8466 && c?.lon == 4.3528 && c?.zoom == 9.5)
        #expect(Viewer.parseCamera(nil) == nil && Viewer.parseCamera("1,2") == nil && Viewer.parseCamera("95,4,9") == nil)
    }

    @Test func startsOverTheMedianNode() {
        let pts = [LatLonPair(lat: 50.8, lon: 4.3), LatLonPair(lat: 50.85, lon: 4.35), LatLonPair(lat: 50.9, lon: 4.4), LatLonPair(lat: 51.0, lon: 4.5),
                   LatLonPair(lat: -33.9, lon: 151.2)]                       // one node far away
        #expect(Viewer.startCenter(pts) == LatLonPair(lat: 50.85, lon: 4.4))
        #expect(Viewer.startCenter([]) == nil)
    }

    @Test func theViewerNeedsOnlyACoreScope() {
        var s = ConnectionSettings()
        #expect(s.corescopeProblem() == nil)                    // empty: fine (map without CoreScope data)
        #expect(s.problem() == nil && !s.isConfigured)          // the phone without broker: map only, mapping off
        s.corescopeUrl = "not a url"
        #expect(s.corescopeProblem() != nil)
        s.corescopeUrl = "cs.example.org"
        #expect(s.corescopeProblem() == nil)
    }
}

@Suite("Auto connect")
/// Settings shows its uploads box only when uploads are stuck, not for every record in flight.
/// Adverts as an observer: off by default, the region code taken only when usable, and
/// an error while it is on without one.
struct ObserverSettingsTests {
    @Test func offByDefaultAndRegionChecked() {
        var s = ConnectionSettings()
        #expect(!s.observerAdverts && s.observerRegion.isEmpty)
        var d = s
        d.observerAdverts = true; d.observerRegion = "vi"
        s.takeFeatures(from: d, typing: true)        // still typing: the code waits
        #expect(s.observerAdverts && s.observerRegion.isEmpty)
        d.observerRegion = " vie "
        s.takeFeatures(from: d, typing: false)
        #expect(s.observerRegion == "VIE")
        d.observerRegion = "V/E"
        s.takeFeatures(from: d, typing: false)       // unusable: the last good code stays
        #expect(s.observerRegion == "VIE")
        var bad = ConnectionSettings(); bad.observerAdverts = true
        #expect(bad.problem() != nil)
        let o = s.asConfigObject()
        #expect(o["observerAdverts"] == .bool(true) && o["observerRegion"] == .string("VIE"))
    }
}

struct SettingsUploadsTests {
    @Test func onlyWhenStuck() {
        #expect(!SettingsView.uploadsStuck(pending: 0, brokerUp: false))
        #expect(!SettingsView.uploadsStuck(pending: 3, brokerUp: true))
        #expect(SettingsView.uploadsStuck(pending: 3, brokerUp: false))
    }
}

struct AutoConnectTests {
    /// The companion's public key once overwrote the remembered Bluetooth identifier under the
    /// same key: a public key is never taken for a device, and an old identifier still counts.
    @Test func remembersTheDeviceNotThePublicKey() {
        let id = "0F2B3C4D-1111-2222-3333-444455556666"
        let pubkey = "a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90"
        #expect(BLETransport.remembered(current: nil, old: pubkey) == nil)
        #expect(BLETransport.remembered(current: nil, old: id) == UUID(uuidString: id))
        #expect(BLETransport.remembered(current: id, old: pubkey) == UUID(uuidString: id))
        #expect(BLETransport.lastDeviceKey != "hexhound.lastCompanion")
    }

    /// It tries whenever the app is on screen with the switch on and a radio remembered,
    /// not while a connect runs, and not right after a drive was stopped by hand.
    @Test func triesOnlyWhenItShould() {
        func may(on: Bool = true, viewer: Bool = false, busy: Bool = false, onScreen: Bool = true, held: Bool = false,
                 tip: Bool = true, remembered: Bool = true) -> Bool {
            AppModel.autoConnectMay(on: on, viewer: viewer, busy: busy, onScreen: onScreen, held: held, tipSeen: tip, remembered: remembered)
        }
        #expect(may())
        #expect(!may(on: false))
        #expect(!may(viewer: true))
        #expect(!may(busy: true))
        #expect(!may(onScreen: false))
        #expect(!may(held: true))       // stopped by hand: not straight back on
        #expect(!may(tip: false))
        #expect(!may(remembered: false))
    }
}

@Suite("Tour and legend")
@MainActor
struct TourLegendTests {
    /// Three cards each for the phone and the Mac, every one with a title and a text in
    /// every language; the legend's keys exist too.
    @Test func everyCardAndLegendRowIsTranslated() {
        for viewer in [false, true] {
            let cards = TourView.cards(viewer: viewer)
            #expect(cards.count == 3)
            for c in cards { #expect(!c.title.hasPrefix("tour.") && !c.body.hasPrefix("tour.")) }
        }
        for b in 0...4 { #expect(!tr(LegendView.bandKey(b)).hasPrefix("legend.")) }
        for r in Theme.roleColors { #expect(!tr(LegendView.roleKey(r.role)).hasPrefix("role.")) }
    }
}

@Suite("Mouse on the map")
@MainActor
struct MouseControlTests {
    private func map() -> OSMMap {
        let m = OSMMap()
        m.view.frame = CGRect(x: 0, y: 0, width: 400, height: 400)
        m.view.setCenter(CLLocationCoordinate2D(latitude: 51.0543, longitude: 3.7174), zoomLevel: 10, animated: false)
        m.view.layoutIfNeeded()
        m.stopFollowing()
        return m
    }

    /// The right button turns and tilts; so does the left with ⌥ or ⌃ held.
    @Test func theRightDragOrAModifierDragTurnsAndTilts() {
        #expect(PointerLayer.turns(.secondary, []))
        #expect(PointerLayer.turns(.primary, .alternate) && PointerLayer.turns(.primary, .control))
        #expect(!PointerLayer.turns(.primary, []) && !PointerLayer.turns(.primary, .shift))
    }

    /// A turn drag on the flat map: sideways turns, up tilts (it never tilted before), and the
    /// zoom and the place stay; north up makes it flat again.
    @Test func aTurnDragTurnsAndTiltsTheFlatMap() {
        let m = map()
        m.mouseDown(at: CGPoint(x: 200, y: 200), turn: true)
        m.mouseDragged(to: CGPoint(x: 250, y: 140))
        m.mouseUp(at: CGPoint(x: 250, y: 140))
        #expect(abs(m.view.direction - 40) < 0.1)
        #expect(abs(m.view.camera.pitch - 30) < 0.1)
        #expect(abs(m.view.zoomLevel - 10) < 1e-3)
        #expect(abs(m.view.centerCoordinate.latitude - 51.0543) < 1e-4)
        #expect(m.pointerTurned)
    }

    /// The place grabbed stays under the pointer, also on a turned and tilted map.
    @Test func aDragKeepsThePlaceUnderThePointer() {
        let m = map()
        m.pointerTurn(degrees: 30, tilt: 40)
        let a = CGPoint(x: 150, y: 250), b = CGPoint(x: 260, y: 180)
        let grabbed = m.view.convert(a, toCoordinateFrom: m.view)
        m.mouseDown(at: a, turn: false)
        m.mouseDragged(to: CGPoint(x: 200, y: 200))
        m.mouseDragged(to: b)
        let now = m.view.convert(b, toCoordinateFrom: m.view)
        #expect(abs(now.latitude - grabbed.latitude) < 1e-4 && abs(now.longitude - grabbed.longitude) < 1e-4)
        m.mouseUp(at: b)
    }

    @Test func zoomAtThePointerKeepsThatSpotInPlace() {
        let m = OSMMap()
        m.view.frame = CGRect(x: 0, y: 0, width: 400, height: 400)
        m.view.setCenter(CLLocationCoordinate2D(latitude: 51.0543, longitude: 3.7174), zoomLevel: 10, animated: false)
        m.view.layoutIfNeeded()
        m.pointerPan(.zero, animated: false)   // stops following
        let p = CGPoint(x: 300, y: 120)
        let before = m.view.convert(p, toCoordinateFrom: m.view)
        m.pointerZoom(1, at: p, animated: false)
        let after = m.view.convert(p, toCoordinateFrom: m.view)
        #expect(abs(m.view.zoomLevel - 11) < 1e-9)
        #expect(abs(before.latitude - after.latitude) < 1e-4 && abs(before.longitude - after.longitude) < 1e-4)
        #expect(MouseControls.coordinateText(before).split(separator: ",").count == 2)
    }
}

@Suite("Redraws")
@MainActor
struct RedrawTests {
    /// The once-a-second tick re-sets the status values: an unchanged one must not redraw
    /// every view watching AppModel, and the log and Nerd stats never do.
    @Test func unchangedValuesAndTheLogDoNotRedrawTheApp() {
        let m = AppModel.shared
        var fired = 0
        let sub = m.objectWillChange.sink { fired += 1 }
        defer { sub.cancel() }
        m.update(\.rateText, m.rateText)
        m.update(\.uplinkChip, m.uplinkChip)
        m.dbg("test line")
        m.nerd.brokerConnects += 1
        #expect(fired == 0)
        m.update(\.rateText, m.rateText + "x")
        #expect(fired == 1)
        #expect(m.logLines.first?.text.hasSuffix("test line") == true)
    }
}

@Suite("Node list to the maps")
@MainActor
struct NodeListTests {
    @Test func theSameListIsNotSentAgain() {
        let n = [MeshNode(pubkey: String(repeating: "a", count: 64), name: "A", role: "repeater", lat: 51.0543, lon: 3.7174)]
        let web = WebMap(), osm = OSMMap()
        for _ in 0..<3 { web.setNodes(n); osm.setNodes(n) }
        #expect(web.nodeUpdates == 1 && osm.nodeUpdates == 1)
        web.setNodes([]); osm.setNodes([])
        #expect(web.nodeUpdates == 2 && osm.nodeUpdates == 2)
    }
}

/// A touch with no button pressed: a finger.
private final class FingerEvent: UIEvent {
    override var type: UIEvent.EventType { .touches }
}

@Suite("Mouse never answers a finger")
@MainActor
struct MouseFingerTests {
    /// Fingers belong to the map below: the pointer layer lets them through and its
    /// recognizers take the trackpad only.
    @Test func noRecognizerTakesADirectTouch() {
        let l = PointerLayer(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let own = l.gestureRecognizers ?? []
        #expect(own.count == 3 && own.allSatisfy { $0.allowedTouchTypes.isEmpty })
        #expect(l.hitTest(CGPoint(x: 50, y: 50), with: FingerEvent()) == nil)
    }
}

@Suite("3D map keeps its terrain")
struct Map3DNetworkTests {
    private func net() throws -> JSValue {
        let url = try #require(Bundle.main.url(forResource: "pick", withExtension: "js"))
        let js = try #require(JSContext())
        js.evaluateScript(try String(contentsOf: url, encoding: .utf8))
        return try #require(js.objectForKeyedSubscript("HHNet"))
    }

    /// A tile failing while the map loads (a gap in mobile data, e.g. after showing a node's
    /// neighbours) no longer swaps the map for the plain page without terrain; only the style
    /// itself failing does, and only once.
    @Test func onlyTheStyleFailingGivesUpTheMap() throws {
        let n = try net()
        func fb(_ m: String, styled: Bool, offline: Bool = false) -> Bool {
            n.invokeMethod("fallBack", withArguments: [m, styled, offline]).toBool()
        }
        func again(_ m: String) -> Bool { n.invokeMethod("retryTile", withArguments: [m]).toBool() }
        #expect(again("Load failed") && again("AJAXError: Service Unavailable (503): https://a/1.png"))
        #expect(!again("AJAXError: Not Found (404): https://a/1.png"))
        #expect(n.invokeMethod("topoWait", withArguments: [1]).toDouble() == 8000)
        #expect(fb("Failed to fetch", styled: false))                  // the style could not be fetched
        #expect(!fb("Failed to fetch", styled: true))                  // a tile, after the style loaded
        #expect(!fb("Failed to fetch", styled: false, offline: true))  // already on the plain page
        #expect(!fb("Expected value to be of type number", styled: false))
    }

    /// Terrain tiles are fetched again after a network gap, not for a tile that is missing.
    @Test func terrainIsFetchedAgainOnlyAfterANetworkGap() throws {
        let n = try net()
        #expect(n.invokeMethod("retryTerrain", withArguments: ["TypeError: Failed to fetch"]).toBool())
        #expect(n.invokeMethod("retryTerrain", withArguments: ["The network connection was lost."]).toBool())
        #expect(!n.invokeMethod("retryTerrain", withArguments: ["AJAXError: Not Found (404)"]).toBool())
    }
}

@Suite("Tapping a node in 3D")
struct BubblePickTests {
    /// pick.js as the 3D page runs it, on a 400 × 400 view.
    private func all(_ drawn: [Any], _ m: [Double], _ x: Double, _ y: Double) throws -> [String] {
        let url = try #require(Bundle.main.url(forResource: "pick", withExtension: "js"))
        let js = try #require(JSContext())
        js.evaluateScript(try String(contentsOf: url, encoding: .utf8))
        let r = js.objectForKeyedSubscript("HHPick").invokeMethod("bubbles", withArguments: [drawn, m, 400, 400, x, y, 22])
        return try #require(r?.toArray() as? [String])
    }
    private func pick(_ drawn: [Any], _ m: [Double], _ x: Double, _ y: Double) throws -> String? { try all(drawn, m, x, y).first }
    /// Straight down: x, y in 0…1 fill the view, height does not move a point.
    private let flat: [Double] = [2, 0, 0, 0, 0, -2, 0, 0, 0, 0, 1, 0, -1, 1, 0, 1]
    /// Tilted: height moves a point up the screen (as the camera looking at a slant).
    private let tilted: [Double] = [2, 0, 0, 0, 0, -2, 0, 0, 0, 2, 1, 0, -1, 1, 0, 1]

    @Test func aFingerBesideTheBubbleStillPicksIt() throws {
        let one: [Any] = ["A", 0.5, 0.5, 0, 0.025]          // 10 points wide on screen
        #expect(try pick(one, flat, 200, 200) == "A")
        #expect(try pick(one, flat, 226, 200) == "A")        // a finger's width beside it
        #expect(try pick(one, flat, 245, 200) == nil)        // well away: the map, not the node
    }

    @Test func theNearestOfTwoWins() throws {
        let two: [Any] = ["A", 0.5, 0.5, 0, 0.025, "B", 0.6, 0.5, 0, 0.025]
        #expect(try pick(two, flat, 226, 200) == "B")
        #expect(try pick(two, flat, 212, 200) == "A")
    }

    /// Bubbles on one spot are all offered; one standing clear of them is not.
    @Test func bubblesOnOneSpotAreAllOffered() throws {
        let d: [Any] = ["A", 0.5, 0.5, 0, 0.025, "B", 0.5, 0.5, 0, 0.025, "C", 0.505, 0.5, 0, 0.025, "D", 0.56, 0.5, 0, 0.025]
        #expect(try Set(all(d, flat, 200, 200)) == ["A", "B", "C"])
        #expect(try all(d, flat, 226, 200) == ["D"])
    }

    /// At a slant the bubble stands up above its foot: a tap on its top picks it, which a
    /// test against the dot on the ground missed.
    @Test func theTopOfAStandingBubblePicksItAtATilt() throws {
        let one: [Any] = ["A", 0.5, 0.5, 0, 0.1]             // foot at y 200, top at y 160
        #expect(try pick(one, tilted, 200, 162) == "A")
        #expect(try pick(one, tilted, 200, 100) == nil)
    }
}

@Suite("A long drive stays light")
struct TrailPiecesTests {
    @Test func aStraightRoadStaysTwoPoints() {
        var t = TrailPieces()
        for i in 0..<100 { t.add(LatLon(lat: 51.0 + Double(i) * 0.0002, lon: 3.7)) }
        #expect(t.count == 2)
        #expect(t.pieces.first?.last == LatLon(lat: 51.0 + 99 * 0.0002, lon: 3.7))
    }

    @Test func aTurnKeepsItsCorner() {
        var t = TrailPieces()
        for i in 0..<5 { t.add(LatLon(lat: 51.0 + Double(i) * 0.0002, lon: 3.7)) }
        for i in 1...5 { t.add(LatLon(lat: 51.0008, lon: 3.7 + Double(i) * 0.0003)) }
        #expect(t.count == 3)                                 // start, corner, end
        #expect(t.pieces[0][1] == LatLon(lat: 51.0008, lon: 3.7))
        #expect(!TrailPieces.onLine(LatLon(lat: 51, lon: 3.7), LatLon(lat: 51.0001, lon: 3.7001), LatLon(lat: 51.0002, lon: 3.7)))
    }

    /// Only the last piece changes; a full one is closed and the next starts at its end.
    @Test func piecesCloseAndJoin() {
        var t = TrailPieces()
        var changes: [TrailPieces.Change] = []
        for i in 0..<(TrailPieces.pieceSize + 5) {
            changes.append(t.add(LatLon(lat: 51.0 + Double(i) * 0.0002, lon: 3.7 + Double(i % 2) * 0.0003)))
        }
        #expect(t.pieces.count == 2)
        #expect(t.pieces[0].count == TrailPieces.pieceSize)
        #expect(t.pieces[1].first == t.pieces[0].last)
        #expect(t.count == TrailPieces.pieceSize + 5)
        #expect(changes.filter { $0 == .newPiece }.count == 2)  // the first point, and the second piece
    }
}

@Suite("The 3D page gets only what changed")
@MainActor
struct WebMapPatchTests {
    func settle() async { try? await Task.sleep(nanoseconds: 50_000_000) }

    @Test func aNewHexOrFixSendsOnlyThat() async {
        let w = WebMap()
        w.received(["t": "ready"])
        w.active = true
        await settle()
        let start = w.sent.count
        w.addPoint(lat: 51.0, lon: 3.7, snr: 6)
        w.addTrail(lat: 51.0, lon: 3.7); w.addTrail(lat: 51.001, lon: 3.7)
        await settle()
        let after = Array(w.sent.dropFirst(start))
        #expect(after.contains("patch live") && after.contains("patch trail"))
        #expect(!after.contains("live") && !after.contains("trail"))
        w.clearLive()
        await settle()
        #expect(w.sent.suffix(2).contains("live"))           // emptied: the whole layer again
    }

    @Test func coolingDownIsAThermalOrPowerChoice() {
        #expect(!LiveMap.shouldCool(.nominal, lowPower: false))
        #expect(!LiveMap.shouldCool(.fair, lowPower: false))
        #expect(LiveMap.shouldCool(.serious, lowPower: false))
        #expect(LiveMap.shouldCool(.critical, lowPower: false))
        #expect(LiveMap.shouldCool(.nominal, lowPower: true))
    }
}

@Suite("Battery and heat")
@MainActor
struct BatteryTests {
    private func state(_ rx: Int, link: Bool = true) -> CaptureActivityAttributes.ContentState {
        .init(receptions: rx, nodes: 1, hexCells: 1, pending: 0, lastSnr: nil, lastNode: nil, lastHeardAt: nil,
              linkUp: link, brokerUp: true, paused: false, gpsOk: true, battery: nil)
    }

    /// With the app in front its Live Activity cannot be seen: new numbers wait (up to a
    /// minute), a lost link does not; on the lock screen they go every 10 s.
    @Test func liveActivityRestsWhileTheAppIsInFront() {
        let a = state(1), b = state(2)
        #expect(!LiveActivityController.shouldSend(last: a, new: b, sinceLast: 10, appOnScreen: true))
        #expect(LiveActivityController.shouldSend(last: a, new: b, sinceLast: 10, appOnScreen: false))
        #expect(!LiveActivityController.shouldSend(last: a, new: b, sinceLast: 6, appOnScreen: false))
        #expect(LiveActivityController.shouldSend(last: a, new: state(1, link: false), sinceLast: 1, appOnScreen: true))
        #expect(LiveActivityController.shouldSend(last: a, new: a, sinceLast: 61, appOnScreen: true))  // stale date moves on
    }

    @Test func uploadsBatchWithTheScreenOff() {
        #expect(AppModel.uploadEveryMs(connected: true, background: false, pending: 0) == 5_000)
        #expect(AppModel.uploadEveryMs(connected: true, background: true, pending: 3) == 15_000)
        #expect(AppModel.uploadEveryMs(connected: false, background: false, pending: 0) == 30_000)
        #expect(AppModel.uploadEveryMs(connected: false, background: false, pending: 2) == 5_000)   // leftovers go soon
    }

    @Test func widgetDataIsWrittenSparingly() {
        #expect(!AppModel.widgetWriteDue(changed: true, urgent: false, sinceLastMs: 5_000))
        #expect(AppModel.widgetWriteDue(changed: true, urgent: false, sinceLastMs: 30_000))
        #expect(!AppModel.widgetWriteDue(changed: false, urgent: false, sinceLastMs: 90_000))
        #expect(AppModel.widgetWriteDue(changed: true, urgent: true, sinceLastMs: 0))   // capture started or stopped
    }

    @Test func theFlatMapRunsFullRateOnlyUnderAFinger() {
        #expect(OSMMap.framesPerSecond(handMoving: false, cool: false, viewer: false) == .lowPower)
        #expect(OSMMap.framesPerSecond(handMoving: true, cool: false, viewer: false) == .default)
        #expect(OSMMap.framesPerSecond(handMoving: false, cool: false, viewer: true) == .default)
        #expect(OSMMap.framesPerSecond(handMoving: true, cool: true, viewer: false) == .lowPower)
    }

    /// The audio hardware is let go after a beep (it stayed powered for the whole drive).
    @Test func theBeepLetsTheAudioSleep() {
        let b = Beeper()
        guard b.beep() else { return }      // no audio output here: nothing to check
        #expect(b.running)
        b.stopNow()
        #expect(!b.running)
        #expect(Beeper.idleStopS <= 5)
    }
}

@Suite("The ? help")
@MainActor
struct HelpTests {
    /// Every "?" has a title and a text in all six languages: a missing key would show
    /// the bare key in the overlay.
    @Test func everyTopicIsWrittenInEveryLanguage() throws {
        #expect(Set(HelpTopic.all.map(\.id)).count == HelpTopic.all.count)
        for lang in ["en", "de", "nl", "sk", "hu", "cs"] {
            let path = try #require(Bundle.main.path(forResource: lang, ofType: "lproj"), "no \(lang).lproj")
            let b = try #require(Bundle(path: path))
            for t in HelpTopic.all {
                for key in ["help." + t.id, t.titleKey] {
                    #expect(b.localizedString(forKey: key, value: "\u{1}", table: nil) != "\u{1}", "\(key) missing in \(lang)")
                }
            }
        }
        for list in [HelpTopic.layersMenu, HelpTopic.mapButtons, HelpTopic.tvSidebar] {
            #expect(list.allSatisfy { HelpTopic.all.contains($0) })
        }
    }
}

@Suite("Mac viewer matches the phone")
struct ViewerParityTests {
    /// The Mac's map help explains only what the Mac shows (no GPS buttons there).
    @MainActor @Test func mapHelpLeavesOutTheGPSButtonsOnTheMac() {
        #expect(HelpTopic.mapButtons(viewer: false) == HelpTopic.mapButtons)
        let mac = HelpTopic.mapButtons(viewer: true)
        #expect(!mac.contains(.follow) && !mac.contains(.headingUp) && mac.contains(.map3d) && mac.contains(.search))
    }

    /// Live packets pause while the map shows groups (grouping on, zoomed out past 8), as
    /// their routes would run between nodes hidden in the circles; zooming in resumes them.
    @Test func livePacketsPauseWhileGrouped() {
        #expect(NodeLayer.grouped(cluster: true, nodes: true, zoomGL: 6))
        #expect(!NodeLayer.grouped(cluster: true, nodes: true, zoomGL: 8))
        #expect(!NodeLayer.grouped(cluster: false, nodes: true, zoomGL: 6))
        #expect(!NodeLayer.grouped(cluster: true, nodes: false, zoomGL: 6))
    }
}

@Suite("Vibration and uplink ping settings")
struct BuzzAndPingTests {
    /// One reception, one vibration: the strongest of what it brought (several at once were
    /// merged or dropped by the Taptic Engine).
    @Test func oneReceptionGivesTheStrongestBuzzOnly() {
        #expect(Buzz.pick(newNode: true, newCell: true, firstEver: true) == .firstEver)
        #expect(Buzz.pick(newNode: true, newCell: true, firstEver: false) == .cell)
        #expect(Buzz.pick(newNode: true, newCell: false, firstEver: false) == .node)
        #expect(Buzz.pick(newNode: false, newCell: false, firstEver: false) == nil)
    }

    /// The lock-screen buzz comes at most every 20 s (iOS limits alerts; a run distracts).
    @MainActor @Test func lockScreenAlertsAreSpacedOut() {
        #expect(LiveActivityController.alertDue(sinceLast: 25))
        #expect(!LiveActivityController.alertDue(sinceLast: 5))
    }

    /// A ping channel is a MeshCore hashtag channel: "#", a name, no spaces, fits 32 bytes.
    @Test func thePingChannelIsAHashtagChannel() {
        #expect(ConnectionSettings.pingChannelValid("#hexhound"))
        #expect(ConnectionSettings.pingChannelValid(" #wien-test "))
        #expect(!ConnectionSettings.pingChannelValid("hexhound"))          // no "#": another key
        #expect(!ConnectionSettings.pingChannelValid("#"))
        #expect(!ConnectionSettings.pingChannelValid("#my channel"))
        #expect(!ConnectionSettings.pingChannelValid("#" + String(repeating: "a", count: 31)))
    }
}

@Suite("MQTT broker is optional")
struct OptionalBrokerTests {
    /// No broker is allowed (coverage mapping off, the map works); a broken address is not.
    @MainActor @Test func setupAndSettingsSaveWithoutABroker() {
        var s = ConnectionSettings()
        s.mqttUrl = ""
        #expect(s.problem() == nil && !s.isConfigured)
        s.mqttUrl = "not a url"
        #expect(s.problem() != nil)
        s.mqttUrl = "mqtts://broker.example.org:8883"
        #expect(s.problem() == nil && s.isConfigured)
    }
}

@Suite("MQTT only with a companion")
struct BrokerWantedTests {
    @Test func onlyWithASessionAndTheCompanionInReach() {
        #expect(AppModel.brokerWanted(session: true, linkUp: true, hasConfig: true))
        #expect(!AppModel.brokerWanted(session: false, linkUp: true, hasConfig: true))  // no session
        #expect(!AppModel.brokerWanted(session: true, linkUp: false, hasConfig: true))  // companion out of reach
        #expect(!AppModel.brokerWanted(session: true, linkUp: true, hasConfig: false))  // no broker set
        #expect(!AppModel.brokerWanted(session: false, linkUp: false, hasConfig: true))
    }
}

@Suite("Apple Watch row")
@MainActor
struct WatchRowTests {
    @Test func everyStateSaysSomethingDifferent() {
        let all: [WatchBridge.Link] = [.none, .notInstalled, .installed, .open]
        let texts = all.map { SettingsView.watchText($0) }
        #expect(Set(texts).count == all.count)
        #expect(texts.allSatisfy { !$0.isEmpty && !$0.hasPrefix("set.watch") })
    }

    @Test func helpTopicExists() {
        #expect(HelpTopic.all.contains { $0.id == "watchApp" })
    }
}

@Suite("coverage prediction overlay")
struct PredictionOverlayTests {
    @Test func featuresAndPicture() async throws {
        let c = LatLon(lat: 47.70, lon: 15.80)
        var r = RadioSetup(); r.maxRangeKm = 5
        let pred = await CoveragePrediction.compute(center: c, radio: r, radials: 36, maxSteps: 40, elevation: { _ in 300 })
        let ras = pred.raster(size: 32)
        let img = PredictionOverlay.image(ras)
        #expect(img != nil)
        #expect(img?.size == CGSize(width: 32, height: 32))
        var o = PredictionOverlay(image: img, corners: ras.corners, site: c, ring: PredictionOverlay.circle(c, radiusM: pred.radiusM, points: 12))
        o.cells = [("t", HexGrid.hexBoundary(HexGrid.hexCellAt(lat: c.lat, lon: c.lon, res: 9)) ?? [])]
        o.line = [c, LatLon(lat: 47.71, lon: 15.81)]
        let kinds = o.features.compactMap { ($0["properties"] as? [String: Any])?["k"] as? String }
        #expect(kinds == ["t", "ring", "line", "site"])
        // the picture for the 3D page: a PNG data URL and four [lon, lat] corners
        let page = try #require(o.pageImage)
        #expect(page.url.hasPrefix("data:image/png;base64,"))
        #expect(page.coords.count == 4 && page.coords[0][0] < page.coords[1][0])
        // a closed ring per cell
        let ring = try #require(((o.features[0]["geometry"] as? [String: Any])?["coordinates"] as? [[[Double]]])?.first)
        #expect(ring.first == ring.last)
    }

    @MainActor @Test func settingsAreKeptAndPerRepeaterHeight() {
        let d = UserDefaults.standard
        let oldSetup = d.data(forKey: PredictionModel.setupKey), oldHeights = d.dictionary(forKey: PredictionModel.heightsKey)
        defer { d.set(oldSetup, forKey: PredictionModel.setupKey); d.set(oldHeights, forKey: PredictionModel.heightsKey) }
        d.removeObject(forKey: PredictionModel.setupKey); d.removeObject(forKey: PredictionModel.heightsKey)
        MainActor.assumeIsolated {
            let m = PredictionModel(map: LiveMap())
            #expect(m.setup == .defaults) // 2 dBi, 22 dBm, 10 m
            m.setup.txGainDbi = 5
            let site = PredictionModel.Site(name: "x", pubkey: "abcd", position: LatLon(lat: 47, lon: 15))
            m.setAntennaHeight(25, for: site)
            let again = PredictionModel(map: LiveMap())
            #expect(again.setup.txGainDbi == 5)
            #expect(again.antennaHeight(for: site) == 25)
            #expect(again.setupFor(site).txHeightM == 25)
            #expect(again.antennaHeight(for: .init(name: "y", pubkey: "other", position: site.position)) == 10)
        }
    }
}

@Suite("role symbols")
@MainActor
struct RoleIconTests {
    @Test func everyRoleHasItsSymbolAndTheSameSize() {
        #expect(RoleIcon.imageName("repeater") == "hh-role-repeater")
        #expect(RoleIcon.imageName("") == "hh-role-other")
        #expect(RoleIcon.imageName("gateway") == "hh-role-other") // unknown roles: the question mark
        let symbols: [String] = RoleIcon.roles.map { RoleIcon.symbol($0) }
        let distinct = Set(symbols).count
        #expect(distinct == RoleIcon.roles.count) // each its own symbol
        for r in RoleIcon.roles {
            #expect(UIImage(systemName: RoleIcon.symbol(r)) != nil, "missing SF Symbol for \(r)")
            #expect(RoleIcon.badge(r, diameter: 20).size == CGSize(width: 20, height: 20))
            #expect(RoleIcon.glyph(r).size == CGSize(width: 20, height: 20))
        }
        #expect(RoleIcon.pageIcons().count == RoleIcon.roles.count)
        // the map expression names an image for each known role and falls back to "other"
        let e = RoleIcon.imageExpression
        #expect(e.last as? String == "hh-role-other")
        let expected = 11 // "match", ["get", "role"], 4 × (role, image), the fallback
        #expect(e.count == expected)
        // the bubble is the same size for every role (no role in the radius expression)
        let radius = String(describing: NodeLayer.radius(scale: 1))
        #expect(!radius.contains("repeater"))
    }
}
