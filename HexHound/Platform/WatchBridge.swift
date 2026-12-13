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
    /// stops or drive mode changes (`urgent`).
    func send(urgent: Bool = false) {
        guard let s = ready, let st = state?() else { return }
        let now = nowMs()
        let changed = last.map { !$0.sameAs(st) } ?? true
        guard WatchSync.due(changed: changed, urgent: urgent, live: s.isReachable, sinceLastMs: now - lastSentAt) else { return }
        var out = st
        out.sentAt = Date()
        let msg = out.encoded()
        last = out
        lastSentAt = now
        if s.isReachable { s.sendMessage(msg, replyHandler: nil, errorHandler: nil) }
        if urgent || !s.isReachable || now - lastContextAt >= WatchSync.backgroundEveryMs {
            lastContextAt = now
            try? s.updateApplicationContext(msg)
        }
        // The complication budget is about 50 a day: only for capture starting or stopping.
        if urgent, s.isComplicationEnabled, s.remainingComplicationUserInfoTransfers > 5 {
            s.transferCurrentComplicationUserInfo(msg)
        }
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
