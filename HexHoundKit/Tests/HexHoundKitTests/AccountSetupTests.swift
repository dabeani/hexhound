import HexHoundKit
import Testing

@Suite("setup: account step")
struct AccountSetupTests {
    func st(_ url: String = "https://cs.example.org", checking: Bool = false, discovered: Bool = true,
            enabled: Bool = true, require: Bool = false, loggedIn: Bool = false) -> AccountSetup.Stage {
        AccountSetup.stage(url: url, checking: checking, discovered: discovered, enabled: enabled, requireLinked: require, loggedIn: loggedIn)
    }

    @Test func stages() {
        #expect(st("  ") == .noServer)
        #expect(st(checking: true) == .checking)
        #expect(st(discovered: false) == .unreachable)
        #expect(st(enabled: false, require: true) == .notOffered)
        #expect(st() == .optional)
        #expect(st(require: true) == .required)
        #expect(st(require: true, loggedIn: true) == .loggedIn)
    }

    @Test func onlyARequiredLoginBlocksSkipping() {
        #expect(!AccountSetup.canSkip(.required))
        for s in [AccountSetup.Stage.noServer, .checking, .unreachable, .notOffered, .optional, .loggedIn] { #expect(AccountSetup.canSkip(s)) }
    }
}
