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

@Test func musicListeningSpeedIsKeptPerBook() throws {
    let suite = "music-listening-speed-books-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    // A speed set before books kept their own is the one a book without its own starts from.
    MusicListeningSpeed.save(1.25, defaults: defaults)
    #expect(MusicListeningSpeed.load(book: "book-a", defaults: defaults) == nil)
    #expect(MusicListeningSpeed.load(defaults: defaults) == 1.25)
    MusicListeningSpeed.save(1.5, book: "book-a", defaults: defaults)
    MusicListeningSpeed.save(0.75, book: "book-b", defaults: defaults)
    #expect(MusicListeningSpeed.load(book: "book-a", defaults: defaults) == 1.5)
    #expect(MusicListeningSpeed.load(book: "book-b", defaults: defaults) == 0.75)
    // The last chosen speed is the fallback for a book never set, and an empty book keeps nothing.
    #expect(MusicListeningSpeed.load(defaults: defaults) == 0.75)
    #expect(MusicListeningSpeed.load(book: "", defaults: defaults) == nil)
    MusicListeningSpeed.save(2, book: "", defaults: defaults)
    #expect(MusicListeningSpeed.load(book: "", defaults: defaults) == nil)
    #expect(MusicListeningSpeed.load(book: "book-a", defaults: defaults) == 1.5)
}
