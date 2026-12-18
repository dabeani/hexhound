// Ground heights for the terrain profile and the coverage prediction: Mapterhorn's
// elevation tiles, the same ones the 3D map stands on (Resources/Map3D/map3d.html).
// 512 px "terrarium" tiles: height = R·256 + G + B/256 − 32768 m. Zoom 12 is about 13 m a
// pixel in central Europe, zoom 10 about 50 m. Tiles are kept on disk (Caches), so a
// second look at the same area needs no network.
import Foundation
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

public enum DEMTiles {
    public static let urlTemplate = "https://tiles.mapterhorn.com/{z}/{x}/{y}.webp"
    public static let tileSize = 512
    public static let maxZoom = 12

    public static func url(z: Int, x: Int, y: Int) -> URL? {
        URL(string: urlTemplate.replacingOccurrences(of: "{z}", with: "\(z)")
            .replacingOccurrences(of: "{x}", with: "\(x)").replacingOccurrences(of: "{y}", with: "\(y)"))
    }

    /// The point in world pixels at zoom z (Web Mercator, 512 px tiles).
    public static func worldPixel(_ p: LatLon, z: Int) -> (x: Double, y: Double) {
        let n = Double(1 << z) * Double(tileSize)
        let lat = min(85.05, max(-85.05, p.lat)) * .pi / 180
        return ((p.lon + 180) / 360 * n, (1 - log(tan(lat) + 1 / cos(lat)) / .pi) / 2 * n)
    }

    public static func terrarium(r: UInt8, g: UInt8, b: UInt8) -> Double {
        Double(r) * 256 + Double(g) + Double(b) / 256 - 32768
    }

    /// Metres per pixel at this latitude.
    public static func metresPerPixel(lat: Double, z: Int) -> Double {
        40_075_016.686 * cos(lat * .pi / 180) / (Double(1 << z) * Double(tileSize))
    }

    /// A zoom that keeps a circle of this radius to about 25 tiles or fewer.
    public static func zoom(forRadiusM r: Double, lat: Double) -> Int {
        var z = maxZoom
        while z > 8 {
            let tileM = metresPerPixel(lat: lat, z: z) * Double(tileSize)
            let across = Int((2 * r / tileM).rounded(.up)) + 1
            if across * across <= 25 { break }
            z -= 1
        }
        return z
    }

    public struct Key: Hashable, Sendable { public let z, x, y: Int }

    /// The tiles a circle needs.
    public static func tiles(center: LatLon, radiusM r: Double, z: Int) -> [Key] {
        let dLat = r / 111_195, dLon = r / (111_195 * max(0.01, cos(center.lat * .pi / 180)))
        let a = worldPixel(LatLon(lat: center.lat + dLat, lon: center.lon - dLon), z: z)
        let b = worldPixel(LatLon(lat: center.lat - dLat, lon: center.lon + dLon), z: z)
        let s = Double(tileSize), last = (1 << z) - 1
        let x0 = max(0, Int(a.x / s)), x1 = min(last, Int(b.x / s))
        let y0 = max(0, Int(a.y / s)), y1 = min(last, Int(b.y / s))
        var out: [Key] = []
        for y in y0...y1 { for x in x0...x1 { out.append(Key(z: z, x: x, y: y)) } }
        return out
    }

    /// The tiles along a line (the terrain profile).
    public static func tiles(from a: LatLon, to b: LatLon, z: Int) -> [Key] {
        let steps = 64
        var seen = Set<Key>()
        let s = Double(tileSize)
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let p = worldPixel(LatLon(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t), z: z)
            seen.insert(Key(z: z, x: Int(p.x / s), y: Int(p.y / s)))
        }
        return Array(seen)
    }
}

/// One tile's heights, row by row.
public struct DEMTile: Sendable {
    public let key: DEMTiles.Key
    public let heights: [Float]
    public init(key: DEMTiles.Key, heights: [Float]) { self.key = key; self.heights = heights }
}

/// Heights from a set of tiles of one zoom, bilinear between pixel centres.
public struct ElevationGrid: Sendable {
    public let z: Int
    private let tiles: [DEMTiles.Key: DEMTile]

    public init(z: Int, tiles: [DEMTile]) {
        self.z = z
        var d: [DEMTiles.Key: DEMTile] = [:]
        for t in tiles where t.key.z == z { d[t.key] = t }
        self.tiles = d
    }

    public var isEmpty: Bool { tiles.isEmpty }

    private func pixel(_ px: Int, _ py: Int) -> Double? {
        let s = DEMTiles.tileSize
        guard let t = tiles[DEMTiles.Key(z: z, x: px >= 0 ? px / s : -1, y: py >= 0 ? py / s : -1)] else { return nil }
        let h = t.heights[(py % s) * s + (px % s)]
        return Double(h)
    }

