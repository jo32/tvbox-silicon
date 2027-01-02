import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import TVCore
@testable import WidgetData

// The widgets' snapshots (Docs/widgets.md): what the app writes to the App Group and the extension reads.

private func temporaryStorage() -> WidgetStorage {
    WidgetStorage(root: FileManager.default.temporaryDirectory.appendingPathComponent("widgets-" + UUID().uuidString, isDirectory: true))
}

private let main = WidgetProfile(id: "main", name: "Main")
private let kids = WidgetProfile(id: "kids", name: "Kids")

private func item(_ id: String, progress: Double? = nil) -> WidgetItem {
    WidgetItem(id: id, title: "Title " + id, subtitle: "Episode 2", caption: "Source", progress: progress,
               date: Date(timeIntervalSince1970: 1_800_000_000), image: "abc", link: .watch(id: id, profile: "main"))
}

@Test func widgetSnapshotsRoundTripThroughTheContainer() throws {
    let storage = temporaryStorage()
    defer { try? FileManager.default.removeItem(at: storage.root) }
    let profile = WidgetProfileSnapshot(profile: main, watching: [item("a", progress: 0.4)], favorites: [item("b")],
                                        updated: Date(timeIntervalSince1970: 1_800_000_100))
    // Whole seconds: a Date's sub-second part doesn't survive the trip through seconds since 1970 bit for bit.
    var shared = WidgetSharedSnapshot(currentProfile: "main", profiles: [main, kids], features: WidgetFeatures(music: false),
                                      updated: Date(timeIntervalSince1970: 1_800_000_200))
    shared.language = "ja"
    shared.theme = .classic
    shared.comics = [item("c", progress: 0.5)]
    let playing = WidgetNowPlaying(title: "Song", artist: "Artist", isPlaying: true, canPlay: true)
    try storage.write(profile)
    try storage.write(shared)
    try storage.write(playing)
    #expect(storage.readProfile("main") == profile)
    #expect(storage.readShared() == shared)
    #expect(storage.readNowPlaying()?.sameContent(as: playing) == true)
    #expect(storage.readProfile("kids") == nil)
}

@Test func widgetLinksRejectOtherURLs() {
    for text in ["yingxia://open?section=music", "https://widget/watch?id=a", "yingxia://widget/unknown", "yingxia://widget/watch",
                 "yingxia://widget/show?id=abc", "yingxia://widget/section?name=settings", "tvbox://widget/calendar"] {
        #expect(WidgetLink(url: URL(string: text)!) == nil, "\(text)")
    }
    #expect(WidgetLink(url: URL(string: "yingxia://widget/watch?id=a&profile=")!) == .watch(id: "a", profile: nil))
}

@Test func libraryLoadsTheChosenProfileOrTheCurrentOne() throws {
    let storage = temporaryStorage()
    defer { try? FileManager.default.removeItem(at: storage.root) }
    #expect(WidgetLibrary.load(storage).isEmpty)
    try storage.write(WidgetSharedSnapshot(currentProfile: "kids", profiles: [main, kids]))
    try storage.write(WidgetProfileSnapshot(profile: main, watching: [item("m")]))
    try storage.write(WidgetProfileSnapshot(profile: kids, watching: [item("k")]))
    #expect(WidgetLibrary.load(storage).items(.watching).map(\.id) == ["k"])
    #expect(WidgetLibrary.load(storage, profile: "main").items(.watching).map(\.id) == ["m"])
    // A widget set to a profile that was deleted shows the current one.
    #expect(WidgetLibrary.load(storage, profile: "gone").items(.watching).map(\.id) == ["k"])
    storage.removeProfiles(except: ["kids"])
    #expect(storage.readProfile("main") == nil)
    #expect(storage.readProfile("kids") != nil)
}

