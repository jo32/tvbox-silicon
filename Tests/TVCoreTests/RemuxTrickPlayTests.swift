import Foundation
import Testing
@testable import TVCore

private typealias Stream = RemuxPlan.Stream

/// The trick-play playlist that lets AVPlayer scan a repackaged file above 2× (Docs/fast-forward-plan.md, #2550,
/// #2679). It exists only where every segment begins at one of the file's own keyframes.
private func plan(keyframes: [Int64], duration: Int64 = 12_000_000) throws -> RemuxPlan {
    let streams = [
        Stream(index: 0, kind: .video, codec: "h264", width: 1920, height: 1080, frameRate: 23.976),
        Stream(index: 1, kind: .audio, codec: "aac", profile: 1, channels: 2, language: "chi", isDefault: true),
    ]
    return try #require(RemuxPlan.make(streams: streams, keyframes: keyframes, start: 0, duration: duration,
                                       size: 9_000_000, device: .init()))
}

@Test func aFileIndexedToTheEndOffersATrickPlayPlaylist() throws {
    let plan = try plan(keyframes: [0, 4_000_000, 8_000_000, 12_000_000])
    #expect(plan.keyAligned)
    let playlist = try #require(plan.iFramePlaylist())
    #expect(playlist.hasPrefix("#EXTM3U\n"))
    #expect(playlist.contains("#EXT-X-INDEPENDENT-SEGMENTS\n"))
    #expect(playlist.contains("#EXT-X-I-FRAMES-ONLY\n"))
    #expect(playlist.contains("#EXTINF:4.000000,\n0-0.m4s\n"))
    #expect(playlist.contains("#EXTINF:4.000000,\n0-1.m4s\n"))
    #expect(playlist.hasSuffix("#EXT-X-ENDLIST\n"))
    // The entries are fragments: like the media playlist, they need the picture's initialization segment.
    #expect(playlist.contains("#EXT-X-MAP:URI=\"0.mp4\"\n"))
}

@Test func theMasterNamesThePlaylistOnlyWhenAsked() throws {
    let plan = try plan(keyframes: [0, 4_000_000, 8_000_000, 12_000_000])
    let asked = plan.masterPlaylist(codecs: [0: "avc1.640028", 1: "mp4a.40.2"], fastForward: true)
    #expect(asked.contains("#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH="))
    #expect(asked.contains(#"CODECS="avc1.640028""#))
    #expect(asked.contains(#"RESOLUTION=1920x1080,URI="iframes-0.m3u8""#))
    // Not asked: the master every repackaged file gets until the listing is measured (`RemuxSession.trickPlay`).
    #expect(!plan.masterPlaylist(codecs: [0: "avc1.640028"], fastForward: false).contains("I-FRAME-STREAM-INF"))
}

@Test func anIndexThatStopsEarlyOffersNone() throws {
    // FLV, MPEG and a Matroska file without Cues get even segments, which begin wherever the stride falls.
    let plan = try plan(keyframes: [0], duration: 30_000_000)
    #expect(!plan.keyAligned)
    #expect(plan.iFramePlaylist() == nil)
    #expect(!plan.masterPlaylist(codecs: [0: "avc1.640028"], fastForward: true).contains("I-FRAME-STREAM-INF"))
}

@Test func aConvertedPictureOffersNone() throws {
    // Converted video is re-encoded: its segments still begin with an I-frame, but the plan only promises the cut
    // for a copied track.
    let stream = Stream(index: 0, kind: .video, codec: "hevc", width: 3840, height: 2160, chroma: 422, frameRate: 60)
    var plan = RemuxPlan(tracks: [RemuxPlan.Track(stream: stream, mode: .hevc)], bounds: [0, 4_000_000, 8_000_000])
    plan.keyAligned = true
    #expect(plan.iFramePlaylist() == nil)
    var copied = plan
    copied.tracks[0].mode = .copy
    #expect(copied.iFramePlaylist() != nil)
}
