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

@Test func aPrivateScriptNamesItsLanguageAndKey() {
    #expect(PrivateScript.header(of: fromCLI) == .init(language: .javascript, keyID: "dev"))
    #expect(PrivateScript.header(of: Data(fromPython.utf8))?.runtime == .python)
    #expect(Site.sniffedRuntime(Data(fromCLI.utf8)) == .javascript)
    #expect(Site.sniffedRuntime(Data(fromPython.utf8)) == .python)
    #expect(PrivateScript.header(of: "print('YXS1.py.dev.')") == nil)
    #expect(PrivateScript.header(of: "YXS1.rb.dev.AAAA") == nil)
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

@Test func plainScriptsPassThrough() throws {
    let plain = "from base.spider import Spider\n"
    #expect(try PrivateScript.openIfSealed(plain) == plain)
    #expect(try PrivateScript.openIfSealed(fromCLI) == "export default { name: \"影匣\" };\n")
}

@Test func privateScriptAddressesPickTheirRuntime() {
    let site = { (api: String) in Site(key: "k", name: "k", type: 3, api: api, raw: [:]) }
    #expect(site("https://a.example/spider.yxpy").runtime == .python)
    #expect(site("https://a.example/spider.yxjs").runtime == .javascript)
    #expect(site("https://a.example/spider.yxjs?v=2").runtime == .javascript)
    #expect(site("./spider.yxpy?v=2").runtime == .python)
}

@Test func bundledKeysUnpackAsTheBuildStepWroteThem() throws {
    // Scripts/embed-script-keys.py's line for the development key under the id t1.
    let keys = PrivateScript.unpack("t1 YKpGY7ojkOuEdqWIttJcy3uAHFCOjaeWhP6HLouv8Wc=\nbroken line\n")
    #expect(keys.keys.sorted() == ["t1"])
    let key = try #require(keys["t1"])
    #expect(key.rawRepresentation == Data(base64Encoded: PrivateScript.developmentKey))
    #expect(try PrivateScript.open(fromCLI, keys: ["dev": key]) == "export default { name: \"影匣\" };\n")
}
