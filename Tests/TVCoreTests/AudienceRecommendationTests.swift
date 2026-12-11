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

@Test func audienceDisplaySettingDefaultsOnAndRespectsToggle() {
    let suite = "test.audienceDisplay.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    #expect(AudienceDisplaySetting.isOn(defaults))
    defaults.set(false, forKey: AudienceDisplaySetting.key)
    #expect(!AudienceDisplaySetting.isOn(defaults))
    defaults.set(true, forKey: AudienceDisplaySetting.key)
    #expect(AudienceDisplaySetting.isOn(defaults))
}
