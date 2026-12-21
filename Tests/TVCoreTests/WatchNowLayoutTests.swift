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

/// Watch Now's section switches were one app-wide setting each (`homeShows.<section>`); now each profile keeps its own.
/// The first read in a profile copies the app-wide values, so every existing profile opens as it looked.
@Test @MainActor func watchNowSwitchesMoveIntoEveryProfile() throws {
    let app = UserDefaults(suiteName: "watchNowSwitches.app." + UUID().uuidString)!
    app.set(false, forKey: "homeShows.liveTV")
    app.set(false, forKey: "homeShows.upNext")
    app.set(true, forKey: "homeShows.favorites")
    let kid = UserDefaults(suiteName: "watchNowSwitches.kid." + UUID().uuidString)!

    // The main profile keeps its settings in the app's own defaults; another profile in its own.
    let main = WatchNowLayout(defaults: app)
    let other = WatchNowLayout(defaults: kid, legacy: app)
    for layout in [main, other] {
        #expect(layout.hiddenSections == ["liveTV", "upNext"])
        #expect(!layout.shows("liveTV") && !layout.shows("upNext"))
        #expect(layout.shows("favorites") && layout.shows("continueWatching"))
    }

    // From then on they are apart: one profile's change leaves the other, and a later read, as they were.
    other.setShows("liveTV", true)
    other.setShows("favorites", false)
    #expect(other.hiddenSections == ["favorites", "upNext"])
    #expect(!main.shows("liveTV"))
    #expect(WatchNowLayout(defaults: kid, legacy: app).hiddenSections == ["favorites", "upNext"])
    #expect(WatchNowLayout(defaults: app).hiddenSections == ["liveTV", "upNext"])
    // The app-wide values stay for profiles not opened yet.
    #expect(app.object(forKey: "homeShows.liveTV") as? Bool == false)

    // A profile with no app-wide switches off shows everything.
    let clean = WatchNowLayout(defaults: UserDefaults(suiteName: "watchNowSwitches.clean." + UUID().uuidString)!,
                               legacy: UserDefaults(suiteName: "watchNowSwitches.none." + UUID().uuidString)!)
    #expect(clean.hiddenSections.isEmpty)

    // Backups carry them; Replace takes the backup's, Merge keeps this device's, an older backup changes nothing.
    let history = PlaybackHistory(file: FileManager.default.temporaryDirectory.appending(path: "wns-\(UUID().uuidString).json"), defaults: kid)
    let library = BackupLibrary(defaults: kid, playback: kid, history: history, legacy: app)
    let snapshot = library.snapshot(Profile(id: "kid", name: "Kid"), subscriptions: [])
    #expect(snapshot.watchNowHidden == ["favorites", "upNext"])
    let decoded = try JSONDecoder().decode(ProfileBackup.self, from: JSONEncoder().encode(snapshot))
    #expect(decoded.watchNowHidden == ["favorites", "upNext"])
    var backup = decoded
    backup.watchNowHidden = ["recommendations"]
    _ = library.restore(backup, subscriptions: [], mode: .merge)
    #expect(library.watchNow.hiddenSections == ["favorites", "upNext"])
    _ = library.restore(backup, subscriptions: [], mode: .replace)
    #expect(library.watchNow.hiddenSections == ["recommendations"])
    backup.watchNowHidden = nil
    _ = library.restore(backup, subscriptions: [], mode: .replace)
    #expect(library.watchNow.hiddenSections == ["recommendations"])
}

@Test @MainActor func watchNowLayoutKeepsCustomRowsInOrder() throws {
    let suite = "watchnow.custom." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let layout = WatchNowLayout(defaults: defaults)
    let a = source("a")
    let category = WatchNowLayout.customRow(a, origin: origin, kind: .category, value: "movie", title: "Movies | 电影")
    let series = WatchNowLayout.customRow(a, origin: origin, kind: .category, value: "series", title: "Series")
    let search = WatchNowLayout.customRow(a, origin: origin, kind: .search, value: "Some Name", title: "Some Name")
    #expect(WatchNowLayout.parseCustom(category)?.title == "Movies | 电影")
    // A search row parses: it is only made after its destination is confirmed (a Rex import).
    #expect(WatchNowLayout.parseCustom(search)?.kind == .search)
    #expect(WatchNowLayout.parseCustom("custom:not json") == nil)
    // Added after the sections, repeats skipped, and kept through a reorder and a subscription move.
    #expect(layout.addCustom([category, series, search, category, "custom:bad"], sections: sections) == 3)
    #expect(layout.rows(sections: sections) == sections + [category, series, search])
    #expect(layout.addCustom([category], sections: sections) == 0)
    layout.reorder(RowOrder.move(layout.rows(sections: sections), fromOffsets: [7], toOffset: 0))
    #expect(layout.rows(sections: sections).first == search)
    #expect(WatchNowLayout(defaults: defaults).customRows == [search, category, series])
    layout.moveOrigin(from: origin, to: moved)
    let movedSearch = try #require(WatchNowLayout.parseCustom(layout.customRows[0]))
    #expect(movedSearch.origin == moved.absoluteString)
    #expect(movedSearch.sourceRow == WatchNowLayout.row(a, origin: moved))
    layout.remove(layout.customRows[0])
    #expect(layout.customRows.count == 2)
}

@Test @MainActor func watchNowLayoutAddsMixedRowsInGivenOrder() throws {
    let suite = "watchnow.mixed." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let layout = WatchNowLayout(defaults: defaults)
    let a = source("a"), b = source("b")
    let category = WatchNowLayout.customRow(a, origin: origin, kind: .category, value: "movie", title: "Movies")
    let search = WatchNowLayout.customRow(b, origin: origin, kind: .search, value: "Some Name", title: "Some Name")
    let rowA = WatchNowLayout.row(a, origin: origin), rowB = WatchNowLayout.row(b, origin: origin)
    // An import's kinds interleaved as its package had them, not source rows first and custom rows after;
    // repeats, rows already shown and non-rows are skipped.
    #expect(layout.addRows([category, rowA, search, rowB, category, "custom:bad", "nonsense"], sections: sections) == 4)
    #expect(layout.rows(sections: sections) == sections + [category, rowA, search, rowB])
    #expect(layout.addRows([rowA, search], sections: sections) == 0)
    #expect(layout.rows(sections: sections) == sections + [category, rowA, search, rowB])
}
