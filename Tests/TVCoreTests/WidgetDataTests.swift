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
private let origin = URL(string: "https://one.example/a.json")!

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

@Test func widgetItemsClampProgressAndCarryTheirLink() {
    #expect(WidgetItem(id: "a", title: "A", progress: 1.7).progress == 1)
    #expect(WidgetItem(id: "a", title: "A", progress: -1).progress == 0)
    #expect(item("x").url.flatMap(WidgetLink.init(url:)) == .watch(id: "x", profile: "main"))
}

@Test func widgetLinksRoundTrip() {
    let links: [WidgetLink] = [
        .watch(id: "https://a.example/x.json|src|42", profile: "main"), .watch(id: "v&id=2", profile: nil),
        .favorite(id: "fav key/with spaces", profile: "kids"), .comic(id: "copy_manga@slime"), .novel(id: "https://b.example@/book/1/"),
        .channel(id: "bilibili-live://room/42", profile: "main"), .show(id: 1399, profile: nil), .upNext(profile: "main"),
        .upNext(profile: nil), .calendar, .nowPlaying, .likedSongs(shuffle: true, profile: "main"), .likedSongs(shuffle: false, profile: nil),
        .song(id: "netease:123", profile: "kids"),
    ] + WidgetSection.allCases.map(WidgetLink.section)
    for link in links {
        #expect(link.url.scheme == "yingxia")
        #expect(WidgetLink(url: link.url) == link, "\(link.url)")
    }
}

@Test func widgetLinksRejectOtherURLs() {
    for text in ["yingxia://open?section=music", "https://widget/watch?id=a", "yingxia://widget/unknown", "yingxia://widget/watch",
                 "yingxia://widget/show?id=abc", "yingxia://widget/section?name=settings", "tvbox://widget/calendar"] {
        #expect(WidgetLink(url: URL(string: text)!) == nil, "\(text)")
    }
    #expect(WidgetLink(url: URL(string: "yingxia://widget/watch?id=a&profile=")!) == .watch(id: "a", profile: nil))
}

@Test func reloadThrottleCoalescesAndSpacesReloads() {
    var throttle = WidgetReloadThrottle(debounce: 2, interval: 20)
    let start = Date(timeIntervalSince1970: 1000)
    #expect(throttle.request([], now: start) == nil)
    #expect(throttle.request(["A"], now: start) == 2)
    // A second request joins the waiting reload.
    #expect(throttle.request(["B"], now: start.addingTimeInterval(1)) == nil)
    #expect(throttle.fire(now: start.addingTimeInterval(2)) == ["A", "B"])
    // The next one waits out the interval since the last reload...
    #expect(throttle.request(["A"], now: start.addingTimeInterval(5)) == 17)
    #expect(throttle.fire(now: start.addingTimeInterval(22)) == ["A"])
    // ...but never less than the debounce.
    #expect(throttle.request(["C"], now: start.addingTimeInterval(60)) == 2)
}

