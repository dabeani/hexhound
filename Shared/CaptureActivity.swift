// The Live Activity of a capture session: lock screen and Dynamic Island. Compiled into
// the app (which starts, updates and ends it) and the widget extension (which draws it).
// Only numbers and short labels the user already sees on Home; nothing secret.
import ActivityKit
import Foundation

struct CaptureActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var receptions: Int
        var nodes: Int
        var hexCells: Int
        var pending: Int
        var lastSnr: Double?
        var lastNode: String?
        var lastHeardAt: Date?
        var linkUp: Bool
        var brokerUp: Bool
        var paused: Bool
        var gpsOk: Bool
        /// Companion battery %, nil when unknown or on external power. Optional, so a
        /// state written by an older build still decodes.
        var battery: Int?
    }

    var companionName: String
    var startedAt: Date
}

/// The SNR colour scale of the app (#00e5ff / #a6ff3d / #ffb300 / #ff2e63), shared so the
/// widget draws the same colours as Home.
enum SnrScale {
    static func rgb(_ snr: Double?) -> (Double, Double, Double) {
        guard let s = snr else { return (0.290, 0.353, 0.376) }
        if s >= 5 { return (0.000, 0.898, 1.000) }
        if s >= -3 { return (0.651, 1.000, 0.239) }
        if s >= -10 { return (1.000, 0.702, 0.000) }
        return (1.000, 0.180, 0.388)
    }
}
