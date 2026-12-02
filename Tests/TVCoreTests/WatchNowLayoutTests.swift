import Foundation
import Testing
@testable import TVCore

private let origin = URL(string: "https://subscription.example/tv.json")!
private let moved = URL(string: "https://moved.example/tv.json")!
private func source(_ key: String) -> Site {
    Site(key: key, name: key, type: 1, api: "https://api.example/" + key, raw: ["key": .string(key)])
}
private let sections = ["continueWatching", "pinnedSources", "recommendations", "favorites", "liveTV"]

@Test func rowOrderKeepsSavedOrderAndPlacesNewSectionsByDefault() {
    #expect(RowOrder.arrange([], defaults: sections) == sections)
    // A section new in an update goes after the default row before it.
    #expect(RowOrder.arrange(["favorites", "continueWatching", "liveTV"], defaults: sections)
            == ["favorites", "continueWatching", "pinnedSources", "recommendations", "liveTV"])
    // A first default row missing goes first; unknown rows and repeats are dropped unless kept.
    #expect(RowOrder.arrange(["liveTV", "gone", "liveTV"], defaults: ["a", "liveTV"]) == ["a", "liveTV"])
    #expect(RowOrder.arrange(["source:x", "liveTV"], defaults: ["liveTV"], keeps: { $0.hasPrefix("source:") }) == ["source:x", "liveTV"])
}

@Test func rowOrderMovesAsAListDragDoes() {
    let rows = ["a", "b", "c", "d"]
    #expect(RowOrder.move(rows, fromOffsets: [0], toOffset: 3) == ["b", "c", "a", "d"])
    #expect(RowOrder.move(rows, fromOffsets: [3], toOffset: 0) == ["d", "a", "b", "c"])
    #expect(RowOrder.move(rows, fromOffsets: [1, 2], toOffset: 4) == ["a", "d", "b", "c"])
    #expect(RowOrder.step(rows, "b", by: -1) == ["b", "a", "c", "d"])
    #expect(RowOrder.step(rows, "d", by: 1) == rows)
}

@Test @MainActor func watchNowLayoutAddsSourceRowsPerProfileDefaults() throws {
    let suite = "watchnow." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let layout = WatchNowLayout(defaults: defaults)
    var changes = 0
    layout.onChange = { changes += 1 }
    let a = source("a"), b = source("b")
    layout.toggle(a, origin: origin, sections: sections)
    layout.toggle(b, origin: origin, sections: sections)
    let rowA = WatchNowLayout.row(a, origin: origin), rowB = WatchNowLayout.row(b, origin: origin)
    #expect(layout.rows(sections: sections) == sections + [rowA, rowB])
    #expect(layout.contains(a, origin: origin) && !layout.contains(a, origin: moved))
    layout.reorder(RowOrder.move(layout.rows(sections: sections), fromOffsets: [6], toOffset: 0))
    #expect(layout.rows(sections: sections).first == rowB)
    #expect(WatchNowLayout(defaults: defaults).sourceRows == [rowB, rowA])
    layout.toggle(b, origin: origin, sections: sections)
    #expect(layout.sourceRows == [rowA])
    layout.moveOrigin(from: origin, to: moved)
    #expect(layout.contains(a, origin: moved))
    #expect(changes == 5)
    layout.adopt(layout.savedKeys)
    #expect(changes == 5)
}

@Test func musicVideoParsesQQAnswers() throws {
    func json(_ text: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }
    #expect(MusicVideoFinder.songVideoID(try json(#"{"songinfo":{"code":0,"data":{"track_info":{"mv":{"id":293791,"vid":"w0026q7f01a"}}}}}"#)) == "w0026q7f01a")
    #expect(MusicVideoFinder.songVideoID(try json(#"{"songinfo":{"code":0,"data":{"track_info":{"mv":{"id":0,"vid":""}}}}}"#)) == nil)

    let search = try json(#"""
    {"req":{"code":0,"data":{"body":{"item_song":[
      {"mid":"x1","title":"晴天 (Live)","singer":[{"name":"周杰伦"}],"interval":300,"mv":{"vid":"live"}},
      {"mid":"x2","title":"晴天","singer":[{"name":"别人"}],"interval":269,"mv":{"vid":"cover"}},
      {"mid":"x3","title":"晴天","singer":[{"name":"周杰伦"}],"interval":269,"mv":{"vid":""}},
      {"mid":"x4","title":"晴天","singer":[{"name":"周杰伦"}],"interval":269,"mv":{"vid":"right"}}]}}}}
    """#)
    let track = MusicTrack(platform: .netease, songID: "186016", title: "晴天", artists: ["周杰伦"], duration: 269)
    #expect(MusicVideoFinder.searchVideoID(search, for: track) == "right")

    let urls = try json(#"""
    {"mv":{"code":0,"data":{"v1":{"mp4":[
      {"code":2000,"filetype":0,"freeflow_url":[]},
      {"code":0,"filetype":10,"freeflow_url":["https://mv.example/360.mp4"]},
      {"code":0,"filetype":30,"freeflow_url":["https://mv.example/720.mp4"]},
      {"code":1000,"filetype":40,"freeflow_url":[]}]}}}}
    """#)
    #expect(MusicVideoFinder.video(urls, vid: "v1") == MusicVideo(url: URL(string: "https://mv.example/720.mp4")!, quality: "720p"))
    #expect(MusicVideoFinder.video(urls, vid: "other") == nil)
}

@Test @MainActor func watchNowLayoutTravelsInBackups() throws {
    func library() -> BackupLibrary {
        let defaults = UserDefaults(suiteName: "watchNowBackup." + UUID().uuidString)!
        let history = PlaybackHistory(file: FileManager.default.temporaryDirectory.appending(path: "wn-\(UUID().uuidString).json"), defaults: defaults)
        return BackupLibrary(defaults: defaults, playback: defaults, history: history)
    }
    var backup = ProfileBackup(id: Profile.mainID, name: "")
    backup.watchNowRows = ["source:a", "favorites", "liveTV"]
    let decoded = try JSONDecoder().decode(ProfileBackup.self, from: JSONEncoder().encode(backup))
    #expect(decoded.watchNowRows == backup.watchNowRows)
    // Older backups have none.
    #expect(try JSONDecoder().decode(ProfileBackup.self, from: Data(#"{"id":"main"}"#.utf8)).watchNowRows.isEmpty)

    let fresh = library()
    _ = fresh.restore(decoded, subscriptions: [], mode: .merge)
    #expect(fresh.watchNow.savedKeys == backup.watchNowRows)
    // A merge keeps an arrangement this device already has; Replace takes the backup's.
    let used = library()
    used.watchNow.adopt(["liveTV", "source:b"])
    _ = used.restore(decoded, subscriptions: [], mode: .merge)
    #expect(used.watchNow.savedKeys == ["liveTV", "source:b"])
    _ = used.restore(decoded, subscriptions: [], mode: .replace)
    #expect(used.watchNow.savedKeys == backup.watchNowRows)
    #expect(fresh.snapshot(Profile(id: Profile.mainID, name: ""), subscriptions: []).watchNowRows == backup.watchNowRows)
}
