// The companion link as the protocol code sees it: send one frame, hear every frame.
// The JS passes a transport with onFrame/offFrame/send; the iOS app's BLE transport
// (HexHound/Platform/BLETransport.swift) conforms to FrameLink, and the tests use a
// fake. Everything runs on the main actor, like the single JS event loop it replaces,
// so frame listeners and the state they touch never race.
import Foundation

@MainActor
public protocol FrameLink: AnyObject {
    /// Writes one whole companion frame (one BLE write). Writes are serialised by the
    /// transport; each caller still sees its own write's outcome.
    func send(_ frame: Bytes) async throws
    /// Registers a listener for every incoming frame (one BLE notification each).
    @discardableResult func addFrameListener(_ cb: @escaping @MainActor (Bytes) -> Void) -> ListenerToken
    func removeFrameListener(_ token: ListenerToken)
    /// Whether the link is up right now.
    var isUp: Bool { get }
}

public struct ListenerToken: Hashable, Sendable {
    public let id: UInt64
    public init(_ id: UInt64) { self.id = id }
}

/// What a reply judge decides about one frame (companionsign.js exchange()).
public enum Verdict<T> {
    case ignore
    case value(T)
    case failure(Error)
}

public struct TimeoutError: Error, CustomStringConvertible {
    public let message: String
    public init(_ m: String) { message = m }
    public var description: String { message }
}

public struct LinkError: Error, CustomStringConvertible {
    public let message: String
    public init(_ m: String) { message = m }
    public var description: String { message }
}

@MainActor
public enum Exchange {
    /// Sends `frame` and settles on the first frame `judge` recognises, or fails with
    /// `onTimeout()` after `timeoutMs`. The listener is removed on every exit path.
    /// This one helper replaces the many hand-written Promise+onFrame+setTimeout blocks
    /// of the JS (requestSelfInfo, getContact, writeContact, companionReply, ...).
    public static func run<T: Sendable>(
        _ link: FrameLink, _ frame: Bytes, timeoutMs: Double,
        judge: @escaping @MainActor (Bytes) -> Verdict<T>,
        onTimeout: @escaping @MainActor () -> Error
    ) async throws -> T {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, Error>) in
            let op = Pending(cont)
            // `op` is held strongly by the listener and the timer on purpose: they are the
            // only owners once the write is done. finish() removes the listener and cancels
            // the timer, which ends the cycle.
            op.token = link.addFrameListener { b in
                switch judge(b) {
                case .ignore: return
                case .value(let v): op.finish(.success(v), link)
                case .failure(let e): op.finish(.failure(e), link)
                }
            }
            op.timer = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(timeoutMs * 1_000_000))
                if !Task.isCancelled { op.finish(.failure(onTimeout()), link) }
            }
            Task { @MainActor in
                do { try await link.send(frame) } catch { op.finish(.failure(error), link) }
            }
        }
    }

    /// One in-flight exchange; settles exactly once and cleans up after itself.
    @MainActor
    final class Pending<T: Sendable> {
        private var cont: CheckedContinuation<T, Error>?
        var token: ListenerToken?
        var timer: Task<Void, Never>?
        init(_ c: CheckedContinuation<T, Error>) { cont = c }
        func finish(_ r: Result<T, Error>, _ link: FrameLink) {
            guard let c = cont else { return }
            cont = nil
            timer?.cancel()
            if let t = token { link.removeFrameListener(t) }
            c.resume(with: r)
        }
    }

    /// Like run, but resolves nil on timeout or a failed write instead of throwing
    /// (app.js companionReply / sendAndReadTag / getContact semantics).
    public static func reply<T: Sendable>(
        _ link: FrameLink?, _ frame: Bytes, timeoutMs: Double,
        judge: @escaping @MainActor (Bytes) -> T?
    ) async -> T? {
        guard let link else { return nil }
        return try? await run(link, frame, timeoutMs: timeoutMs, judge: { b in
            if let v = judge(b) { return .value(v) }
            return .ignore
        }, onTimeout: { TimeoutError("timeout") })
    }

    /// The first frame whose code is in `codes` (companionReply in app.js).
    public static func replyCode(_ link: FrameLink?, _ frame: Bytes, codes: [UInt8], timeoutMs: Double = 4000) async -> Bytes? {
        await reply(link, frame, timeoutMs: timeoutMs) { b in
            guard let c = b.first, codes.contains(c) else { return nil }
            return b
        }
    }
}

/// Main-actor sleep in milliseconds.
public func sleepMs(_ ms: Double) async {
    try? await Task.sleep(nanoseconds: UInt64(max(0, ms) * 1_000_000))
}
