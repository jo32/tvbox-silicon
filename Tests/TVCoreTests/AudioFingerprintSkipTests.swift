import Foundation
import Testing
@testable import TVCore

/// A deterministic tone sequence: a new note every half second, as an opening theme would have.
private func tones(seconds: Double, frequencies: [Double], seed: UInt64) -> [Float] {
    var state = seed
    func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state >> 33 }
    let rate = 16_000, step = rate / 2
    var samples = [Float](repeating: 0, count: Int(seconds) * rate)
    var start = 0
    while start < samples.count {
        let frequency = frequencies[Int(next() % UInt64(frequencies.count))]
        for index in start..<min(start + step, samples.count) {
            let time = Double(index - start) / Double(rate)
            samples[index] = Float(0.3 * sin(2 * Double.pi * frequency * time)
                + 0.15 * sin(2 * Double.pi * frequency * 2 * time))
        }
        start += step
    }
    return samples
}

@Test func fingerprintFindsTheRepeatedOpening() {
    let opening = tones(seconds: 20, frequencies: [440, 523, 587, 659, 784, 880], seed: 1)
    // The same opening after cold opens of different lengths, in different episodes.
    let first = tones(seconds: 20, frequencies: [196, 220, 247], seed: 2) + opening
        + tones(seconds: 20, frequencies: [262, 294], seed: 3)
    let second = tones(seconds: 35, frequencies: [175, 208, 233], seed: 4) + opening
        + tones(seconds: 15, frequencies: [311, 349], seed: 5)
    let repeated = AudioFingerprint.repeated(current: AudioFingerprint(samples: second, start: 0),
                                             previous: AudioFingerprint(samples: first, start: 0))
    #expect(repeated != nil)
    if let repeated {
        #expect(abs(repeated.start - 35) <= 1)
        #expect(abs(repeated.end - 55) <= 1)
    }
}

@Test func fingerprintDoesNotInventARepeat() {
    // Different sound throughout: nothing repeats.
    let first = tones(seconds: 60, frequencies: [196, 220, 247, 262], seed: 6)
    let second = tones(seconds: 60, frequencies: [440, 494, 554, 659], seed: 8)
    #expect(AudioFingerprint.repeated(current: AudioFingerprint(samples: second, start: 0),
                                      previous: AudioFingerprint(samples: first, start: 0)) == nil)
    // A shared sting shorter than the minimum is not an opening.
    let sting = tones(seconds: 4, frequencies: [440, 523, 587], seed: 9)
    let third = tones(seconds: 20, frequencies: [196, 220], seed: 10) + sting
        + tones(seconds: 20, frequencies: [262], seed: 11)
    let fourth = tones(seconds: 25, frequencies: [175, 208], seed: 12) + sting
        + tones(seconds: 20, frequencies: [311], seed: 13)
    #expect(AudioFingerprint.repeated(current: AudioFingerprint(samples: fourth, start: 0),
                                      previous: AudioFingerprint(samples: third, start: 0)) == nil)
    // Shared silence is not a repeat either.
    let quiet = [Float](repeating: 0, count: 30 * 16_000)
    #expect(AudioFingerprint.repeated(current: AudioFingerprint(samples: quiet + first, start: 0),
                                      previous: AudioFingerprint(samples: quiet + second, start: 0)) == nil)
}

@Test func recognisedTimesNeverReplaceTheViewersOwn() {
    var times = FingerprintSkipTimes()
    times.introStart = 30; times.introEnd = 120; times.outroLength = 90; times.outroTail = 10
    // Nothing set: both kinds are filled.
    let filled = times.applying(to: EpisodeSkipSettings(enabled: true), sourceKinds: [])
    #expect(filled.introStart == 30 && filled.introEnd == 120 && filled.outroLength == 90 && filled.outroTail == 10)
    // The viewer's intro and the source's outro outrank the recognised ones.
    let manual = EpisodeSkipSettings(enabled: true, introEnd: 60)
    let kept = times.applying(to: manual, sourceKinds: [.outro])
    #expect(kept.introEnd == 60 && kept.outroLength == 0)
    // As Skip-button markers for when automatic skipping is off.
    #expect(times.markers(duration: 2700) == [PlaybackSkip(start: 30, end: 120, kind: .intro),
                                               PlaybackSkip(start: 2610, end: 2690, kind: .outro)])
}

