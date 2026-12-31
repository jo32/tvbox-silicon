import Foundation
import Testing
@testable import TVCore

/// The Following Calendar opens a show's page, which must come back to the source last chosen for it (#5853).
@Test func titleChoicePrefersTheRememberedSource() {
    let remembered = "slow\u{1F}old-copy"
    #expect(TitleChoice.preferred(remembered: remembered, among: ["fast\u{1F}a", "slow\u{1F}old-copy"]) == remembered)
    // The source re-listed the show (a new season's entry): its copy still wins over the search's best.
    #expect(TitleChoice.preferred(remembered: remembered, among: ["fast\u{1F}a", "slow\u{1F}season-2"]) == "slow\u{1F}season-2")
    #expect(TitleChoice.preferred(remembered: remembered, among: ["fast\u{1F}a"]) == "fast\u{1F}a")
    #expect(TitleChoice.preferred(remembered: nil, among: ["fast\u{1F}a"]) == "fast\u{1F}a")
    #expect(TitleChoice.isRemembered("slow\u{1F}season-2", remembered: remembered))
    #expect(!TitleChoice.isRemembered("fast\u{1F}a", remembered: remembered))
}

@Test func titleChoiceWaitsOnlyForAnUnansweredRememberedSource() {
    let remembered = "slow\u{1F}old-copy", arrived = ["fast\u{1F}a"]
    func waits(_ ids: [String], finished: Bool = false, expired: Bool = false, answered: Bool = false) -> Bool {
        TitleChoice.waitsForRemembered(remembered: remembered, among: ids, finished: finished,
                                       graceExpired: expired, rememberedAnswered: answered)
    }
    // A decisive match from another source arrived first: hold the automatic pick for the grace.
    #expect(waits(arrived))
    #expect(!waits(arrived, answered: true))
    #expect(!waits(arrived, finished: true))
    #expect(!waits(arrived, expired: true))
    #expect(!waits(arrived + ["slow\u{1F}season-2"]))
    #expect(!TitleChoice.waitsForRemembered(remembered: nil, among: arrived, finished: false,
                                             graceExpired: false, rememberedAnswered: false))
}

/// One key for every title, capped: remembering a source never writes a defaults key per show.
@Test func titleChoiceKeepsOneBoundedKey() throws {
    let suite = "title-choice." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    for index in 0...TitleChoice.limit {
        TitleChoice.remember(source: "s\(index)\u{1F}copy", for: "tv:\(index)", defaults: defaults,
                             now: Date(timeIntervalSince1970: TimeInterval(index)), incognito: Incognito(defaults: defaults))
    }
    #expect(TitleChoice.load(defaults).count == TitleChoice.limit)
    #expect(TitleChoice.source(for: "tv:0", defaults: defaults) == nil)
    #expect(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("discover.") } == [TitleChoice.key])
}
