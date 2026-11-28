// CoreScope account for the app — Swift port of src/account.js: discovery (the
// gate), device-token login, the linked-companions cache, companion auto-linking and the
// "hold until linked" flag. The HTTP contract is CoreScope's
// docs/specs/2026-10-08-companion-linking-design.md (user management, sub-project F).
//
// Everything is keyed on ONE origin, config.corescopeUrl. A token or remembered flag
// stored for any other origin is ignored: corescopeUrl can change and a token means
// nothing to another server.
//
// The token never leaves this class except in the Authorization header: not logged, not
// returned by any getter, not rendered. The app stores it through a Keychain-backed
// KeyValueStore.
import Foundation

public enum RetryWhat: String, Sendable { case discover, link }

public enum LinkStatus: String, Sendable { case idle, working, linked, waiting, unsupported, failed }

/// What link() resolves to: the link status, or loggedOut / skipped.
public enum LinkOutcome: String, Sendable {
    case idle, working, linked, waiting, unsupported, failed, loggedOut = "logged-out", skipped
    init(_ s: LinkStatus) { self = LinkOutcome(rawValue: s.rawValue)! }
}

public struct LinkedCompanion: Equatable, Sendable {
    public var pubkey: String
    public var name: String
    public init(pubkey: String, name: String) { self.pubkey = pubkey; self.name = name }
}

public struct LinkState: Equatable, Sendable {
    public var pubkey: String
    public var name: String
    public var status: LinkStatus
    public var reason: String
    public init(pubkey: String = "", name: String = "", status: LinkStatus = .idle, reason: String = "") {
        self.pubkey = pubkey; self.name = name; self.status = status; self.reason = reason
    }
}

public struct DiscoverResult: Equatable, Sendable {
    public let enabled: Bool
    public let requireLinked: Bool
    public let reason: String
}

/// The companion firmware cannot sign at all. CompanionSign's SignUnsupportedError
/// conforms to this (declared in the app layer), so this file needs no compile-time
/// dependency on CompanionSign.swift.
public protocol AccountSignUnsupported: Error {}

/// A failure that says nothing about the companion or the account (BLE drop mid-sign).
/// The link flow parks it as 'waiting' and retries instead of reporting "Linking failed".
public struct TransientError: Error, CustomStringConvertible, Equatable {
    public let message: String
    public init(_ m: String) { message = m }
    public var description: String { message }
}

public enum AccountSupport {
    /// What the companion signs: "corescope-link:" + host + ":" + challenge, UTF-8.
    public static func linkMessage(host: String, challenge: String) -> Bytes {
        Array(("corescope-link:" + host + ":" + challenge).utf8)
    }

    /// The label CoreScope shows under Devices. The JS derives it from the user agent; the
    /// native iOS app has no browser, so it names itself.
    public static func deviceName() -> String { "iOS · HexHound" }

    public static func transientError(_ message: String) -> Error { TransientError(message) }

    /// With the BLE link down, or dropped and back while signing (the transport reconnects
    /// in ~1.5 s, a sign step times out after 4 s), the error says nothing about the
    /// firmware: it becomes transient so the link is retried.
    public static func signFailure(_ err: Error, linkUp: Bool, linkChanged: Bool) -> Error {
        if !linkUp || linkChanged { return TransientError("the companion link dropped while signing (" + errText(err) + ")") }
        return err
    }

    public static func errText(_ e: Error) -> String {
        if let d = e as? CustomStringConvertible { return d.description }
        return e.localizedDescription
    }
}

@MainActor
public final class Account {
    public static let tokenKey = "hexhound.cs-token"
    public static let requireKey = "hexhound.cs-require-linked"
    public static let discoverTimeoutMs: Millis = 5000
    public static let requestTimeoutMs: Millis = 10000
    /// How long a FRESH link keeps the queue held. With requireLinkedCompanion, CoreScope's
    /// ingestor re-reads its linked list on a miss at most once per 5 s and drops what
    /// arrives in between — after the broker acked it.
    public static let linkSettleMs: Millis = 6000
    /// Retry delays for an unanswered discovery or a 'waiting' link, the last repeating.
    public static let retryDelaysMs: [Millis] = [30000, 60000, 120000, 300000, 600000]

