import XCTest

/// The map's layers menu holds still while the map follows a moving position (demo drive):
/// scrolled down, it stays scrolled down.
final class MenuStillTests: XCTestCase {
    func testLayersMenuHoldsWhileDriving() throws { try run(drive: true) }
    func testLayersMenuScrollsStill() throws { try run(drive: false) }
    func testLayersMenuHoldsWhileDrivingNoFollow() throws { try run(drive: true, unfollow: true) }

    private func run(drive: Bool, unfollow: Bool = false) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-startTab", "map", "-demoDrive", drive ? "YES" : "NO", "-AppleLanguages", "(en)", "-hexhound.tourSeen", "1"]
        app.launch()
        sleep(6)
        if unfollow {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)))
            sleep(2)
        }
        app.buttons["CoreScope coverage"].firstMatch.tap()
        sleep(1)
        let shot = { (n: String) in
            let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = (drive ? (unfollow ? "nofollow-" : "drive-") : "still-") + n; a.lifetime = .keepAlways; self.add(a)
        }
        let item = app.buttons["Live packets"].firstMatch
        let y0 = item.frame.minY
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.85))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
        from.press(forDuration: 0.1, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.1)
        let y1 = item.frame.minY
        shot("scrolled")
        sleep(6)
        let y2 = item.frame.minY
        shot("after6s")
        XCTAssertLessThan(y1, y0 - 20, "the drag scrolled the menu")
        XCTAssertEqual(y2, y1, accuracy: 2, "the open menu stayed where it was scrolled to")
    }
}
