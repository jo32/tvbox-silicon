import CryptoKit
import Foundation
import Testing
@testable import TVCore

// Sealed to the development key by `yingxia encrypt --key dev` (Tools/yingxia-cli) and by
// Tools/private-scripts/yingxia-encrypt.py, so the app opens what both tools make.
private let fromCLI = "YXS1.js.dev.EvNYFIb4QUUGvlz6aQgRH5O0gI899kHKFWDBGhX9QREMjSKcaQoKfk1ADVtDg6vRbP9ib-n2ONijPCERY5KRVs5dGQ-V6QTaMj7iEQXm36oWoDa9o48mSj_fRqPaXvOV-4fioqolMQ\n"
private let fromPython = "YXS1.py.dev.gwOhP1G_GH_3WYutJAZxj4vi5_l2R__ENZbx1gKFDkmEI5m_3v4VlFel0Av0Af6cmxTmbcGd_GvDQL2n4jP6392Wr1_7iOMV3BUV-VlYT_c5yaEKORIDdWwHz53esOMtHyXcEPay9mSGqAzIM8qG0w\n"

@Test func privateScriptsFromBothToolsOpen() throws {
    #expect(try PrivateScript.open(fromCLI) == "export default { name: \"影匣\" };\n")
    #expect(try PrivateScript.open(fromPython) == "from base.spider import Spider\nNAME = \"影匣\"\n")
    // An editor's byte order mark, blank lines and wrapped lines don't matter.
    let wrapped = "\u{FEFF}\n" + fromCLI.prefix(40) + "\n" + fromCLI.dropFirst(40)
    #expect(try PrivateScript.open(String(wrapped)) == "export default { name: \"影匣\" };\n")
}

@Test func aChangedPrivateScriptDoesNotOpen() {
    // The header is authenticated: a Python script can't pass for JavaScript.
    #expect(throws: TVError.self) { try PrivateScript.open(fromPython.replacingOccurrences(of: "YXS1.py", with: "YXS1.js")) }
    var body = Array(fromCLI)
    body[60] = body[60] == "A" ? "B" : "A"
    #expect(throws: TVError.self) { try PrivateScript.open(String(body)) }
    #expect(throws: TVError.self) { try PrivateScript.open("YXS1.js.dev.AAAA") }
}

@Test func aPrivateScriptForAKeyTheBuildLacksSaysSo() {
    let other = fromCLI.replacingOccurrences(of: "YXS1.js.dev.", with: "YXS1.js.k9.")
    #expect(performing: { try PrivateScript.open(other) }, throws: { error in
        error.localizedDescription == L10n.text("This private script can't be opened by this version of Yingxia. Update the app and try again.")
    })
}

@Test func bundledReleaseKeysMatchTheirPublicHalves() {
    // The build-injected vault (Scripts/generate-script-vault.sh) on the release Mac, or the committed stub (no keys)
    // anywhere else: either way every embedded key opens what its public half seals, and `dev` is never embedded.
    let keys = BundledScriptVault.releaseKeys()
    #expect(keys["dev"] == nil)
    for (id, key) in keys {
        #expect(key.publicKey.rawRepresentation.base64EncodedString() == PrivateScript.publicKeys[id])
    }
}

// MARK: Sealing in the app (#6264)
