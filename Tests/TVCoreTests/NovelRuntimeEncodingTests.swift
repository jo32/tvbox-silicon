import Foundation
import Testing
@testable import TVCore

struct NovelRuntimeEncodingTests {
    @Test func chineseEncodingAliasesUseGB18030AndRoundTripBytes() throws {
        let host = NovelHost()
        let expected = Data([0xD6, 0xD0, 0xCE, 0xC4])
        let canonical = NovelHost.encoding("gb18030")
        for label in ["gbk", "GB2312", "GB18030", " x-gbk ", "gb_2312-80"] {
            #expect(NovelHost.encoding(label) == canonical)
            let encodedResult = try host.answer("novel.encode", "{\"text\":\"中文\",\"encoding\":\"\(label)\"}")
            let encoded = try #require(encodedResult ?? nil)
            #expect(Data(base64Encoded: encoded) == expected)
            let decoded = try host.answer("novel.decode", "{\"base64\":\"\(encoded)\",\"encoding\":\"\(label)\"}")
            #expect((decoded ?? nil) == "中文")
        }
    }

    @Test func missingAndUnknownEncodingLabelsFallBackToUTF8() throws {
        let host = NovelHost()
        for label in ["", "UTF-8", " utf8 ", "unknown-fixture-encoding"] {
            #expect(NovelHost.encoding(label) == .utf8)
            let answer = try host.answer("novel.encode", "{\"text\":\"測試\",\"encoding\":\"\(label)\"}")
            #expect((answer ?? nil) == Data("測試".utf8).base64EncodedString())
        }
        #expect(NovelHost.encoding(nil) == .utf8)
        let absent = try host.answer("novel.encode", #"{"text":"測試"}"#)
        #expect((absent ?? nil) == Data("測試".utf8).base64EncodedString())
    }

    @Test func malformedUTF8UsesTheExistingReplacementCharacterFallback() throws {
        let host = NovelHost()
        let encoded = Data([0xFF, 0x41]).base64EncodedString()
        let answer = try host.answer("novel.decode", "{\"base64\":\"\(encoded)\",\"encoding\":\"utf8\"}")
        #expect((answer ?? nil) == "\u{FFFD}A")
    }
}