    public func elevation(_ p: LatLon) -> Double? {
        let w = DEMTiles.worldPixel(p, z: z)
        let fx = w.x - 0.5, fy = w.y - 0.5
        let x0 = Int(floor(fx)), y0 = Int(floor(fy))
        let tx = fx - Double(x0), ty = fy - Double(y0)
        guard let a = pixel(x0, y0) else { return nil }
        let b = pixel(x0 + 1, y0) ?? a, c = pixel(x0, y0 + 1) ?? a, d = pixel(x0 + 1, y0 + 1) ?? a
        return (a * (1 - tx) + b * tx) * (1 - ty) + (c * (1 - tx) + d * tx) * ty
    }
}

public enum DEMError: Error, LocalizedError {
    case download(Int), decode, offline
    public var errorDescription: String? {
        switch self {
        case .download(let c): return "elevation tile download failed (\(c))"
        case .decode: return "elevation tile could not be read"
        case .offline: return "no elevation data (offline?)"
        }
    }
}

/// Fetches and keeps elevation tiles: in memory for this run, on disk across runs.
public actor DEMStore {
    public static let shared = DEMStore()

    private var memory: [DEMTiles.Key: DEMTile] = [:]
    private var order: [DEMTiles.Key] = []
    /// About 1 MB a tile in memory: enough for a large prediction and a profile.
    public static let memoryCap = 48
    private let dir: URL?
    private let session: URLSession

    public init(directory: URL? = nil, session: URLSession = .shared) {
        self.dir = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("dem", isDirectory: true)
        self.session = session
    }

    /// The tiles, fetched a few at a time; `progress` gets (done, total).
    public func grid(_ keys: [DEMTiles.Key], progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> ElevationGrid {
        guard let z = keys.first?.z else { return ElevationGrid(z: 0, tiles: []) }
        var out: [DEMTile] = []
        var missing: [DEMTiles.Key] = []
        for k in keys { if let t = memory[k] { out.append(t) } else { missing.append(k) } }
        var done = out.count
        progress?(done, keys.count)
        var i = 0
        while i < missing.count {
            let batch = Array(missing[i..<min(missing.count, i + 4)])
            i += batch.count
            let got = try await withThrowingTaskGroup(of: DEMTile.self) { g -> [DEMTile] in
                for k in batch { g.addTask { try await self.load(k) } }
                var r: [DEMTile] = []
                for try await t in g { r.append(t) }
                return r
            }
            for t in got { remember(t); out.append(t) }
            done += got.count
            progress?(done, keys.count)
        }
        return ElevationGrid(z: z, tiles: out)
    }

    /// Lets the tiles in memory go (iOS short of memory); the disk cache keeps them.
    public func dropMemory() {
        memory = [:]
        order = []
    }

    /// Tiles held in memory now (tests).
    public var inMemory: Int { memory.count }

    private func remember(_ t: DEMTile) {
        if memory[t.key] == nil { order.append(t.key) }
        memory[t.key] = t
        while order.count > Self.memoryCap { memory[order.removeFirst()] = nil }
    }

    private func file(_ k: DEMTiles.Key) -> URL? { dir?.appendingPathComponent("\(k.z)-\(k.x)-\(k.y).webp") }

    private func load(_ k: DEMTiles.Key) async throws -> DEMTile {
        if let f = file(k), let data = try? Data(contentsOf: f), let t = Self.decode(data, key: k) { return t }
        guard let u = DEMTiles.url(z: k.z, x: k.x, y: k.y) else { throw DEMError.offline }
        let (data, resp) = try await session.data(from: u)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 200
        guard code == 200 else { throw DEMError.download(code) }
        guard let t = Self.decode(data, key: k) else { throw DEMError.decode }
        if let f = file(k), let d = dir {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            try? data.write(to: f, options: .atomic)
        }
        return t
    }

    /// Reads the tile's pixels unchanged (no colour management: the colours ARE the heights).
    public static func decode(_ data: Data, key: DEMTiles.Key) -> DEMTile? {
        #if canImport(ImageIO)
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = img.width, h = img.height
        guard w == DEMTiles.tileSize, h == DEMTiles.tileSize else { return nil }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let ok: Bool = rgba.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: img.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var heights = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            heights[i] = Float(DEMTiles.terrarium(r: rgba[i * 4], g: rgba[i * 4 + 1], b: rgba[i * 4 + 2]))
        }
        return DEMTile(key: key, heights: heights)
        #else
        return nil
        #endif
    }
}