@Test func changedKindsFollowTheSnapshotDifferences() {
    let old = WidgetProfileSnapshot(profile: main, watching: [item("a")])
    var new = old
    #expect(WidgetKind.changed(from: old, to: new).isEmpty)
    new.watching = [item("a", progress: 0.5)]
    #expect(WidgetKind.changed(from: old, to: new) == [.continueWatching])
    new.channels = [item("tv")]
    #expect(WidgetKind.changed(from: old, to: new) == [.continueWatching, .liveChannels])
    #expect(WidgetKind.changed(from: old, to: old.withheld()).contains(.favorites))
    #expect(WidgetKind.changed(from: nil, to: old).count == 5)

    let shared = WidgetSharedSnapshot(currentProfile: "main", profiles: [main])
    var next = shared
    next.novels = [item("n")]
    #expect(WidgetKind.changed(from: shared, to: next) == [.novels])
    next.airingToday = [item("t")]
    #expect(WidgetKind.changed(from: shared, to: next) == [.novels, .upNext])
    next.currentProfile = "kids"
    #expect(WidgetKind.changed(from: shared, to: next) == Set(WidgetKind.allCases))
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

@Test func appGroupComesFromTheInfoPlistAndSideloadGroupsFirst() {
    #expect(WidgetStorage.groupIdentifiers(info: [:]).isEmpty)
    #expect(WidgetStorage.groupIdentifiers(info: ["YingxiaAppGroup": "group.com.jo32.yingxia.ios"]) == ["group.com.jo32.yingxia.ios"])
    #expect(WidgetStorage.groupIdentifiers(info: ["YingxiaAppGroup": "$(YINGXIA_APP_GROUP)"]).isEmpty)
    #expect(WidgetStorage.groupIdentifiers(info: ["YingxiaAppGroup": "group.own", "ALTAppGroups": ["group.alt"]]) == ["group.alt", "group.own"])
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

@Test func thumbnailsAreSmallAndUnreferencedOnesAreRemoved() throws {
    let storage = temporaryStorage()
    defer { try? FileManager.default.removeItem(at: storage.root) }
    let context = CGContext(data: nil, width: 1200, height: 800, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
    let data = try #require(WidgetImages.encode(context.makeImage()!))
    let image = try #require(CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
    #expect(max(image.width, image.height) == WidgetImages.maxPixels)
    #expect(image.width == 300 && image.height == 200)
    // Opaque artwork is a JPEG.
    #expect(data.starts(with: [0xFF, 0xD8]))
    #expect(WidgetImages.thumbnail(data, maxPixels: 100).flatMap { CGImageSourceCreateWithData($0 as CFData, nil) } != nil)

    let keep = WidgetStorage.imageName(for: "https://a.example/1.jpg"), drop = WidgetStorage.imageName(for: "https://a.example/2.jpg")
    #expect(keep.count == 40 && keep != drop)
    try storage.saveImage(data, name: keep)
    try storage.saveImage(data, name: drop)
    var profile = WidgetProfileSnapshot(profile: main)
    profile.watching = [WidgetItem(id: "a", title: "A", image: keep)]
    try storage.write(profile)
    #expect(storage.referencedImages() == [keep])
    storage.removeImages(keeping: storage.referencedImages())
    #expect(storage.hasImage(keep))
    #expect(!storage.hasImage(drop))
    #expect(WidgetImages.load(storage.imageFile(keep)) != nil)
}

@Test func continueWatchingSkipsFinishedAndRepeatedTitles() {
    func context(_ id: String, episode: String = "第2集", poster: URL? = URL(string: "https://img.example/p.jpg")) -> PlaybackHistoryContext {
        PlaybackHistoryContext(origin: origin, sourceKey: "src", sourceName: "Source", videoID: id, videoName: "Show " + id, poster: poster,
                               episodeID: "0-1", episodeName: episode, episodeFlag: "m3u8")
    }
    let entries = [
        PlaybackHistoryEntry(context: context("a"), position: 333, duration: 1000, updatedAt: Date()),
        PlaybackHistoryEntry(context: context("b"), position: 1000, duration: 1000, updatedAt: Date()),
        PlaybackHistoryEntry(context: context("c", poster: nil), position: 5, duration: 0, updatedAt: Date()),
        PlaybackHistoryEntry(context: context("d", episode: "Show d"), position: 10, duration: 100, updatedAt: Date()),
    ]
    let items = WidgetItems.watching(entries, profile: "main")
    #expect(items.map(\.item.title) == ["Show a", "Show d"])
    #expect(items[0].item.progress == 0.33)
    #expect(items[0].item.subtitle == "第2集")
    // The episode is the show's name for a movie: no subtitle.
    #expect(items[1].item.subtitle == nil)
    #expect(items[0].item.image == items[0].image?.fileName)
    #expect(items[0].item.url.flatMap(WidgetLink.init(url:)) == .watch(id: context("a").id, profile: "main"))
    let many = (0..<20).map { PlaybackHistoryEntry(context: context("\($0)"), position: 1, duration: 10, updatedAt: Date()) }
    #expect(WidgetItems.watching(many, profile: "main").count == WidgetItems.limit)
}

@Test func continueReadingShowsChapterAndProgress() {
    let comic = MangaComic(id: "slime", sourceKey: "copy_manga", title: "Slime", cover: "https://img.example/c.jpg")
    let older = MangaComic(id: "old", sourceKey: "copy_manga", title: "Old")
    let comics = WidgetItems.comics([
        MangaLibrary.Progress(comic: older, chapterID: nil, chapterTitle: "", chapterIndex: 0, chapterCount: 0, page: 0, pageCount: 0,
                              updated: Date(timeIntervalSince1970: 1)),
        MangaLibrary.Progress(comic: comic, chapterID: "c4", chapterTitle: "Chapter 4", chapterIndex: 3, chapterCount: 8, page: 2, pageCount: 20,
                              updated: Date(timeIntervalSince1970: 2)),
    ])
    #expect(comics.map(\.item.title) == ["Slime", "Old"])
    #expect(comics[0].item.caption == "4/8")
    #expect(comics[0].item.progress == 0.5)
    #expect(comics[0].image == .comic(source: "copy_manga", url: "https://img.example/c.jpg"))
    #expect(comics[0].item.url.flatMap(WidgetLink.init(url:)) == .comic(id: "copy_manga@slime"))
    #expect(comics[1].item.caption == nil && comics[1].image == nil)

    let book = NovelBook(sourceKey: "https://b.example", url: "/book/1/", name: "Book", author: "Author")
    let unread = NovelBook(sourceKey: "https://b.example", url: "/book/2/", name: "Unread", author: "Author")
    let novels = WidgetItems.novels([
        NovelLibrary.ShelfBook(book: book, chapterIndex: 4, chapterTitle: "Five", chapterCount: 10, position: 0.5),
        NovelLibrary.ShelfBook(book: unread),
    ])
    #expect(novels.map(\.item.title) == ["Book"])
    #expect(novels[0].item.caption == "5/10")
    #expect(novels[0].item.progress == 0.45)
    #expect(novels[0].item.url.flatMap(WidgetLink.init(url:)) == .novel(id: book.id))
}

@Test func favoritesChannelsAndSongsLinkBackToTheirProfile() {
    let video = FavoriteVideo(origin: origin, sourceKey: "src", sourceName: "Source", videoID: "v", videoName: "Video",
                              poster: URL(string: "https://img.example/v.jpg"), posterHeaders: ["Referer": "https://img.example"], year: "2024")
    let favorites = WidgetItems.favorites([.video(video)], profile: "kids")
    #expect(favorites.first?.item.subtitle == "2024")
    #expect(favorites.first?.image == .poster(URL(string: "https://img.example/v.jpg")!, headers: ["Referer": "https://img.example"]))
    #expect(favorites.first?.item.url.flatMap(WidgetLink.init(url:)) == .favorite(id: FavoriteItem.video(video).key, profile: "kids"))

    let channel = Channel(name: "News", group: "TV", url: URL(string: "https://tv.example/news.m3u8")!)
    #expect(WidgetItems.channels([channel], profile: "main").first?.item.url.flatMap(WidgetLink.init(url:)) == .channel(id: channel.id, profile: "main"))

    let track = MusicTrack(platform: .netease, songID: "1", title: "Song", artists: ["A", "B"])
    let songs = WidgetItems.songs([track], profile: "main")
    #expect(songs.first?.item.subtitle == track.artistLine)
    #expect(songs.first?.item.url.flatMap(WidgetLink.init(url:)) == .song(id: track.id, profile: "main"))
}
