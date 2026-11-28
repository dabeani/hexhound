import Testing
@testable import HexHoundKit

@Suite("CompanionSign")
@MainActor
struct CompanionSignTests {
    static let sig = Bytes(repeating: 0x5a, count: 64)

    /// A companion that signs: START → maxLen, DATA → OK, FINISH → signature. An
    /// earlier command's OK arrives before SIGN_START and must be ignored.
    static func signer(maxLen: UInt32 = 256) -> FakeLink {
        FakeLink { f in
            switch f.first {
            case 0x21: return [[0x00], [0x13, 0] + Bytes.le32(maxLen)]
            case 0x22: return [[0x00]]
            case 0x23: return [[0x14] + sig]
            default: return []
            }
        }
    }

    @Test func signsInChunks() async throws {
        let link = Self.signer()
        let data = Bytes((0..<200).map { UInt8($0) })
        let s = try await CompanionSign.signWithCompanion(link, data: data)
        #expect(s == Self.sig)
        #expect(link.sent.map { $0[0] } == [0x21, 0x22, 0x22, 0x23])
        #expect(link.sent[1].count == 129 && link.sent[2].count == 73)
        #expect(link.listenerCount == 0)
    }

    @Test func unsupportedFirmware() async {
        let err = FakeLink { f in f.first == 0x21 ? [[0x01, 0x01]] : [] }
        await #expect(throws: SignUnsupportedError.self) { try await CompanionSign.signWithCompanion(err, data: [1]) }
        await #expect(throws: SignUnsupportedError.self) { try await CompanionSign.signWithCompanion(FakeLink(), data: [1], timeoutMs: 20) }
    }

    @Test func tooLongAndRefusals() async {
        await #expect { try await CompanionSign.signWithCompanion(Self.signer(maxLen: 4), data: [1, 2, 3, 4, 5]) }
            throws: { "\($0)" == "the message is 5 bytes, the companion signs at most 4" }
        let refuse = FakeLink { f in
            f.first == 0x21 ? [[0x13, 0] + Bytes.le32(64)] : f.first == 0x22 ? [[0x01, 7]] : []
        }
        await #expect { try await CompanionSign.signWithCompanion(refuse, data: [1]) }
            throws: { "\($0)" == "the companion refused sign data (error 7)" }
        let silentFinish = FakeLink { f in
            f.first == 0x21 ? [[0x13, 0] + Bytes.le32(64)] : f.first == 0x22 ? [[0x00]] : []
        }
        await #expect { try await CompanionSign.signWithCompanion(silentFinish, data: [1], timeoutMs: 30) }
            throws: { "\($0)" == "signature timeout" }
    }

    @Test func emptyDataThrows() {
        #expect(throws: LinkError.self) { try CompanionSign.signDataFrames([]) }
    }
}
