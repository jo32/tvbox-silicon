import Foundation
import Testing
@testable import TVCore

@Suite("Playback sync")
struct PlaybackSyncTests {
    // MARK: Offset maths

    @Test func aTappedLineLandsWhenItWasHeard() {
        // The line starts at 100 s in its own clock; the viewer heard it at 97.3 s and tapped at 97.6 s: it must show at
        // 97.3, 2.7 s earlier.
        #expect(PlaybackSyncMath.offset(lineStart: 100, heardAt: 97.6) == -2.7)
        // Late subtitles: heard at 52.3, the line is at 50: 2.3 s later.
        #expect(PlaybackSyncMath.offset(lineStart: 50, heardAt: 52.6) == 2.3)
        // A file made for another frame rate's cut is scaled first.
        #expect(PlaybackSyncMath.offset(lineStart: 100, scale: 1.001, heardAt: 100.4) == 0)
        #expect(PlaybackSyncMath.offset(lineStart: 10, heardAt: 10.3, reaction: 0) == 0.3)
    }

    @Test func aTappedLineStaysInRange() {
        #expect(PlaybackSyncMath.offset(lineStart: 500, heardAt: 10) == PlaybackSyncMath.subtitleRange.lowerBound)
        #expect(PlaybackSyncMath.offset(lineStart: 0, heardAt: 900) == PlaybackSyncMath.subtitleRange.upperBound)
        #expect(PlaybackSyncMath.offset(lineStart: .nan, heardAt: 10) == 0)
        #expect(PlaybackSyncMath.offset(lineStart: 1, scale: 0, heardAt: 10) == 0)
    }

    @Test func clampingGoesToWholeTenths() {
        #expect(PlaybackSyncMath.clamp(0.04, to: -1...1) == 0)
        #expect(PlaybackSyncMath.clamp(-0.06, to: -1...1) == -0.1)
        #expect(PlaybackSyncMath.clamp(0.26, to: -1...1) == 0.3)
        #expect(PlaybackSyncMath.clamp(7, to: -5...5) == 5)
        #expect(PlaybackSyncMath.clamp(.infinity, to: -5...5) == 0)
        // Steps of a tenth there and back come to exactly zero (#6303).
        var value = 0.0
        for _ in 0..<7 { value = PlaybackSyncMath.clamp(value + 0.1, to: -5...5) }
        #expect(value == 0.7)
        for _ in 0..<7 { value = PlaybackSyncMath.clamp(value - 0.1, to: -5...5) }
        #expect(value == 0)
    }

    @Test func theReadoutSaysEarlierOrLater() {
        #expect(PlaybackSyncMath.readout(.subtitles, -0.8) == L10n.text("Subtitles %@ s earlier", "0.8"))
        #expect(PlaybackSyncMath.readout(.subtitles, 1.26) == L10n.text("Subtitles %@ s later", "1.3"))
        #expect(PlaybackSyncMath.readout(.sound, 0.3) == L10n.text("Sound %@ s later", "0.3"))
        #expect(PlaybackSyncMath.readout(.sound, -2) == L10n.text("Sound %@ s earlier", "2.0"))
        #expect(PlaybackSyncMath.readout(.subtitles, 0.01) == L10n.text("No subtitle offset"))
        #expect(PlaybackSyncMath.readout(.sound, -0.0) == L10n.text("No sound offset"))
        #expect(!PlaybackSyncMath.readout(.sound, 0.3).contains("+"))
        #expect(PlaybackSyncMath.tickLabel(0) == "0")
        #expect(PlaybackSyncMath.tickLabel(2) == "+2")
        #expect(PlaybackSyncMath.tickLabel(-3) == "-3")
    }

    @Test func aetherEngineCarriesLessSound() {
        #expect(PlaybackSyncMath.soundRange(aether: true) == -2...2)
        #expect(PlaybackSyncMath.soundRange(aether: false) == PlaybackSyncMath.soundRange)
        #expect(SubtitleDelay.range == -30...30)
    }

