import XCTest

/// Sheets on the map come one at a time: a node picked in the search (keyboard up), the
/// legend over an open node, a tap on the map under an open node. Each of these once
/// opened a second sheet while the first was still there or still leaving, which crashed
/// UIKit on iOS 26. The app must still be running, with the new sheet up.
final class SheetSwapTests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-startTab", "map", "-AppleLanguages", "(en)", "-hexhound.tourSeen", "1"]
        app.launch()
        sleep(4)
        return app
    }

    /// Search, type, pick: the node's sheet opens after the search and its keyboard have gone.
    private func pick(_ app: XCUIApplication, _ query: String) {
        let find = app.buttons["Find a node"].firstMatch
        if app.navigationBars.firstMatch.exists, app.navigationBars.firstMatch.frame.minY < find.frame.maxY {
            // the open node's card came up full height, over the button: pull it down first
            app.navigationBars.firstMatch.swipeDown(velocity: .fast)
            sleep(1)
        }
        find.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(query)
        let row = app.cells.element(boundBy: 0)
        XCTAssertTrue(row.waitForExistence(timeout: 20), "the node list loaded")
        row.tap()                                  // keyboard still up
    }

    func testSearchPickLegendAndMapTaps() throws {
        let app = launch()
        for q in ["a", "e", "r"] {
            pick(app, q)
            sleep(2)
            XCTAssertEqual(app.state, .runningForeground)
        }
        // legend over the open node: the node closes first
        app.buttons["What the map shows"].firstMatch.tap()
        sleep(2)
        XCTAssertEqual(app.state, .runningForeground)
        app.swipeDown()
        sleep(1)
        // map taps (nodes or cells) in quick turns
        for i in 0..<8 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.2 + 0.08 * Double(i), dy: 0.25 + 0.03 * Double(i))).tap()
            usleep(300_000)
        }
        sleep(2)
        XCTAssertEqual(app.state, .runningForeground)
        // straight back to the search with a sheet maybe open
        pick(app, "o")
        sleep(2)
        XCTAssertEqual(app.state, .runningForeground)
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = "after"; a.lifetime = .keepAlways; add(a)
    }
}
