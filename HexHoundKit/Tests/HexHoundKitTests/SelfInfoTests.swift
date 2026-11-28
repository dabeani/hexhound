import Testing
@testable import HexHoundKit

@Suite("SelfInfo")
@MainActor
struct SelfInfoTests {
    static func selfInfoFrame(name: String) -> Bytes {
        var f: Bytes = [0x05, 0, 0, 0] + Bytes(repeating: 0xab, count: 32) + Bytes(repeating: 0, count: 22)
        f += Bytes(name.utf8) + [0, 0]
        return f
    }

    @Test func appStartFrame() {
        #expect(SelfInfo.buildAppStart(appName: "ab") == [1, 0, 0, 0, 0, 0, 0, 0, 0x61, 0x62])
    }

    @Test func parsesSelfInfo() {
        let id = SelfInfo.parseSelfInfo(Self.selfInfoFrame(name: "Bernhard 📡"))
        #expect(id == CompanionIdentity(pubkey: String(repeating: "ab", count: 32), name: "Bernhard 📡"))
        #expect(SelfInfo.parseSelfInfo(Bytes(repeating: 5, count: 35)) == nil)
        #expect(SelfInfo.parseSelfInfo(Bytes(repeating: 5, count: 40))?.name == "")
    }

    @Test func requestSelfInfoIgnoresOtherFramesThenResolves() async throws {
        let link = FakeLink { f in f.first == 0x01 ? [[0x00], Self.selfInfoFrame(name: "C1")] : [] }
        let id = try await SelfInfo.requestSelfInfo(link)
        #expect(id.name == "C1")
        #expect(link.sent.first?.first == 0x01)
        #expect(link.listenerCount == 0)
    }

    @Test func requestSelfInfoMalformedAndTimeout() async {
        let bad = FakeLink { _ in [[0x05, 1, 2]] }
        await #expect { try await SelfInfo.requestSelfInfo(bad) } throws: { "\($0)" == "malformed SELF_INFO" }
        let silent = FakeLink()
        await #expect { try await SelfInfo.requestSelfInfo(silent, timeoutMs: 20) } throws: { "\($0)" == "SELF_INFO timeout" }
        #expect(silent.listenerCount == 0)
        let broken = FakeLink()
        broken.failWrites = true
        await #expect(throws: LinkError.self) { try await SelfInfo.requestSelfInfo(broken) }
    }

    @Test func deviceInfo() async throws {
        var frame = Bytes(repeating: 0, count: 82)
        frame[0] = 0x0d; frame[1] = 13; frame[3] = 8; frame[81] = 1
        let link = FakeLink { f in f == [0x16, 0x03] ? [frame] : [] }
        let d = try await SelfInfo.requestDeviceInfo(link)
        #expect(d == DeviceInfo(fwVer: 13, maxChannels: 8, pathHashMode: 1))
        #expect(SelfInfo.parseDeviceInfo([0x0d, 9]) == DeviceInfo(fwVer: 9, maxChannels: nil, pathHashMode: nil))
        await #expect { try await SelfInfo.requestDeviceInfo(FakeLink(), timeoutMs: 20) } throws: { "\($0)" == "DEVICE_INFO timeout" }
        try await SelfInfo.setPathHashMode(link, mode: 1)
        #expect(link.sent.last == [0x3d, 0x00, 0x01])
    }
}
