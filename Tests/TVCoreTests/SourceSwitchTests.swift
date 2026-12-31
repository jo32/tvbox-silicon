import Foundation
import Testing
@testable import TVCore

private func episodes(_ names: [String], flag: String = "线路一") -> [Episode] {
    names.enumerated().map { Episode(id: "\(flag)-\($0.offset)", name: $0.element, address: "https://media.example/\($0.offset).m3u8", flag: flag) }
}

/// Change Source in the player (#3981) carries on with the same episode on the other source.
@Test func sourceSwitchKeepsTheEpisode() {
    let playing = episodes(["第1集", "第2集", "第3集"])
    // By its number, whatever the other source calls it and wherever its list starts.
    let other = episodes(["EP02", "EP03", "EP04"], flag: "高清")
    #expect(SourceSwitch.episode(for: playing[2], among: playing, in: other)?.name == "EP03")
    // A number the other copy doesn't have yet: nothing, rather than another episode.
    #expect(SourceSwitch.episode(for: playing[0], among: playing, in: other) == nil)
    // Names without numbers: the same place in the line.
    let named = episodes(["序章", "开端", "结局"])
    let otherNamed = episodes(["Prologue", "Opening", "Ending"], flag: "B")
    #expect(SourceSwitch.episode(for: named[1], among: named, in: otherNamed)?.name == "Opening")
    // A film: the other copy's first file, even when it calls it something else.
    let film = episodes(["HD中字"])
    #expect(SourceSwitch.episode(for: film[0], among: film, in: episodes(["正片"], flag: "x"))?.name == "正片")
    // Seasons named on both sides: S02E03 is the other copy's S02E03, not the S01E03 ahead of it.
    let seasons = episodes(["S02E02", "S02E03", "S02E04"])
    let mixed = episodes(["S01E03", "S02E03", "S03E03"], flag: "全季")
    #expect(SourceSwitch.episode(for: seasons[1], among: seasons, in: mixed)?.name == "S02E03")
    // No episode of the playing season: nothing, rather than the same number of another season.
    #expect(SourceSwitch.episode(for: seasons[1], among: seasons, in: episodes(["S01E03"], flag: "一季")) == nil)
    // The other copy names no seasons: the number alone still matches, as before.
    #expect(SourceSwitch.episode(for: seasons[1], among: seasons, in: other)?.name == "EP03")
    #expect(SourceSwitch.episode(for: playing[0], among: playing, in: []) == nil)
}

@Test func sourceSwitchMatchesSavedHistoryEpisodeName() {
    let numbered = episodes(["EP02", "EP03", "EP04"], flag: "高清")
    #expect(SourceSwitch.episode(named: "第3集", in: numbered)?.name == "EP03")
    #expect(SourceSwitch.episode(named: "第1集", in: numbered) == nil)
    let mixed = episodes(["S01E03", "S02E03", "S03E03"], flag: "全季")
    #expect(SourceSwitch.episode(named: "S02E03", in: mixed)?.name == "S02E03")
    #expect(SourceSwitch.episode(named: "S02E03", in: episodes(["S01E03"], flag: "一季")) == nil)
    #expect(SourceSwitch.episode(named: "HD中字", in: episodes(["正片"], flag: "x"))?.name == "正片")
    #expect(SourceSwitch.episode(named: "第3集", in: []) == nil)
    // Never the first episode for one it can't place.
    #expect(SourceSwitch.episode(named: "花絮", in: numbered) == nil)
    #expect(SourceSwitch.episode(named: "第12集", in: episodes(["正片"], flag: "x")) == nil)
}