    /// Instance-overridable for tests.
    public var retryDelaysMs: [Millis] = Account.retryDelaysMs
    public var linkSettleMs: Millis = Account.linkSettleMs

    final class Session {
        let origin: String
        let token: String
        let displayName: String
        var companions: [LinkedCompanion]
        init(origin: String, token: String, displayName: String, companions: [LinkedCompanion]) {
            self.origin = origin; self.token = token; self.displayName = displayName; self.companions = companions
        }
    }

    struct Retry { var timer: Task<Void, Never>?; var n = 0 }

    private let baseUrl: String
    private let host: String
    private let http: HTTPClient
    private let storage: KeyValueStore
    private let now: () -> Millis
    private let log: LogFn
    private let onChange: () -> Void
    private let onRetry: (RetryWhat) -> Void

    private var st = (enabled: false, discovered: false, requireLinked: false)
    private var session: Session?
    private var linkSt = LinkState()
    private var blocked = Set<String>()       // definite link failures on this connection
    private var inFlight: (pubkey: String, task: Task<LinkOutcome, Never>)?
    private var settling: [String: Millis] = [:]
    private var settleTimers: [Task<Void, Never>] = []
    private var retries: [RetryWhat: Retry] = [.discover: Retry(), .link: Retry()]

    public init(baseUrl: String, http: HTTPClient, storage: KeyValueStore, now: @escaping () -> Millis = nowMs,
                log: @escaping LogFn = { _, _ in }, onChange: @escaping () -> Void = {}, onRetry: @escaping (RetryWhat) -> Void = { _ in }) {
        self.baseUrl = baseUrl
        self.host = URLParts(baseUrl)?.hostWithPort ?? ""
        self.http = http
        self.storage = storage
        self.now = now
        self.log = log
        self.onChange = onChange
        self.onRetry = onRetry
        st.requireLinked = Account.loadRequireLinked(storage, baseUrl)
        session = Account.loadSession(storage, baseUrl)
    }

    // MARK: storage

    /// String(x || '')
    static func orEmpty(_ v: JSONValue?) -> String { v.flatMap { $0.truthy ? $0.jsString : nil } ?? "" }

    static func normCompanions(_ v: JSONValue?) -> [LinkedCompanion] {
        (v?.array ?? []).compactMap { c in
            guard let pk = c["pubkey"]?.string, !pk.isEmpty else { return nil }
            return LinkedCompanion(pubkey: pk.lowercased(), name: Account.orEmpty(c["name"]))
        }
    }

    /// The session stored for `origin`, or nil. A session for another origin is dropped on sight.
    static func loadSession(_ storage: KeyValueStore, _ origin: String) -> Session? {
        guard let s = storage.getItem(tokenKey), !s.isEmpty, let rec = try? JSONValue.parse(s), rec != .null else { return nil }
        guard rec["origin"]?.string == origin, let token = rec["token"]?.string, !token.isEmpty else {
            storage.removeItem(tokenKey)
            return nil
        }
        return Session(origin: origin, token: token,
                       displayName: Account.orEmpty(rec["displayName"]),
                       companions: normCompanions(rec["companions"]))
    }

    static func saveSession(_ storage: KeyValueStore, _ s: Session) {
        let comps = JSONValue.array(s.companions.map { .object(JSONObject([("pubkey", .string($0.pubkey)), ("name", .string($0.name))])) })
        let v = JSONValue.object(JSONObject([("origin", .string(s.origin)), ("token", .string(s.token)),
                                             ("displayName", .string(s.displayName)), ("companions", comps)]))
        storage.setItem(tokenKey, v.stringify())
    }

