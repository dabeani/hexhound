// When drive mode (big numbers, screen kept on) opens by itself: after moving at 15 km/h
// or more for 10 s. Once per leg: if the driver closes it, it stays closed until the next
// session or until the car has been parked (capture paused) and drives off again.
import Foundation

public struct DriveModeGate: Sendable {
    public static let enterKmh = 15.0
    public static let holdMs: Millis = 10_000

    private var last: (lat: Double, lon: Double, at: Millis)?
    private var fastSince: Millis?
    public private(set) var used = false   // opened (or closed by hand) this session

    public init() {}

    /// A new session.
    public mutating func reset() { self = DriveModeGate() }

    /// The driver opened or closed drive mode: no automatic opening this session.
    public mutating func markUsed() { used = true }

    /// Speed in km/h between two fixes, or nil when they are too close in time.
    public static func kmh(_ a: (lat: Double, lon: Double, at: Millis), _ b: (lat: Double, lon: Double, at: Millis)) -> Double? {
        let dt = Double(b.at - a.at) / 1000
        guard dt >= 1 else { return nil }
        let k = cos((a.lat + b.lat) / 2 * .pi / 180)
        let dx = (b.lon - a.lon) * 111_195 * k, dy = (b.lat - a.lat) * 111_195
        return (dx * dx + dy * dy).squareRoot() / dt * 3.6
    }

    /// Feed a GPS fix; true means: open drive mode now.
    public mutating func fix(lat: Double, lon: Double, at: Millis) -> Bool {
        guard !used else { return false }
        let p = (lat, lon, at)
        defer { if last == nil || at - last!.at >= 1_000 { last = p } }
        guard let l = last, let v = Self.kmh(l, p) else { return false }
        if v >= Self.enterKmh {
            if fastSince == nil { fastSince = l.at }
            if at - fastSince! >= Self.holdMs { used = true; return true }
        } else {
            fastSince = nil
        }
        return false
    }
}
