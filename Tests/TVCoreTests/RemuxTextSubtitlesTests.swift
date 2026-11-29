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
    /// Reading only picture segments fills the same cache a second subtitle line uses. No subtitle rendition
    /// needs to be selected or fetched, and a retained handle stops returning lines when its stream closes.
    @Test func textSubtitlesReuseThePictureReadAndCloseWithTheStream() async throws {
        let url = try await Remux.open(try Remux.fileSource(remuxTextFixture("remux-copy")), subtitles: [], headers: [:], session: .shared, translator: nil)
        defer { Remux.stop(url) }
        let track = try #require(Remux.textSubtitles(url).first)
        let master = String(decoding: try await remuxTextFetch(url), as: UTF8.self)
        #expect(master.contains("NAME=\"\(track.name)\""))
        #expect(track.position == 0 && Remux.textSubtitles(url).count == 1)
        _ = try await remuxTextFetch(url.deletingLastPathComponent().appending(path: "0-0.m4s"))
        #expect(track.texts(at: 500_000) == ["Hello & welcome"])
        #expect(track.texts(at: 2_000_000).isEmpty)
        #expect(track.texts(at: -1).isEmpty && track.texts(at: .max).isEmpty)
        Remux.stop(url)
        #expect(Remux.textSubtitles(url).isEmpty && track.texts(at: 500_000).isEmpty)
        #expect(Remux.textSubtitles(URL(string: "https://example.com/movie.m3u8")!).isEmpty)
    }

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

    @Test func assFallbackTextCountsFromThePicture() async throws {
        let srt = RangeServer.add("late-text-\(UUID().uuidString).srt", Data("1\n00:00:01,000 --> 00:00:02,000\nImported line\n".utf8))
        let url = try await Remux.open(try Remux.fileSource(remuxTextFixture("remux-late-picture")),
                                       subtitles: [ExternalSubtitle(name: "Imported", url: srt)], headers: [:], session: RangeServer.session, translator: nil)
        defer { Remux.stop(url) }
        let track = try #require(Remux.textSubtitles(url).first)
        let styled = try #require(Remux.styledSubtitles(url).first)
        #expect(track.name == styled.name && track.position == styled.position)
        let folder = url.deletingLastPathComponent()
        let playlist = String(decoding: try await remuxTextFetch(folder.appending(path: "0.m3u8")), as: UTF8.self)
        for name in playlist.split(separator: "\n").filter({ $0.hasSuffix(".m4s") }) {
            _ = try await remuxTextFetch(folder.appending(path: String(name)))
        }
        // Sound starts at zero, picture at 0.5 s, the ASS line at 1.5 s: it is on screen 1 s into the item.
        #expect(track.texts(at: 900_000).isEmpty)
        #expect(track.texts(at: 1_100_000).count == 1)
        #expect(track.texts(at: .max).isEmpty)
        let imported = try #require(Remux.textSubtitles(url).last)
        #expect(imported.position == 1 && imported.texts(at: 1_100_000) == ["Imported line"])
        #expect(imported.texts(at: 900_000).isEmpty && imported.texts(at: 2_000_000).isEmpty)
    }

    @Test func sourceFilesKeepMasterNamesAndPositionsAroundUnsupportedTracks() async throws {
        let srt = RangeServer.add("text-\(UUID().uuidString).srt", Data("1\n00:00:01,000 --> 00:00:02,000\n<i>Imported</i> &amp; ready\n".utf8))
        let url = try await Remux.open(try Remux.fileSource(remuxTextFixture("remux-bitmap")),
                                       subtitles: [ExternalSubtitle(name: "PGS", url: srt, language: "eng"),
                                                   ExternalSubtitle(name: "PGS", url: srt.appending(queryItems: [.init(name: "copy", value: "1")]), language: "chi")],
                                       headers: [:], session: RangeServer.session, translator: FakeTranslator(), device: .init(bitmapSubtitles: true))
        defer { Remux.stop(url) }
        let master = String(decoding: try await remuxTextFetch(url), as: UTF8.self)
        let tracks = Remux.textSubtitles(url)
        #expect(Remux.bitmapSubtitles(url).map(\.position) == [0, 1])
        #expect(tracks.map(\.name) == ["PGS (2)", "PGS (3)"] && tracks.map(\.position) == [2, 3])
        #expect(master.components(separatedBy: "\n").filter { $0.contains("TYPE=SUBTITLES") }.count == 5)
        let requests = RangeServer.requests(srt.lastPathComponent)
        for track in tracks {
            #expect(master.contains("NAME=\"\(track.name)\""))
            #expect(track.texts(at: 1_000_000) == ["Imported & ready"])
            #expect(track.texts(at: 2_000_000).isEmpty)
        }
        let shared = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    (0..<50).allSatisfy { _ in tracks.allSatisfy { $0.texts(at: 1_500_000) == ["Imported & ready"] } }
                }
            }
            var passed = true
            for await result in group { passed = passed && result }
            return passed
        }
        #expect(shared && RangeServer.requests(srt.lastPathComponent) == requests)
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
