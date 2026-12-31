import Foundation
import Testing
@testable import TVCore

/// #256: credits and their links, Bilibili's ids, subtitles and skip segments.
@Suite struct BilibiliAPITests {

    /// A reply to a reply is sent into the same thread and names whom it answers.
    @Test func commentsAreSentWhereTheyBelong() throws {
        func made(_ id: Int, _ name: String) throws -> BilibiliAPI.Comment {
            try #require(BilibiliAPI.comment(["rpid": .number(Double(id)), "mid": .number(7), "member": .object(["uname": .string(name)])]))
        }
        let root = try made(10, "甲"), answer = try made(11, "乙")
        #expect(root.mid == 7)
        #expect(BilibiliAPI.commentFields("好", aid: 5, root: nil, to: nil) == ["type": "1", "oid": "5", "plat": "1", "message": "好"])
        #expect(BilibiliAPI.commentFields("好", aid: 5, root: root, to: root) == ["type": "1", "oid": "5", "plat": "1", "message": "好", "root": "10", "parent": "10"])
        #expect(BilibiliAPI.commentFields("好", aid: 5, root: root, to: answer) == ["type": "1", "oid": "5", "plat": "1", "message": "回复 @乙 :好", "root": "10", "parent": "11"])
    }

    @Test func commentLikeStateAndFields() throws {
        let liked = try #require(BilibiliAPI.comment(["rpid": .number(42), "mid": .number(7), "like": .number(9), "action": .number(1)]))
        let unliked = try #require(BilibiliAPI.comment(["rpid": .number(43), "mid": .number(7), "like": .number(3), "action": .number(0)]))
        #expect(liked.liked)
        #expect(liked.likes == 9)
        #expect(!unliked.liked)
        #expect(BilibiliAPI.likeCommentFields(42, aid: 99, liked: true) == ["type": "1", "oid": "99", "rpid": "42", "action": "1"])
        #expect(BilibiliAPI.likeCommentFields(42, aid: 99, liked: false) == ["type": "1", "oid": "99", "rpid": "42", "action": "0"])
    }

    @Test func csrfComesFromTheAccountCookie() {
        #expect(BilibiliAPI.csrf("SESSDATA=a; bili_jct=token; DedeUserID=1") == "token")
        #expect(BilibiliAPI.csrf("SESSDATA=a") == nil)
        #expect(BilibiliAPI.language("ai-zh") == "zh")
        #expect(BilibiliAPI.language("en-US") == "en-US")
    }

    @Test func bilibiliSubtitlesAreRead() throws {
        let bcc = #"{"font_size":0.4,"body":[{"from":1.5,"to":3,"location":2,"content":"你好 <世界> & 朋友"},{"from":0.2,"to":1,"content":"第一句"},{"from":4,"to":5,"content":""}]}"#
        let document = try SubtitleDocument(id: "a", name: "中文（自动生成）", data: Data(bcc.utf8), format: "application/json")
        #expect(document.cues.map(\.text) == ["第一句", "你好 <世界> & 朋友"])
        #expect(document.cues.first?.start == 200_000)
        #expect(document.texts(at: 2_000_000) == ["你好 <世界> & 朋友"])
        // Not every JSON file is BCC.
        #expect(SubtitleFile.bccCues(#"{"a":1}"#) == nil)
        #expect(SubtitleFile.bccCues("1\n00:00:01,000 --> 00:00:02,000\nhi") == nil)
    }

    @Test func skipSegmentsComeFromThePlayResult() {
        let value: JSONValue = .array([
            .object(["start": .number(89), "end": .number(179), "type": .string("intro")]),
            .object(["start": .number(1294), "end": .number(1385), "type": .string("outro")]),
            .object(["start": .number(5), "end": .number(5), "type": .string("intro")]),
            .object(["start": .number(1), "end": .number(2), "type": .string("recap")]),
        ])
        let skips = PlaybackSkip.parse(value)
        #expect(skips == [PlaybackSkip(start: 89, end: 179, kind: .intro), PlaybackSkip(start: 1294, end: 1385, kind: .outro)])
        #expect(PlaybackSkip.current(skips, at: 88) == nil)
        #expect(PlaybackSkip.current(skips, at: 100)?.kind == .intro)
        // Not in its last second, where skipping would only stutter.
        #expect(PlaybackSkip.current(skips, at: 178.5) == nil)
        #expect(PlaybackSkip.current(skips, at: 1300)?.kind == .outro)
        #expect(PlaybackSkip.parse(nil).isEmpty)
    }
}
