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
