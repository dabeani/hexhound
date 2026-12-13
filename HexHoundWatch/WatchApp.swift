// HexHound on the Apple Watch: shows the iPhone's capture live and is its remote.
// The iPhone does all the work (companion, GPS, uploads); see WatchModel.
import SwiftUI

@main
struct HexHoundWatchApp: App {
    var body: some Scene {
        WindowGroup {
            WatchRootView()
        }
        // The iPhone sent something while the app was not running (a complication update):
        // let it arrive before watchOS suspends the app again.
        .backgroundTask(.watchConnectivity) {
            await WatchModel.shared.drainPending()
        }
    }
}
