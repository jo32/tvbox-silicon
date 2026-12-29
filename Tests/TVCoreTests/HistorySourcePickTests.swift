import Foundation
import Testing
@testable import TVCore

private func entry(_ video: String, source: String, name: String? = nil, flag: String = "line") -> PlaybackHistoryEntry {
    let context = PlaybackHistoryContext(origin: URL(string: "https://one.example/sub.json")!, sourceKey: source,
                                         sourceName: name ?? "Source " + source, videoID: video, videoName: video,
                                         episodeID: "1", episodeName: "1", episodeFlag: flag)
    return PlaybackHistoryEntry(context: context, position: 60, duration: 600, updatedAt: Date(timeIntervalSince1970: 100))
}

@Test func historySourcePickNarrowsToOneSource() {
    let entries = [entry("1", source: "b"), entry("2", source: "a", name: ""), entry("3", source: "b", flag: "other")]
    let sources = HistorySourcePick.sources(entries)
    #expect(sources.map(\.name) == ["Source b", "a"])
    #expect(sources.count == 2)
    guard let first = sources.first else { return }
    #expect(HistorySourcePick.filter(entries, source: first.id).map(\.context.videoID) == ["1", "3"])
    #expect(HistorySourcePick.filter(entries, source: "missing").isEmpty)
}

@Test func historySourcePickKeepsDrivesApart() {
    let entries = [entry("1", source: CloudFiles.sourceKey, name: "One", flag: "d1"),
                   entry("2", source: CloudFiles.sourceKey, name: "Two", flag: "d2")]
    #expect(HistorySourcePick.sources(entries).map(\.id) == ["d1", "d2"])
    #expect(HistorySourcePick.filter(entries, source: "d2").map(\.context.videoID) == ["2"])
}