    /// The hold flag as THIS origin last answered it; false when it never answered.
    static func loadRequireLinked(_ storage: KeyValueStore, _ origin: String) -> Bool {
        guard let s = storage.getItem(requireKey), let rec = try? JSONValue.parse(s) else { return false }
        return rec["origin"]?.string == origin && rec["value"] == .bool(true)
    }

    static func saveRequireLinked(_ storage: KeyValueStore, _ origin: String, _ value: Bool) {
        storage.setItem(requireKey, JSONValue.object(JSONObject([("origin", .string(origin)), ("value", .bool(value))])).stringify())
    }

    // MARK: getters

    public var enabled: Bool { st.enabled }
    public var discovered: Bool { st.discovered }
    public var requireLinked: Bool { st.requireLinked }
    public var loggedIn: Bool { session != nil }
    public var displayName: String { session?.displayName ?? "" }
    public var companions: [LinkedCompanion] { session?.companions ?? [] }
    public var linkState: LinkState { linkSt }

    // MARK: timers

    private func scheduleRetry(_ what: RetryWhat) {
        var r = retries[what]!
        if r.timer != nil { return }
        let ms = retryDelaysMs[Swift.min(r.n, retryDelaysMs.count - 1)]
        r.n += 1
        r.timer = Task { @MainActor [weak self] in
            await sleepMs(ms)
            guard !Task.isCancelled, let self else { return }
            self.retries[what]?.timer = nil
            self.onRetry(what)
        }
        retries[what] = r
    }

    private func stopRetry(_ what: RetryWhat) {
        retries[what]?.timer?.cancel()
        retries[what] = Retry()
    }

    /// Cancels every pending retry and settle timer (the app calls it when it drops the account).
    public func cancelTimers() {
        stopRetry(.discover)
        stopRetry(.link)
        for t in settleTimers { t.cancel() }
        settleTimers.removeAll()
    }

    private func changed() { onChange() }

    // MARK: link state

    public func isLinked(_ pubkey: String) -> Bool {
        let pk = pubkey.lowercased()
        guard !pk.isEmpty, let s = session else { return false }
        return s.companions.contains { $0.pubkey == pk }
    }

    /// CoreScope drops data from unlinked companions, so it is not sent. Off (the default)
    /// means publishing never waits on the account.
    public func shouldHold(_ pubkey: String) -> Bool {
        if !st.requireLinked { return false }
        if !isLinked(pubkey) { return true }
        guard let until = settling[pubkey.lowercased()] else { return false }
        return now() < until
    }

    /// A freshly linked companion stays held for linkSettleMs, then onChange lets the queue drain.
    private func settle(_ pubkey: String) {
        settling[pubkey] = now() + linkSettleMs
        let ms = linkSettleMs
        settleTimers.append(Task { @MainActor [weak self] in
            await sleepMs(ms)
            guard !Task.isCancelled, let self else { return }
            self.settling[pubkey] = nil
            self.changed()
        })
    }

    // MARK: HTTP

    struct CallResult { let status: Int; let json: JSONValue?; let headers: HTTPResponse }

    /// One API request. No answer at all throws NetworkError; every HTTP answer resolves.
    /// A 401 on a call that carried the token ends the session here, once, for every caller.
    private func call(_ method: String, _ path: String, _ body: JSONObject? = nil, auth: Bool = true) async throws -> CallResult {
        var headers: [String: String] = [:]
        if body != nil { headers["Content-Type"] = "application/json" }
        let sent = auth ? session : nil
        if let s = sent { headers["Authorization"] = "Bearer " + s.token }
        let r: HTTPResponse
        do {
            r = try await http.send(method: method, url: baseUrl + path, headers: headers,
                                    body: body.map { Data(JSONValue.object($0).stringify().utf8) },
                                    timeout: Account.requestTimeoutMs / 1000)
        } catch let e as NetworkError {
            throw e
        } catch {
            throw NetworkError(AccountSupport.errText(error))
        }
        if r.status == 401, let s = sent, session === s {
            endSession("CoreScope answered 401 (token expired or revoked)")
        }
        return CallResult(status: r.status, json: r.json, headers: r)
    }

