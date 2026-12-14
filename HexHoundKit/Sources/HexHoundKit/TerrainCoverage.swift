// Where a repeater should be heard: lines out from the antenna in every direction, the
// ground along each one from the elevation tiles, and PathProfile's link estimate at each
// step. The result answers "how good here?" for any point inside the circle, draws itself
// as a picture for the map, and is compared with the coverage actually measured.
// An estimate for planning; never recorded or uploaded.
import Foundation

public struct ProfileSample: Equatable, Sendable {
    public let distanceM: Double
    public let groundM: Double
}

/// A terrain profile between two points, with the link estimate (the "profile" tool).
public struct TerrainProfile: Equatable, Sendable {
    public let from: LatLon
    public let to: LatLon
    public let samples: [ProfileSample]
    public let link: LinkResult
    public let radio: RadioSetup

    /// Samples every `step` m (at most 600 samples) from `from` (the repeater) to `to`.
    public static func make(from a: LatLon, to b: LatLon, radio: RadioSetup, elevation: (LatLon) -> Double?) -> TerrainProfile? {
        let d = RadarGeo.distanceM(a, b)
        guard d >= 20 else { return nil }
        let n = max(2, min(600, Int(d / 15) + 1))
        let step = d / Double(n - 1)
        var g: [Double] = []
        g.reserveCapacity(n)
        var last: Double?
        for i in 0..<n {
            let t = Double(i) / Double(n - 1)
            let p = LatLon(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t)
            guard let h = elevation(p) ?? last else { return nil }
            last = h
            g.append(h)
        }
        let link = PathProfile.analyse(ground: g, step: step, radio: radio)
        return TerrainProfile(from: a, to: b, samples: g.enumerated().map { ProfileSample(distanceM: Double($0.offset) * step, groundM: $0.element) },
                              link: link, radio: radio)
    }
}

public struct CoveragePrediction: Sendable {
    public let center: LatLon
    public let radio: RadioSetup
    public let radiusM: Double
    public let stepM: Double
    public let radials: Int
    /// margins[radial * steps + i]: dB left over at i·step along the radial (NaN unknown).
    private let margins: [Float]
    public let steps: Int
    /// Ground height at the antenna.
    public let siteGroundM: Double?

    /// How far each grade reaches and how much of the circle it covers.
    public struct Stats: Equatable, Sendable {
        public var strongPct = 0.0
        public var marginalPct = 0.0
        public var farthestM = 0.0
    }
    public let stats: Stats

    /// Lines out every 360/radials degrees, steps of about radius/steps; the ground from
    /// `elevation`. `progress` gets 0…1. Runs the radials in parallel.
    public static func compute(center: LatLon, radio: RadioSetup, radials: Int = 360, maxSteps: Int = 400,
                               minStepM: Double = 25,
                               elevation: @escaping @Sendable (LatLon) -> Double?,
                               progress: (@Sendable (Double) -> Void)? = nil) async -> CoveragePrediction {
        let r = radio.clamped()
        let radius = min(LinkBudget.flatRangeM(r) * 1.6, r.maxRangeKm * 1000)
        let step = max(minStepM, radius / Double(maxSteps))
        let steps = Int(radius / step) + 1
        let site = elevation(center)
        let chunk = max(1, radials / 24)
        var out = [Float](repeating: .nan, count: radials * steps)
        await withTaskGroup(of: (Int, [Float]).self) { g in
            for start in stride(from: 0, to: radials, by: chunk) {
                g.addTask {
                    var part = [Float](repeating: .nan, count: chunk * steps)
                    for k in 0..<min(chunk, radials - start) {
                        let row = radial(center: center, bearing: Double(start + k) * 360 / Double(radials), step: step,
                                         steps: steps, radio: r, elevation: elevation)
                        for i in 0..<steps { part[k * steps + i] = row[i] }
                    }
                    return (start, part)
                }
            }
            var done = 0
            for await (start, part) in g {
                for k in 0..<min(chunk, radials - start) {
                    for i in 0..<steps { out[(start + k) * steps + i] = part[k * steps + i] }
                }
                done += 1
                progress?(Double(done * chunk) / Double(radials))
            }
        }
        // stats, weighted by the ring area of each step
        var area = 0.0, strong = 0.0, marginal = 0.0, far = 0.0
        for a in 0..<radials {
            for i in 1..<steps {
                let m = out[a * steps + i]
                let w = Double(i)
                area += w
                guard !m.isNaN else { continue }
                if m >= 10 { strong += w } else if m >= 0 { marginal += w }
                if m >= 0 { far = max(far, Double(i) * step) }
            }
        }
        let st = Stats(strongPct: area > 0 ? 100 * strong / area : 0, marginalPct: area > 0 ? 100 * marginal / area : 0, farthestM: far)
        return CoveragePrediction(center: center, radio: r, radiusM: Double(steps - 1) * step, stepM: step, radials: radials,
                                  margins: out, steps: steps, siteGroundM: site, stats: st)
    }

