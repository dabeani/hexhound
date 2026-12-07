// On a Mac (HexHound's iPad app on Apple silicon) HexHound is a CoreScope map viewer:
// the Map tab with everything it shows (coverage, nodes, live packets, neighbours and line
// of sight, important links, 3D) and the CoreScope address in Settings. Nothing is
// captured or sent: no companion over Bluetooth, no GPS, no MQTT broker, no upload queue.
// A Mac does not drive around, and its position would only make coverage wrong.
import Foundation

enum Viewer {
    /// True on a Mac. In debug builds `-viewerMode YES` turns it on in the simulator too.
    static let on: Bool = {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "viewerMode") { return true }
        #endif
        return ProcessInfo.processInfo.isiOSAppOnMac
    }()

    /// Where the map was when the viewer was last closed: "lat,lon,zoom".
    static let cameraKey = "hexhound.viewer.camera"

    static func parseCamera(_ s: String?) -> (lat: Double, lon: Double, zoom: Double)? {
        guard let p = s?.split(separator: ",").compactMap({ Double($0) }), p.count == 3,
              (-90...90).contains(p[0]), (-180...180).contains(p[1]), (0...22).contains(p[2]) else { return nil }
        return (p[0], p[1], p[2])
    }

    /// A starting view over a node list: the median node (robust against a few nodes far
    /// away), at a zoom that shows a region.
    static func startCenter(_ pts: [LatLonPair]) -> LatLonPair? {
        guard !pts.isEmpty else { return nil }
        let lats = pts.map(\.lat).sorted(), lons = pts.map(\.lon).sorted()
        return LatLonPair(lat: lats[lats.count / 2], lon: lons[lons.count / 2])
    }
    static let startZoom = 9.0
}

struct LatLonPair: Equatable { let lat: Double; let lon: Double }
