import MapKit
import Testing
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
}
