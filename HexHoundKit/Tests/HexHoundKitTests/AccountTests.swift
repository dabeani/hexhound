// Account flows (Account.swift, port of src/account.js) against a scripted CoreScope.
import Testing
import Foundation
@testable import HexHoundKit

struct FakeSignUnsupported: AccountSignUnsupported, CustomStringConvertible {
    var description: String { "the companion firmware does not support signing" }
}

@MainActor
@Suite("account")
struct AccountTests {
    static let base = "https://cs.example"
    static let pk = String(repeating: "ab", count: 32)
    static let um = #"{"userManagement":{"enabled":true,"companionLinking":true},"clientRxRequireLinkedCompanion":true}"#

    final class Box { var logs: [(String, LogLevel)] = []; var changes = 0; var retries: [RetryWhat] = [] }

    func make(_ http: FakeHTTP, _ store: MemoryStore = MemoryStore(), now: @escaping () -> Millis = nowMs) -> (Account, Box) {
        let box = Box()
        let a = Account(baseUrl: Self.base, http: http, storage: store, now: now,
                        log: { m, l in box.logs.append((m, l)) }, onChange: { box.changes += 1 }, onRetry: { box.retries.append($0) })
        a.retryDelaysMs = [20, 40]
        a.linkSettleMs = 30
        return (a, box)
    }

