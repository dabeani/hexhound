// Background fix use + the iOS spell text (Background.swift).
import Testing
@testable import HexHoundKit

@Suite("background")
struct BackgroundTests {
    @Test func staleFixOnlyRefusedWhileHidden() {
        let f = Fix(lat: 1, lon: 2, accM: 3, at: 0)
        #expect(Background.usableFix(f, now: 60000, hidden: false) != nil)
        #expect(Background.usableFix(f, now: 60000, hidden: true) == nil)
    }

    @Test func iosSpellWording() {
        let t = Background.spellText(.init(ms: 125000, saved: 1, skipped: 2))
        #expect(t == "The app was in the background for 2 min: 1 reception saved, 2 receptions not saved because iOS paused GPS. Allow location access while using the app so capture can continue in the background. Tap to dismiss.")
        #expect(Background.spellText(.init(ms: 20000, saved: 0, skipped: 0)).hasPrefix("The app was in the background for under a minute: 0 receptions saved."))
    }
}
