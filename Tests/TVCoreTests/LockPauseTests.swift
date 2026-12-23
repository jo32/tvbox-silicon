import Foundation
import Testing
@testable import TVCore

@Test func pauseWhenLockedIsOffUntilTurnedOn() {
    let name = "lock-pause-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(!LockPause.isOn(defaults))
    defaults.set(true, forKey: LockPause.key)
    #expect(LockPause.isOn(defaults))
    // Its own key: Play Sound in Background and Picture in Picture keep theirs, and the switch changes neither.
    #expect(LockPause.key == "player.pauseOnLock")
    #expect(!BackgroundSound.isOn(defaults))
    #expect(PictureInPicturePreference.isOn(defaults))
    defaults.set(false, forKey: LockPause.key)
    #expect(!LockPause.isOn(defaults))
}

@Test func lockingPausesAPlayingVideoOnlyWithTheSwitchOn() {
    // Off, nothing changes: the sound or the window carries on as before (#8520 keeps today's behaviour by default).
    #expect(LockPause.outcome(.init(isOn: false, playing: true)) == .keepsGoing)
    // On, a video playing in the background pauses, and plays on when the viewer is back in the player.
    #expect(LockPause.outcome(.init(isOn: true, playing: true)) == .pauses(resumesOnReturn: true))
    // Already paused, by the viewer or by leaving the app with both switches off (#6454): left alone, and nothing
    // starts it again on return.
    #expect(LockPause.outcome(.init(isOn: true, playing: false)) == .keepsGoing)
}

@Test func lockingLeavesAVideoOnAnotherScreenPlaying() {
    // A cast, AirPlay or a playback handed to another device: the TV is what's watched.
    #expect(LockPause.outcome(.init(isOn: true, playing: true, playingElsewhere: true)) == .keepsGoing)
    #expect(LockPause.outcome(.init(isOn: true, playing: true, playingElsewhere: true), playerOpen: false) == .keepsGoing)
}

@Test func aLockNoticeWhileTheAppIsActiveIsLetBe() {
    // The device has locked only once the app is in the background; a stray notice in front of the viewer pauses nothing.
    #expect(LockPause.outcome(.init(isOn: true, playing: true, away: false)) == .keepsGoing)
    #expect(LockPause.outcome(.init(isOn: true, playing: true, away: false), playerOpen: false) == .keepsGoing)
}

@Test func aFloatingVideoPausesInItsWindowAndStaysPaused() {
    // Floating in Picture in Picture after its player screen closed: paused, with no player to play it on return.
    #expect(LockPause.outcome(.init(isOn: true, playing: true), playerOpen: false) == .pauses(resumesOnReturn: false))
    #expect(LockPause.outcome(.init(isOn: false, playing: true), playerOpen: false) == .keepsGoing)
    #expect(LockPause.outcome(.init(isOn: true, playing: false), playerOpen: false) == .keepsGoing)
}

@Test func everyCombinationPausesOnlyWhenAllFourAllowIt() {
    for isOn in [false, true] {
        for playing in [false, true] {
            for away in [false, true] {
                for elsewhere in [false, true] {
                    for open in [false, true] {
                        let outcome = LockPause.outcome(.init(isOn: isOn, playing: playing, away: away, playingElsewhere: elsewhere),
                                                        playerOpen: open)
                        let pauses = isOn && playing && away && !elsewhere
                        #expect(outcome == (pauses ? .pauses(resumesOnReturn: open) : .keepsGoing))
                    }
                }
            }
        }
    }
}
