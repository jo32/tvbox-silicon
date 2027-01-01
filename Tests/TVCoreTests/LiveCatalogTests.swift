import Foundation
import Testing
@testable import TVCore

/// A live script's numbers are untrusted: one past what an `Int` holds (or an infinity named as a
/// string) reads as unknown, never as a crash.
@Test func liveNumbersPastAnIntReadAsUnknown() throws {
    #expect(LiveText.whole(.number(1e30)) == nil)
    #expect(LiveText.whole(.number(-1e30)) == nil)
    #expect(LiveText.whole(.string("inf")) == nil)
    #expect(LiveText.whole(.string("1e30")) == nil)
    #expect(LiveText.whole(.number(123.9)) == 123)
    #expect(LiveText.whole(.number(-5)) == -5)
    #expect(LiveText.whole(nil) == nil)
    #expect(LiveText.count("1.2万") == 12_000)
    #expect(LiveText.count("1e30万") == 0)

    let platform = try #require(LivePlatform(json: ["id": .string("test"), "scheme": .string("test-live"),
                                                     "api": .string("./live.js")]))
    let room = try #require(LiveRoom(platform: platform, json: ["id": .string("1"), "online": .number(1e30)]))
    #expect(room.online == 0)
    let busy = try #require(LiveRoom(platform: platform, json: ["id": .string("2"), "online": .number(42)]))
    #expect(busy.online == 42)
}
