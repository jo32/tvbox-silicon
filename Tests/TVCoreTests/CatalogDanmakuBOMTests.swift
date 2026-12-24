import Foundation
import Testing
@testable import TVCore

@Test func catalogDanmakuRecognizesUTF8BOMBeforeXML() throws {
    let xml = Data(#"<?xml version="1.0" encoding="UTF-8"?><i><d p="1,1,25,16711680">Fixture A</d><d p="2,5,25,255">Fixture &amp; B</d></i>"#.utf8)
    let bom = Data([0xef, 0xbb, 0xbf])
    let plain = try CatalogDanmakuParser.parse(xml)
    let marked = try CatalogDanmakuParser.parse(bom + xml)
    #expect(marked == plain)
    #expect(marked.map(\.time) == [1, 2])
    #expect(marked.map(\.text) == ["Fixture A", "Fixture & B"])
    #expect(marked.map(\.color) == [0xff0000, 0x0000ff])
    #expect(marked.map(\.mode) == [.scroll, .top])

    // Whitespace before a root element (without an XML declaration) is also valid.
    let spaced = Data("  \n<i><d p=\"1,1,25,16711680\">Fixture</d></i>".utf8)
    #expect(try CatalogDanmakuParser.parse(bom + spaced) == CatalogDanmakuParser.parse(spaced))
}

@Test func catalogDanmakuBOMDoesNotBypassXMLValidation() {
    let bom = Data([0xef, 0xbb, 0xbf])
    let invalid = [
        "<i><d>broken",
        "<html>not XML danmaku</html>",
        "<!DOCTYPE i [<!ENTITY x 'fixture'>]><i/>",
    ]
    for xml in invalid {
        #expect(throws: (any Error).self) { try CatalogDanmakuParser.parse(bom + Data(xml.utf8)) }
    }
}
