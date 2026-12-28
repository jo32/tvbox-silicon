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

@Test func fingerprintStoreKeepsTwoEpisodesLocally() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FingerprintSkipStore(directory: directory)
    var record = FingerprintSkipStore.Record(scope: "scope")
    record.times.introEnd = 90
    for episode in ["one", "two", "three"] {
        record.episodes.append(FingerprintSkipStore.Episode(
            episode: episode, intro: AudioFingerprint(start: 0, frames: Data(repeating: 1, count: 240))))
        store.save(record)
    }
    let loaded = store.load(scope: "scope")
    #expect(loaded?.episodes.map(\.episode) == ["two", "three"])
    #expect(loaded?.times.introEnd == 90)
    #expect(store.load(scope: "another") == nil)
}
