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
    #expect(SourceSwitch.episode(for: playing[0], among: playing, in: []) == nil)
}
