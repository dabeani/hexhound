import XCTest

/// Real mouse events on both maps (iPad simulator; the Mac app is the iPad app): the wheel
/// zooms at the pointer, a left drag moves, a turn drag turns and tilts, a double click
/// zooms in. `-mapProbe YES` shows the view in numbers.
@MainActor
final class MouseTests: XCTestCase {
    struct View: Equatable { var zoom, bearing, pitch, lat, lon: Double }
    private var app: XCUIApplication!

    private func launch(_ d3: Bool) throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "a pointer needs an iPad")
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["-startTab", "map", "-AppleLanguages", "(en)", "-hexhound.tourSeen", "1", "-viewerMode", "YES", "-hexhound.mouseTipSeen", "1",
                               "-mapProbe", "YES", "-hexhound.map3d", d3 ? "1" : "0", "-mapCenter", "48.2082,16.3738", "-mapZoom", "12"]
        app.launch()
        XCTAssertTrue(app.staticTexts["mapProbe"].waitForExistence(timeout: 10))
        sleep(d3 ? 8 : 4)
    }
    private func view() -> View {
        let n = app.staticTexts["mapProbe"].label.split(separator: " ").compactMap { Double($0) }
        return n.count == 5 ? View(zoom: n[0], bearing: n[1], pitch: n[2], lat: n[3], lon: n[4]) : View(zoom: -1, bearing: 0, pitch: 0, lat: 0, lon: 0)
    }
    private func at(_ x: Double, _ y: Double) -> XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
    private func step(_ name: String, _ act: () -> Void) -> (View, View) {
        let a = view(); act(); sleep(1); let b = view()
        print("HHSTEP \(name): \(a) -> \(b)")
        return (a, b)
    }
    private func optionDrag(to: XCUICoordinate) {
        let from = at(0.65, 0.4)
        XCUIElement.perform(withKeyModifiers: .option) { MainActor.assumeIsolated { from.click(forDuration: 0.05, thenDragTo: to) } }
    }
    private func run(_ d3: Bool) throws {
        try launch(d3)
        // (the simulator sends a scroll as one burst and may drop it: four make it sure)
        var (a, b) = step("wheel up") { for _ in 0..<4 { at(0.65, 0.4).scroll(byDeltaX: 0, deltaY: 40) } }
        XCTAssertLessThan(b.zoom, a.zoom - 0.2, "the wheel zooms out")
        XCTAssertGreaterThan(b.zoom, a.zoom - 4, "but does not run away")
        (a, b) = step("wheel down") { for _ in 0..<4 { at(0.65, 0.4).scroll(byDeltaX: 0, deltaY: -40) } }
        XCTAssertGreaterThan(b.zoom, a.zoom + 0.2, "the wheel zooms in")
        (a, b) = step("left drag") { at(0.65, 0.4).click(forDuration: 0.05, thenDragTo: at(0.8, 0.4)) }
        XCTAssertLessThan(b.lon, a.lon - 0.001, "a left drag moves the map")
        XCTAssertEqual(b.zoom, a.zoom, accuracy: 0.01)
        (a, b) = step("option drag sideways") { optionDrag(to: at(0.72, 0.4)) }
        XCTAssertGreaterThan(b.bearing, a.bearing + 20, "a turn drag turns, the same way on both maps")
        (a, b) = step("option drag up/down") { optionDrag(to: at(0.65, d3 ? 0.45 : 0.35)) }
        XCTAssertGreaterThan(abs(b.pitch - a.pitch), 5, "a turn drag tilts")
        (a, b) = step("double click") { at(0.65, 0.4).doubleClick() }
        XCTAssertGreaterThan(b.zoom, a.zoom + 0.5, "a double click zooms in")
        (a, b) = step("right click") { at(0.65, 0.6).rightClick() }
        XCTAssertTrue(app.buttons["Zoom in here"].firstMatch.exists || app.menuItems["Zoom in here"].firstMatch.exists, "the menu")
    }
    func testFlat() throws { try run(false) }
    func test3D() throws { try run(true) }
}
