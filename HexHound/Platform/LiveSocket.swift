// The WebSocket to CoreScope's live feed (/ws). It is open only while someone looks: the
// Map tab on screen, the app in front and "Live packets" switched on; CoverageLayer starts
// and stops it. The feed is every packet of the whole network, so it costs data while open.
// Lost connections are retried after 3 s (then 6, 12, up to 30); a feed silent for 60 s is
// treated as lost (CoreScope sends a heartbeat in between).
import Foundation

@MainActor
final class LiveSocket {
    private var task: URLSessionWebSocketTask?
    private var url: URL?
    private var retryMs: Double = 3000
    private var watchdog: Task<Void, Never>?
    private var reconnect: Task<Void, Never>?
    private var lastMessage = Date()
    private(set) var connected = false
    /// Each text message as it arrives.
    var onMessage: ((String) -> Void)?

    var isRunning: Bool { url != nil }

    func start(_ u: URL) {
        guard url != u else { return }
        stop()
        url = u
        open()
    }

    func stop() {
        url = nil
        reconnect?.cancel(); reconnect = nil
        watchdog?.cancel(); watchdog = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        connected = false
    }

    private func open() {
        guard let url else { return }
        let t = URLSession.shared.webSocketTask(with: url)
        task = t
        lastMessage = Date()
        t.resume()
        receive(t)
        watchdog?.cancel()
        watchdog = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self, !Task.isCancelled, self.task === t else { return }
                if Date().timeIntervalSince(self.lastMessage) > 60 { self.lost(t); return }
            }
        }
    }

    private func receive(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            Task { @MainActor in
                guard let self, self.task === t else { return }
                switch result {
                case .success(let m):
                    self.connected = true
                    self.retryMs = 3000
                    self.lastMessage = Date()
                    if case .string(let s) = m { self.onMessage?(s) }
                    else if case .data(let d) = m, let s = String(data: d, encoding: .utf8) { self.onMessage?(s) }
                    self.receive(t)
                case .failure:
                    self.lost(t)
                }
            }
        }
    }

    private func lost(_ t: URLSessionWebSocketTask) {
        guard task === t else { return }
        t.cancel(with: .goingAway, reason: nil)
        task = nil
        connected = false
        let wait = retryMs
        retryMs = min(30_000, retryMs * 2)
        reconnect?.cancel()
        reconnect = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000))
            guard let self, !Task.isCancelled, self.url != nil else { return }
            self.open()
        }
    }
}
