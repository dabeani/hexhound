// Group-channel crypto for the uplink ping — Swift port of src/grptxt.js. Just enough to
// recognise our own channel message when a repeater re-broadcasts it, and to name it by
// the same packet hash CoreScope stores. Layouts verified against meshcore-firmware:
//
//   channel key   SHA-256("#name")[0..16] for a hashtag channel
//   channel hash  SHA-256(key)[0]                       (helpers/BaseChatMesh.cpp:908)
//   GRP_TXT       [channel hash 1][MAC 2][ciphertext]   (Mesh.cpp:540-557)
//   MAC           HMAC-SHA256 over the ciphertext, keyed with key + 16 zero bytes,
//                 first 2 bytes                          (Utils.cpp:127-145)
//   ciphertext    AES-128-ECB, zero-padded to the block  (Utils.cpp encrypt)
//   plaintext     timestamp u32 LE, flags 1, "<node name>: <text>", NUL padding
//   packet hash   SHA-256(payload_type byte + payload)[0..8]; route, transport codes and
//                 path are not hashed, so every re-broadcast hashes the same.
import CryptoKit
import CommonCrypto
import Foundation

public struct GroupText: Equatable, Sendable {
    public let timestamp: UInt32
    public let text: String
}

public enum GrpTxt {
    public static let payloadTypeGrpTxt = 5
    static let macSize = 2

    static func sha256(_ b: Bytes) -> Bytes { Bytes(SHA256.hash(data: b)) }

    /// The 16-byte key of a hashtag channel. The name is used exactly as given, '#'
    /// included, as MeshCore apps and CoreScope do.
    public static func channelKey(_ name: String) -> Bytes { Bytes(sha256(Bytes(name.utf8)).prefix(16)) }

    public static func channelHash(_ key: Bytes) -> UInt8 { sha256(key)[0] }

    /// The 16-hex-character id CoreScope files a transmission under.
    public static func packetHash(payloadType: Int, payload: Bytes) -> String {
        Hex.encode(sha256([UInt8(truncatingIfNeeded: payloadType)] + payload).prefix(8))
    }

    static func aesEcbDecrypt(_ ct: Bytes, key: Bytes) -> Bytes? {
        var out = Bytes(repeating: 0, count: ct.count)
        var moved = 0
        let status = CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                             key, key.count, nil, ct, ct.count, &out, out.count, &moved)
        guard status == kCCSuccess else { return nil }
        return Bytes(out.prefix(moved))
    }

    /// Opens one GRP_TXT payload with `key`. nil when the channel hash or MAC does not
    /// match, which is the normal outcome for every other channel's traffic.
    public static func decryptGroupText(_ payload: Bytes, key: Bytes, hashByte: UInt8) -> GroupText? {
        guard payload.count >= 1 + macSize + 16, payload[0] == hashByte, key.count == 16 else { return nil }
        let mac = payload.sliced(1, 1 + macSize)
        let ct = payload.sliced(1 + macSize)
        guard ct.count % 16 == 0 else { return nil }
        let secret = key + Bytes(repeating: 0, count: 16)
        let sig = Bytes(HMAC<SHA256>.authenticationCode(for: ct, using: SymmetricKey(data: secret)))
        guard sig[0] == mac[0], sig[1] == mac[1] else { return nil }
        guard let plain = aesEcbDecrypt(ct, key: key), plain.count >= 5 else { return nil }
        var end = plain.count
        while end > 5 && plain[end - 1] == 0 { end -= 1 }
        return GroupText(timestamp: plain.u32LE(0), text: utf8Decode(plain.sliced(5, end)))
    }
}
