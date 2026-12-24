import Foundation
import Testing
@testable import TVCore

/// The text decoder is also used for a request's response body. Exercise it
/// directly with local bytes; no script is executed and no request is sent.
@Test func scriptRuntimeTextDecodesKnownCharsetsAndFallsBackToUTF8() {
    let sample = "Sample 中文"
    let utf8 = Data(sample.utf8)
    for encoding in ["utf-8", "UTF8", "", "unknown-charset-fixture"] {
        #expect(ScriptHTTP.text(utf8, encoding: encoding) == sample)
    }

    let latin1 = Data([0x43, 0x61, 0x66, 0xE9])
    #expect(ScriptHTTP.text(latin1, encoding: "ISO-8859-1") == "Café")

    let gb18030 = Data([0xD6, 0xD0, 0xCE, 0xC4])
    #expect(ScriptHTTP.text(gb18030, encoding: "GB18030") == "中文")

    // A failed decode must not trap or return an empty body: use the same
    // replacement-character decoding as the ordinary UTF-8 path.
    let invalid = Data([0x61, 0xFF, 0x62])
    #expect(ScriptHTTP.text(invalid, encoding: "utf8") == "a\u{FFFD}b")
    #expect(ScriptHTTP.text(invalid, encoding: "unknown-charset-fixture") == "a\u{FFFD}b")
}

@Test func scriptRuntimeURLPartsResolveRelativeAddressWithoutLosingEscapes() throws {
    let json = try ScriptURL.parse(#"{"href":"../other?q=1%20x#part","base":"https://example.invalid:8443/dir/list?old=1"}"#)
    let parts = try JSONDecoder().decode([String: String].self, from: Data(json.utf8))
    #expect(parts["href"] == "https://example.invalid:8443/other?q=1%20x#part")
    #expect(parts["protocol"] == "https:")
    #expect(parts["hostname"] == "example.invalid")
    #expect(parts["host"] == "example.invalid:8443")
    #expect(parts["port"] == "8443")
    #expect(parts["pathname"] == "/other")
    #expect(parts["search"] == "?q=1%20x")
    #expect(parts["hash"] == "#part")
    #expect(parts["origin"] == "https://example.invalid:8443")

    let emptyPath = try ScriptURL.parse(#"{"href":"https://example.invalid"}"#)
    let root = try JSONDecoder().decode([String: String].self, from: Data(emptyPath.utf8))
    #expect(root["pathname"] == "/")
    #expect(root["href"] == "https://example.invalid/")
    #expect(root["search"] == "")
    #expect(root["hash"] == "")
}
