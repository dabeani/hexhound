// Drives the capture Live Activity (lock screen + Dynamic Island) from the app. Started on
// connect, updated from the 1 s monitor tick, ended on disconnect.
//
// Updates are local (no push server): the app keeps running in the background through its
// Bluetooth and location background modes, and ActivityKit accepts updates from a running
// app. They are throttled to one per 10 s unless something the user must notice flips
// (link, broker, paused, GPS), which keeps the system's update budget for what matters.
// Every update carries a stale date two minutes ahead, so a session the app can no longer
// update shows as stale instead of as live numbers.
import ActivityKit
import Foundation

@MainActor
final class LiveActivityController {
    private static let minInterval: TimeInterval = 10
    private static let staleAfter: TimeInterval = 120

    private var activityRef: Any?          // Activity<CaptureActivityAttributes>, iOS 16.1+
    private var last: CaptureActivityAttributes.ContentState?
    private var lastSentAt = Date.distantPast
    private var pending: CaptureActivityAttributes.ContentState?
    var log: ((String) -> Void)?

    /// HexHound itself is on screen: its own Live Activity is not shown then (no lock
    /// screen, and the Dynamic Island hides the app in front), so only what the user must
    /// notice and the once-a-minute stale-date refresh go out. Leaving the screen sends
    /// the latest at once.
    var appOnScreen = false {
        didSet {
            guard appOnScreen != oldValue, !appOnScreen, let p = pending else { return }
            send(p)
        }
    }

    /// Whether a new state goes out now: something the user must notice flipped, or it
    /// changed and the last one is `minInterval` (10 s) old (`onScreenInterval` while the app is
    /// in front), or a minute passed (the stale date moves on).
    static func shouldSend(last: CaptureActivityAttributes.ContentState?, new: CaptureActivityAttributes.ContentState,
                           sinceLast: TimeInterval, appOnScreen: Bool) -> Bool {
        let urgent = last.map { $0.linkUp != new.linkUp || $0.brokerUp != new.brokerUp || $0.paused != new.paused || $0.gpsOk != new.gpsOk } ?? true
        let due = sinceLast >= (appOnScreen ? onScreenInterval : minInterval)
        return urgent || (due && new != last) || sinceLast >= 60
    }
    static let onScreenInterval: TimeInterval = 60

    var enabled: Bool {
        if #available(iOS 16.1, *) { return ActivityAuthorizationInfo().areActivitiesEnabled }
        return false
    }

    /// Ends Live Activities left by a run that was killed (swiped away, crashed): at launch no
    /// session is running yet, so any activity on the lock screen is stale by definition.
    func endLeftovers() {
        guard #available(iOS 16.2, *) else { return }
        let left = Activity<CaptureActivityAttributes>.activities
        guard !left.isEmpty else { return }
        log?("live activity: ended \(left.count) left over from a previous run")
        for a in left { let box = ActivityBox(a); Task { await box.a.end(nil, dismissalPolicy: .immediate) } }
    }

    func start(companionName: String, state: CaptureActivityAttributes.ContentState) {
        guard #available(iOS 16.2, *) else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { log?("live activity: disabled in Settings › HexHound"); return }
        end() // one session, one activity
        // Activities left over from a run that was killed would otherwise sit there stale.
        for a in Activity<CaptureActivityAttributes>.activities { let box = ActivityBox(a); Task { await box.a.end(nil, dismissalPolicy: .immediate) } }
        do {
            let a = try Activity.request(
                attributes: CaptureActivityAttributes(companionName: companionName.isEmpty ? "Companion" : companionName, startedAt: Date()),
                content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(Self.staleAfter)),
                pushType: nil)
            activityRef = a
            last = state
            lastSentAt = Date()
            log?("live activity: started on the lock screen / Dynamic Island")
        } catch {
            log?("live activity: could not start (\(error.localizedDescription))")
        }
    }

    func update(_ state: CaptureActivityAttributes.ContentState) {
        guard #available(iOS 16.2, *), activityRef != nil else { return }
        guard Self.shouldSend(last: last, new: state, sinceLast: Date().timeIntervalSince(lastSentAt), appOnScreen: appOnScreen) else {
            pending = state == last ? nil : state
            return
        }
        send(state)
    }

    private func send(_ state: CaptureActivityAttributes.ContentState) {
        guard #available(iOS 16.2, *), let a = activityRef as? Activity<CaptureActivityAttributes> else { return }
        pending = nil
        last = state
        lastSentAt = Date()
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(Self.staleAfter))
        let box = ActivityBox(a)
        Task { await box.a.update(content) }
    }

    /// A vibration while HexHound is not on screen (iOS plays no app vibrations then): the
    /// Live Activity updates with an alert, which lights the lock screen and buzzes (or plays
    /// the alert sound with the ringer on). At most one per `alertGap`: iOS limits how often an
    /// app may alert, and a run of them would only distract while driving.
    func alert(title: String, body: String, state: CaptureActivityAttributes.ContentState) {
        guard #available(iOS 16.2, *), let a = activityRef as? Activity<CaptureActivityAttributes>,
              Self.alertDue(sinceLast: Date().timeIntervalSince(lastAlertAt)) else { return }
        lastAlertAt = Date()
        pending = nil
        last = state
        lastSentAt = Date()
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(Self.staleAfter))
        let alert = AlertConfiguration(title: LocalizedStringResource(stringLiteral: title),
                                       body: LocalizedStringResource(stringLiteral: body), sound: .default)
        let box = ActivityBox(a)
        Task { await box.a.update(content, alertConfiguration: alert) }
    }
    static let alertGap: TimeInterval = 20
    static func alertDue(sinceLast: TimeInterval) -> Bool { sinceLast >= alertGap }
    private var lastAlertAt = Date.distantPast

    func end() {
        guard #available(iOS 16.2, *), let a = activityRef as? Activity<CaptureActivityAttributes> else { return }
        activityRef = nil
        let final = last.map { ActivityContent(state: $0, staleDate: nil) }
        let box = ActivityBox(a)
        Task { await box.a.end(final, dismissalPolicy: .default) }
    }
}

/// ActivityKit's Activity is documented as callable from any context but is not marked
/// Sendable in the SDK; this box states that for the update/end calls above.
@available(iOS 16.2, *)
private struct ActivityBox: @unchecked Sendable {
    let a: Activity<CaptureActivityAttributes>
    init(_ a: Activity<CaptureActivityAttributes>) { self.a = a }
}
