import XCTest

/// On a real phone: connecting by hand once, then auto connect after a fresh start.
final class DeviceConnectTests: XCTestCase {
    override func setUpWithError() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("needs a real phone with its companion")
        #endif
    }
    private func shot(_ n: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a)
    }
    private func app() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-hexhound.tourSeen", "1"]
        return app
    }

    /// Opens the companion list from Home's big button and shows it (picks nothing).
    func testShowPicker() throws {
        let app = app(); app.launch(); sleep(4)
        shot("home")
        let start = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'start drive'")).firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 5)); start.tap()
        sleep(8)
        shot("picker")
        for c in app.cells.allElementsBoundByIndex { print("HHDEV cell: \(c.label)") }
        for b in app.buttons.allElementsBoundByIndex where b.isHittable { print("HHDEV button: \(b.label)") }
    }

    /// Picks the companion whose list entry contains PICK (environment), and waits for the link.
    func testPickAndConnect() throws {
        let name = ProcessInfo.processInfo.environment["PICK"] ?? ""
        try XCTSkipIf(name.isEmpty, "no companion named")
        let app = app(); app.launch(); sleep(4)
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'start drive'")).firstMatch.tap()
        let entry = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 15)); entry.tap()
        sleep(20)
        shot("connected")
    }

    /// A fresh start, nothing tapped: auto connect brings the companion up.
    func testAutoConnects() throws {
        let app = app(); app.launch()
        sleep(30)
        shot("auto")
        let stop = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'stop'")).firstMatch
        XCTAssertTrue(stop.exists, "not connected 30 s after start")
    }
}
