// Ed25519 verification of an advert's signature — Swift port of src/advertsig.js. The
// only cryptographic proof of identity MeshCore offers: pubkey, name and position are
// whatever the sender wrote. Adverts captured here are published to CoreScope, the
// registry the name resolvers read from, so a forged advert heard once would become a
// named node on someone else's screen. The signed message is assembled in MeshPacket.
import CryptoKit

public enum AdvertVerify {
    /// true only for a signature that checks out. A forged advert can carry a pubkey that
    /// is not a valid curve point at all; that is a failed verification, not a crash.
    public static func verify(_ sig: AdvertSig?) -> Bool {
        guard let sig, sig.pubkey.count == 32, sig.signature.count == 64 else { return false }
        guard let pk = try? Curve25519.Signing.PublicKey(rawRepresentation: sig.pubkey) else { return false }
        return pk.isValidSignature(sig.signature, for: sig.message)
    }

    /// The capture gate: the heard key unchanged, or nil when a 0-hop advert failed its
    /// signature check. Only `.advert` is gated — a path hash or discover reply names a
    /// node that had to exist to transmit. The reception itself is kept (its SNR/RSSI were
    /// genuinely measured); only the identity is dropped, which also keeps the app from
    /// asking region questions of an invented address.
    public static func heardKeyAfterVerify(_ hk: HeardKey?, _ pkt: ParsedPacket?, enabled: Bool) -> HeardKey? {
        guard enabled, let hk, hk.src == .advert else { return hk }
        return verify(pkt?.advertSig) ? hk : nil
    }
}
