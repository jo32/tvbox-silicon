import Foundation
import Testing
@testable import TVCore

private let phone = MessageFeed.Build(platform: "ios", appStore: false, version: "1.7.9", number: 28)
private let testFlight = MessageFeed.Build(platform: "ios", appStore: true, version: "1.7.7", number: 27)
private let now = MessageFeed.Message.date("2026-10-24T12:00:00Z")!

private func message(_ id: String = "m", platforms: [String]? = nil, channels: [String]? = nil, minVersion: String? = nil,
                     maxVersion: String? = nil, minBuild: Int? = nil, maxBuild: Int? = nil, start: String? = nil,
                     end: String? = nil) -> MessageFeed.Message {
    .init(id: id, title: "Title", body: "Body", platforms: platforms, channels: channels, minVersion: minVersion,
          maxVersion: maxVersion, minBuild: minBuild, maxBuild: maxBuild, start: start, end: end)
}

@Test func messagesFollowPlatformAndChannel() {
    #expect(!message(platforms: ["tvos", "macos"]).applies(to: phone, at: now))
    #expect(message(platforms: ["ios"]).applies(to: phone, at: now))
    #expect(message(channels: ["appstore"]).applies(to: testFlight, at: now))
    #expect(!message(channels: ["appstore"]).applies(to: phone, at: now))
    #expect(message(channels: ["direct"]).applies(to: phone, at: now))
}

@Test func messagesFollowVersionAndBuildBounds() {
    #expect(message(minVersion: "1.7.9").applies(to: phone, at: now))
    #expect(!message(minVersion: "1.7.10").applies(to: phone, at: now))
    #expect(message(maxVersion: "1.7.9").applies(to: phone, at: now))
    #expect(!message(maxVersion: "1.7.8").applies(to: phone, at: now))
    // TestFlight builds share a version; the build number picks the broken one.
    #expect(message(maxBuild: 27).applies(to: testFlight, at: now))
    #expect(!message(maxBuild: 27).applies(to: phone, at: now))
    #expect(!message(minBuild: 28).applies(to: testFlight, at: now))
}

/// The published file: a mistake there would hide every message, so check what a test can.
@Test func websiteMessagesAreValid() throws {
    let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../website/public/messages.json")
    let feed = try JSONDecoder().decode(MessageFeed.self, from: Data(contentsOf: url))
    #expect(Set(feed.messages.map(\.id)).count == feed.messages.count, "message IDs must be unique")
    for message in feed.messages {
        #expect(!message.title.text(language: "en").isEmpty && !message.body.text(language: "en").isEmpty, "\(message.id): empty text")
        #expect(Set(message.platforms ?? []).isSubset(of: ["macos", "ios", "tvos"]), "\(message.id): unknown platform")
        #expect(Set(message.channels ?? []).isSubset(of: ["direct", "appstore"]), "\(message.id): unknown channel")
        for time in [message.start, message.end].compactMap({ $0 }) {
            #expect(MessageFeed.Message.date(time) != nil, "\(message.id): \(time) is not an ISO 8601 date")
        }
    }
}
