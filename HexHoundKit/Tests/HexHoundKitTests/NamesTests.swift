// Name resolution with caching (Names.swift, port of src/names.js).
import Testing
import Foundation
@testable import HexHoundKit

@MainActor
@Suite("names")
struct NamesTests {
    func cfg(search: Bool = true) -> Config {
        var c = Config()
        c.mqttUrl = "wss://b"
        c.resolveUrl = "https://cs/api/nodes/resolve"
        c.searchUrl = search ? "https://cs/api/nodes/search" : ""
        return c
    }

    @Test func unconfiguredAsksNothing() async {
        let http = FakeHTTP()
        let n = NameResolver(http: http, config: { nil })
        #expect(await n.resolveName("abcd") == "")
        #expect(await n.nameMissing("ab") == nil)
        #expect(http.requests.isEmpty)
    }

    @Test func uniqueAnswerIsCachedOnce() async {
        let http = FakeHTTP()
        http.on("GET", "https://cs/api/nodes/resolve?prefix=abcd", .json(200, #"{"pubkey":"abcdef","name":"R1"}"#))
        let n = NameResolver(http: http, config: { self.cfg() })
        #expect(await n.resolveName("ABCD") == "R1")
        #expect(await n.resolvePubkey("abcd") == "abcdef")
        #expect(http.requests.count == 1)
    }

    @Test func networkErrorIsNotCached() async {
        let http = FakeHTTP()
        http.on("GET", "https://cs/api/nodes/resolve?prefix=abcd", .network("down"), .json(200, #"{"name":"R"}"#))
        let n = NameResolver(http: http, config: { self.cfg() })
        #expect(await n.resolveName("abcd") == "")
        #expect(await n.resolveName("abcd") == "R")
    }

    @Test func ambiguousPathHashUsesSearch() async {
        let http = FakeHTTP()
        http.on("GET", "https://cs/api/nodes/resolve?prefix=ab12", .json(200, #"{"ambiguous":true}"#))
        http.on("GET", "https://cs/api/nodes/search?q=ab12", .json(200, #"{"nodes":[{"public_key":"ab12ff","role":"repeater","name":"R"},{"public_key":"ab12ee","role":"companion","name":"C"}]}"#))
        let n = NameResolver(http: http, config: { self.cfg() })
        #expect(await n.resolveName("ab12") == "R")
    }

    @Test func ambiguousLongKeyDoesNotSearch() async {
        let http = FakeHTTP()
        http.on("GET", "https://cs/api/nodes/resolve?prefix=ab12ab12ab", .json(200, #"{"ambiguous":true}"#))
        let n = NameResolver(http: http, config: { self.cfg() })
        #expect(await n.resolveName("ab12ab12ab") == "")
        #expect(http.requests.count == 1)
    }

    @Test func fullPubkeyNeedsNoRequestAndNameMissing() async {
        let http = FakeHTTP()
        let pk = String(repeating: "cd", count: 32)
        http.on("GET", "https://cs/api/nodes/resolve?prefix=" + pk, .json(200, #"{"pubkey":"x","name":""}"#))
        let n = NameResolver(http: http, config: { self.cfg() })
        #expect(await n.resolvePubkey(pk.uppercased()) == pk)
        #expect(http.requests.isEmpty)
        #expect(await n.nameMissing(pk) == true)
        n.rememberName(pk, "Own")
        #expect(await n.nameMissing(pk) == false)
        #expect(await n.resolveName(pk) == "Own")
    }

    @Test func encodeURIComponentMatchesJS() {
        #expect(NamesSupport.encodeURIComponent("a b&c/é~*'()!") == "a%20b%26c%2F%C3%A9~*'()!")
    }
}
