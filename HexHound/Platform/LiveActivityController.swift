// Drives the capture Live Activity (lock screen + Dynamic Island) from the app. Started on
// connect, updated from the 1 s monitor tick, ended on disconnect.
//
// Updates are local (no push server): the app keeps running in the background through its
// Bluetooth and location background modes, and ActivityKit accepts updates from a running
// app. They are throttled to one per 5 s unless something the user must notice flips
// (link, broker, paused, GPS), which keeps the system's update budget for what matters.
// Every update carries a stale date two minutes ahead, so a session the app can no longer
// update shows as stale instead of as live numbers.
import ActivityKit
import Foundation

@MainActor
final class LiveActivityController {
    private static let minInterval: TimeInterval = 5
    private static let staleAfter: TimeInterval = 120

    private var activityRef: Any?          // Activity<CaptureActivityAttributes>, iOS 16.1+
    private var last: CaptureActivityAttributes.ContentState?
    private var lastSentAt = Date.distantPast
    var log: ((String) -> Void)?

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
        guard #available(iOS 16.2, *), let a = activityRef as? Activity<CaptureActivityAttributes> else { return }
        let urgent = last.map { $0.linkUp != state.linkUp || $0.brokerUp != state.brokerUp || $0.paused != state.paused || $0.gpsOk != state.gpsOk } ?? true
        let due = Date().timeIntervalSince(lastSentAt) >= Self.minInterval
        // An unchanged state still refreshes the stale date once a minute.
        let refresh = Date().timeIntervalSince(lastSentAt) >= 60
        guard urgent || (due && state != last) || refresh else { return }
        last = state
        lastSentAt = Date()
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(Self.staleAfter))
        let box = ActivityBox(a)
        Task { await box.a.update(content) }
    }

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
