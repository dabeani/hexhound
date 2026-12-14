// What the coverage prediction puts on both maps (OSMMap flat, WebMap 3D): the picture of
// the predicted coverage, the predicted-vs-measured cells, the repeater, its outer circle
// and the line to a terrain-profile point. Built by PredictionModel.
import HexHoundKit
import UIKit

struct PredictionOverlay {
    /// The prediction as a picture, stretched over `corners` (NW, NE, SE, SW).
    var image: UIImage?
    var corners: [LatLon] = []
    /// "c" heard and predicted, "s" heard though predicted not, "t" go drive here.
    var cells: [(kind: String, ring: [LatLon])] = []
    var site: LatLon?
    var ring: [LatLon] = []
    var line: [LatLon] = []
    var point: LatLon?

    static func circle(_ c: LatLon, radiusM r: Double, points: Int = 120) -> [LatLon] {
        (0...points).map { CoveragePrediction.destination(c, bearing: Double($0) * 360 / Double(points), distanceM: r) }
    }

    static func image(_ r: CoveragePrediction.Raster) -> UIImage? {
        let data = Data(r.rgba)
        guard let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(width: r.width, height: r.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: r.width * 4,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// The picture for the 3D page: a PNG data URL and its corners as [lon, lat].
    var pageImage: (url: String, coords: [[Double]])? {
        guard let image, corners.count == 4, let png = image.pngData() else { return nil }
        return ("data:image/png;base64," + png.base64EncodedString(), corners.map { [$0.lon, $0.lat] })
    }

    /// Everything but the picture as GeoJSON features ([lon, lat], rings closed).
    var features: [[String: Any]] {
        func coords(_ r: [LatLon], close: Bool) -> [[Double]] {
            var c = r.map { [$0.lon, $0.lat] }
            if close, let f = c.first, f != c.last { c.append(f) }
            return c
        }
        var out: [[String: Any]] = cells.map { c in
            ["type": "Feature", "properties": ["k": c.kind], "geometry": ["type": "Polygon", "coordinates": [coords(c.ring, close: true)]]]
        }
        if ring.count > 1 {
            out.append(["type": "Feature", "properties": ["k": "ring"], "geometry": ["type": "LineString", "coordinates": coords(ring, close: false)]])
        }
        if line.count > 1 {
            out.append(["type": "Feature", "properties": ["k": "line"], "geometry": ["type": "LineString", "coordinates": coords(line, close: false)]])
        }
        if let s = site {
            out.append(["type": "Feature", "properties": ["k": "site"], "geometry": ["type": "Point", "coordinates": [s.lon, s.lat]]])
        }
        if let p = point {
            out.append(["type": "Feature", "properties": ["k": "point"], "geometry": ["type": "Point", "coordinates": [p.lon, p.lat]]])
        }
        return out
    }
}
