import Foundation
import Testing
@testable import TVCore

struct LiveCatalogNumberTests {
    private func makePlatform() throws -> LivePlatform {
        try #require(LivePlatform(json: [
            "id": .string("test"), "scheme": .string("test-live"),
            "api": .string("https://example.invalid/live.js")
        ]))
    }

    @Test func roomCountsRejectInvalidNumericValues() throws {
        let platform = try makePlatform()
        let invalid: [Double] = [.nan, .infinity, -.infinity, -1, 0, Double(Int.max), 1e300]
        for number in invalid {
            let plugin = try #require(LivePluginCatalog.room(platform, [
                "roomId": .string("123"), "liveWatchedCount": .number(number)
            ], area: "test"))
            let script = try #require(LiveRoom(platform: platform, json: [
                "id": .string("123"), "online": .number(number)
            ]))
            #expect(plugin.online == 0)
            #expect(script.online == 0)
        }
    }

    @Test func roomCountsPreserveValidNumericsAndTruncation() throws {
        let platform = try makePlatform()
        let largest = Double(Int.max).nextDown
        let values: [(Double, Int)] = [(0.9, 0), (1, 1), (42.9, 42), (largest, Int(largest))]
        for (number, expected) in values {
            let plugin = try #require(LivePluginCatalog.room(platform, [
                "roomId": .string("123"), "liveWatchedCount": .number(number)
            ], area: "test"))
            let script = try #require(LiveRoom(platform: platform, json: [
                "id": .string("123"), "online": .number(number)
            ]))
            #expect(plugin.online == expected)
            #expect(script.online == expected)
        }
    }

    @Test func textPopularityKeepsSuffixesAndRejectsOverflow() throws {
        let platform = try makePlatform()
        let values: [(String?, Int)] = [
            (nil, 0), ("", 0), ("unknown", 0), ("NaN", 0), ("inf", 0), ("-inf", 0),
            ("-1.2万", 0), ("1e300亿", 0), ("1e308万", 0), ("9.223372036854776e18", 0),
            (" 42.9 ", 42), ("1.2万", 12_000), ("0.25亿", 25_000_000)
        ]
        for (value, expected) in values {
            #expect(LiveText.count(value) == expected)
            var json: [String: JSONValue] = ["roomId": .string("123")]
            if let value { json["liveWatchedCount"] = .string(value) }
            let room = try #require(LivePluginCatalog.room(platform, json, area: "test"))
            #expect(room.online == expected)
        }
        let script = try #require(LiveRoom(platform: platform, json: [
            "id": .string("123"), "online": .string("NaN")
        ]))
        #expect(script.online == 0)
        let validScript = try #require(LiveRoom(platform: platform, json: [
            "id": .string("123"), "online": .string("42.9")
        ]))
        #expect(validScript.online == 42)
    }
}