    // MARK: Ruler

    @Test func theRulerFollowsTheFinger() {
        let ruler = SyncRuler(spacing: 10, detent: 20, range: -5...5)
        // Dragging left brings the later ticks to the mark.
        #expect(ruler.value(dragging: -30, from: 0) == 0.1)
        #expect(ruler.value(dragging: -40, from: 0) == 0.2)
        #expect(ruler.value(dragging: 40, from: 0) == -0.2)
        // From 1 s, dragging right by three ticks.
        #expect(ruler.value(dragging: 30, from: 1) == 0.7)
        #expect(ruler.value(dragging: -10_000, from: 0) == 5)
    }

    @Test func zeroHoldsOnLongerThanOtherTicks() {
        let ruler = SyncRuler(spacing: 10, detent: 20, range: -5...5)
        // Twenty points past zero still read zero; a tick elsewhere is ten points.
        #expect(ruler.value(dragging: -20, from: 0) == 0)
        #expect(ruler.value(dragging: 20, from: 0) == 0)
        #expect(ruler.value(dragging: 20, from: 1) == 0.8)
        // Coming back from 0.3 lands on 0 and stays through the detent.
        #expect(ruler.value(dragging: 30, from: 0.3) == 0)
        #expect(ruler.value(dragging: 50, from: 0.3) == 0)
        #expect(ruler.value(dragging: 80, from: 0.3) == -0.1)
        // Positions round-trip.
        for value in stride(from: -2.0, through: 2.0, by: 0.1) {
            let tidy = PlaybackSyncMath.clamp(value, to: -5...5)
            #expect(ruler.value(at: ruler.position(of: tidy)) == tidy)
        }
    }

    @Test func aStepIsATenth() {
        let ruler = SyncRuler(range: -2...2)
        #expect(ruler.value(stepping: 1, from: 0) == 0.1)
        #expect(ruler.value(stepping: -3, from: 0.1) == -0.2)
        #expect(ruler.value(stepping: 5, from: 1.9) == 2)
    }

    // MARK: Lines

    private let lines = (0..<20).map { SyncLine(start: Double($0) * 5, end: Double($0) * 5 + 3, text: "line \($0)") }

    @Test func theListCentresOnTheLineAtTheClock() {
        let around = SyncLine.around(lines, time: 51, before: 2, after: 2)
        #expect(around.map(\.text) == ["line 8", "line 9", "line 10", "line 11", "line 12"])
        #expect(SyncLine.around(lines, time: -10, before: 2, after: 2).map(\.text) == ["line 0", "line 1"])
        #expect(SyncLine.around(lines, time: 1000, before: 1, after: 3).map(\.text) == ["line 18", "line 19"])
        #expect(SyncLine.around([], time: 3).isEmpty)
    }

    @Test func theShowingLineIsTheOneUpNow() {
        #expect(SyncLine.showing(lines, at: 51)?.text == "line 10")
        #expect(SyncLine.showing(lines, at: 54) == nil)
        #expect(SyncLine.showing(lines, at: -1) == nil)
    }

    @Test func historyKeepsTheFirstHandOverOfALine() {
        var history = SyncLineHistory()
        history.record("你好", at: 10)
        // Repeated while it shows.
        history.record("你好", at: 10.5)
        history.record("", at: 12)
        history.record("再见", at: 14)
        history.record("再见", at: 14)
        #expect(history.lines.map(\.text) == ["你好", "再见"])
        #expect(history.lines[0].start == 10)
        #expect(history.lines[0].end == 12)
        #expect(history.lines[1].end == nil)
        // The next line ends the one before it.
        history.record("第三句", at: 16)
        #expect(history.lines[1].end == 16)
        // The same words later on are a new line.
        history.record("你好", at: 30)
        #expect(history.lines.count == 4)
    }