    private func serverError(_ res: CallResult) -> String { res.json?["error"]?.string ?? "" }

    private func endSession(_ why: String) {
        session = nil
        storage.removeItem(Account.tokenKey)
        linkSt = LinkState()
        log("account: logged out — " + why, why == "by you" ? .st : .no)
        changed()
    }

    // MARK: discovery

    /// Fetches /api/config/client once. Only userManagement.enabled === true with
    /// companionLinking === true turns the feature on; every other outcome is off with one
    /// log line saying why. Any parsed answer refreshes the hold flag; none keeps the last.
    @discardableResult
    public func discover() async -> DiscoverResult {
        var json: JSONValue?
        var reason = ""
        do {
            let r = try await http.send(method: "GET", url: baseUrl + "/api/config/client", headers: [:], body: nil,
                                        timeout: Account.discoverTimeoutMs / 1000)
            if r.status != 200 { reason = "answered HTTP " + String(r.status) }
            else if let j = r.json { json = j }
            else { reason = "answered something that is not JSON" }
        } catch {
            reason = "is unreachable (" + AccountSupport.errText(error) + "); if CoreScope runs on another origin than this app, its corsAllowedOrigins must list this origin"
        }
        st.discovered = reason.isEmpty
        if reason.isEmpty {
            st.requireLinked = json?["clientRxRequireLinkedCompanion"] == .bool(true)
            Account.saveRequireLinked(storage, baseUrl, st.requireLinked)
            let um = json?["userManagement"]
            if um?.object == nil { reason = "has no userManagement block (older CoreScope, or user management off)" }
            else if um?["enabled"] != .bool(true) { reason = "has userManagement.enabled off" }
            // A CoreScope with accounts but without companion linking answers the
            // device-token POST with its SPA page: a login there could only fail.
            else if um?["companionLinking"] != .bool(true) { reason = "has user management but no companion linking (CoreScope older than companion linking)" }
        }
        st.enabled = reason.isEmpty
        if st.discovered { stopRetry(.discover) } else { scheduleRetry(.discover) }
        if st.enabled {
            log("account: " + baseUrl + " has user management — CoreScope login available"
                + (st.requireLinked ? "; it only accepts data from linked companions" : ""), .ok)
        } else {
            log("account: off — " + baseUrl + " " + reason
                + (st.requireLinked ? "; uploads from unlinked companions stay held (last known setting)" : ""), .st)
        }
        changed()
        return DiscoverResult(enabled: st.enabled, requireLinked: st.requireLinked, reason: reason)
    }

    // MARK: companions, login, logout

    /// Replaces the linked cache with the server's list. Throws NetworkError when
    /// CoreScope cannot be reached; the cache is then left as it was.
    @discardableResult
    public func refreshCompanions() async throws -> [LinkedCompanion] {
        guard session != nil else { return [] }
        let res = try await call("GET", "/api/account/companions")
        guard let s = session else { return [] }
        guard res.status == 200, res.json?.array != nil else { return s.companions }
        s.companions = Account.normCompanions(res.json)
        Account.saveSession(storage, s)
        changed()
        return s.companions
    }

