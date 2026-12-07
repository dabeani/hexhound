// Idle gate + distance — Swift port of src/motion.js. Decides moving vs. stationary from
// the stream of GPS fixes, so capture pauses when parked and resumes on movement.
// Displacement from an anchor absorbs GPS jitter without hex-edge flicker.

/// A GPS fix: position, accuracy and when it was received (ms epoch).
public struct Fix: Equatable, Sendable {
    public var lat: Double
    public var lon: Double
    public var accM: Double
    public var at: Millis?
    /// CoreLocation's speed (m/s), course (° from true north) and course accuracy (°);
    /// nil when unknown. Used for the direction of travel only.
    public var speedMps: Double?
    public var course: Double?
    public var courseAccDeg: Double?
    public init(lat: Double, lon: Double, accM: Double, at: Millis? = nil,
                speedMps: Double? = nil, course: Double? = nil, courseAccDeg: Double? = nil) {
        self.lat = lat
        self.lon = lon
        self.accM = accM
        self.at = at
        self.speedMps = speedMps
        self.course = course
        self.courseAccDeg = courseAccDeg
    }
}

public struct LatLon: Equatable, Sendable {
    public var lat: Double
    public var lon: Double
    public init(lat: Double, lon: Double) { self.lat = lat; self.lon = lon }
}

public enum Motion {
    /// Haversine distance in metres.
    public static func distanceM(_ a: LatLon, _ b: LatLon) -> Double {
        let R = 6371000.0
        let toRad = { (d: Double) in d * .pi / 180 }
        let dLat = toRad(b.lat - a.lat)
        let dLon = toRad(b.lon - a.lon)
        let lat1 = toRad(a.lat)
        let lat2 = toRad(b.lat)
        let h = pow(sin(dLat / 2), 2) + cos(lat1) * cos(lat2) * pow(sin(dLon / 2), 2)
        return 2 * R * asin(sqrt(h))
    }

    public static let defaultRadiusM = 75.0
    public static let defaultDwellMs: Millis = 5 * 60 * 1000

    public struct State: Equatable, Sendable {
        public var anchor: LatLon
        public var anchorTime: Millis
        public var paused: Bool
    }

    public static func initial(_ fix: Fix, _ now: Millis) -> State {
        State(anchor: LatLon(lat: fix.lat, lon: fix.lon), anchorTime: now, paused: false)
    }

    /// Moving (> radius from the anchor) re-anchors and unpauses; staying within the
    /// radius past the dwell pauses (the anchor time is kept so jitter cannot reset it).
    public static func update(_ state: State?, _ fix: Fix, _ now: Millis,
                              radiusM: Double = defaultRadiusM, dwellMs: Millis = defaultDwellMs) -> State {
        guard let s = state else { return initial(fix, now) }
        if distanceM(s.anchor, LatLon(lat: fix.lat, lon: fix.lon)) > radiusM {
            return State(anchor: LatLon(lat: fix.lat, lon: fix.lon), anchorTime: now, paused: false)
        }
        return State(anchor: s.anchor, anchorTime: s.anchorTime, paused: now - s.anchorTime >= dwellMs)
    }

    /// Wake-on-packet: a heard packet also advances the gate.
    public static func captureDecision(_ state: State?, _ fix: Fix, _ now: Millis) -> (motion: State, capture: Bool) {
        let m = update(state, fix, now)
        return (m, !m.paused)
    }
}

import Foundation
