import Foundation
import Testing

// #11405: after a long pause (the app suspended while the video was paused, another app holding the
// session meanwhile) resuming played the video without sound, and quitting and reopening was the only
// way back. `reactivateAudioSession` answered `setActive(true)` with `try?`: a refused activation
// ('!act', or '!pla' when another app holds the session) was swallowed, no recovery was tried, and the
// "audio start" line that follows still reported a start that never happened. The view can't run in a
// unit test, so this reads the source: the activation must be checked, recovered and recorded.

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func source(_ path: String) throws -> String {
    try String(contentsOf: root.appending(path: path), encoding: .utf8)
}

@Test func resumingPlaybackRecoversARefusedAudioSessionActivation() throws {
    let text = try source("App/PlaybackView.swift")
    // The activation is checked, not `try?`: a refusal is written down before anything else.
    #expect(text.contains("do { try session.setActive(true) }"))
    #expect(text.contains("Diagnostics.shared.failure(\"player\", \"audio reactivation\", error)"))
    // Recovery deactivates, puts the player's own category back (which also restores drifted options)
    // and tries once more; a second refusal is recorded too, so a device that stays silent after both
    // finally shows why in the log the viewer sends from Settings.
    #expect(text.contains("try? session.setActive(false, options: [])"))
    #expect(text.contains("try choice.apply()"))
    #expect(text.contains("Diagnostics.shared.failure(\"player\", \"audio reactivation retry\", error)"))
    // The swallowed form is gone from the resume path.
    #expect(!text.contains("try? session.setActive(true)"))
}
