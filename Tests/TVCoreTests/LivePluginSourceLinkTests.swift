import Foundation
import Testing
@testable import TVCore

@Test func livePluginSourceLinkPreservesItsEncodedAddressWithoutImportingIt() throws {
    let source = "https://example.invalid/index.json?mode=test&label=a%20b"
    var components = URLComponents()
    components.scheme = "yingxia"
    components.host = "install-source"
    components.queryItems = [URLQueryItem(name: "source", value: "  \(source)  ")]
    let url = try #require(components.url)
    let link = try #require(LivePluginSourceLink(url))
    #expect(link.source == source)
    #expect(link.id == source)
    #expect(SubscriptionImportLink(url) == nil)
}

@Test func livePluginSourceLinkRefusesUnrelatedRoutesAndInvalidSourceValues() throws {
    for text in [
        "yingxia://import?source=https%3A%2F%2Fexample.invalid%2Findex.json",
        "https://example.invalid/install-source?source=https%3A%2F%2Fexample.invalid%2Findex.json",
        "yingxia://install-source",
        "yingxia://install-source?source=%20%20",
        "yingxia://install-source?source=file%3A%2F%2F%2Fexample.json",
        "yingxia://install-source?source=not%20a%20source"
    ] {
        let url = try #require(URL(string: text))
        #expect(LivePluginSourceLink(url) == nil, "\(text)")
    }
}
