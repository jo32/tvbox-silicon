import CryptoKit
import Foundation

/// The private X25519 keys a *release* build of Yingxia uses to open private scripts (`.yxpy`/`.yxjs`; see
/// ``PrivateScript``). The real implementation is injected at build time by `Scripts/generate-script-vault.sh`
/// from the private `yingxia-accounts` repository and is deliberately **not** part of this (public) repository.
///
/// The generated vault embeds each key sealed with ChaCha20-Poly1305 under a secret "pepper" (also kept only in
/// `yingxia-accounts`), with the pepper split and masked across several byte arrays, so the key is never a
/// findable constant and there is no named key resource in the app bundle. This committed stub is what a plain
/// checkout compiles: it opens nothing, exactly like a build made without the release keys. A debug build still
/// opens `dev`-sealed scripts through ``PrivateScript/developmentKey``.
///
/// This raises the bar against pulling the key out of the IPA by hand; it cannot defeat a debugger attached to a
/// running (e.g. jailbroken) device, because the app must reconstruct the key to decrypt. See Docs/PRIVATE_SCRIPTS.md.
enum BundledScriptVault {
    /// The release keys this build embeds, keyed by id (e.g. `k1`). Empty unless the build-injected vault replaced
    /// this file.
    static func releaseKeys() -> [String: Curve25519.KeyAgreement.PrivateKey] { [:] }
}
