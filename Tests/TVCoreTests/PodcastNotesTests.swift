import Foundation
import Testing
@testable import TVCore

// Podcasts: the show's own lines that open or close every episode's notes come off before the notes are shown.

private let intro = "📙 欢迎来到《投资ABC》，这是一档由 有知有行 出品的播客节目。\n"
private let outro = "\n\n关注我们：微信公众号「有知有行」。"

@Test func podcastNotesFindTheShowsOpeningLines() {
    let notes = [
        intro + "本期我们聊了指数基金。",
        intro + "本期我们聊了债券。",
        intro + "本期我们聊了退休规划。" + outro,
        intro + "本期我们聊了房贷。" + outro,
        intro + "本期嘉宾：老王。" + outro,
    ]
    let boilerplate = PodcastNotes.boilerplate(notes)
    // The shared "本期我们聊了" is the episodes' own opening, not the show's: it stops at the line's end.
    #expect(boilerplate.head == intro)
    #expect(boilerplate.tail == outro)
    #expect(PodcastNotes.clean(notes[0], removing: boilerplate) == "本期我们聊了指数基金。")
    // Three of five close with the same lines: the show's too.
    #expect(PodcastNotes.clean(notes[2], removing: boilerplate) == "本期我们聊了退休规划。")
    #expect(PodcastNotes.clean(notes[4], removing: boilerplate) == "本期嘉宾：老王。")
}

@Test func podcastNotesFindTheShowsClosingLines() {
    let notes = ["Part one of the story.", "We talk to Ann.", "A quiet week.", "Questions from you."].map {
        $0 + "\n\nFollow us on the web at example.com. Thanks for listening!"
    }
    let boilerplate = PodcastNotes.boilerplate(notes)
    #expect(boilerplate.head.isEmpty)
    #expect(boilerplate.tail.trimmingCharacters(in: .whitespacesAndNewlines) == "Follow us on the web at example.com. Thanks for listening!")
    #expect(notes.map { PodcastNotes.clean($0, removing: boilerplate) } == ["Part one of the story.", "We talk to Ann.", "A quiet week.", "Questions from you."])
}

@Test func podcastNotesKeepTextOnlyAFewEpisodesShare() {
    // Two of six alike is no show-wide boilerplate; nor are fewer than three notes at all.
    let notes = [intro + "一", intro + "二", "三期内容。", "四期内容。", "五期内容。", "六期内容。"]
    #expect(PodcastNotes.boilerplate(notes) == .none)
    #expect(PodcastNotes.boilerplate([intro + "一", intro + "二"]) == .none)
    // Episodes opening with the same words but no line or sentence end in common keep them.
    let alike = ["Today we talk about bonds", "Today we talk about stocks", "Today we talk about gold"]
    #expect(PodcastNotes.boilerplate(alike) == .none)
}

@Test func podcastNotesOnlyBoilerplateLeaveNothing() {
    let notes = [intro, intro, intro + "本期：特别节目。"]
    let boilerplate = PodcastNotes.boilerplate(notes)
    #expect(PodcastNotes.clean(notes[0], removing: boilerplate) == nil)
    #expect(PodcastNotes.clean(notes[2], removing: boilerplate) == "本期：特别节目。")
    #expect(PodcastNotes.clean(nil) == nil)
}

@Test func podcastNotesDropLeadingEmoji() {
    #expect(PodcastNotes.clean("🎙️ 新的一期") == "新的一期")
    #expect(PodcastNotes.clean("❤️📙  Notes") == "Notes")
    #expect(PodcastNotes.clean("1984 is a book") == "1984 is a book")
    #expect(PodcastNotes.clean("#42: numbers") == "#42: numbers")
    #expect(PodcastNotes.withoutLeadingEmoji("© 2026 Example") == "© 2026 Example")
}
