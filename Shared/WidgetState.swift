// What the Home Screen widget and the Control Center control show: written by the app into
// the shared App Group, read by the widget extension. Numbers only, nothing secret.
import Foundation

struct WidgetState: Codable, Equatable {
    struct LastDrive: Codable, Equatable {
        var startedAt: Date
        var durationS: Double
        var receptions: Int
        var hexCells: Int
        var distanceM: Double
    }

    var capturing = false
    var companion = ""
    var receptions = 0
    var nodes = 0
    var hexCells = 0
    var pending = 0
    var updatedAt = Date(timeIntervalSince1970: 0)
    var last: LastDrive?

    static let appGroup = "group.eu.on8ar.hexhound"
    static let key = "widget.state"
    static let widgetKind = "HexHoundSession"
    static let controlKind = "eu.on8ar.hexhound.capture"

    static func load(_ d: UserDefaults? = UserDefaults(suiteName: appGroup)) -> WidgetState {
        guard let data = d?.data(forKey: key), let s = try? JSONDecoder().decode(WidgetState.self, from: data) else { return WidgetState() }
        return s
    }

    func save(_ d: UserDefaults? = UserDefaults(suiteName: WidgetState.appGroup)) {
        if let data = try? JSONEncoder().encode(self) { d?.set(data, forKey: Self.key) }
    }
}

/// The app's URL scheme (widgets, the control, Shortcuts): hexhound://start, stop, toggle,
/// home, map, history.
enum CaptureURL: Equatable {
    case start, stop, toggle, open(String)

    static let scheme = "hexhound"

    static func parse(_ url: URL) -> CaptureURL? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let what = (url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()
        switch what {
        case "start": return .start
        case "stop": return .stop
        case "toggle": return .toggle
        case "home", "map", "history", "settings", "nerd": return .open(what)
        default: return nil
        }
    }

    var url: URL {
        switch self {
        case .start: return URL(string: "hexhound://start")!
        case .stop: return URL(string: "hexhound://stop")!
        case .toggle: return URL(string: "hexhound://toggle")!
        case .open(let s): return URL(string: "hexhound://" + s)!
        }
    }
}
