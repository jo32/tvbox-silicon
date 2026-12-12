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

// MARK: Sealing in the app (#6264)

@Test func aScriptSealedInTheAppOpens() throws {
    let source = "export default { name: \"影匣\", detail() {} };\n" + String(repeating: "// 注释 comment\n", count: 3000)
    let sealed = try PrivateScript.seal(source, language: .javascript, keyID: "dev")
    #expect(try PrivateScript.open(sealed) == source)
    let key = try #require(PrivateScript.keys["dev"])
    #expect(try PrivateScript.open(sealed, keys: ["dev": key]) == source)
    // Each seal has its own ephemeral key and nonce.
    #expect(try PrivateScript.seal(source, language: .javascript, keyID: "dev") != sealed)
    // Python goes both ways too.
    let python = "from base.spider import Spider\nNAME = \"影匣\"\n"
    #expect(try PrivateScript.open(PrivateScript.seal(python, language: .python, keyID: "dev")) == python)
}

@Test func aScriptSealedInTheAppIsForReleases() throws {
    let sealed = try PrivateScript.seal("export default { detail() {} };\n", language: .javascript)
    #expect(sealed.hasPrefix("YXS1.js.k1.") && sealed.hasSuffix("\n"))
    #expect(PrivateScript.header(of: sealed) == .init(language: .javascript, keyID: "k1"))
    #expect(PrivateScript.header(of: Data(sealed.utf8))?.runtime == .javascript)
    #expect(Site.sniffedRuntime(Data(sealed.utf8)) == .javascript)
    // One line of base64url without padding, as the CLI writes.
    let payload = sealed.dropFirst("YXS1.js.k1.".count).dropLast()
    #expect(payload.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
    // A build without the release key says so rather than calling it damaged.
    #expect(performing: { try PrivateScript.open(sealed, keys: [:]) }, throws: { error in
        error.localizedDescription == L10n.text("This private script can't be opened by this version of Yingxia. Update the app and try again.")
    })
    #expect(try PrivateScript.seal("x", language: .python).hasPrefix("YXS1.py.k1."))
    #expect(throws: TVError.self) { try PrivateScript.seal("x", language: .python, keyID: "k9") }
}

@Test func aPickedScriptIsSealedUnderItsNewName() throws {
    let js = try PrivateScript.seal(file: Data("export default { detail() {} };\n".utf8), named: "我的 源.js")
    #expect(js.name == "我的 源.yxjs" && js.language == .javascript && js.text.hasPrefix("YXS1.js.k1."))
    #expect(try PrivateScript.seal(file: Data("export default {}".utf8), named: "spider.MJS").name == "spider.yxjs")
    let py = try PrivateScript.seal(file: Data("from base.spider import Spider\n".utf8), named: "my_source.py")
    #expect(py.name == "my_source.yxpy" && py.language == .python && py.text.hasPrefix("YXS1.py.k1."))
    // Refused: a private script already, not a .py or .js file, nothing in it, not text.
    #expect(performing: { try PrivateScript.seal(file: Data(fromCLI.utf8), named: "spider.js") }, throws: { error in
        error.localizedDescription == L10n.text("This file is already a private script.")
    })
    #expect(throws: TVError.self) { try PrivateScript.seal(file: Data(fromCLI.utf8), named: "spider.yxjs") }
    #expect(performing: { try PrivateScript.seal(file: Data("{}".utf8), named: "tvbox.json") }, throws: { error in
        error.localizedDescription == L10n.text("Choose a Python (.py) or JavaScript (.js) script.")
    })
    #expect(throws: TVError.self) { try PrivateScript.seal(file: Data(" \n".utf8), named: "a.py") }
    #expect(throws: TVError.self) { try PrivateScript.seal(file: Data([0xFF, 0xFE, 0x00, 0xD8]), named: "a.js") }
    #expect(throws: TVError.self) { try PrivateScript.seal(file: Data("PK\u{03}\u{04}export default".utf8), named: "a.js") }
}

@Test func sealingCompressesAsZlibDoes() throws {
    // RFC 1950 framing: header 78 9C, raw deflate, then the Adler-32 of the input ("Wikipedia" is 0x11E60398).
    let framed = try ScriptCrypto.deflate(Data("Wikipedia".utf8))
    #expect(Array(framed.prefix(2)) == [0x78, 0x9C] && Array(framed.suffix(4)) == [0x11, 0xE6, 0x03, 0x98])
    #expect(try ScriptCrypto.inflate(framed, zlibHeader: true) == Data("Wikipedia".utf8))
    // Long input crosses the Adler-32 reduction blocks; random bytes don't compress.
    let long = Data((0..<200_000).map { _ in UInt8.random(in: 0...255) })
    #expect(try ScriptCrypto.inflate(ScriptCrypto.deflate(long), zlibHeader: true) == long)
    #expect(Array(try ScriptCrypto.deflate(Data())) == [0x78, 0x9C, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01])
}
