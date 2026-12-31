import Foundation
import Testing

// #11415: a short drama's auto-advanced episode played its sound alone over a black screen, and only
// reloading the episode by tapping it brought the picture back. The queued episode took the session over
// (`queueMoved`) without the ahead-of-playback picture check an opened one gets — `attach` runs
// `checkPictureAhead` for every fresh start, so a server whose playlists carry HEVC in MPEG-TS was
// repackaged before its picture showed there, while the queued episode played its raw stream. And the
// check itself gated on `showsPicture`, still true from the finished episode, so the carried-over flag
// could not tell whether the new one's picture shows. The view can't run in a unit test, so this reads
// the source: the queue's takeover must run the check, and the check must decide on frames drawn.

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func source(_ path: String) throws -> String {
    try String(contentsOf: root.appending(path: path), encoding: .utf8)
}

@Test func theQueuedEpisodeGetsTheAheadOfPlaybackPictureCheck() throws {
    let text = try source("App/PlaybackView.swift")
    // `queueMoved` runs the check for the item that takes over, as `attach` does for a fresh one.
    #expect(text.contains("checkPictureAhead(upcoming.item, channel: channel, url: upcoming.url, generation: activeGeneration)"))
    // The check counts frames drawn, the same evidence `checkSegmentedPicture` ends on, instead of the
    // finished episode's `showsPicture`.
    #expect(text.contains("!item.tracks.contains(where: { $0.assetTrack?.mediaType == .video && $0.isEnabled && $0.currentVideoFrameRate > 0 })"))
    #expect(!text.contains("!self.showsPicture, !self.repackagingSegments"))
}