    func loggedInStore(companions: String = "[]") -> MemoryStore {
        MemoryStore([Account.tokenKey: #"{"origin":"https://cs.example","token":"T0K","displayName":"Bernd","companions":\#(companions)}"#])
    }

    let okSign: @MainActor (Bytes, String) async throws -> Bytes = { _, _ in Bytes(repeating: 7, count: 64) }

    // MARK: discover

    @Test func discoverEnablesOnlyWithLinking() async {
        let cases: [(FakeHTTP.Answer, Bool, String)] = [
            (.json(200, Self.um), true, ""),
            (.json(200, #"{}"#), false, "has no userManagement block (older CoreScope, or user management off)"),
            (.json(200, #"{"userManagement":{"enabled":false}}"#), false, "has userManagement.enabled off"),
            (.json(200, #"{"userManagement":{"enabled":true}}"#), false, "has user management but no companion linking (CoreScope older than companion linking)"),
            (.json(500, "x"), false, "answered HTTP 500"),
            (.json(200, "<html>"), false, "answered something that is not JSON"),
        ]
        for (answer, enabled, reason) in cases {
            let http = FakeHTTP()
            http.on("GET", Self.base + "/api/config/client", answer)
            let (a, _) = make(http)
            let r = await a.discover()
            #expect(r.enabled == enabled)
            #expect(r.reason == reason)
            // Only a parsed answer counts as discovered (JS: st.discovered = !reason, before
            // the userManagement checks); HTTP errors and non-JSON are retried.
            #expect(a.discovered == !(reason.hasPrefix("answered")))
            a.cancelTimers()
        }
    }

    @Test func discoverUnreachableSchedulesRetryAndKeepsHoldFlag() async throws {
        let http = FakeHTTP()
        http.on("GET", Self.base + "/api/config/client", .network("offline"))
        let store = MemoryStore([Account.requireKey: #"{"origin":"https://cs.example","value":true}"#])
        let (a, box) = make(http, store)
        let r = await a.discover()
        #expect(!r.enabled && !a.discovered)
        #expect(a.requireLinked) // last known setting kept
        #expect(r.reason.hasPrefix("is unreachable (offline)"))
        #expect(box.logs.last!.0.hasSuffix("; uploads from unlinked companions stay held (last known setting)"))
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(box.retries == [.discover])
        a.cancelTimers()
    }

    @Test func holdFlagIsOriginBound() {
        let store = MemoryStore([Account.requireKey: #"{"origin":"https://other","value":true}"#])
        let (a, _) = make(FakeHTTP(), store)
        #expect(!a.requireLinked)
    }

    // MARK: sessions

    @Test func sessionForAnotherOriginIsDropped() {
        let store = MemoryStore([Account.tokenKey: #"{"origin":"https://other","token":"T"}"#])
        let (a, _) = make(FakeHTTP(), store)
        #expect(!a.loggedIn)
        #expect(store.getItem(Account.tokenKey) == nil)
    }

    @Test func sessionLoadsForSameOrigin() {
        let (a, _) = make(FakeHTTP(), loggedInStore(companions: #"[{"pubkey":"ABCD","name":"Car"},{"name":"bad"}]"#))
        #expect(a.loggedIn)
        #expect(a.displayName == "Bernd")
        #expect(a.companions == [LinkedCompanion(pubkey: "abcd", name: "Car")])
    }

    // MARK: login

    @Test func loginSuccessStoresTokenNeverPassword() async {
        let http = FakeHTTP()
        http.on("POST", Self.base + "/api/auth/device-token", .json(200, #"{"token":"NEW","user":{"displayName":"Bernd"}}"#))
        http.on("GET", Self.base + "/api/account/companions", .json(200, #"[{"pubkey":"AA","name":"x"}]"#))
        let store = MemoryStore()
        let (a, box) = make(http, store)
        let r = await a.login(email: " me@x ", password: "secret", deviceName: AccountSupport.deviceName())
        #expect(r.ok)
        #expect(a.loggedIn && a.displayName == "Bernd")
        #expect(a.companions == [LinkedCompanion(pubkey: "aa", name: "x")])
        let req = http.requests[0]
        #expect(req.json?["email"]?.string == "me@x")
        #expect(req.json?["deviceName"]?.string == "iOS · HexHound")
        #expect(req.headers["Authorization"] == nil)
        #expect(!(store.getItem(Account.tokenKey) ?? "").contains("secret"))
        #expect(http.requests[1].headers["Authorization"] == "Bearer NEW")
        #expect(!box.logs.contains { $0.0.contains("NEW") }) // the token is never logged
    }

    @Test func login429AndErrors() async {
        let http = FakeHTTP()
        let url = Self.base + "/api/auth/device-token"
        http.on("POST", url, .json(429, "", ["Retry-After": "30"]), .json(429, ""), .json(400, #"{"error":"bad password"}"#), .json(500, "nope"), .network("down"))
        let (a, _) = make(http)
        #expect(await a.login(email: "", password: "", deviceName: "").message == "Try again in 30 s.")
        #expect(await a.login(email: "", password: "", deviceName: "").message == "Too many attempts. Try again later.")
        #expect(await a.login(email: "", password: "", deviceName: "").message == "bad password")
        #expect(await a.login(email: "", password: "", deviceName: "").message == "Login failed (HTTP 500)")
        #expect(await a.login(email: "", password: "", deviceName: "").message == "CoreScope is unreachable (down)")
        #expect(!a.loggedIn)
    }

    @Test func unauthorizedEndsSessionOnce() async throws {
        let http = FakeHTTP()
        http.on("GET", Self.base + "/api/account/companions", .json(401, #"{"error":"expired"}"#))
        let store = loggedInStore()
        let (a, box) = make(http, store)
        let list = try await a.refreshCompanions()
        #expect(list.isEmpty)
        #expect(!a.loggedIn)
        #expect(store.getItem(Account.tokenKey) == nil)
        #expect(box.logs.filter { $0.0.hasPrefix("account: logged out") }.count == 1)
    }

    @Test func logoutRevokesWithOldToken() async throws {
        let http = FakeHTTP()
        http.on("POST", Self.base + "/api/auth/logout", .json(200, "{}"))
        let (a, box) = make(http, loggedInStore())
        a.logout()
        #expect(!a.loggedIn)
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(http.requests.first?.headers["Authorization"] == "Bearer T0K")
        #expect(box.logs.last!.0 == "account: logged out — by you")
        #expect(box.logs.last!.1 == .st)
    }

    // MARK: linking

    func linkable(_ http: FakeHTTP, companions: String = "[]") async -> (Account, Box) {
        http.on("GET", Self.base + "/api/config/client", .json(200, Self.um))
        http.on("GET", Self.base + "/api/account/companions", .json(200, companions))
        let r = make(http, loggedInStore(companions: companions))
        await r.0.discover()
        return r
    }

    @Test func linkSuccessSignsHostChallengeAndSettles() async throws {
        let http = FakeHTTP()
        http.on("POST", Self.base + "/api/account/companions/challenge", .json(200, #"{"challenge":"CH","host":"pub.example"}"#))
        http.on("POST", Self.base + "/api/account/companions", .json(200, #"{"name":"Car"}"#))
        let (a, box) = await linkable(http)
        var signed: Bytes = []
        let out = await a.link(pubkey: Self.pk.uppercased(), name: "Car", sign: { b, pk in
            signed = b
            #expect(pk == Self.pk)
            return Bytes(repeating: 1, count: 64)
        })
        #expect(out == .linked)
        #expect(utf8Decode(signed) == "corescope-link:pub.example:CH")
        let post = http.requests.last!
        #expect(post.json?["signature"]?.string == String(repeating: "01", count: 64))
        #expect(post.json?["challenge"]?.string == "CH")
        #expect(a.isLinked(Self.pk))
        #expect(a.shouldHold(Self.pk)) // settling
        let before = box.changes
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(!a.shouldHold(Self.pk))
        #expect(box.changes > before)
        #expect(a.linkState.status == .linked)
    }

    @Test func linkFallsBackToCorescopeHost() async {
        let http = FakeHTTP()
        http.on("POST", Self.base + "/api/account/companions/challenge", .json(200, #"{"challenge":"C2"}"#))
        http.on("POST", Self.base + "/api/account/companions", .json(200, "{}"))
        let (a, _) = await linkable(http)
        var signed = ""
        _ = await a.link(pubkey: Self.pk, name: "", sign: { b, _ in signed = utf8Decode(b); return Bytes(repeating: 0, count: 64) })
        #expect(signed == "corescope-link:cs.example:C2")
        #expect(a.companions.last?.name == "")
    }

    @Test func alreadyLinkedSkipsChallenge() async {
        let http = FakeHTTP()
        let (a, _) = await linkable(http, companions: #"[{"pubkey":"\#(Self.pk)","name":"Car"}]"#)
        #expect(await a.link(pubkey: Self.pk, name: "Car", sign: okSign) == .linked)
        #expect(http.count("POST", Self.base + "/api/account/companions/challenge") == 0)
    }

    @Test func gone410RetriesOnceThenFails() async {
        let http = FakeHTTP()
        http.on("POST", Self.base + "/api/account/companions/challenge", .json(200, #"{"challenge":"C"}"#))
        http.on("POST", Self.base + "/api/account/companions", .json(410, "{}"))
        let (a, _) = await linkable(http)
        let out = await a.link(pubkey: Self.pk, name: "", sign: okSign)
        #expect(out == .failed)
        #expect(a.linkState.reason == "the challenge expired twice (HTTP 410)")
        #expect(http.count("POST", Self.base + "/api/account/companions/challenge") == 2)
        // A definite failure is not repeated on this connection — until forced.
        #expect(await a.link(pubkey: Self.pk, name: "", sign: okSign) == .failed)
        #expect(http.count("POST", Self.base + "/api/account/companions/challenge") == 2)
        _ = await a.link(pubkey: Self.pk, name: "", sign: okSign, force: true)
        #expect(http.count("POST", Self.base + "/api/account/companions/challenge") == 4)
    }

    @Test func gone410ThenSuccess() async {
        let http = FakeHTTP()
        http.on("POST", Self.base + "/api/account/companions/challenge", .json(200, #"{"challenge":"C"}"#))
        http.on("POST", Self.base + "/api/account/companions", .json(410, "{}"), .json(200, "{}"))
        let (a, _) = await linkable(http)
        #expect(await a.link(pubkey: Self.pk, name: "", sign: okSign) == .linked)
    }

    @Test func badSignatureFails() async {
        let http = FakeHTTP()
        http.on("POST", Self.base + "/api/account/companions/challenge", .json(200, #"{"challenge":"C"}"#))
        http.on("POST", Self.base + "/api/account/companions", .json(400, #"{"error":"bad signature"}"#))
        let (a, box) = await linkable(http)
        #expect(await a.link(pubkey: Self.pk, name: "", sign: okSign) == .failed)
        #expect(a.linkState.reason == "CoreScope rejected the signature (bad signature)")
        #expect(box.logs.contains { $0.0 == "account: the signed message was bound to host cs.example; it must equal the host of CoreScope's userManagement.publicBaseUrl" })
    }

    @Test func rateLimitWaitsAndSchedulesRetry() async throws {
        let http = FakeHTTP()
        http.on("POST", Self.base + "/api/account/companions/challenge", .json(429, "{}"))
        let (a, box) = await linkable(http)
        #expect(await a.link(pubkey: Self.pk, name: "", sign: okSign) == .waiting)
        #expect(a.linkState.reason == "CoreScope is rate limiting (HTTP 429)")
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(box.retries.contains(.link))
        a.cancelTimers()
    }

    @Test func networkErrorWaits() async {
        let http = FakeHTTP()
        http.on("POST", Self.base + "/api/account/companions/challenge", .network("offline"))
        let (a, _) = await linkable(http)
        #expect(await a.link(pubkey: Self.pk, name: "", sign: okSign) == .waiting)
        #expect(a.linkState.reason == "CoreScope unreachable (offline)")
        a.cancelTimers()
    }

    @Test func signUnsupportedBlocks() async {
        let http = FakeHTTP()
        http.on("POST", Self.base + "/api/account/companions/challenge", .json(200, #"{"challenge":"C"}"#))
        let (a, box) = await linkable(http)
        #expect(await a.link(pubkey: Self.pk, name: "Car", sign: { _, _ in throw FakeSignUnsupported() }) == .unsupported)
        #expect(box.logs.contains { $0.0 == "account: Car cannot sign (the companion firmware does not support signing) — update its firmware to link it" })
        #expect(await a.link(pubkey: Self.pk, name: "Car", sign: okSign) == .unsupported)
        a.newConnection()
        #expect(a.linkState.status == .idle)
    }

    @Test func transientSignErrorWaits() async {
        let http = FakeHTTP()
        http.on("POST", Self.base + "/api/account/companions/challenge", .json(200, #"{"challenge":"C"}"#))
        let (a, _) = await linkable(http)
        let out = await a.link(pubkey: Self.pk, name: "", sign: { _, _ in
            throw AccountSupport.signFailure(TimeoutError("sign data timeout"), linkUp: true, linkChanged: true)
        })
        #expect(out == .waiting)
        #expect(a.linkState.reason == "the companion link dropped while signing (sign data timeout)")
        a.cancelTimers()
    }

    @Test func otherSignErrorFails() async {
        let http = FakeHTTP()
        http.on("POST", Self.base + "/api/account/companions/challenge", .json(200, #"{"challenge":"C"}"#))
        let (a, _) = await linkable(http)
        let out = await a.link(pubkey: Self.pk, name: "", sign: { _, _ in throw LinkError("refused") })
        #expect(out == .failed)
        #expect(a.linkState.reason == "signing failed: refused")
    }

    @Test func skippedWhenDisabledOrLoggedOut() async {
        let (a, _) = make(FakeHTTP())
        #expect(await a.link(pubkey: Self.pk, name: "", sign: okSign) == .skipped)
    }

    @Test func sameCompanionJoinsRunningAttempt() async {
        let http = FakeHTTP()
        http.on("POST", Self.base + "/api/account/companions/challenge", .json(200, #"{"challenge":"C"}"#))
        http.on("POST", Self.base + "/api/account/companions", .json(200, "{}"))
        let (a, _) = await linkable(http)
        var signs = 0
        let sign: @MainActor (Bytes, String) async throws -> Bytes = { _, _ in
            signs += 1
            await sleepMs(20)
            return Bytes(repeating: 0, count: 64)
        }
        async let one = a.link(pubkey: Self.pk, name: "", sign: sign)
        async let two = a.link(pubkey: Self.pk, name: "", sign: sign)
        let r = await [one, two]
        #expect(r == [.linked, .linked])
        #expect(signs == 1)
    }

    @Test func shouldHoldRules() async {
        let http = FakeHTTP()
        let (a, _) = await linkable(http, companions: #"[{"pubkey":"\#(Self.pk)","name":""}]"#)
        #expect(a.requireLinked)
        #expect(!a.shouldHold(Self.pk))
        #expect(a.shouldHold(String(repeating: "cd", count: 32)))
    }

    @Test func signFailurePassesThroughWhenLinkStable() {
        let e = AccountSupport.signFailure(LinkError("x"), linkUp: true, linkChanged: false)
        #expect(e is LinkError)
        #expect(AccountSupport.signFailure(LinkError("x"), linkUp: false, linkChanged: false) is TransientError)
    }
}
