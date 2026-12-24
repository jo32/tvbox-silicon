import Foundation
import Testing
@testable import TVCore

@Test func duplicateChannelMetadataUsesFirstProvidedValuePerLanguage() throws {
    let json = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
    {"api":"https://example.invalid/metadata.js",
     "channels":[{"id":"sample","name":"First","platforms":["qq"],"budget":12,
                  "names":{"en":"Name","ja":"First JP"},"details":{"en":"Details"},
                  "credit":{"en":"Credit"},"key":{"en":"Label"}},
                 {"id":"sample","name":"Second","platforms":["netease"],"budget":24,
                  "names":{"en":"Other","ko":"Second KO"},"details":{"ja":"Other JP"},
                  "credit":{"en":"Other credit","ja":"JP credit"},"key":{"ko":"KO label"}}]}
    """#.utf8))
    let listing = try #require(CloudMusic.Listing(json: json))
    let channel = try #require(listing.channels.first)
    #expect(listing.channels.count == 1)
    #expect(channel.fallbackName == "First")
    #expect(channel.platforms == [.qq, .netease])
    #expect(channel.budget == 12)
    #expect(channel.names == ["en": "Name", "ja": "First JP", "ko": "Second KO"])
    #expect(channel.details == ["en": "Details", "ja": "Other JP"])
    #expect(channel.credits == ["en": "Credit", "ja": "JP credit"])
    #expect(channel.keyLabels == ["en": "Label", "ko": "KO label"])
}

@Test func invalidChannelBudgetAndNonTextMetadataAreIgnored() throws {
    let json = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
    {"api":"https://example.invalid/metadata.js",
     "channels":[{"id":"zero","platforms":["qq"],"budget":0,
                  "names":{"en":true,"ja":null,"ko":"Name"}},
                 {"id":"negative","platforms":["netease"],"budget":-4},
                 {"id":"missing","platforms":["kuwo"]}]}
    """#.utf8))
    let listing = try #require(CloudMusic.Listing(json: json))
    #expect(listing.channels.count == 3)
    #expect(listing.channels.allSatisfy { $0.budget == nil })
    let zero = try #require(listing.channels.first)
    #expect(zero.names == ["ko": "Name"])
    #expect(zero.fallbackName == "zero")
}