    /// Exchanges email + password for a device token. The password is sent once and
    /// never stored. Never throws.
    public func login(email: String, password: String, deviceName: String) async -> (ok: Bool, message: String) {
        let res: CallResult
        do {
            res = try await call("POST", "/api/auth/device-token", JSONObject([
                ("email", .string(email.trimmingCharacters(in: .whitespacesAndNewlines))),
                ("password", .string(password)),
                ("deviceName", .string(deviceName)),
            ]), auth: false)
        } catch {
            return (false, "CoreScope is unreachable (" + AccountSupport.errText(error) + ")")
        }
        if res.status == 200, let token = res.json?["token"]?.string, !token.isEmpty {
            let user = res.json?["user"]
            let dn = Account.orEmpty(user?["displayName"])
            let s = Session(origin: baseUrl, token: token, displayName: dn, companions: [])
            session = s
            Account.saveSession(storage, s)
            log("account: logged in as " + (dn.isEmpty ? "(no display name)" : dn), .ok)
            changed()
            do { try await refreshCompanions() } catch {
                log("account: companions list not loaded yet (" + AccountSupport.errText(error) + ")", .no)
            }
            return (true, "")
        }
        if res.status == 429 {
            let after = Account.jsNumber(res.headers.header("Retry-After"))
            return (false, after.isFinite && after > 0 ? "Try again in " + JSONValue.formatNumber(after) + " s." : "Too many attempts. Try again later.")
        }
        let se = serverError(res)
        return (false, se.isEmpty ? "Login failed (HTTP " + String(res.status) + ")" : se)
    }

    /// Number(x) for a header value: absent/blank → 0, unparsable → NaN.
    static func jsNumber(_ s: String?) -> Double {
        let t = (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return 0 }
        return Double(t) ?? .nan
    }

    /// Revokes the token on the server without waiting for the answer, then forgets it.
    public func logout() {
        guard session != nil else { return }
        // The request is built with the token BEFORE the session is cleared below.
        let headers = ["Authorization": "Bearer " + session!.token]
        let http = self.http, url = baseUrl + "/api/auth/logout"
        Task { _ = try? await http.send(method: "POST", url: url, headers: headers, body: nil, timeout: Account.requestTimeoutMs / 1000) }
        endSession("by you")
    }

    // MARK: linking

    @discardableResult
    private func setLink(_ pubkey: String, _ name: String, _ status: LinkStatus, _ reason: String = "") -> LinkOutcome {
        linkSt = LinkState(pubkey: pubkey, name: name, status: status, reason: reason)
        changed()
        return LinkOutcome(status)
    }

    private func label(_ pubkey: String, _ name: String) -> String { name.isEmpty ? String(pubkey.prefix(12)) + "…" : name }

    /// A DEFINITE failure: shown with Retry, not repeated automatically on this connection.
    private func fail(_ pubkey: String, _ name: String, _ reason: String) -> LinkOutcome {
        blocked.insert(pubkey)
        log("account: linking " + label(pubkey, name) + " failed — " + reason, .no)
        return setLink(pubkey, name, .failed, reason)
    }

    /// A failure that says nothing about the companion: retried later.
    private func wait(_ pubkey: String, _ name: String, _ reason: String) -> LinkOutcome {
        log("account: linking " + label(pubkey, name) + " waits — " + reason + "; retrying on the next connect or when the network returns", .no)
        return setLink(pubkey, name, .waiting, reason)
    }

