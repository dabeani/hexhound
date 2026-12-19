import XCTest

/// Three made-up nodes on one spot (`-nodeStack YES`): a tap there lists them, and the one
/// chosen opens, on the flat and on the 3D map.
final class NodeStackTests: XCTestCase {
    private func run(_ d3: Bool) {
        let app = XCUIApplication()
        app.launchArguments = ["-startTab", "map", "-AppleLanguages", "(en)", "-hexhound.tourSeen", "1", "-nodeStack", "YES",
                               "-hexhound.map.nodes", "1", "-hexhound.map3d", d3 ? "1" : "0", "-mapCenter", "48.2082,16.3738", "-mapZoom", "14"]
        app.launch()
        sleep(d3 ? 15 : 7)
        // the spot is in the middle of the map, which the bars push off the screen's middle: feel for it
        var found = false
        for dy in [0.50, 0.48, 0.52, 0.46, 0.54, 0.44, 0.56] where !found {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: dy)).tap()
            found = app.staticTexts["Nodes here: 3"].waitForExistence(timeout: 2)
        }
        shot("list")
        XCTAssertTrue(found, "the list of the three nodes")
        app.staticTexts["Tower Sensor"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Tower Sensor"].waitForExistence(timeout: 5), "the chosen node's card")
        shot("card")
    }
    private func shot(_ n: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a)
    }
    func testFlat() { run(false) }
    func test3D() { run(true) }
}
