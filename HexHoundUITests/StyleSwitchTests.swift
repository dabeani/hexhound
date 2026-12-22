import XCTest

/// Switches the base map with the layers menu, as a finger does, and keeps pictures of it:
/// the topographic map has to appear, also straight after another switch.
@MainActor
final class StyleSwitchTests: XCTestCase {
    private let app = XCUIApplication()

    private func pick(_ name: String) {
        app.buttons["CoreScope coverage"].firstMatch.tap()
        let look = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Map style'")).firstMatch
        for _ in 0..<4 where !look.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.75))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.4)))
        }
        look.tap()
        let item = app.buttons[name].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the style \(name) in the menu")
        item.tap()
    }

    private func shot(_ n: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a)
    }

    private func launch(_ d3: Bool, _ style: String, zoom: String, extra: [String] = []) {
        app.launchArguments = ["-startTab", "map", "-AppleLanguages", "(en)", "-hexhound.tourSeen", "1",
                               "-hexhound.map3d", d3 ? "1" : "0", "-hexhound.map.style", style,
                               "-mapCenter", "47.0745,12.6939", "-mapZoom", zoom] + extra
        app.launch()
        sleep(d3 ? 12 : 6)
    }

    /// Dark to topographic, on to light and straight back, and to dark again.
    private func run(_ d3: Bool, zoom: String) {
        launch(d3, "dark", zoom: zoom)
        shot("0 dark")
        pick("Topographic"); sleep(2); shot("1 topo 2s"); sleep(8); shot("2 topo 10s")
        pick("Light"); pick("Topographic"); sleep(2); shot("3 topo again 2s"); sleep(8); shot("4 topo again 10s")
        pick("Dark"); sleep(6); shot("5 dark again")
        XCTAssertFalse(app.staticTexts["Map offline – retrying"].exists)
    }
    func testFlat() { run(false, zoom: "13") }
    func test3D() { run(true, zoom: "12.5") }
    /// Closer than the topographic map's last zoom when it is chosen.
    func testFlatClose() { run(false, zoom: "19") }
    func test3DClose() { run(true, zoom: "19") }

    /// A tile server that is slow and drops pictures (a third fail once): the map must
    /// still come up whole. Needs one at this address, so it is skipped without it.
    private func runUnreliable(_ d3: Bool) throws {
        let tiles = "http://127.0.0.1:8099/{z}/{x}/{y}.png"
        guard (try? Data(contentsOf: URL(string: "http://127.0.0.1:8099/1/0/0.png")!)) != nil else { throw XCTSkip("no test tile server") }
        launch(d3, "dark", zoom: d3 ? "12" : "13", extra: ["-topoTiles", tiles])
        pick("Topographic"); sleep(1); shot("0 1s"); sleep(3); shot("1 4s"); sleep(10); shot("2 14s"); sleep(20); shot("3 34s")
    }
    func testUnreliableFlat() throws { try runUnreliable(false) }
    func testUnreliable3D() throws { try runUnreliable(true) }

    /// Started with the topographic map, then between flat and 3D, and a style chosen while
    /// the 3D map is still coming up: the place stays the same.
    func testStartsTopographic() {
        launch(false, "topo", zoom: "13", extra: ["-mapProbe", "YES"]); shot("0 flat")
        note("start")
        app.buttons["3D view"].firstMatch.tap(); sleep(8); shot("1 3d"); note("3d")
        app.buttons["3D view"].firstMatch.tap(); sleep(4); shot("2 flat"); note("flat")
        app.buttons["3D view"].firstMatch.tap(); sleep(2); note("3d, 2 s")
        pick("Dark"); note("dark"); pick("Topographic"); note("topo"); sleep(6); shot("3 3d topo"); note("topo 6 s")
        app.buttons["3D view"].firstMatch.tap(); sleep(4); shot("4 flat topo"); note("flat again")
    }
    private func note(_ n: String) { print("PROBE", n, app.staticTexts["mapProbe"].firstMatch.label) }
}
