// Asks the connected companion to sign bytes with its own Ed25519 identity key — Swift
// port of src/companionsign.js. This is how CoreScope learns that whoever links a
// companion holds its key (Account.swift). Layouts: examples/companion_radio/MyMesh.cpp:
//
//   CMD_SIGN_START  [0x21]          → RESP_CODE_SIGN_START [0x13][reserved][max_len u32 LE]
//   CMD_SIGN_DATA   [0x22][chunk…]  → RESP_CODE_OK [0x00] | RESP_CODE_ERR [0x01][err]
//   CMD_SIGN_FINISH [0x23]          → RESP_CODE_SIGNATURE [0x14][64-byte signature]
//
// Older firmware answers CMD_SIGN_START with RESP_CODE_ERR + ERR_CODE_UNSUPPORTED_CMD.
// OK and ERR carry no correlator, so the CALLER must hold the radio for the whole
// exchange; an OK/ERR before SIGN_START belongs to an earlier command and is ignored.
// SIGN_CHUNK keeps every frame well under MAX_FRAME_SIZE 176 / MTU 176.

/// The firmware cannot sign at all. The account shows "firmware cannot sign" and does
/// not ask again until the next connect.
public struct SignUnsupportedError: Error, CustomStringConvertible, Equatable {
    public let message: String
    public init(_ m: String) { message = m }
    public var description: String { message }
}

public enum CompanionSign {
    public static let cmdSignStart: UInt8 = 0x21
    public static let cmdSignData: UInt8 = 0x22
    public static let cmdSignFinish: UInt8 = 0x23
    public static let respCodeOk: UInt8 = 0x00
    public static let respCodeErr: UInt8 = 0x01
    public static let respCodeSignStart: UInt8 = 0x13
    public static let respCodeSignature: UInt8 = 0x14
    public static let errCodeUnsupportedCmd: UInt8 = 0x01
    public static let signatureSize = 64
    public static let signChunk = 128
    public static let signStepTimeoutMs: Double = 4000

    public static func signDataFrames(_ data: Bytes, chunk: Int = signChunk) throws -> [Bytes] {
        guard !data.isEmpty, chunk > 0 else { throw LinkError("signDataFrames: expected non-empty bytes") }
        return stride(from: 0, to: data.count, by: chunk).map { i in [cmdSignData] + data.sliced(i, i + chunk) }
    }

    /// [0x13][reserved][max_len u32 LE] → maxLen
    public static func parseSignStart(_ b: Bytes) -> UInt32? {
        guard b.count >= 6, b[0] == respCodeSignStart else { return nil }
        return b.u32LE(2)
    }

    /// [0x14][64 bytes] → the signature
    public static func parseSignature(_ b: Bytes) -> Bytes? {
        guard b.count >= 1 + signatureSize, b[0] == respCodeSignature else { return nil }
        return b.sliced(1, 1 + signatureSize)
    }

    /// The companion's 64-byte Ed25519 signature over `data`. Throws SignUnsupportedError
    /// when the firmware cannot sign (ERR or silence on START), LinkError/TimeoutError later.
    @MainActor
    public static func signWithCompanion(_ link: FrameLink, data: Bytes, timeoutMs: Double = signStepTimeoutMs) async throws -> Bytes {
        let frames = try signDataFrames(data)
        let maxLen: UInt32 = try await Exchange.run(link, [cmdSignStart], timeoutMs: timeoutMs, judge: { b in
            if b.first == respCodeSignStart {
                if let m = parseSignStart(b) { return .value(m) }
                return .failure(LinkError("malformed SIGN_START reply"))
            }
            if b.count >= 2 && b[0] == respCodeErr && b[1] == errCodeUnsupportedCmd {
                return .failure(SignUnsupportedError("the companion firmware does not support signing"))
            }
            return .ignore // an earlier command's OK/ERR, or any other frame
        }, onTimeout: { SignUnsupportedError("no answer to CMD_SIGN_START — the companion firmware cannot sign") })

        if UInt32(data.count) > maxLen {
            throw LinkError("the message is \(data.count) bytes, the companion signs at most \(maxLen)")
        }

        for f in frames {
            let _: Bool = try await Exchange.run(link, f, timeoutMs: timeoutMs, judge: { b in
                if b.first == respCodeOk { return .value(true) }
                if b.first == respCodeErr { return .failure(LinkError("the companion refused sign data (error \(b.count > 1 ? String(b[1]) : "undefined"))")) }
                return .ignore
            }, onTimeout: { TimeoutError("sign data timeout") })
        }

        return try await Exchange.run(link, [cmdSignFinish], timeoutMs: timeoutMs, judge: { b in
            if b.first == respCodeSignature {
                if let s = parseSignature(b) { return .value(s) }
                return .failure(LinkError("malformed SIGNATURE reply"))
            }
            if b.first == respCodeErr { return .failure(LinkError("the companion refused to sign (error \(b.count > 1 ? String(b[1]) : "undefined"))")) }
            return .ignore
        }, onTimeout: { TimeoutError("signature timeout") })
    }
}

/// Account (Account.swift) reports a companion that cannot sign as "unsupported", not "failed".
extension SignUnsupportedError: AccountSignUnsupported {}
