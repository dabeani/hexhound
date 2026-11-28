// Share/mail the debug log as a real .txt attachment (src/sharelog.js 'native' path):
// the system share sheet offers Mail, Messages, Files, AirDrop and every chat app.
import SwiftUI
import UIKit

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

/// Writes the log to a temporary file named like the Android one and returns its URL.
func writeShareFile(_ text: String, filename: String = "hexhound-debug.txt") throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
    try Data(text.utf8).write(to: url, options: .atomic)
    return url
}

/// A share item that also sets the mail subject.
final class LogShareItem: NSObject, UIActivityItemSource {
    let url: URL
    init(url: URL) { self.url = url }
    func activityViewControllerPlaceholderItem(_ c: UIActivityViewController) -> Any { url }
    func activityViewController(_ c: UIActivityViewController, itemForActivityType t: UIActivity.ActivityType?) -> Any? { url }
    func activityViewController(_ c: UIActivityViewController, subjectForActivityType t: UIActivity.ActivityType?) -> String {
        "HexHound debug log"
    }
}
