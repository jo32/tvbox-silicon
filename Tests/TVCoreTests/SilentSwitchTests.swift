import Foundation
import Testing
@testable import TVCore

@Test func respectSilentSwitchIsOffUntilTurnedOn() {
    let name = "silent-switch-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(!SilentSwitch.isOn(defaults))
    defaults.set(true, forKey: SilentSwitch.key)
    #expect(SilentSwitch.isOn(defaults))
    #expect(SilentSwitch.key == "player.respectSilentSwitch")
    defaults.set(false, forKey: SilentSwitch.key)
    #expect(!SilentSwitch.isOn(defaults))
}

@Test func offKeepsTodaysSessionsExactly() {
    // Video: playback in movie mode, never mixing, as before (#7707 changes nothing by default).
    #expect(SilentSwitch.session(respecting: false, movie: true)
            == .init(category: .playback, movieMode: true, mixesWithOthers: false))
    // Music: playback in the default mode, mixing only when Play Alongside Other Apps is on (#8266).
    #expect(SilentSwitch.session(respecting: false, movie: false)
            == .init(category: .playback, movieMode: false, mixesWithOthers: false))
    #expect(SilentSwitch.session(respecting: false, movie: false, mixesWithOthers: true)
            == .init(category: .playback, movieMode: false, mixesWithOthers: true))
}

@Test func onObeysTheSwitchForVideoAndMusic() {
    // Solo ambient obeys the switch and still interrupts other apps; the movie mode goes with the
    // playback category, so it is dropped rather than asked for in a combination iOS refuses.
    #expect(SilentSwitch.session(respecting: true, movie: true)
            == .init(category: .soloAmbient, movieMode: false, mixesWithOthers: false))
    #expect(SilentSwitch.session(respecting: true, movie: false)
            == .init(category: .soloAmbient, movieMode: false, mixesWithOthers: false))
}

@Test func onStillPlaysAlongsideOtherAppsWhenAsked() {
    // Ambient obeys the switch and mixes by itself, so no mix option is carried with it.
    #expect(SilentSwitch.session(respecting: true, movie: false, mixesWithOthers: true)
            == .init(category: .ambient, movieMode: false, mixesWithOthers: false))
}

@Test func theStoredSwitchDecidesTheSession() {
    let name = "silent-switch-session-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(SilentSwitch.session(movie: true, defaults: defaults).category == .playback)
    defaults.set(true, forKey: SilentSwitch.key)
    #expect(SilentSwitch.session(movie: true, defaults: defaults).category == .soloAmbient)
    #expect(SilentSwitch.session(movie: false, mixesWithOthers: true, defaults: defaults).category == .ambient)
}
