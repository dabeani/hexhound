// "You" on the Map tab while no capture runs: the follow button and heading-up work any
// time, not only during a drive. Location (and the compass for heading-up) runs only while
// the Map is on screen, the app is in front and follow or heading-up is on; the position
// is only drawn, never stored or sent. During capture the capture's own GPS takes over.
// The permission is asked only when the follow or heading-up button is tapped.
import CoreLocation
import Foundation

@MainActor
final class MapLocator: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var running = false
    private var compass = false
    private var pending: Bool?            // asked for permission; start (with compass?) when granted
    var onFix: ((CLLocation) -> Void)?
    var onHeading: ((CLLocationDirection) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 5
        manager.headingFilter = 4
    }

    var allowed: Bool {
        let s = manager.authorizationStatus
        return s == .authorizedWhenInUse || s == .authorizedAlways
    }

    /// Starts location (and the compass when `heading`). `ask`: may show the permission prompt.
    func start(heading: Bool, ask: Bool) {
        if !allowed {
            guard ask, manager.authorizationStatus == .notDetermined else { return }
            pending = heading
            manager.requestWhenInUseAuthorization()
            return
        }
        if !running { running = true; manager.startUpdatingLocation() }
        if heading && !compass && CLLocationManager.headingAvailable() { compass = true; manager.startUpdatingHeading() }
        if !heading && compass { compass = false; manager.stopUpdatingHeading() }
    }

    func stop() {
        pending = nil
        if running { running = false; manager.stopUpdatingLocation() }
        if compass { compass = false; manager.stopUpdatingHeading() }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            if let h = pending, allowed { pending = nil; start(heading: h, ask: false) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let l = locations.last else { return }
        MainActor.assumeIsolated { onFix?(l) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading h: CLHeading) {
        let v = h.trueHeading >= 0 ? h.trueHeading : h.magneticHeading
        guard v >= 0 else { return }
        MainActor.assumeIsolated { onHeading?(v) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
