import Foundation
import Testing
@testable import TVCore

struct RemuxTextSubtitleIndexTests {
    @Test func longOverlapsKeepTheirLinesAndHalfOpenBoundaries() {
        let cues: [RemuxPlan.Cue] = [
            .init(start: 0, end: 12_000_000, text: "<i>Long</i> &amp; lasting"),
            .init(start: 1_000_000, end: 2_000_000, text: "First\nline"),
            .init(start: 1_000_000, end: 3_000_000, text: "&lt;Sign&gt;"),
            .init(start: 3_000_000, end: 4_000_000, text: "<b> </b>"),
            .init(start: 10_000_000, end: 11_000_000, text: "Later")
        ]
        let index = RemuxTextSubtitleIndex(cues)
        #expect(index.texts(at: -1, in: cues).isEmpty)
        #expect(index.texts(at: 0, in: cues) == ["Long & lasting"])
        #expect(index.texts(at: 1_000_000, in: cues) == ["Long & lasting", "First\nline", "<Sign>"])
        #expect(index.texts(at: 2_000_000, in: cues) == ["Long & lasting", "<Sign>"])
        #expect(index.texts(at: 3_000_000, in: cues) == ["Long & lasting"])
        #expect(index.texts(at: 9_000_000, in: cues) == ["Long & lasting"])
        #expect(index.texts(at: 10_000_000, in: cues) == ["Long & lasting", "Later"])
        #expect(index.texts(at: 11_000_000, in: cues) == ["Long & lasting"])
        #expect(index.texts(at: 12_000_000, in: cues).isEmpty)
        #expect(index.texts(at: .max, in: cues).isEmpty)
        #expect(RemuxTextSubtitleIndex([]).texts(at: 0, in: []).isEmpty)
    }
}

extension RemuxTests {
    /// A text-only consumer activates the existing seek lookback too: this line starts in an unread segment
    /// and crosses into the one the picture seeks straight to. Repeated reads must not duplicate it.
    @Test func textSubtitlesRecoverCrossingLinesOnAPictureSeek() async throws {
        let url = try await Remux.open(try Remux.fileSource(remuxTextFixture("remux-crossing")), subtitles: [], headers: [:], session: .shared, translator: nil)
        defer { Remux.stop(url) }
        let track = try #require(Remux.textSubtitles(url).first)
        _ = track.texts(at: 5_000_000)
        let folder = url.deletingLastPathComponent()
        _ = try await remuxTextFetch(folder.appending(path: "0-1.m4s"))
        #expect(track.texts(at: 5_000_000).contains("Hello & welcome"))
        _ = try await remuxTextFetch(folder.appending(path: "0-0.m4s"))
        #expect(track.texts(at: 1_000_000) == ["Hello & welcome"])
    }

}

private func remuxTextFixture(_ name: String) throws -> URL {
    try #require(Bundle.module.url(forResource: name, withExtension: "mkv", subdirectory: "Fixtures"))
}

private func remuxTextFetch(_ url: URL) async throws -> Data {
    let (data, response) = try await URLSession.shared.data(from: url)
    #expect((response as? HTTPURLResponse)?.statusCode == 200, "\(url.lastPathComponent)")
    return data
}