    private func runLink(_ pubkey: String, _ name: String, _ sign: @escaping @MainActor (Bytes, String) async throws -> Bytes, _ force: Bool) async -> LinkOutcome {
        if !st.enabled || session == nil || pubkey.isEmpty { return .skipped }
        if force { blocked.remove(pubkey) }
        if blocked.contains(pubkey) { return LinkOutcome(linkSt.status) }
        if isLinked(pubkey) { return setLink(pubkey, name, .linked) }
        setLink(pubkey, name, .working)
        do {
            try await refreshCompanions()
            if session == nil { return .loggedOut }
            if isLinked(pubkey) { return setLink(pubkey, name, .linked) }
            var attempt = 1
            while true {
                let ch = try await call("POST", "/api/account/companions/challenge", JSONObject([("pubkey", .string(pubkey))]))
                if session == nil { return .loggedOut }
                if ch.status == 429 { return wait(pubkey, name, "CoreScope is rate limiting (HTTP 429)") }
                guard ch.status == 200, let challenge = ch.json?["challenge"]?.string, !challenge.isEmpty else {
                    let se = serverError(ch)
                    return fail(pubkey, name, "no challenge: " + (se.isEmpty ? "HTTP " + String(ch.status) : se))
                }
                // Sign the host the server says it verifies against (its publicBaseUrl);
                // corescopeUrl's host only when the answer names none.
                let h = ch.json?["host"]?.string ?? ""
                let signHost = h.isEmpty ? host : h
                let signature: Bytes
                do {
                    signature = try await sign(AccountSupport.linkMessage(host: signHost, challenge: challenge), pubkey)
                } catch let e as AccountSignUnsupported {
                    blocked.insert(pubkey)
                    log("account: " + label(pubkey, name) + " cannot sign (" + AccountSupport.errText(e) + ") — update its firmware to link it", .no)
                    return setLink(pubkey, name, .unsupported)
                } catch let e as TransientError {
                    return wait(pubkey, name, e.message)
                } catch {
                    return fail(pubkey, name, "signing failed: " + AccountSupport.errText(error))
                }
                let res = try await call("POST", "/api/account/companions", JSONObject([
                    ("pubkey", .string(pubkey)), ("challenge", .string(challenge)),
                    ("signature", .string(Hex.encode(signature))), ("name", .string(name)),
                ]))
                guard let s = session else { return .loggedOut }
                if res.status == 200 {
                    if !isLinked(pubkey) {
                        let n = res.json?["name"].flatMap { $0.truthy ? $0.jsString : nil } ?? name
                        s.companions.append(LinkedCompanion(pubkey: pubkey, name: n))
                    }
                    Account.saveSession(storage, s)
                    settle(pubkey)
                    log("account: linked " + label(pubkey, name) + " to " + (s.displayName.isEmpty ? "this account" : s.displayName), .ok)
                    return setLink(pubkey, name, .linked)
                }
                if res.status == 429 { return wait(pubkey, name, "CoreScope is rate limiting (HTTP 429)") }
                if res.status == 410 && attempt == 1 {
                    log("account: challenge expired or already used (410) — one retry with a new challenge", .st)
                    attempt += 1
                    continue
                }
                if res.status == 400 {
                    // The server verifies against the host of its publicBaseUrl; a
                    // corescopeUrl on another host makes every signature "bad".
                    log("account: the signed message was bound to host " + host + "; it must equal the host of CoreScope's userManagement.publicBaseUrl", .no)
                    let se = serverError(res)
                    return fail(pubkey, name, "CoreScope rejected the signature (" + (se.isEmpty ? "HTTP 400" : se) + ")")
                }
                if res.status == 410 { return fail(pubkey, name, "the challenge expired twice (HTTP 410)") }
                let se = serverError(res)
                return fail(pubkey, name, se.isEmpty ? "HTTP " + String(res.status) : se)
            }
        } catch let e as NetworkError {
            return wait(pubkey, name, "CoreScope unreachable (" + e.message + ")")
        } catch {
            return fail(pubkey, name, AccountSupport.errText(error))
        }
    }

    /// The auto-link flow for the connected companion, one attempt at a time: a caller for
    /// the SAME companion joins the running attempt; one for another companion waits for it
    /// and then runs its own (the radio signs one challenge at a time). `force` is Retry.
    @discardableResult
    public func link(pubkey: String, name: String, sign: @escaping @MainActor (Bytes, String) async throws -> Bytes, force: Bool = false) async -> LinkOutcome {
        let pk = pubkey.lowercased()
        if let f = inFlight {
            if f.pubkey == pk { return await f.task.value }
            _ = await f.task.value
            return await link(pubkey: pubkey, name: name, sign: sign, force: force)
        }
        let task = Task { @MainActor [weak self] () -> LinkOutcome in
            guard let self else { return .skipped }
            let status = await self.runLink(pk, name, sign, force)
            if status == .waiting { self.scheduleRetry(.link) } else { self.stopRetry(.link) }
            self.inFlight = nil
            return status
        }
        inFlight = (pk, task)
        return await task.value
    }

    /// A user connected a companion: definite failures of the previous connection no longer apply.
    public func newConnection() {
        blocked.removeAll()
        linkSt = LinkState()
        changed()
    }
}
