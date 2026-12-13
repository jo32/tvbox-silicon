import CryptoKit
import Foundation

/// Yingxia private scripts (`.yxpy`, `.yxjs`): a Python or JavaScript source sealed to a key only Yingxia builds hold,
/// so it runs in the app but can't be read or run elsewhere. Docs/PRIVATE_SCRIPTS.md describes the format:
///
///     YXS1.<py|js>.<key id>.<base64url(ephemeral X25519 public key (32) ‖ nonce (12) ‖ ciphertext ‖ tag (16))>
///
/// The ciphertext is ChaCha20-Poly1305 over the zlib-compressed UTF-8 source, with `YXS1.<py|js>.<key id>` as
/// associated data, under HKDF-SHA256(X25519(key, ephemeral), salt: ephemeral ‖ the key's public half,
/// info: "yingxia-script-v1"). Anyone can seal one with a public key (Tools/yingxia-cli, or `seal` here, which the app's
/// Encrypt a Script page uses); only a key in `keys` opens it.
///
/// A script is opened where a runtime takes it, and its opened source is never kept on disk: QuickJS's module loader,
/// the source in the request on iOS and tvOS, and on the Mac a session file the host deletes as it reads it. Caches
/// keep the sealed text.
public enum PrivateScript {
    public enum Language: String, Sendable { case python = "py", javascript = "js" }

    public struct Header: Equatable, Sendable {
        public let language: Language
        public let keyID: String
        var associatedData: Data { Data("YXS1.\(language.rawValue).\(keyID)".utf8) }
        public var runtime: SourceRuntime { language == .python ? .python : .javascript }
    }

    static let info = Data("yingxia-script-v1".utf8)

    /// The header of a sealed script, from its first bytes; nil for anything else.
    public static func header(of data: Data) -> Header? { parse(String(decoding: data.prefix(96), as: UTF8.self))?.header }
    public static func header(of text: String) -> Header? { parse(text)?.header }

    /// The source of a sealed script, or `text` itself when it isn't one.
    public static func openIfSealed(_ text: String) throws -> String {
        guard let sealed = parse(text) else { return text }
        return try open(sealed, keys: keys)
    }

    /// The source of a sealed script.
    public static func open(_ text: String) throws -> String { try open(text, keys: keys) }

    static func open(_ text: String, keys: [String: Curve25519.KeyAgreement.PrivateKey]) throws -> String {
        guard let sealed = parse(text) else { throw damaged }
        return try open(sealed, keys: keys)
    }

