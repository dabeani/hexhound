// Local notifications, for the one event the user must hear about while the phone is in a
// pocket: capture stopped by itself because the companion was gone too long.
//
// Provisional authorization: iOS asks nothing and delivers quietly to Notification Center,
// where the user can keep or upgrade it. No permission prompt for a one-line notice.
import Foundation
import UserNotifications

enum Notifier {
    static func prepare() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.provisional, .alert, .sound]) { _, _ in }
    }

    /// First-time setup: the full prompt, so battery, link and drive alerts also show on the
    /// lock screen. Reports whether alerts are allowed.
    static func requestFull() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// The current permission: .authorized shows alerts, .provisional only delivers quietly
    /// (setup offers the full prompt then), .denied needs the Settings app.
    static func status() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    static func post(_ body: String, id: String) {
        let c = UNMutableNotificationContent()
        c.title = "HexHound"
        c.body = body
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }
}
