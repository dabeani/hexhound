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

    func testSettingsHoldsStill() throws {
        let app = launch("settings")
        shot("settings-start")
        app.swipeUp(velocity: .slow)
        sleep(1)
        let probe = app.staticTexts.allElementsBoundByIndex.first { $0.isHittable && $0.frame.minY > 250 && !$0.label.isEmpty }
        let p = try XCTUnwrap(probe)
        let label = p.label
        var ys: [Double] = []
        for _ in 0..<15 { ys.append(p.frame.minY); sleep(1) }
        shot("settings-after15s")
        print("HHDEV settings probe '\(label)' y: \(ys)")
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