    /// One line out: the margin at each step (the receiver there, the repeater at 0).
    static func radial(center: LatLon, bearing: Double, step: Double, steps: Int, radio: RadioSetup,
                       elevation: (LatLon) -> Double?) -> [Float] {
        var g = [Double](repeating: 0, count: steps)
        var last = elevation(center) ?? 0
        for i in 0..<steps {
            let p = Self.destination(center, bearing: bearing, distanceM: Double(i) * step)
            if let h = elevation(p) { last = h }
            g[i] = last
        }
        var row = [Float](repeating: .nan, count: steps)
        g.withUnsafeBufferPointer { buf in
            for j in 1..<steps {
                row[j] = Float(PathProfile.analyse(buf, count: j + 1, step: step, radio: radio).marginDb)
            }
        }
        return row
    }

    public static func destination(_ p: LatLon, bearing: Double, distanceM d: Double) -> LatLon {
        let b = bearing * .pi / 180
        return LatLon(lat: p.lat + d * cos(b) / 111_195,
                      lon: p.lon + d * sin(b) / (111_195 * max(0.01, cos(p.lat * .pi / 180))))
    }

    /// The margin at a point (dB), nil outside the circle.
    public func margin(at p: LatLon) -> Double? {
        let d = RadarGeo.distanceM(center, p)
        guard d <= radiusM else { return nil }
        let i = min(steps - 1, Int((d / stepM).rounded()))
        guard i > 0 else { return Double(margins[radials > 0 ? 1 : 0]) }
        var a = Int((RadarGeo.bearing(center, p) / 360 * Double(radials)).rounded()) % radials
        if a < 0 { a += radials }
        let m = margins[a * steps + i]
        return m.isNaN ? nil : Double(m)
    }

    // MARK: Picture for the map

    /// The picture shows only where the link should work: one colour, stronger where it is
    /// strong; nothing else (no shadow, no border), so the covered area is all there is.
    public struct Palette: Equatable, Sendable {
        public var r: UInt8, g: UInt8, b: UInt8
        public var strongAlpha: Double
        public var weakAlpha: Double
        public init(r: UInt8, g: UInt8, b: UInt8, strongAlpha: Double, weakAlpha: Double) {
            self.r = r; self.g = g; self.b = b; self.strongAlpha = strongAlpha; self.weakAlpha = weakAlpha
        }
        /// On the dark map: red, see-through so roads, names and relief stay readable.
        public static let darkMap = Palette(r: 0xff, g: 0x2a, b: 0x2a, strongAlpha: 0.38, weakAlpha: 0.18)
        /// On the light and the topographic map: blue, see-through in the same way.
        public static let lightMap = Palette(r: 0x15, g: 0x65, b: 0xff, strongAlpha: 0.38, weakAlpha: 0.18)
    }

    public struct Raster: Sendable {
        public let width: Int
        public let height: Int
        /// RGBA, premultiplied, rows from the north.
        public let rgba: [UInt8]
        /// Corners: north-west, north-east, south-east, south-west.
        public let corners: [LatLon]
    }

