import Testing
@testable import TVCore

@Test func audioOnlyKeepsTheSoundWithoutTheSettingOrTheFloatingPicture() {
    // Neither on: leaving pauses, unless Picture in Picture floats it.
    #expect(!AudioOnlyPlayback.keepsSoundInBackground(backgroundSound: false, audioOnly: false))
    #expect(AudioOnlyPlayback.startsPictureInPictureWhenLeaving(allowed: true, backgroundSound: false, audioOnly: false))
    #expect(AudioOnlyPlayback.pausesWhenLeaving(pictureInPictureAllowed: false, backgroundSound: false, audioOnly: false,
                                                pictureInPictureActive: false, playingElsewhere: false, paused: false))
    // Audio Only alone: the sound goes on away from the screen, the picture does not float, and
    // leaving does not pause — the same as Play Sound in Background, for this video only.
    #expect(AudioOnlyPlayback.keepsSoundInBackground(backgroundSound: false, audioOnly: true))
    #expect(!AudioOnlyPlayback.startsPictureInPictureWhenLeaving(allowed: true, backgroundSound: false, audioOnly: true))
    #expect(!AudioOnlyPlayback.pausesWhenLeaving(pictureInPictureAllowed: false, backgroundSound: false, audioOnly: true,
                                                 pictureInPictureActive: false, playingElsewhere: false, paused: false))
    // The setting alone behaves as it did, and both together change nothing further.
    #expect(AudioOnlyPlayback.keepsSoundInBackground(backgroundSound: true, audioOnly: false))
    #expect(!AudioOnlyPlayback.startsPictureInPictureWhenLeaving(allowed: true, backgroundSound: true, audioOnly: true))
    // A floating window, a cast or the viewer's own pause still keeps leaving from pausing it.
    #expect(!AudioOnlyPlayback.pausesWhenLeaving(pictureInPictureAllowed: false, backgroundSound: false, audioOnly: false,
                                                 pictureInPictureActive: true, playingElsewhere: false, paused: false))
    #expect(!AudioOnlyPlayback.pausesWhenLeaving(pictureInPictureAllowed: false, backgroundSound: false, audioOnly: false,
                                                 pictureInPictureActive: false, playingElsewhere: true, paused: false))
    #expect(!AudioOnlyPlayback.pausesWhenLeaving(pictureInPictureAllowed: false, backgroundSound: false, audioOnly: false,
                                                 pictureInPictureActive: false, playingElsewhere: false, paused: true))
}
