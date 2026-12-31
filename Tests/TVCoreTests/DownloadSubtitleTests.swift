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