@Test func aKnownThemeIsFoundAtItsOwnTimeInEveryEpisode() throws {
    let theme = tones(seconds: 60, frequencies: [440, 523, 587, 659, 784, 880], seed: 21)
    // Each episode has notes of its own around the theme: two episodes drawing on the same few would repeat by chance.
    func episode(coldOpen: Double, notes: [Double], seed: UInt64) -> AudioFingerprint {
        AudioFingerprint(samples: tones(seconds: coldOpen, frequencies: notes, seed: seed) + theme
            + tones(seconds: 20, frequencies: notes, seed: seed + 100), start: 0)
    }
    let second = episode(coldOpen: 35, notes: [196, 220, 247], seed: 23)
    let repeated = try #require(AudioFingerprint.repeated(current: second, previous: episode(coldOpen: 20, notes: [311, 349, 1100], seed: 22)))
    let known = second.slice(from: repeated.start, to: repeated.end)
    // The third episode's cold open is of another length again: its own times, not the second's.
    let third = episode(coldOpen: 90, notes: [150, 1300, 1900], seed: 24)
    let found = try #require(third.find(known))
    #expect(abs(found.lowerBound - 90) <= 1 && abs(found.upperBound - 150) <= 1)
    // Heard for 20 seconds, it is known to the end; for less, not yet.
    #expect(third.slice(from: 0, to: 112).find(known).map { abs($0.upperBound - 150) <= 1 } == true)
    #expect(third.slice(from: 0, to: 100).find(known) == nil)
    #expect(AudioFingerprint(samples: tones(seconds: 120, frequencies: [311, 349, 415], seed: 25), start: 0).find(known) == nil)
}

@Test func anOpeningWithOtherEffectsOverItIsStillTheSame() throws {
    let theme = tones(seconds: 60, frequencies: [440, 523, 587, 659, 784, 880], seed: 31)
    // Two seconds in eight differ: a loud effect over the music, elsewhere in each episode.
    func episode(_ seed: UInt64, effectAt: Int, notes: [Double]) -> AudioFingerprint {
        var sound = theme
        let effect = tones(seconds: 60, frequencies: [1200, 1700, 2300], seed: seed)
        for index in sound.indices where (index / 16_000) % 8 == effectAt { sound[index] = sound[index] * 0.2 + effect[index] }
        return AudioFingerprint(samples: sound + tones(seconds: 60, frequencies: notes, seed: seed + 50), start: 0)
    }
    let repeated = try #require(AudioFingerprint.repeated(current: episode(32, effectAt: 2, notes: [196, 220, 247]), previous: episode(33, effectAt: 5, notes: [311, 349, 1100])))
    // The last effect starts at 58 seconds, so the part known to repeat may stop there.
    #expect(repeated.start <= 1 && (57...61).contains(repeated.end))
}

@Test func anEndingThatRunsToTheEndHasNoSceneAfterIt() {
    var times = FingerprintSkipTimes()
    times.set(PlaybackSkip(start: 2610, end: 2697, kind: .outro), duration: 2700)
    #expect(times.outroLength == 90 && times.outroTail == 0)
    times.set(PlaybackSkip(start: 2580, end: 2670, kind: .outro), duration: 2700)
    #expect(times.outroLength == 120 && times.outroTail == 30)
}

@Test func fingerprintStoreKeepsWhatIsStillNeeded() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FingerprintSkipStore(directory: directory)
    var record = FingerprintSkipStore.Record(scope: "scope")
    let sound = AudioFingerprint(start: 0, frames: Data(repeating: 1, count: 240))
    record.outro.theme = sound
    for episode in ["one", "two", "three"] {
        record.intro.unmatched.append(.init(episode: episode, sound: sound))
        store.save(record)
    }
    let loaded = store.load(scope: "scope")
    #expect(loaded?.intro.unmatched.map(\.episode) == ["two", "three"])
    #expect(loaded?.outro.theme == sound)
    #expect(store.load(scope: "another") == nil)
}

@Test func nothingIsReadWhileRecognitionIsOff() async {
    #expect(!FingerprintSkip.enabled)
    let store = FingerprintSkipStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true))
    let found = await FingerprintSkipCollector.find(.intro, scope: "off", episode: "1", sources: [(URL(fileURLWithPath: "/nowhere"), [:])],
                                                    duration: 2700, store: store)
    #expect(found == nil && store.load(scope: "off") == nil)
}
