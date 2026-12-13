import CryptoKit
import Foundation

/// The release private-script key vault (Docs/PRIVATE_SCRIPTS.md).
///
/// The real key material is compiled from a git-ignored file, `BundledScriptVault.generated.swift`, that
/// `Scripts/generate-script-vault.sh` writes before a release/device build from the private yingxia-accounts repo.
/// That file is never tracked here, so the public repo never holds the key and a normal checkout stays clean. When
/// it is absent (contributors, CI, a debug build without the private material) there are no release keys, exactly
/// as before these keys existed.
enum BundledScriptVault {
    static func releaseKeys() -> [String: Curve25519.KeyAgreement.PrivateKey] {
        // The injected vault registers an @objc class, found here only by name, so nothing in the tracked source
        // refers to it and a build without it still links. It unseals the raw key bytes; we turn them into keys.
        guard let type = NSClassFromString("TVBoxInjectedScriptVault") as? NSObject.Type,
              let provider = type.init() as? InjectedScriptVault else { return [:] }
        var out: [String: Curve25519.KeyAgreement.PrivateKey] = [:]
        for (id, raw) in provider.sealedScriptKeys() {
            if let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw) { out[id] = key }
        }
        return out
    }
}

/// Implemented by the git-ignored, build-injected vault (`Scripts/generate-script-vault.sh`, and the generator in
/// the private yingxia-accounts repo). It returns each release key's raw 32 bytes, keyed by its id.
@objc protocol InjectedScriptVault {
    func sealedScriptKeys() -> [String: Data]
}
