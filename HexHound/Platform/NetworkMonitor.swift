// The `online` event of the web app: NWPathMonitor reports when a usable network comes
// back (a cellular↔Wi-Fi handoff, leaving a garage), which is the moment a config fetch
// that failed at startup can succeed and a held backlog can go out.
import Foundation
import Network

@MainActor
final class NetworkMonitor {
    static let shared = NetworkMonitor()
    var onOnline: (() -> Void)?
    private let monitor = NWPathMonitor()
    private var wasSatisfied: Bool?

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            let ok = path.status == .satisfied
            Task { @MainActor in self?.update(ok) }
        }
        monitor.start(queue: DispatchQueue(label: "hexhound.network"))
    }

    private func update(_ ok: Bool) {
        defer { wasSatisfied = ok }
        if ok && wasSatisfied == false { onOnline?() }
    }
}