    private static func open(_ sealed: (header: Header, body: Substring), keys: [String: Curve25519.KeyAgreement.PrivateKey]) throws -> String {
        guard let key = keys[sealed.header.keyID] else {
            throw TVError.unsupported(L10n.text("This private script can't be opened by this version of Yingxia. Update the app and try again."))
        }
        var encoded = String(sealed.body.filter { !$0.isWhitespace })
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while encoded.count % 4 != 0 { encoded += "=" }
        guard let payload = Data(base64Encoded: encoded), payload.count > 32 + 12 + 16 else { throw damaged }
        do {
            let ephemeral = payload.prefix(32)
            let shared = try key.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: ephemeral))
            let symmetric = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: ephemeral + key.publicKey.rawRepresentation,
                                                           sharedInfo: info, outputByteCount: 32)
            let box = try ChaChaPoly.SealedBox(combined: payload.dropFirst(32))
            let compressed = try ChaChaPoly.open(box, using: symmetric, authenticating: sealed.header.associatedData)
            guard let source = String(data: try ScriptCrypto.inflate(compressed, zlibHeader: true), encoding: .utf8) else { throw damaged }
            return source
        } catch { throw damaged }
    }

    // MARK: Sealing

    /// The key scripts are sealed to unless another is named: the one Yingxia releases open, as `yingxia encrypt`'s
    /// default. A debug build seals to it too, so what it makes opens for everyone; a debug build opens it only when it
    /// was built with the release keys (Scripts/embed-script-keys.py).
    public static let releaseKeyID = "k1"

    /// The public halves of the keys the app opens, as in Tools/yingxia-cli/src/private-script.mjs. Sealing needs no more.
    static let publicKeys: [String: String] = [
        "k1": "H7TNnYRRXL16DbUgifM7N8lKE/kDZd4sGMuZljdMhnw=",
        "dev": "faWU5dd+mmOvd8Rs7AvL8pAJeNO8OCojGvZR6XW7UGY=",
    ]

    /// `source` sealed to the key `keyID`, in the same form as `yingxia encrypt` writes (with a final line break).
    public static func seal(_ source: String, language: Language, keyID: String = releaseKeyID) throws -> String {
        guard let base64 = publicKeys[keyID], let raw = Data(base64Encoded: base64) else { throw TVError.unsupported("unknown key \(keyID)") }
        return try seal(source, language: language, keyID: keyID, recipient: .init(rawRepresentation: raw))
    }

    static func seal(_ source: String, language: Language, keyID: String,
                     recipient: Curve25519.KeyAgreement.PublicKey) throws -> String {
        let header = Header(language: language, keyID: keyID)
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let ephemeralPublic = ephemeral.publicKey.rawRepresentation
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: recipient)
        let symmetric = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: ephemeralPublic + recipient.rawRepresentation,
                                                       sharedInfo: info, outputByteCount: 32)
        let compressed = try ScriptCrypto.deflate(Data(source.utf8))
        // `combined` is nonce (12) ‖ ciphertext ‖ tag (16).
        let box = try ChaChaPoly.seal(compressed, using: symmetric, authenticating: header.associatedData)
        let payload = (ephemeralPublic + box.combined).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return "YXS1.\(language.rawValue).\(keyID).\(payload)\n"
    }

    /// A picked script file sealed for Yingxia releases, under the name `yingxia encrypt` gives it: `name.py` becomes
    /// `name.yxpy`, `name.js` (or `.mjs`) `name.yxjs`. A file that is already sealed, isn't named `.py` or `.js`, or
    /// holds no text is refused with a message to show.
    public static func seal(file data: Data, named fileName: String) throws -> (name: String, text: String, language: Language) {
        if header(of: data) != nil { throw TVError.unsupported(L10n.text("This file is already a private script.")) }
        let file = URL(fileURLWithPath: fileName)
        let language: Language
        switch file.pathExtension.lowercased() {
        case "py": language = .python
        case "js", "mjs": language = .javascript
        default: throw TVError.unsupported(L10n.text("Choose a Python (.py) or JavaScript (.js) script."))
        }
        guard !data.starts(with: Data("PK".utf8)), let source = String(data: data, encoding: .utf8),
              !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TVError.unsupported(L10n.text("This file is empty, or isn't a script in plain text."))
        }
        let base = file.deletingPathExtension().lastPathComponent
        let name = (base.isEmpty ? "script" : base) + (language == .python ? ".yxpy" : ".yxjs")
        return (name, try seal(source, language: language), language)
    }

    static var damaged: TVError { .unsupported(L10n.text("This private script is damaged, or was changed after it was encrypted.")) }

    /// `YXS1.<language>.<key id>.` and what follows, once a byte order mark and leading blank lines are skipped.
    static func parse(_ text: String) -> (header: Header, body: Substring)? {
        let trimmed = text.drop(while: { $0 == "\u{FEFF}" || $0.isWhitespace })
        guard trimmed.hasPrefix("YXS1.") else { return nil }
        let parts = trimmed.split(separator: ".", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 4, let language = Language(rawValue: String(parts[1])), (1...16).contains(parts[2].count),
              parts[2].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else { return nil }
        return (Header(language: language, keyID: String(parts[2])), parts[3])
    }

    /// The keys this build opens: those the build bundled (Scripts/embed-script-keys.py), and in debug builds the
    /// development key, whose private half is public so that anyone can test (Tools/yingxia-cli/src/private-script.mjs).
    static let keys: [String: Curve25519.KeyAgreement.PrivateKey] = {
        var keys: [String: Curve25519.KeyAgreement.PrivateKey] = [:]
        #if DEBUG
        keys["dev"] = Data(base64Encoded: developmentKey).flatMap { try? .init(rawRepresentation: $0) }
        #endif
        if let file = Bundle.main.url(forResource: "ScriptKeys", withExtension: "dat"),
           let text = try? String(contentsOf: file, encoding: .utf8) {
            keys.merge(unpack(text)) { _, bundled in bundled }
        }
        return keys
    }()

    static let developmentKey = "uMtYJqOdl1Csrau3GJ+Gtb19UTvqhLwDIKEMmFMT2FI="

    /// ScriptKeys.dat: a `<key id> <base64>` line per key, each key XORed with SHA-256("yingxia-script-key|<key id>").
    /// That only keeps the keys out of a plain search of the app; nothing a build ships can keep them secret.
    static func unpack(_ text: String) -> [String: Curve25519.KeyAgreement.PrivateKey] {
        var keys: [String: Curve25519.KeyAgreement.PrivateKey] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ")
            guard fields.count == 2, let masked = Data(base64Encoded: String(fields[1])), masked.count == 32 else { continue }
            let mask = SHA256.hash(data: Data("yingxia-script-key|\(fields[0])".utf8))
            let raw = Data(zip(masked, mask).map { $0 ^ $1 })
            if let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw) { keys[String(fields[0])] = key }
        }
        return keys
    }
}
