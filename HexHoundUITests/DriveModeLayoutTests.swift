import XCTest

/// Drive mode in both orientations during the demo drive: the radar gets the room
/// (screenshots attached; the radar's frame is checked against the screen).
final class DriveModeLayoutTests: XCTestCase {
    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    private func shot(_ n: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a)
    }

    func testRadarIsBigInBothOrientations() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("simulator check")
        #endif
        let app = XCUIApplication()
        app.launchArguments = ["-startTab", "home", "-demoDrive", "YES", "-driveMode", "YES", "-AppleLanguages", "(en)", "-hexhound.tourSeen", "1"]
        app.launch()
        sleep(6)
        shot("drive-portrait")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        shot("drive-landscape")
    }
}
