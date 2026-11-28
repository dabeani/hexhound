// Account card (AccountView.swift); the full matrix is in GoldenAppTests.
import Testing
@testable import HexHoundKit

@Suite("accountview")
struct AccountViewTests {
    @Test func heldButDisabledStaysVisible() {
        let v = AccountView.view(enabled: false, loggedIn: false, displayName: "", companions: [], connectedPubkey: "ab",
                                 link: nil, holding: true, pending: 3)
        #expect(v.visible && v.mode == .out && v.holdText == "Log in to contribute your data – 3 waiting")
    }

    @Test func linkStateOfAnotherCompanionIsHidden() {
        let v = AccountView.view(enabled: true, loggedIn: true, displayName: "B", companions: [], connectedPubkey: "aa",
                                 link: LinkState(pubkey: "bb", name: "x", status: .failed, reason: "r"), holding: false, pending: 0)
        #expect(v.linkText == "" && !v.showRetry)
    }
}
