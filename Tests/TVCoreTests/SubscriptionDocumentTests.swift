import Foundation
import Testing
@testable import TVCore

struct SubscriptionDocumentTests {
    @Test func bomAndCommentsLeaveQuotedDelimitersAndEscapesIntact() throws {
        let source = #"""
        // header
        {
          # metadata
          "note": "https://example.invalid/a//b#fragment",
          "literal": "/* keep */ #keep //keep",
          "escaped": "a\"//b\\#c", // actual comment
          "marker": "Abcd1234**not-an-envelope",
          /* separator */
          "empty": {},
        }
        """#
        let decoded = try SubscriptionDocument.decode(Data([0xEF, 0xBB, 0xBF]) + Data(source.utf8))
        #expect(decoded == [
            "note": .string("https://example.invalid/a//b#fragment"),
            "literal": .string("/* keep */ #keep //keep"),
            "escaped": .string("a\"//b\\#c"),
            "marker": .string("Abcd1234**not-an-envelope"),
            "empty": .object([:])
        ])
    }

    @Test func trailingCommasAreRemovedOnlyOutsideStrings() throws {
        let source = #"""
        {
          "values": [1, 2, /* trailing array comma */],
          "object": {"end": "keep ,} and ,]", // trailing object comma
          },
          "nested": [{"a": [true,],},],
        }
        """#
        let decoded = try SubscriptionDocument.decode(Data(source.utf8))
        #expect(decoded == [
            "values": .array([.number(1), .number(2)]),
            "object": .object(["end": .string("keep ,} and ,]")]),
            "nested": .array([.object(["a": .array([.bool(true)])])])
        ])
        #expect(throws: (any Error).self) {
            try SubscriptionDocument.decode(Data(#"{"a": }"#.utf8))
        }
        #expect(throws: TVError.self) {
            try SubscriptionDocument.decode(Data(#"{"a": 1} /* unclosed"#.utf8))
        }
    }

    @Test func literalControlCharactersAndExistingEscapesDecodeWithoutDataLoss() throws {
        let controls = String((0..<32).map { Character(UnicodeScalar($0)!) })
        let source = "{\"value\":\"" + controls + #"" ,"escaped": "\t\n\u001f\\"}"#
        let decoded = try SubscriptionDocument.decode(Data(source.utf8))
        #expect(decoded["value"]?.string == controls)
        #expect(decoded["escaped"]?.string == "\t\n\u{001f}\\")
    }

    @Test func htmlRaisesTheSpecificUnsupportedConfigurationError() throws {
        let html = [
            Data("  \n<!DOCTYPE HTML><html>fixture</html>".utf8),
            Data([0xEF, 0xBB, 0xBF]) + Data("<HTML>fixture</HTML>".utf8)
        ]
        for input in html {
            do {
                _ = try SubscriptionDocument.decode(input)
                Issue.record("An HTML page was accepted as a subscription")
            } catch TVError.unsupported(let reason) {
                #expect(reason == L10n.text("The subscription server returned a web page instead of a configuration."))
            } catch {
                Issue.record("HTML should report unsupported configuration, got \(error)")
            }
        }
    }

    @Test func binaryEnvelopeHandlesWrappedBase64AndAnInnerBOM() throws {
        let payload = Data([0xEF, 0xBB, 0xBF]) + Data(#"""
        // fixture
        {"values": [1, 2,], "label": "測試"}
        """#.utf8)
        let encoded = payload.base64EncodedString()
        let wrapped = Data([0x89, 0x50, 0x4E, 0x47, 0xFF, 0x00])
            + Data(("AbCd1234**\r\n" + String(encoded.prefix(16)) + " \t\r\n" + String(encoded.dropFirst(16)) + "\n").utf8)
        let decoded = try SubscriptionDocument.decode(wrapped)
        #expect(decoded == ["values": .array([.number(1), .number(2)]), "label": .string("測試")])
        let invalid = Data([0xFF, 0x00]) + Data("AbCd1234**!not-base64".utf8)
        #expect(throws: TVError.self) { try SubscriptionDocument.decode(invalid) }
    }

    @Test func catVodCBCEnvelopeRoundTripsSyntheticConfiguration() throws {
        // The envelope carries uppercase/mixed-case text; its key and 13-byte IV
        // become lowercase ASCII padded with "0" to 16 bytes.
        let payload = Data([0xEF, 0xBB, 0xBF]) + Data(#"""
        // synthetic configuration only
        {"label":"測試", "items":[true, "/*literal*/",],}
        """#.utf8)
        let ciphertext = try ScriptCrypto.aes(encrypt: true, ecb: false, padding: true,
            key: Data("synthetickey0000".utf8), iv: Data("abcdefghijklm000".utf8), data: payload)
        let envelope = Data("$#SyntheticKey#$".utf8) + ciphertext + Data("AbCDefGHiJKLm".utf8)
        let hex = envelope.map { String(format: "%02X", $0) }.joined()
        #expect(hex.hasPrefix("2423"))
        let wrapped = " \n" + String(hex.prefix(18)) + "\r\n" + String(hex.dropFirst(18)) + "\n"
        let decoded = try SubscriptionDocument.decode(Data(wrapped.utf8))
        #expect(decoded == ["label": .string("測試"), "items": .array([.bool(true), .string("/*literal*/")])])
        // Removing a single hex digit must fail instead of yielding a partial document.
        #expect(throws: TVError.self) { try SubscriptionDocument.decode(Data(hex.dropLast().utf8)) }
    }
}
