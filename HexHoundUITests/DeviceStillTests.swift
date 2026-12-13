import XCTest

/// On a real phone, connected to its companion (auto connect): the open layers menu and the
/// Settings page hold still while GPS fixes and packets come in. Run on the device only.
final class DeviceStillTests: XCTestCase {
    override func setUpWithError() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("needs a real phone with its companion")
        #endif
    }
    private func launch(_ tab: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-startTab", tab, "-AppleLanguages", "(en)", "-hexhound.tourSeen", "1"]
        app.launch()
        sleep(25)   // auto connect, first fixes
        return app
    }
    private func shot(_ n: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a)
    }

    /// Watches a row under the uploads box ("Map behind the radar", in Look): records queued
    /// and sent every few seconds made that box come and go, and everything under it jumped.
    func testSettingsHoldsStill() throws {
        let app = launch("home")
        app.tabBars.buttons["Settings"].tap(); sleep(2)
        let probe = app.switches["Map behind the radar"].firstMatch
        for _ in 0..<8 where !(probe.exists && probe.isHittable && probe.frame.minY > 200 && probe.frame.minY < 700) {
            // on the left edge, away from every switch (a swipe must never flip a setting)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.75))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.3)))
            sleep(1)
        }
        shot("settings-start")
        var ys: [Double] = []
        for _ in 0..<30 { ys.append(probe.frame.minY); sleep(1) }
        shot("settings-after30s")
        print("HHDEV settings probe y: \(ys)")
        XCTAssertLessThan((ys.max() ?? 0) - (ys.min() ?? 0), 2, "Settings moved while scrolled: \(ys)")
    }

    func testLayersMenuHoldsStill() throws {
        let app = launch("home")
        app.tabBars.buttons["Map"].tap(); sleep(3)
        shot("map-start")
        app.buttons["CoreScope coverage"].firstMatch.tap()
        sleep(1)
        let item = app.buttons["Live packets"].firstMatch
        let y0 = item.frame.minY
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.85))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)),
                   withVelocity: .slow, thenHoldForDuration: 0.1)
        var ys: [Double] = []
        for _ in 0..<15 { ys.append(item.frame.minY); sleep(1) }
        shot("map-menu-after15s")
        print("HHDEV menu y0 \(y0) then \(ys)")
        XCTAssertLessThan(ys[0], y0 - 20, "the drag scrolled the menu")
        XCTAssertLessThan((ys.max() ?? 0) - (ys.min() ?? 0), 2, "the open menu moved: \(ys)")
    }
}
