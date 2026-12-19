// Waiting for a closing sheet of the map. The next sheet must not come up while one is still
// leaving: UIKit crashed on that, or SwiftUI dropped the new one without a word.
import UIKit

@MainActor
enum MapSheets {
    /// Returns once the sheet just closed has gone: after its usual time, and on a busy phone
    /// when it has really left (never longer than about two seconds more).
    static func gone() async {
        try? await Task.sleep(nanoseconds: 450_000_000)
        for _ in 0..<40 {
            guard isUp, !Task.isCancelled else { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private static var isUp: Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .contains { $0.rootViewController?.presentedViewController != nil }
    }
}
