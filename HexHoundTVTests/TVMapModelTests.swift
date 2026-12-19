import MapKit
import Testing
import HexHoundKit
@testable import HexHound

@Suite("Apple TV map")
@MainActor
struct TVMapModelTests {
    @Test func theSavedCameraIsReadBackAndBadOnesAreDropped() throws {
        let r = try #require(TVMapModel.parseCamera("51.0543,3.7174,0.3,0.8"))
        #expect(abs(r.center.latitude - 51.0543) < 1e-9 && abs(r.span.longitudeDelta - 0.8) < 1e-9)
        #expect(TVMapModel.parseCamera("95,3,1,1") == nil && TVMapModel.parseCamera("51,3,0,1") == nil && TVMapModel.parseCamera("x") == nil)
    }

    @Test func theCoverageGridFollowsTheZoom() {
        // A view 360° wide on a 1920 px screen is about zoom 3; each halving adds one.
        #expect(TVMapModel.zoomLevel(lonDelta: 360) == 3)
        #expect(TVMapModel.zoomLevel(lonDelta: 180) == 3 + 1)
        #expect(TVMapModel.zoomLevel(lonDelta: 0.35) == 13)
    }

    @Test func theSpanMapKitShowsIsWidenedToTheScreen() {
        // A tall region is widened to 16:9 (more at 60° north than at the equator).
        let s = MKCoordinateSpan(latitudeDelta: 1, longitudeDelta: 0.1)
        #expect(abs(TVMapModel.shownLonSpan(s, lat: 0) - 16.0 / 9) < 1e-9)
        #expect(abs(TVMapModel.shownLonSpan(s, lat: 60) - 32.0 / 9) < 1e-6)
        #expect(TVMapModel.shownLonSpan(MKCoordinateSpan(latitudeDelta: 0.1, longitudeDelta: 5), lat: 51) == 5)
    }

    @Test func liveRoutesFadeOut() {
        #expect(TVMapModel.liveOpacity(age: 0) > 0.9)
        #expect(TVMapModel.liveOpacity(age: TVMapModel.liveS / 2) < 0.5 * TVMapModel.liveOpacity(age: 0))
        #expect(TVMapModel.liveOpacity(age: TVMapModel.liveS) == 0 && TVMapModel.liveOpacity(age: 99) == 0)
    }

    @Test func theOpenNodeSitsLeftOfTheCard() {
        // the middle of the part of the screen the card leaves free
        #expect(TVMapModel.openMiddle > 0.2 && TVMapModel.openMiddle < 0.4)
    }