@Test func lockedProfilesAndAppLockHideTheirLists() {
    var shared = WidgetSharedSnapshot(currentProfile: "main", profiles: [main], comics: [item("c")], novels: [item("n")], airingToday: [item("t")])
    let profile = WidgetProfileSnapshot(profile: main, watching: [item("w")], favorites: [item("f")], upNext: [item("u")],
                                        channels: [item("tv")], likedSongs: [item("s")])
    var library = WidgetLibrary(shared: shared, profile: profile)
    for list in WidgetList.allCases { #expect(library.items(list).count == 1, "\(list)") }

    // A profile with a passcode: the app writes it withheld, and its lists stay hidden; reading and the calendar don't.
    library.profile = profile.withheld()
    #expect(library.profile?.watching.isEmpty == true)
    library.profile = WidgetProfileSnapshot(profile: main, locked: true, watching: [item("w")])
    #expect(library.items(.watching).isEmpty)
    #expect(library.isLocked(.watching))
    #expect(library.items(.comics).count == 1)
    #expect(!library.isLocked(.comics))

    // App Lock hides everything personal; the TV calendar is public.
    shared.appLocked = true
    library = WidgetLibrary(shared: shared, profile: profile)
    for list in WidgetList.allCases where list != .airingToday {
        #expect(library.items(list).isEmpty, "\(list)")
        #expect(library.isLocked(list), "\(list)")
    }
    #expect(library.items(.airingToday).count == 1)

    // Music hidden (the App Store gate): no songs even unlocked.
    shared.appLocked = false
    shared.features = WidgetFeatures(music: false)
    #expect(WidgetLibrary(shared: shared, profile: profile).items(.likedSongs).isEmpty)
}

@Test func profileFileNamesAreSafe() {
    #expect(WidgetStorage.safeName("main") == "main")
    #expect(WidgetStorage.safeName("A-b_9") == "A-b_9")
    for id in ["../etc", "用户", "", String(repeating: "a", count: 80), "a/b"] {
        let name = WidgetStorage.safeName(id)
        #expect(name.hasPrefix("h-") && name.count == 34, "\(id)")
    }
    #expect(WidgetStorage.safeName("a/b") != WidgetStorage.safeName("a\\b"))
}

@Test func dashboardReloadsWithAnyListItShows() {
    let base = WidgetProfileSnapshot(profile: main, watching: [item("w")], favorites: [item("f")], upNext: [item("u")],
                                     channels: [item("tv")], likedSongs: [item("s")])
    #expect(WidgetKind.changed(from: base, to: base).isEmpty)
    var watching = base; watching.watching = [item("w2")]
    #expect(WidgetKind.changed(from: base, to: watching) == [.continueWatching, .dashboard])
    var upNext = base; upNext.upNext = [item("u2")]
    #expect(WidgetKind.changed(from: base, to: upNext) == [.upNext, .dashboard])
    var channels = base; channels.channels = [item("tv2")]
    #expect(WidgetKind.changed(from: base, to: channels) == [.liveChannels, .dashboard])
    // Lists the dashboard doesn't show don't reload it.
    var favorites = base; favorites.favorites = [item("f2")]
    #expect(WidgetKind.changed(from: base, to: favorites) == [.favorites])
    // No previous snapshot (or a lock change) reloads it with the other profile widgets.
    #expect(WidgetKind.changed(from: nil, to: base).contains(.dashboard))
    var locked = base; locked.locked = true
    #expect(WidgetKind.changed(from: base, to: locked).contains(.dashboard))

    let shared = WidgetSharedSnapshot(currentProfile: "main", profiles: [main], comics: [item("c")], novels: [item("n")],
                                      airingToday: [item("t")])
    #expect(WidgetKind.changed(from: shared, to: shared).isEmpty)
    var comics = shared; comics.comics = [item("c2")]
    #expect(WidgetKind.changed(from: shared, to: comics) == [.comics, .dashboard])
    var novels = shared; novels.novels = [item("n2")]
    #expect(WidgetKind.changed(from: shared, to: novels) == [.novels, .dashboard])
    var airing = shared; airing.airingToday = [item("t2")]
    #expect(WidgetKind.changed(from: shared, to: airing) == [.upNext, .dashboard])
}
