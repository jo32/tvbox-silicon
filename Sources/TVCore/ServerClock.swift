import CryptoKit
import Foundation

// Keeps the app's clock in step with the edge and carries its light, per-client flags. The edge answers a plain GET
// with the time and, now and then, a short instruction for one client; the app heeds an instruction only after it
// proves, by signature, that it came from us. The constants below are kept out of the binary in the clear.
public enum EdgeTime {
    // obfuscated (XOR 0xA7) so they are not plain in the binary
    static let _k: [UInt8] = [0x00,0x9c,0xed,0xcc,0xf9,0x12,0x6e,0x60,0x14,0x30,0x3f,0x18,0x73,0x98,0xd1,0x1c,0xae,0x1e,0x4a,0x1c,0x63,0xce,0x1c,0xc5,0x1c,0x1f,0x5f,0x73,0xc6,0xf2,0xa7,0x52]
    static let _kt: [UInt8] = [0xd3]
    static let _kn: [UInt8] = [0xc9]
    static let _km: [UInt8] = [0xca]
    static let _pfx: [UInt8] = [0xc0,0x96]
    static let _aBlock: [UInt8] = [0xc5,0xcb,0xc8,0xc4,0xcc]
    static let _aFreeze: [UInt8] = [0xc1,0xd5,0xc2,0xc2,0xdd,0xc2]
    static let _aQuit: [UInt8] = [0xd6,0xd2,0xce,0xd3]
    static let _host: [UInt8] = [0xcf,0xd3,0xd3,0xd7,0xd4,0x9d,0x88,0x88,0xd3,0x89,0xc0,0xc2,0xd3,0xca,0xc2,0xc0,0xc6,0xd7,0xc8,0xd5,0xd3,0xc6,0xcb,0x89,0xc4,0xc8,0xca,0x88,0xd3]

    static func s(_ b: [UInt8]) -> String { String(decoding: b.map { $0 ^ 0xA7 }, as: UTF8.self) }
    static func raw(_ b: [UInt8]) -> [UInt8] { b.map { $0 ^ 0xA7 } }

    public static var endpoint: String { s(_host) }
    public static var fieldTime: String { s(_kt) }
    public static var fieldOrder: String { s(_kn) }
    public static var fieldNote: String { s(_km) }

    /// What the reply asks of this one client.
    public enum Verdict: Equatable { case clear, notice(String), stop, stutter(Int) }

    /// The embedded public half, or nil if it won't load.
    public static var trustKey: Curve25519.Signing.PublicKey? {
        try? Curve25519.Signing.PublicKey(rawRepresentation: Data(raw(_k)))
    }

    /// This client's tag, the same the edge works out: the first 8 bytes of sha256(bundle \n name \n platform), in hex,
    /// over the identity the app already reports (`ServerPass.client` = "bundle|name|version|platform").
    public static var tag: String {
        let parts = ServerPass.client.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        let bundle = parts.first ?? "", name = parts.count > 1 ? parts[1] : "", platform = parts.count > 3 ? parts[3] : ""
        let digest = SHA256.hash(data: Data("\(bundle)\n\(name)\n\(platform)".utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func unpack(_ value: String) -> Data? {
        var t = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        return Data(base64Encoded: t)
    }

    /// Reads a reply's order (`order`) and optional note, and says what to do. Returns `.clear` unless the signature is
    /// ours, the order has not expired, and it is addressed to this client's tag. Pure, so tests cover it.
    public static func read(order: String, note: String, key: Curve25519.Signing.PublicKey, tag: String, now: Date) -> Verdict {
        let halves = order.split(separator: ".", maxSplits: 1)
        guard halves.count == 2, let message = unpack(String(halves[0])), let signature = unpack(String(halves[1])),
              key.isValidSignature(signature, for: message) else { return .clear }
        let parts = String(decoding: message, as: UTF8.self).split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 5, parts[0] == s(_pfx), let expires = Double(parts[2]),
              expires / 1000 > now.timeIntervalSince1970, parts[3] == tag else { return .clear }
        switch parts[1] {
        case s(_aBlock): return .notice(note)
        case s(_aFreeze): return .stutter(max(1, min(100, Int(parts[4]) ?? 25)))
        case s(_aQuit): return .stop
        default: return .clear
        }
    }
}