    /// Zoomed out, nodes sharing a grid square become one group with their number; a
    /// node alone in its square stays a pin (as the phone groups them).
    @Test func nodesGroupWhenZoomedOut() {
        func n(_ k: String, _ lat: Double, _ lon: Double) -> MeshNode { MeshNode(pubkey: k, name: k, role: "repeater", lat: lat, lon: lon) }
        let r = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 50, longitude: 10),
                                   span: MKCoordinateSpan(latitudeDelta: 9, longitudeDelta: 16))
        // squares are 1° x 1° here
        let (single, groups) = TVMapModel.group([n("a", 50.1, 10.1), n("b", 50.2, 10.2), n("c", 50.3, 10.3), n("d", 47.5, 6.5)], region: r)
        #expect(single.map(\.pubkey) == ["d"])
        #expect(groups.count == 1 && groups[0].count == 3)
        #expect(abs(groups[0].coordinate.latitude - 50.2) < 1e-9)
        #expect(TVMapModel.zoomLevel(lonDelta: 16) < TVMapModel.groupBelowZoom)
    }

    /// Live packets pause while the map shows groups, and run again once zoomed in.
    @Test func livePacketsPauseWhileGrouped() {
        func r(_ lonDelta: Double) -> MKCoordinateRegion {
            MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 48.2, longitude: 16.4),
                               span: MKCoordinateSpan(latitudeDelta: lonDelta / 2, longitudeDelta: lonDelta))
        }
        #expect(TVMapModel.liveGrouped(cluster: true, nodes: true, region: r(16)))
        #expect(!TVMapModel.liveGrouped(cluster: true, nodes: true, region: r(0.2)))
        #expect(!TVMapModel.liveGrouped(cluster: false, nodes: true, region: r(16)))
        #expect(!TVMapModel.liveGrouped(cluster: true, nodes: false, region: r(16)))
        #expect(!TVMapModel.liveGrouped(cluster: true, nodes: true, region: nil))
    }

    /// Moving the map is a request with a new id each time; opening a node asks for that
    /// node under the crosshair.
    @Test func cameraRequestsCountUpAndAnOpenedNodeIsTheAnchor() {
        let m = TVMapModel(http: NoHTTP())
        let before = m.cameraRequest?.id ?? 0
        m.move(to: MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 48, longitude: 16),
                                      span: MKCoordinateSpan(latitudeDelta: 1, longitudeDelta: 2)))
        let first = m.cameraRequest
        #expect((first?.id ?? 0) > before && first?.anchor == nil)
        let n = MeshNode(pubkey: "ab", name: "Hill", role: "repeater", lat: 48.2, lon: 16.3)
        m.open(n)
        #expect(m.selected?.pubkey == "ab")
        #expect(m.cameraRequest!.id > first!.id)
        #expect(abs(m.cameraRequest!.anchor!.latitude - 48.2) < 1e-9 && abs(m.cameraRequest!.anchor!.longitude - 16.3) < 1e-9)
    }

    /// Several nodes under the crosshair: a click lists them; one opens right away.
    @Test func aClickOnSeveralNodesAsksWhich() {
        let m = TVMapModel(http: NoHTTP())
        let a = MeshNode(pubkey: "a", name: "Beta", role: "repeater", lat: 48, lon: 16), b = MeshNode(pubkey: "b", name: "Alpha", role: "room", lat: 48, lon: 16)
        m.hover = a; m.hoverAll = [a, b]
        m.clickMap()
        #expect(m.choices.map(\.name) == ["Alpha", "Beta"] && m.selected == nil)
        m.choices = []; m.hoverAll = [a]
        m.clickMap()
        #expect(m.choices.isEmpty && m.selected == a)
    }

    /// "Open the live view at start" is kept, and opens it once at launch.
    @Test func liveViewSettingIsKeptAndLiveViewOpens() {
        let key = "hexhound.tv.startLive"
        let old = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(old, forKey: key) }
        UserDefaults.standard.removeObject(forKey: key)
        let m = TVMapModel(http: NoHTTP())
        #expect(!m.startInLive)                       // off unless chosen
        m.startInLive = true
        #expect(TVMapModel(http: NoHTTP()).startInLive)   // kept across launches
        let m2 = TVMapModel(http: NoHTTP())
        m2.openLiveAtStartIfWanted()
        #expect(m2.liveViewOpen)
        m2.liveViewOpen = false
        m2.openLiveAtStartIfWanted()                  // only once, at launch
        #expect(!m2.liveViewOpen)
    }

    /// The live view's radar: the range ends where the nearest nodes end, and a node due
    /// north of the middle sits straight above it.
    @Test func radarPlacesNodesByDirectionAndDistance() {
        let c = LatLon(lat: 48, lon: 16)
        let north = MeshNode(pubkey: "n", name: "N", role: "repeater", lat: 48.1, lon: 16)
        let east = MeshNode(pubkey: "e", name: "E", role: "companion", lat: 48, lon: 16.1)
        let s = TVRadarSnapshot.make(center: c, nodes: [north, east])
        #expect(s.rangeM >= 5_000 && s.rangeM <= 150_000)
        let n = s.dots.first { $0.repeater }!
        #expect(abs(n.x) < 1e-6 && n.y < 0)            // up on the screen
        let e = s.dots.first { !$0.repeater }!
        #expect(e.x > 0 && abs(e.y) < 0.02)
        #expect(TVRadarSnapshot.make(center: c, nodes: []).dots.isEmpty)
    }
}

/// No network in tests.
private struct NoHTTP: HTTPClient {
    func send(method: String, url: String, headers: [String: String], body: Data?, timeout: TimeInterval) async throws -> HTTPResponse {
        throw URLError(.notConnectedToInternet)
    }
}
