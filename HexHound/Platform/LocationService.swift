// Phone GPS, CoreLocation edition of src/gps-native.js. The Android app runs a
// foreground service so fixes keep coming with the screen off; on iOS the same comes
// from UIBackgroundModes `location` with allowsBackgroundLocationUpdates, started while
// the app is in front (the Connect tap). iOS shows the blue location pill meanwhile,
// which is the user's reminder that capture is running — the counterpart of the
// Android notification.
//
// "When In Use" is enough for capture: updates started in the foreground continue in the
// background. "Always" is optional (Settings › Capture): with it, GPS can start again from
// the background when the companion comes back after a drop, instead of waiting until the
// app is opened. The app only asks when the user taps that row.
@preconcurrency import CoreLocation
import HexHoundKit
import Foundation

@MainActor
final class LocationService: NSObject, ObservableObject {
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    @Published private(set) var lastFix: Fix?
    /// The fix a reception may be stamped with: only one from this run of GPS. After Stop, or
    /// before the first fix of a new drive, `lastFix` is a place from earlier.
    private(set) var captureFix: Fix?
    /// A fix measured longer ago than this is one iOS had stored, not where the phone is.
    nonisolated static let maxFixAge: TimeInterval = 10
    nonisolated static func isCurrent(_ taken: Date, now: Date = Date()) -> Bool { now.timeIntervalSince(taken) <= maxFixAge }
    /// The full CoreLocation reading (speed, course, altitude) for the Nerd tab.
    @Published private(set) var lastLocation: CLLocation?
    private(set) var fixCount = 0

    private let manager = CLLocationManager()
    private var onFix: ((Fix) -> Void)?
    var onError: ((String) -> Void)?
    private var running = false
    /// Whether location updates are on right now (Nerd tab, log).
    @Published private(set) var isRunning = false
    // No CLBackgroundActivitySession: CLLocationManager updates started in the foreground with
    // allowsBackgroundLocationUpdates keep running in the background on their own. A session
    // would add nothing, and iOS keeps one alive across app termination, which left the
    // location indicator on with no capture running (clearLeftovers removes such leftovers).

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.activityType = .otherNavigation
        manager.pausesLocationUpdatesAutomatically = false // a parked probe must keep its fix
        authorization = manager.authorizationStatus
    }

    /// Clears background location left by a run that was killed mid-session. iOS 17+ keeps a
    /// CLBackgroundActivitySession alive across app termination so the app can resume, and
    /// with it the location indicator — which then shows with no session and no companion,
    /// and tapping it opens the app. At launch no capture is running, so nothing may hold
    /// location: end any such session and any updates iOS resumed for it.
    /// Returns whether anything had to be cleared (for the log).
    @discardableResult
    func clearLeftovers() -> Bool {
        guard !running else { return false }
        var cleared = manager.allowsBackgroundLocationUpdates
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        if #available(iOS 17.0, *) {
            // A new session object for this app, invalidated at once, ends the app's
            // background-activity state the system kept from the killed run.
            CLBackgroundActivitySession().invalidate()
            cleared = true
        }
        return cleared
    }

    func start(_ onFix: @escaping (Fix) -> Void) {
        self.onFix = onFix
        captureFix = nil
        running = true
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization() // begin() follows in the delegate
        case .denied, .restricted:
            onError?("location access is off — allow it in Settings › HexHound › Location (While Using the App)")
        default:
            begin()
        }
    }

    private func begin() {
        guard running else { return }
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        isRunning = true
    }

    func stop() {
        running = false
        isRunning = false
        captureFix = nil
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        onFix = nil
    }

    func latest() -> Fix? { lastFix }

    /// The setup screen's "Allow location": the prompt without starting updates.
    func requestWhenInUse() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
    }

    /// "While Using the App" lets an app START location updates only in the foreground; with
    /// "Always" it may also start them from the background (when the companion comes back
    /// while the phone is in a pocket).
    var canStartInBackground: Bool { manager.authorizationStatus == .authorizedAlways }

    private static let alwaysAskedKey = "hexhound.alwaysAsked"

    /// iOS shows the "Change to Always Allow" prompt once per install; after that only the
    /// Settings app can change it.
    var alwaysPromptUsed: Bool { UserDefaults.standard.bool(forKey: Self.alwaysAskedKey) }

    /// Asks for "Always" (from "While Using"). Returns false when iOS will not show a prompt
    /// any more, so the caller opens the Settings app instead.
    func requestAlways() -> Bool {
        let st = manager.authorizationStatus
        guard st == .authorizedWhenInUse || st == .notDetermined, !alwaysPromptUsed else { return false }
        UserDefaults.standard.set(true, forKey: Self.alwaysAskedKey)
        manager.requestAlwaysAuthorization()
        return true
    }

    /// Reduced accuracy ("Precise: Off") places a fix kilometres off: unusable for a hex
    /// map. Reported so the user can fix it, as the web app reports a bad fix by its acc_m.
    var preciseDenied: Bool { manager.accuracyAuthorization == .reducedAccuracy }
}

extension LocationService: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        MainActor.assumeIsolated {
            authorization = status
            switch status {
            case .authorizedWhenInUse, .authorizedAlways: begin()
            case .denied, .restricted:
                if running { onError?("location access is off — allow it in Settings › HexHound › Location (While Using the App)") }
            default: break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last, loc.horizontalAccuracy >= 0, Self.isCurrent(loc.timestamp) else { return }
        let loc2 = loc
        let lat = loc.coordinate.latitude, lon = loc.coordinate.longitude, acc = loc.horizontalAccuracy
        let speed = loc.speed, course = loc.course, courseAcc = loc.courseAccuracy
        MainActor.assumeIsolated {
            // `at` is when the fix ARRIVED (Date.now() in gps-native.js), which is what
            // usableFix's staleness rule measures.
            let f = Fix(lat: lat, lon: lon, accM: acc, at: nowMs(),
                        speedMps: speed >= 0 ? speed : nil, course: course >= 0 ? course : nil,
                        courseAccDeg: courseAcc >= 0 ? courseAcc : nil)
            lastFix = f
            if running { captureFix = f }
            lastLocation = loc2
            fixCount += 1
            onFix?(f)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let msg = (error as? CLError)?.code == .denied ? "location access denied" : error.localizedDescription
        MainActor.assumeIsolated {
            // kCLErrorLocationUnknown is transient: CoreLocation keeps trying.
            if (error as? CLError)?.code == .locationUnknown { return }
            onError?(msg)
        }
    }
}
