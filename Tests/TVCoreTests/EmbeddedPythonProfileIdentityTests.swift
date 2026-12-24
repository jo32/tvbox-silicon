#if os(iOS) || os(tvOS)
import Foundation
import Testing
@testable import TVCore

@Test func embeddedPythonProfileIdentityIsStableForTheSameMetadata() throws {
    let script = try #require(URL(string: "https://example.invalid/spider.py"))
    let origin = try #require(URL(string: "https://example.invalid/playlist.json"))
    let first = Site(key: "example", name: "Original", type: 3, api: "spider.py",
                     raw: ["key": .string("example"), "ext": .object(["a": .number(1), "b": .string("two")])])
    let reordered = Site(key: "example", name: "Viewer alias", type: 3, api: "spider.py",
                         raw: ["ext": .object(["b": .string("two"), "a": .number(1)]), "key": .string("example")])
    let original = try EmbeddedPythonHost.profileKey(site: first, scriptURL: script, origin: origin)
    let repeated = try EmbeddedPythonHost.profileKey(site: reordered, scriptURL: script, origin: origin)
    #expect(original == repeated)
    #expect(original.count == 64)
    #expect(original.allSatisfy { $0.isHexDigit })
}

@Test func embeddedPythonProfileIdentitySeparatesDistinctSourceMetadata() throws {
    let script = try #require(URL(string: "https://example.invalid/spider.py"))
    let otherScript = try #require(URL(string: "https://example.invalid/other.py"))
    let origin = try #require(URL(string: "https://example.invalid/playlist.json"))
    let otherOrigin = try #require(URL(string: "https://other.invalid/playlist.json"))
    let source = Site(key: "example", name: "Example", type: 3, api: "spider.py", raw: ["ext": .string("one")])
    let otherKey = Site(key: "other", name: "Example", type: 3, api: "spider.py", raw: ["ext": .string("one")])
    let otherAPI = Site(key: "example", name: "Example", type: 3, api: "alias.py", raw: ["ext": .string("one")])
    let otherRaw = Site(key: "example", name: "Example", type: 3, api: "spider.py", raw: ["ext": .string("two")])
    let identities = [
        try EmbeddedPythonHost.profileKey(site: source, scriptURL: script, origin: origin),
        try EmbeddedPythonHost.profileKey(site: source, scriptURL: script, origin: otherOrigin),
        try EmbeddedPythonHost.profileKey(site: source, scriptURL: otherScript, origin: origin),
        try EmbeddedPythonHost.profileKey(site: otherKey, scriptURL: script, origin: origin),
        try EmbeddedPythonHost.profileKey(site: otherAPI, scriptURL: script, origin: origin),
        try EmbeddedPythonHost.profileKey(site: otherRaw, scriptURL: script, origin: origin)
    ]
    #expect(Set(identities).count == identities.count)
}
#endif
