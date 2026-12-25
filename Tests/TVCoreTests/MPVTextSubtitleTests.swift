import AVFoundation
import Foundation
import Testing
@testable import TVCore

/// MP4's own text subtitles (mov_text) in the mpv engine: the FFmpeg it links must decode them (#9480).
@Suite(.serialized) struct MPVTextSubtitleTests {
    @Test(.timeLimit(.minutes(1))) func mpvShowsTheTextSubtitlesInsideAnMP4() async throws {
        let file = try #require(Bundle.module.url(forResource: "text-subtitle.mp4", withExtension: nil, subdirectory: "Fixtures"))
        let player = MPVPlayer(layer: AVSampleBufferDisplayLayer())
        try player.start(logLevel: "error")
        defer { player.stop() }
        player.setProperty("mute", "yes")
        player.setProperty("pause", "yes")
        player.setProperty("sid", "1")
        player.load(file, start: 1)
        var text = ""
        for _ in 0..<100 where text.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
            text = player.string("sub-text") ?? ""
        }
        #expect(text == "Hello from tx3g")
    }
}
