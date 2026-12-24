import Foundation
import Testing
@testable import TVCore

// Recommendations (a title with a note) on people's profiles, and the web links that share them
// (yingxia-accounts src/social.ts; the website renders /u/ and /r/).

private let profileJSON = #"""
{"id":"e00000000000000000000000","name":"Mei","avatar":null,"tier":"pro","tierUntil":null,"memberSince":1795239984,
"providers":["telegram"],"points":{"total":12,"days":10,"sent":2,"fixed":0,"adopted":0,"pullRequests":0},
"history":false,"watched":null,
"recommendations":{"count":31,"items":[{"id":"aB3dE5gH7j","work":"movie:603","note":"Still the best.","created":1796000000,"updated":1796000100},
{"id":"Zx9Yw8Vu7T","work":"tv:1399","note":"","created":1795000000,"updated":1795000000}]}}
"""#

@Test func profileDecodesItsRecommendationsEvenWithHistoryHidden() throws {
    let profile = try JSONDecoder().decode(Audience.Profile.self, from: Data(profileJSON.utf8))
    #expect(profile.history == false && profile.watched == nil)
    #expect(profile.recommendations?.count == 31 && profile.recommendations?.items.count == 2)
    let first = try #require(profile.recommendations?.items.first)
    #expect(first.id == "aB3dE5gH7j" && first.note == "Still the best." && first.updated == 1_796_000_100)
    #expect(first.title?.type == .movie && first.title?.id == 603)
    #expect(profile.recommendations?.items.last?.title?.type == .tv)
}

@Test func profileFromAServerBeforeRecommendationsStillDecodes() throws {
    let older = profileJSON.replacingOccurrences(of: #""recommendations":"#, with: #""unused":"#)
    let profile = try JSONDecoder().decode(Audience.Profile.self, from: Data(older.utf8))
    #expect(profile.recommendations == nil && profile.name == "Mei")
}

@Test func recommendationPageAndUpdatedAreOptional() throws {
    let page = try JSONDecoder().decode(Audience.RecommendationPage.self, from: Data(
        #"{"count":61,"items":[{"id":"aB3dE5gH7j","work":"movie:603","note":"x","created":1796000000}],"next":60}"#.utf8))
    #expect(page.next == 60 && page.items.first?.updated == nil)
    #expect(Audience.title(of: "book:1") == nil && Audience.title(of: "tv:x") == nil)
}

@Test func accountSocialCarriesThePublicProfileID() throws {
    let social = try JSONDecoder().decode(Account.Social.self, from: Data(
        #"{"id":"e00000000000000000000000","avatar":null,"sharing":true,"history":true}"#.utf8))
    #expect(social.id == "e00000000000000000000000")
    // A server from before: no ID.
    let older = try JSONDecoder().decode(Account.Social.self, from: Data(#"{"avatar":null,"sharing":true}"#.utf8))
    #expect(older.id == nil && older.showsHistory)
}

@Test func shareLinksPointAtTheWebsite() {
    #expect(Audience.shareURL(person: "e00000000000000000000000").absoluteString == "https://yingxia.getmegaportal.com/u/e00000000000000000000000")
    #expect(Audience.shareURL(recommendation: "aB3dE5gH7j").absoluteString == "https://yingxia.getmegaportal.com/r/aB3dE5gH7j")
}

@Test func refusedNotesSayWhy() {
    let reasons = ["note_too_long", "note_link", "bad_note"]
    let messages = Set(reasons.map { AccountService.Failure.note($0).errorDescription ?? "" })
    #expect(messages.count == reasons.count && !messages.contains(""))
}

// Discover's Most Commented on Yingxia shelf (yingxia-accounts GET /v1/commented).
@Test func mostCommentedDecodesWorksWithTheirNotesAndWriters() throws {
    let list = try JSONDecoder().decode(Audience.Commented.self, from: Data(#"""
    {"days":30,"works":[
    {"work":"tv:324502","count":3,"notes":[
     {"id":"UoeWA8G3jc","note":"Rough, but fun.","created":1796999389,"updated":1797000000,
      "person":{"id":"f0077cf2a1ef34b2ecff1f14","name":"Kusu","avatar":"https://example.com/a.jpg?v=1","tier":"pro"}},
     {"id":"F2SB28iFzx","note":"还不错","created":1796951574,"person":{"id":"8b462c14b956992de7112464","name":"","avatar":null,"tier":"member"}}]},
    {"work":"book:1","count":1,"notes":[]}]}
    """#.utf8))
    #expect(list.days == 30 && list.works.count == 2)
    let first = try #require(list.works.first)
    #expect(first.count == 3 && first.notes.count == 2 && first.title?.type == .tv && first.title?.id == 324_502)
    #expect(first.notes[0].person.isPro && first.notes[0].updated == 1_797_000_000 && first.notes[0].person.avatar != nil)
    // A note without `updated`, and a writer without a name, still decode; the shelf shows the stand-in name.
    #expect(first.notes[1].updated == nil && first.notes[1].person.avatar == nil && first.notes[1].person.shownName == L10n.text("Yingxia Viewer"))
    // A work this app doesn't know has no title, so the shelf leaves it out.
    #expect(list.works[1].title == nil)
}

// A title's page: the notes people wrote on it (yingxia-accounts GET /v1/works/<work>/notes).
@Test func titleNotesDecodeAPageWithItsNext() throws {
    let page = try JSONDecoder().decode(Audience.Notes.self, from: Data(#"""
    {"work":"movie:603","count":31,"notes":[
     {"id":"UoeWA8G3jc","note":"Still the best.","created":1796999389,"updated":1797000000,
      "person":{"id":"f0077cf2a1ef34b2ecff1f14","name":"Kusu","avatar":"https://example.com/a.jpg?v=1","tier":"core"}},
     {"id":"F2SB28iFzx","note":"还不错","created":1796951574,"person":{"id":null,"name":"","avatar":null,"tier":"member"}}],
    "next":30}
    """#.utf8))
    #expect(page.work == "movie:603" && page.count == 31 && page.next == 30 && page.notes.count == 2)
    #expect(page.notes[0].person.isCore && page.notes[0].updated == 1_797_000_000 && page.notes[0].person.id == "f0077cf2a1ef34b2ecff1f14")
    // No profile to open, no updated time, no name: still a note, under the stand-in name.
    #expect(page.notes[1].person.id == nil && page.notes[1].updated == nil && page.notes[1].person.shownName == L10n.text("Yingxia Viewer"))
    let last = try JSONDecoder().decode(Audience.Notes.self, from: Data(#"{"work":"tv:1399","count":0,"notes":[],"next":null}"#.utf8))
    #expect(last.next == nil && last.notes.isEmpty)
}

@Test func aStackTurnsThroughEveryoneThreeAtATime() {
    // Three or fewer stay as they are; the newest three show first, the newest in front.
    #expect(Audience.Summary.shown(of: 0, turn: 3) == [])
    #expect(Audience.Summary.shown(of: 2, turn: 5) == [0, 1])
    #expect(Audience.Summary.shown(of: 3, turn: 5) == [0, 1, 2])
    #expect(Audience.Summary.shown(of: 5, turn: 0) == [0, 1, 2])
    for count in 4...8 {
        var seen = Set<Int>()
        for turn in 0..<count {
            let now = Audience.Summary.shown(of: count, turn: turn), next = Audience.Summary.shown(of: count, turn: turn + 1)
            #expect(Set(now).count == 3)
            // One comes in at the front, the others move back a place: what the layers' animation counts on.
            #expect(Array(next.dropFirst()) == Array(now.dropLast()))
            seen.formUnion(now)
        }
        #expect(seen.count == count)
        #expect(Audience.Summary.shown(of: count, turn: count) == Audience.Summary.shown(of: count, turn: 0))
    }
}
