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

/// The SNR colour scale of the app (#2ecc71 / #f1c40f / #e67e22 / #e74c3c), shared so the
/// widget draws the same colours as Home.
enum SnrScale {
    static func rgb(_ snr: Double?) -> (Double, Double, Double) {
        guard let s = snr else { return (0.584, 0.647, 0.651) }
        if s >= 5 { return (0.180, 0.800, 0.443) }
        if s >= -3 { return (0.945, 0.769, 0.059) }
        if s >= -10 { return (0.902, 0.494, 0.133) }
        return (0.906, 0.298, 0.235)
    }
}