    public func raster(size: Int = 640, palette: Palette = .darkMap) -> Raster {
        let dLat = radiusM / 111_195, dLon = radiusM / (111_195 * max(0.01, cos(center.lat * .pi / 180)))
        let nw = LatLon(lat: center.lat + dLat, lon: center.lon - dLon)
        let se = LatLon(lat: center.lat - dLat, lon: center.lon + dLon)
        // rows evenly spaced in Web Mercator, as the map stretches the picture
        func mercY(_ lat: Double) -> Double { log(tan(.pi / 4 + lat * .pi / 360)) }
        func latOf(_ y: Double) -> Double { (2 * atan(exp(y)) - .pi / 2) * 180 / .pi }
        let y0 = mercY(nw.lat), y1 = mercY(se.lat)
        var px = [UInt8](repeating: 0, count: size * size * 4)
        for row in 0..<size {
            let lat = latOf(y0 + (y1 - y0) * (Double(row) + 0.5) / Double(size))
            for col in 0..<size {
                let lon = nw.lon + (se.lon - nw.lon) * (Double(col) + 0.5) / Double(size)
                guard let m = margin(at: LatLon(lat: lat, lon: lon)), m >= 0 else { continue }
                let a = m >= 10 ? palette.strongAlpha : palette.weakAlpha
                let o = (row * size + col) * 4
                px[o] = UInt8(Double(palette.r) * a); px[o + 1] = UInt8(Double(palette.g) * a)
                px[o + 2] = UInt8(Double(palette.b) * a); px[o + 3] = UInt8(255 * a)
            }
        }
        return Raster(width: size, height: size, rgba: px,
                      corners: [nw, LatLon(lat: nw.lat, lon: se.lon), se, LatLon(lat: se.lat, lon: nw.lon)])
    }

    // MARK: Predicted vs measured

    public struct Comparison: Equatable, Sendable {
        /// Heard, and predicted to work.
        public var confirmed: [String] = []
        /// Heard although the prediction said no: the antenna data is probably off.
        public var surprise: [String] = []
        /// Predicted strong but nobody measured it yet: "go drive here", nearest first.
        public var targets: [String] = []
        public var res = 8
    }

    /// Compares at hex resolution `res`: measured cells (any resolution, mapped by their
    /// centre) against the prediction. Targets are the nearest `maxTargets` strong cells
    /// from `near` (the driver, or else the repeater) that nobody measured.
    public func compare(measured: [LatLon], res: Int, near: LatLon?, maxTargets: Int = 150) -> Comparison {
        var out = Comparison(res: res)
        var heard = Set<String>()
        for p in measured where RadarGeo.distanceM(center, p) <= radiusM {
            let id = HexGrid.hexCellAt(lat: p.lat, lon: p.lon, res: res)
            guard heard.insert(id).inserted else { continue }
            let m = margin(at: p) ?? -99
            if m >= 0 { out.confirmed.append(id) } else { out.surprise.append(id) }
        }
        // candidate cells: the centres of a grid over the circle at the cell spacing
        let cellM = HexGrid.hexSizeForRes(res) * cos(center.lat * .pi / 180)
        let n = Int(radiusM / cellM)
        var cand: [(String, Double)] = []
        var seen = Set<String>()
        let ref = near ?? center
        if n > 0 {
            for iy in -n...n {
                for ix in -n...n {
                    let p = LatLon(lat: center.lat + Double(iy) * cellM / 111_195,
                                   lon: center.lon + Double(ix) * cellM / (111_195 * max(0.01, cos(center.lat * .pi / 180))))
                    guard let m = margin(at: p), m >= 10 else { continue }
                    let id = HexGrid.hexCellAt(lat: p.lat, lon: p.lon, res: res)
                    guard !heard.contains(id), seen.insert(id).inserted else { continue }
                    cand.append((id, RadarGeo.distanceM(ref, p)))
                }
            }
        }
        out.targets = cand.sorted { $0.1 < $1.1 }.prefix(maxTargets).map(\.0)
        return out
    }
}
