// A scripted companion for protocol tests: records every frame sent and answers with
// whatever `onSend` returns, delivered asynchronously after the write (as BLE does).
@testable import HexHoundKit

@MainActor
final class FakeLink: FrameLink {
    var sent: [Bytes] = []
    var onSend: (Bytes) -> [Bytes] = { _ in [] }
    var failWrites = false
    var isUp = true
    private var listeners: [UInt64: @MainActor (Bytes) -> Void] = [:]
    private var next: UInt64 = 0

    init(onSend: @escaping (Bytes) -> [Bytes] = { _ in [] }) { self.onSend = onSend }

    func send(_ frame: Bytes) async throws {
        if failWrites { throw LinkError("GATT write failed") }
        sent.append(frame)
        let replies = onSend(frame)
        Task { @MainActor in
            await Task.yield()
            for r in replies { self.deliver(r) }
        }
    }

    /// Pushes one frame to every listener, like a BLE notification.
    func deliver(_ frame: Bytes) {
        for l in Array(listeners.values) { l(frame) }
    }

    @discardableResult
    func addFrameListener(_ cb: @escaping @MainActor (Bytes) -> Void) -> ListenerToken {
        next += 1
        listeners[next] = cb
        return ListenerToken(next)
    }

    func removeFrameListener(_ token: ListenerToken) { listeners[token.id] = nil }

    var listenerCount: Int { listeners.count }
}
