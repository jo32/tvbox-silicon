import Foundation
import Testing
@testable import TVCore

@Test func musicListeningSpeedFineStepsAndPresets() {
    #expect(MusicListeningSpeed.normalized(1 + MusicListeningSpeed.step) == 1.05)
    #expect(MusicListeningSpeed.normalized(1.05 + MusicListeningSpeed.step) == 1.1)
    #expect(MusicListeningSpeed.normalized(1.1 + MusicListeningSpeed.step) == 1.15)
    for preset in MusicListeningSpeed.presets {
        #expect(MusicListeningSpeed.normalized(preset) == preset)
    }
    #expect(MusicListeningSpeed.normalized(0.1) == 0.25)
    #expect(MusicListeningSpeed.normalized(10) == 4)
    #expect(MusicListeningSpeed.normalized(.nan) == 1)
    #expect(MusicListeningSpeed.normalized(.infinity) == 1)
}

@Test func musicListeningSpeedKeepsExistingPreferenceAndFineValue() throws {
    let suite = "music-listening-speed-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(MusicListeningSpeed.load(defaults: defaults) == 1)
    defaults.set(1.25, forKey: "musicAudiobookSpeed")
    #expect(MusicListeningSpeed.load(defaults: defaults) == 1.25)
    MusicListeningSpeed.save(1.1 + 0.05, defaults: defaults)
    #expect(MusicListeningSpeed.load(defaults: defaults) == 1.15)
    #expect(defaults.double(forKey: "musicAudiobookSpeed") == 1.15)
}
