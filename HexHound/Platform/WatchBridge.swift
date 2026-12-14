// The iPhone end of the Apple Watch app (HexHoundWatch). The phone keeps doing all the
// work; this sends the watch what Home shows (WatchState, HexHoundKit/WatchLink.swift)
// and carries out what the watch asks for (start, stop, drive mode, push).
//
// Sending: live messages at most every 2 s while the watch app is open, otherwise the
// latest state as an application context (the watch reads it when its app opens) at
// most every 30 s; capture starting or stopping goes at once, and also refreshes the
// watch face complication. Not on a Mac (the viewer has no capture).
import Foundation
import HexHoundKit
@preconcurrency import WatchConnectivity

@MainActor
final class WatchBridge: NSObject {
    /// The current state, built by AppModel when a send is due.
    var state: (() -> WatchState)?
    /// Carries out a command from the watch.
    var onCommand: ((WatchCommand) async -> WatchReply)?
    /// Pairing, app installed or reachability changed (Settings shows it).
    var onChange: (() -> Void)?

    private var session: WCSession?
    private var last: WatchState?
    private var lastSentAt: Millis = 0
    private var lastContextAt: Millis = 0

    func activate() {
        guard session == nil, WCSession.isSupported() else { return }
        let s = WCSession.default
        s.delegate = self
        s.activate()
        session = s
    }

    private var ready: WCSession? {
        guard let s = session, s.activationState == .activated, s.isPaired, s.isWatchAppInstalled else { return nil }
        return s
    }

    enum Link: Equatable { case none, notInstalled, installed, open }

    /// For Settings: no watch, watch without the app, app installed, app open now.
    var link: Link {
        guard let s = session, s.activationState == .activated, s.isPaired else { return .none }
        if !s.isWatchAppInstalled { return .notInstalled }
        return s.isReachable ? .open : .installed
    }

    /// From the monitor tick (once a second while capturing) and whenever capture starts,
    /// stops or drive mode changes (`urgent`). An urgent send waits until the code that
    /// changed the flag has finished its turn, so the watch gets the whole new state (the
    /// status line, lights and counts set after the flag) and not a half-updated one.
    /// `face` also refreshes the watch face: only for capture starting or stopping, since
    /// watchOS allows about 50 of those a day.
    func send(urgent: Bool = false, face: Bool = false) {
        guard urgent else { sendNow(urgent: false, face: false); return }
        facePending = facePending || face
        guard !urgentScheduled else { return }
        urgentScheduled = true
        Task { @MainActor in
            self.urgentScheduled = false
            let f = self.facePending
            self.facePending = false
            self.sendNow(urgent: true, face: f)
        }
    }

    private var urgentScheduled = false
    private var facePending = false

    private func sendNow(urgent: Bool, face: Bool) {
        guard let s = ready, let st = state?() else { return }
        let now = nowMs()
        let changed = last.map { !$0.sameAs(st) } ?? true
        guard WatchSync.due(changed: changed, urgent: urgent, live: s.isReachable, sinceLastMs: now - lastSentAt,
                            capturing: st.capturing || st.connecting) else { return }
        var out = st
        out.sentAt = Date()
        let msg = out.encoded()
        last = out
        lastSentAt = now
        if s.isReachable { s.sendMessage(msg, replyHandler: nil, errorHandler: Self.resendOnError(Weak(self))) }
        if urgent || !s.isReachable || now - lastContextAt >= WatchSync.backgroundEveryMs {
            lastContextAt = now
            try? s.updateApplicationContext(msg)
        }
        if face, s.isComplicationEnabled, s.remainingComplicationUserInfoTransfers > 5 {
            s.transferCurrentComplicationUserInfo(msg)
        }
    }

    /// A live message that did not arrive (the watch app went to the background meanwhile,
    /// or the link hiccupped): forget what was "sent", so the next tick sends it again.
    /// Made outside the main actor: WatchConnectivity calls it on its own queue, and a
    /// main-actor closure called there stops the app (Swift 6).
    nonisolated private static func resendOnError(_ w: Weak) -> @Sendable (Error) -> Void {
        { _ in Task { @MainActor in w.bridge?.last = nil } }
    }

    private final class Weak: @unchecked Sendable {
        weak var bridge: WatchBridge?
        init(_ b: WatchBridge) { bridge = b }
    }

    private func changed() {
        onChange?()
        last = nil // a watch app that just opened gets the full state at once
        send(urgent: true)
    }

    private func handle(_ cmd: WatchCommand) async -> WatchReply {
        let r = await onCommand?(cmd) ?? WatchReply(ok: false, text: "")
        send(urgent: true)
        return r
    }
}

/// WCSession's reply handler is not Sendable; it is called exactly once, from the main actor.
private struct ReplyBox: @unchecked Sendable { let reply: ([String: Any]) -> Void }

extension WatchBridge: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in self.changed() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    /// Switching to another watch: activate again for the new one.
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.changed() }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in self.changed() }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        let box = ReplyBox(reply: replyHandler)
        guard let cmd = WatchCommand.from(message) else { box.reply(WatchReply(ok: false, text: "?").message); return }
        Task { @MainActor in box.reply(await self.handle(cmd).message) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let cmd = WatchCommand.from(message) else { return }
        Task { @MainActor in _ = await self.handle(cmd) }
    }
}
