// The diagnostics report never carries a secret (Diagnostics.swift).
import Testing
@testable import HexHoundKit

@Suite("diagnostics")
struct DiagnosticsTests {
    @Test func secretsAndUrlCredentialsAreMasked() {
        let t = "broker mqtts://bob:hunter22@mq.example:8883 ok\npassword=hunter22 token abcDEF123 wss://x@h/p"
        let r = Diagnostics.redact(t, secrets: ["hunter22", "abcDEF123", "", "ab"])
        #expect(!r.contains("hunter22") && !r.contains("abcDEF123") && !r.contains("bob"))
        #expect(r.contains("mqtts://•••@mq.example:8883"))
        #expect(r.contains("wss://•••@h/p"))
        #expect(Diagnostics.redact("https://corescope.example/api", secrets: []) == "https://corescope.example/api")
    }

    @Test func blockAligns() {
        let b = Diagnostics.block("phone", [("iOS", "18.2"), ("model", "iPhone")])
        #expect(b == "--- phone ---\niOS        18.2\nmodel      iPhone\n")
    }
}
