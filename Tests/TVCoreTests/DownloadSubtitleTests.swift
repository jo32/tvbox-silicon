import Foundation
import Testing
@testable import TVCore

/// #10484: subtitles that matched a video while streaming stay with its cached copy.
@MainActor @Test func cachedVideoKeepsOnlyTheSourceSubtitlesThatMatch() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "cached-subs-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appending(path: "source")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    let names = ["Show.S01E02.chs.ass", "Show.S01E02.en.srt", "Show.S01E03.chs.srt"]
    let bodies = ["Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,你好",
                  "1\n00:00:01,000 --> 00:00:02,000\nHello",
                  "1\n00:00:01,000 --> 00:00:02,000\nNext episode"]
    for (index, name) in names.enumerated() { try Data(bodies[index].utf8).write(to: source.appending(path: name)) }
    let channel = Channel(name: "Show.S01E02.1080p.WEB-DL.mkv", url: URL(string: "https://cdn.example.com/Show.S01E02.1080p.WEB-DL.mkv")!,
                          subtitles: zip(names, bodies).map { name, _ in
                              ExternalSubtitle(name: name, url: source.appending(path: name))
                          })
    let folder = root.appending(path: "download")
    let saved = await Transfer.saveSubtitles(from: channel, in: folder)
    #expect(saved.map(\.name) == Array(names.prefix(2)))
    #expect(saved.allSatisfy { $0.file.hasPrefix("Subs/") })
    for (index, entry) in saved.enumerated() {
        #expect(try Data(contentsOf: folder.appending(path: entry.file)) == Data(bodies[index].utf8))
        #expect(try await SubtitleFile.download(folder.appending(path: entry.file), headers: [:]) == Data(bodies[index].utf8))
    }
}

@MainActor @Test func cachedChannelCarriesItsSavedSubtitles() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "cached-channel-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let site = Site(key: "s", name: "S", type: 3, api: "csp_Test", raw: [:])
    let episode = Episode(id: "1", name: "", address: "https://example.com/1.mkv", flag: "line")
    let item = DownloadItem(id: "cache1", title: "阿诺拉（臻彩）", episode: "", poster: nil, posterHeaders: [:],
                            source: DownloadSource(site: site, videoID: "v", episode: episode), created: Date(),
                            status: .completed, media: "media.mp4")
    let folder = root.appending(path: item.id)
    try FileManager.default.createDirectory(at: folder.appending(path: "Subs"), withIntermediateDirectories: true)
    try Data("mp4".utf8).write(to: folder.appending(path: "media.mp4"))
    let subtitleData = Data("1\n00:00:01,000 --> 00:00:02,000\n你好".utf8)
    try subtitleData.write(to: folder.appending(path: "Subs/0-chs.srt"))
    var plan = TransferPlan(kind: .file, headers: [:])
    plan.subtitles = [.init(name: "[15.31GB] Anora.2024.chs.srt", file: "Subs/0-chs.srt", language: "zh-Hans", format: "")]
    try JSONEncoder().encode(plan).write(to: folder.appending(path: "plan.json"))
    try JSONEncoder().encode([item]).write(to: root.appending(path: "downloads.json"))

    let library = DownloadLibrary(root: root)
    let channel = library.channel(for: item)
    #expect(channel.subtitles.count == 1)
    #expect(channel.subtitles[0].name == "[15.31GB] Anora.2024.chs.srt")
    #expect(channel.subtitles[0].url.isFileURL)
    #expect(SubtitleMatch.videoName(for: channel) == item.displayName)
    #expect(try Data(contentsOf: channel.subtitles[0].url) == subtitleData)
}

@MainActor private final class BackfillCalls { var count = 0 }

@MainActor @Test func olderCachedVideoBackfillsOnlyItsSubtitles() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "cached-backfill-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let site = Site(key: "s", name: "S", type: 3, api: "csp_Test", raw: [:])
    let episode = Episode(id: "1", name: "", address: "https://example.com/1.mkv", flag: "line")
    let item = DownloadItem(id: "old1", title: "Movie", episode: "", poster: nil, posterHeaders: [:],
                            source: DownloadSource(site: site, videoID: "v", episode: episode), created: Date(),
                            status: .completed, media: "media.mp4")
    let folder = root.appending(path: item.id)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("mp4".utf8).write(to: folder.appending(path: "media.mp4"))
    try JSONEncoder().encode(TransferPlan(kind: .file, headers: [:])).write(to: folder.appending(path: "plan.json"))
    try JSONEncoder().encode([item]).write(to: root.appending(path: "downloads.json"))
    let source = root.appending(path: "source")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    let subtitle = source.appending(path: "Movie.2024.chs.srt")
    try Data("1\n00:00:01,000 --> 00:00:02,000\n字幕".utf8).write(to: subtitle)

    let library = DownloadLibrary(root: root)
    let calls = BackfillCalls()
    library.resolver = { _ in
        calls.count += 1
        return Channel(name: "Movie.2024.2160p.mkv", url: URL(string: "https://cdn.example.com/Movie.2024.2160p.mkv")!,
                       subtitles: [ExternalSubtitle(name: subtitle.lastPathComponent, url: subtitle)])
    }
    let address = URL(string: "tvbox-download://\(item.id)")!
    let found = await library.fetchSubtitlesIfNeeded(for: address)
    #expect(calls.count == 1)
    #expect(found.count == 1)
    #expect(found[0].name == subtitle.lastPathComponent)
    #expect(try Data(contentsOf: found[0].url) == Data(contentsOf: subtitle))
    #expect(try Data(contentsOf: folder.appending(path: "media.mp4")) == Data("mp4".utf8))
    // Already saved, and with the channel: no second resolution, and nothing more to offer.
    let again = await library.fetchSubtitlesIfNeeded(for: address)
    #expect(calls.count == 1)
    #expect(again.isEmpty)
}

/// A plan saved before subtitles were kept still reads: a paused download goes on from it, and a cached one plays.
@Test func aPlanWithoutSubtitlesStillReads() throws {
    let plan = try JSONDecoder().decode(TransferPlan.self, from: Data(#"{"kind":"file","headers":{},"files":[],"parts":[]}"#.utf8))
    #expect(plan.subtitles == nil)
}