    @Test func historyStaysInOrderAndInSize() {
        var history = SyncLineHistory()
        history.record("b", at: 20)
        history.record("a", at: 10)
        #expect(history.lines.map(\.text) == ["a", "b"])
        for index in 0..<200 { history.record("\(index)", at: 100 + Double(index)) }
        #expect(history.lines.count == SyncLineHistory.limit)
        #expect(history.lines.last?.text == "199")
        history.reset()
        #expect(history.lines.isEmpty)
    }

    // MARK: Per-show memory

    private func defaults(_ name: String = #function) throws -> UserDefaults {
        let suite = "PlaybackSyncTests." + name
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test func aShowKeepsItsOffsetsForTheNextEpisode() throws {
        let defaults = try defaults()
        #expect(PlaybackSyncStore.load(scope: "show-a", defaults) == PlaybackSyncStore.Entry())
        PlaybackSyncStore.save(.init(subtitles: -1.2, sound: 0.3), scope: "show-a", defaults)
        #expect(PlaybackSyncStore.load(scope: "show-a", defaults) == .init(subtitles: -1.2, sound: 0.3))
        // Another show is untouched.
        #expect(PlaybackSyncStore.load(scope: "show-b", defaults) == PlaybackSyncStore.Entry())
        // No scope (a pasted address): nothing is kept.
        PlaybackSyncStore.save(.init(subtitles: 2), scope: nil, defaults)
        #expect(PlaybackSyncStore.load(scope: nil, defaults) == PlaybackSyncStore.Entry())
    }

    @Test func zeroSubtitlesIsKeptButNoOffsetAtAllIsForgotten() throws {
        let defaults = try defaults()
        // 0 is a choice: it overrides a Settings default that isn't 0.
        PlaybackSyncStore.save(.init(subtitles: 0), scope: "show", defaults)
        #expect(PlaybackSyncStore.load(scope: "show", defaults).subtitles == 0)
        // Reset (nil) and sound in step: the entry goes.
        PlaybackSyncStore.save(.init(subtitles: nil, sound: 0), scope: "show", defaults)
        #expect(PlaybackSyncStore.load(scope: "show", defaults).subtitles == nil)
        #expect(defaults.data(forKey: PlaybackSyncStore.key).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?.isEmpty == true)
    }

    @Test func savedOffsetsAreClampedWhenRead() throws {
        let defaults = try defaults()
        PlaybackSyncStore.save(.init(subtitles: 99, sound: -40), scope: "show", defaults)
        #expect(PlaybackSyncStore.load(scope: "show", defaults) == .init(subtitles: 30, sound: -5))
    }

    @Test func theStoreKeepsTheLatestShows() throws {
        let defaults = try defaults()
        for index in 0..<(PlaybackSyncStore.limit + 5) { PlaybackSyncStore.save(.init(sound: 0.1), scope: "show-\(index)", defaults) }
        let saved = try #require(defaults.data(forKey: PlaybackSyncStore.key).flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        #expect(saved.count == PlaybackSyncStore.limit)
        #expect(PlaybackSyncStore.load(scope: "show-\(PlaybackSyncStore.limit + 4)", defaults).sound == 0.1)
    }

    // MARK: AVPlayer's lines ahead of time

    @Test func earlySubtitlesShowAheadOfTheirTime() {
        // AVPlayer hands lines over 3 s early; the subtitles go 2 s earlier.
        var schedule = SubtitleSchedule(delay: -2)
        schedule.ahead = 3
        schedule.enqueue(["第一句"], at: 13)
        #expect(schedule.lines(at: 10.5) == nil)
        #expect(schedule.lines(at: 11) == ["第一句"])
    }

    @Test func aSeekKeepsTheLinesHandedOverAhead() {
        var schedule = SubtitleSchedule(delay: -2)
        schedule.ahead = 10
        #expect(schedule.lines(at: 10) == nil)
        // Jumped to 100: AVPlayer hands over 108 before the clock reports the jump; it must still be there.
        schedule.enqueue(["ahead"], at: 108)
        #expect(schedule.lines(at: 100) == [])
        #expect(schedule.lines(at: 106) == ["ahead"])
    }
}
