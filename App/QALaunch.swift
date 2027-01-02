#if DEBUG
import AVFoundation
import SwiftUI
import TVCore
#if os(macOS)
import WebKit
#endif

/// Debug-only launch hooks for screenshot QA on simulators without input:
/// `simctl launch <device> <bundle> -qaSection live -qaPage channels:0`.
/// Launch arguments land in UserDefaults' argument domain, so nothing persists.
enum QALaunch {
    static var section: AppSection? { UserDefaults.standard.string(forKey: "qaSection").flatMap(AppSection.init(rawValue:)) ?? sectionByKey }
    private static var sectionByKey: AppSection? {
        switch UserDefaults.standard.string(forKey: "qaSection") {
        case "home": .home
        case "discover": .discover
        case "live": .live
        case "music": .music
        case "manga": .manga
        case "novels": .novels
        case "rss": .rss
        case "search": .search
        case "sites": .sites
        case "favorites": .favorites
        case "downloads": .downloads
        case "files": .files
        case "history": .history
        case "settings": .settings
        case "messages": .messages
        case "podcasts": .podcasts
        case "audiobooks": .audiobooks
        case "radio": .radio
        case "festival": .festival
        case "activity": .activity1
        case "more": .more
        default: nil
        }
    }
    static var page: String? { UserDefaults.standard.string(forKey: "qaPage") }
    /// `-qaPage douban-list:<feed>` has opened its list (Discover reloads its shelves).
    @MainActor static var openedDoubanList = false
    /// `-qaScroll live` scrolls Watch Now to that section once recommendations have loaded.
    static var scrollTarget: String? { UserDefaults.standard.string(forKey: "qaScroll") }

    #if os(macOS)
    @MainActor private static func webView(in view: NSView) -> WKWebView? {
        if let web = view as? WKWebView { return web }
        for child in view.subviews { if let web = webView(in: child) { return web } }
        return nil
    }
    #endif

    @MainActor static func start(_ store: Store) async {
        #if os(macOS) || os(iOS)
        // `-qaCloudflareMute <site>`: the mute offer a site gets after its check window was closed twice (#6118).
        if let site = UserDefaults.standard.string(forKey: "qaCloudflareMute") {
            Task { try? await Task.sleep(for: .seconds(3)); CloudflareMuteOffer.present(site: site) { _ in } }
        }
        #endif
        #if !os(macOS)
        QAFramePacing.startIfAsked()
        #endif
        // `-qaMainStall <seconds>`: holds the main thread that long every 5 seconds, to see what keeps moving through a
        // stall (danmaku, #3612).
        let stall = UserDefaults.standard.double(forKey: "qaMainStall")
        if stall > 0 { Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in Thread.sleep(forTimeInterval: stall) } }
        #if os(iOS)
        // Temporary screenshot sessions only; a regular launch restores normal auto-lock.
        UIApplication.shared.isIdleTimerDisabled = UserDefaults.standard.bool(forKey: "qaKeepAwake")
        UserDefaults.standard.removeObject(forKey: "qaDiscoverTrailer")
        #endif
        // `-qaAListServer <address>` adds that AList server to Cloud Files, as the Add form would.
        if let address = UserDefaults.standard.string(forKey: "qaAListServer"), let url = try? WebAddress.resolve(address) {
            if let server = await AList.probe(url) { _ = try? AListServers.add([server]) }
        }
        // `-qaWebDAVServer <address>` adds that WebDAV share, as the Add form would (a local share for Cloud Files QA).
        if let address = UserDefaults.standard.string(forKey: "qaWebDAVServer"), let url = URL(string: address),
           let server = try? await WebDAV.shared.probe(url) {
            _ = try? AListServers.add([server])
        }
        // `-qaFnOSServer <address> -qaServerUser <name> -qaServerPassword <password>` adds a 飞牛 fnOS NAS, as the Add form would.
        if let address = UserDefaults.standard.string(forKey: "qaFnOSServer"), let url = try? WebAddress.resolve(address),
           var server = await FnOS.probe(url) {
            server.username = UserDefaults.standard.string(forKey: "qaServerUser") ?? ""
            server.password = UserDefaults.standard.string(forKey: "qaServerPassword") ?? ""
            if (try? await FnOS.shared.check(server)) != nil { _ = try? AListServers.add([server]) }
        }
        // `-qaEmbyServer <address> -qaServerUser <name> -qaServerPassword <password>` adds an Emby or Jellyfin server, as the
        // Add form would.
        if let address = UserDefaults.standard.string(forKey: "qaEmbyServer"), let url = try? WebAddress.resolve(address),
           var server = await Emby.probe(url) {
            server.username = UserDefaults.standard.string(forKey: "qaServerUser") ?? ""
            server.password = UserDefaults.standard.string(forKey: "qaServerPassword") ?? ""
            if (try? await Emby.shared.check(server)) != nil { _ = try? AListServers.add([server]) }
        }
        #if !os(tvOS)
        // `-qaLocalFolder <path>` adds that folder to Cloud Files, as picking it would; `-qaOpenFile <path>` plays that
        // file as opening it with the app would.
        if let path = UserDefaults.standard.string(forKey: "qaLocalFolder") { _ = try? LocalFolders.add(URL(fileURLWithPath: path)) }
        if let path = UserDefaults.standard.string(forKey: "qaOpenFile") { store.playLocalFile(URL(fileURLWithPath: path)) }
        #endif
        // `-qaBackupWebDAV <address> -qaBackupUser <name> -qaBackupPassword <password>` sets up backups to that server.
        await QABackup.prepare()
        #if os(iOS)
        if PlayerLayoutComparison.wanted, let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first {
            return await PlayerLayoutComparison.run(in: window)
        }
        #endif
        guard section != nil || page != nil || UserDefaults.standard.string(forKey: "qaPlay") != nil
                || UserDefaults.standard.string(forKey: "qaDownload") != nil
                || UserDefaults.standard.string(forKey: "qaPlayLive") != nil
                || UserDefaults.standard.string(forKey: "qaPlayURL") != nil
                || UserDefaults.standard.string(forKey: "qaReplayLive") != nil
                || UserDefaults.standard.string(forKey: "qaPlayChannel") != nil else { return }
        if UserDefaults.standard.bool(forKey: "qaResetHistory") { store.playbackHistory.clear() }
        #if os(macOS)
        // `-qaAppearance dark|light`: the app in that appearance whatever the Mac's, for screenshots of both.
        if let look = UserDefaults.standard.string(forKey: "qaAppearance") { NSApp.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua) }
        // `-qaWindowSnapshot <png> [-qaWindowSize 1230x830] [-qaSnapshotDelay 20]`: draws the main window into a PNG
        // itself, for a Mac with no display or no screen-recording permission.
        if let path = UserDefaults.standard.string(forKey: "qaWindowSnapshot") {
            Task { @MainActor in
                let size = (UserDefaults.standard.string(forKey: "qaWindowSize") ?? "").split(separator: "x").compactMap { Double($0) }
                try? await Task.sleep(for: .seconds(1))
                if size.count == 2 { NSApp.windows.first { $0.isVisible }?.setContentSize(NSSize(width: size[0], height: size[1])) }
                // `-qaResizeSheet 1300x850`: resizes the window showing a web page (a sign-in sheet) as a person would, while it loads.
                let resize = (UserDefaults.standard.string(forKey: "qaResizeSheet") ?? "").split(separator: "x").compactMap { Double($0) }
                if resize.count == 2 {
                    try? await Task.sleep(for: .seconds(6))
                    for window in NSApp.windows where window.isVisible {
                        if let view = window.contentView?.superview, Self.webView(in: view) != nil { window.setContentSize(NSSize(width: resize[0], height: resize[1])) }
                    }
                }
                let delay = UserDefaults.standard.object(forKey: "qaSnapshotDelay") == nil ? 20 : UserDefaults.standard.double(forKey: "qaSnapshotDelay")
                try? await Task.sleep(for: .seconds(delay))
                // The main window into the path; each other visible window (a sheet, a popover) beside it as <path>-1.png, -2…
                for (index, window) in NSApp.windows.filter(\.isVisible).enumerated() {
                    guard let view = window.contentView?.superview, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                    view.cacheDisplay(in: view.bounds, to: rep)
                    let file = index == 0 ? path : (path as NSString).deletingPathExtension + "-\(index).png"
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
                    // A web view draws in another process, so cacheDisplay leaves it blank: its own snapshot goes beside
                    // as <file>-web.png, with the window's size limits and the page zoom in <file>.txt.
                    if let web = Self.webView(in: view) {
                        let base = (file as NSString).deletingPathExtension
                        let info = "frame=\(window.frame) resizable=\(window.styleMask.contains(.resizable)) min=\(window.minSize) contentMin=\(window.contentMinSize) web=\(web.bounds.size) pageZoom=\(web.pageZoom)\n"
                        try? info.write(toFile: base + ".txt", atomically: true, encoding: .utf8)
                        if let image = try? await web.takeSnapshot(configuration: nil), let tiff = image.tiffRepresentation {
                            try? NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: base + "-web.png"))
                        }
                    }
                }
            }
        }
        #endif
        // `-qaEnhance up,smooth` saves the Picture settings (unlike passing the keys, which would pin them
        // and stop the player's menu from switching them).
        if let enhance = UserDefaults.standard.string(forKey: "qaEnhance") {
            UserDefaults.standard.set(enhance.contains("up"), forKey: VideoEnhancement.upscaleKey)
            UserDefaults.standard.set(enhance.contains("smooth"), forKey: VideoEnhancement.smoothKey)
            UserDefaults.standard.set(enhance.contains("hdr"), forKey: VideoEnhancement.hdrKey)
        }
        if UserDefaults.standard.bool(forKey: "qaResetPlayerSettings") {
            EpisodeSkipSettings().saveGlobal(defaults: store.playbackDefaults)
            EpisodeSkipSettings.removeAllTitles(defaults: store.playbackDefaults)
            store.playbackDefaults.removeObject(forKey: "episodeSkip.auto.v2")
        }
        if UserDefaults.standard.bool(forKey: "qaResetCache") { MediaCache.shared.clear() }
        // `-qaSourceVariables 1`: sample Source Variables, a made-up Quark and UC sign-in and an answer for
        // `sampleConfig`, in the Keychain of the simulator it runs in. Never on the user's own Mac or phone.
        if UserDefaults.standard.bool(forKey: "qaSourceVariables") { await seedSourceVariables() }
        // `-qaDriveAccessPrompt 1`: the question a source's first read of a drive sign-in asks;
        // `-qaDriveAccessPrompt account`: the one about the Yingxia account (`yingxia_*` keys);
        // `-qaDriveAccessPrompt music`: the one about a music extension (MusicExtensionAccess).
        if let prompt = UserDefaults.standard.string(forKey: "qaDriveAccessPrompt"), ["1", "account", "music"].contains(prompt) {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                if prompt == "music" { DriveAccessPrompt.shared.showSample(name: "Fake FM", source: "Fake FM", drives: [], musicExtension: true); return }
                DriveAccessPrompt.shared.showSample(name: "饺子影视", source: "夸克搜索", drives: prompt == "account" ? [.yingxia] : [.quark, .uc])
            }
        }
        if let subscription = UserDefaults.standard.string(forKey: "qaSubscription") {
            // With isolated data the QA subscription is the only one, as before several subscriptions:
            // one left from an earlier run would come first and win the duplicate source keys.
            // `-qaMoreSubscriptions <url>,<url>` adds those after it, as sources added one at a time (#3670).
            let more = UserDefaults.standard.string(forKey: "qaMoreSubscriptions")?.split(separator: ",").map(String.init) ?? []
            if UserDefaults.standard.bool(forKey: "qaIsolatedData") {
                for entry in store.subscriptions where entry.address != subscription && !more.contains(entry.address) { store.removeSubscription(entry) }
            }
            await store.importSubscription(address: subscription)
            for address in more where !store.subscriptions.contains(where: { $0.address == address }) {
                await store.importSubscription(address: address)
            }
        }
        // `-qaSubscriptionOff <url>` switches that subscription off, for its card's "Off" line.
        if let off = UserDefaults.standard.string(forKey: "qaSubscriptionOff"),
           let entry = store.subscriptions.first(where: { $0.address == off && $0.enabled }) {
            await store.setSubscription(entry, enabled: false)
        }
        // `-qaAgentTool <name> -qaAgentArgs <json>`: runs one of the assistant's tools (App/Agent/Tools/AgentToolsQA.swift).
        AgentToolsQA.start(store)
        // `-qaMusicDemo <n>` plays n made-up songs, all on this device (App/MusicQADemo.swift).
        #if DEBUG
        MusicQADemo.start(store)
        // `-qaMusicSpider <source key>`: marks that source music, then logs its search, its Music page shelves, a chart's
        // songs and the first song's address ("QA spider" lines), as the music catalog and channel get them.
        if let key = UserDefaults.standard.string(forKey: "qaMusicSpider"), let config = store.subscription,
           let site = config.sites.first(where: { $0.key == key }) {
            store.setMediaKind(.music, for: site, origin: config.origin)
            Task.detached {
                let catalog = MusicSpiderCatalog()
                do {
                    let found = try await catalog.search("晴天", page: 1)
                    NSLog("QA spider search: %d %@", found.count, found.prefix(3).map { $0.title + " / " + $0.artistLine }.joined(separator: " | "))
                    let shelves = try await catalog.browseSections()
                    NSLog("QA spider shelves: %@", shelves.map { "\($0.title) (\($0.collections.count))" }.joined(separator: " | "))
                    if let chart = shelves.first?.collections.first {
                        let songs = try await catalog.tracks(of: chart)
                        NSLog("QA spider chart %@: %d %@", chart.title, songs.count, songs.prefix(3).map { $0.title + " / " + $0.artistLine }.joined(separator: " | "))
                        if let first = songs.first, let id = first.ids[.spider], let provider = MusicSpiderProvider() {
                            let stream = try await provider.resolve(id, platform: .spider, quality: .high)
                            NSLog("QA spider resolve: %@", stream.url.host() ?? "-")
                        }
                    }
                    if let lists = shelves.dropFirst().first?.collections.first {
                        let songs = try await catalog.tracks(of: lists)
                        NSLog("QA spider playlist %@: %d %@", lists.title, songs.count, songs.prefix(2).map { $0.title + " / " + $0.artistLine }.joined(separator: " | "))
                    }
                } catch {
                    NSLog("QA spider failed: %@", String(describing: error))
                }
            }
        }
        #endif
        // `-qaAppLockAsk create|confirm|profile:<name>` shows that passcode screen (App/AppLock.swift).
        AppLock.shared.startQA(store)
        // `-qaOpenProfile <name>` opens that profile, adding it first if there is none by that name; `main` is the main one.
        if let name = UserDefaults.standard.string(forKey: "qaOpenProfile") {
            store.openProfile(name == "main" ? .main : Profiles.shared.all.first { $0.name == name } ?? Profiles.shared.add(named: name))
        }
        if QASweep.enabled, let config = store.subscription { Task.detached(priority: .utility) { await QASweep.run(config) } }
        // `-qaSeedHistory <source key>:<video id>` records that video's first episode as part watched, for Watch Now's
        // Up Next and Continue Watching.
        if let seeds = UserDefaults.standard.string(forKey: "qaSeedHistory"), let config = store.subscription {
            // Several, separated by commas, fill the History page; each is a little further along than the last.
            for (index, seed) in seeds.split(separator: ",").enumerated() {
                let parts = seed.split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2, let site = config.sites.first(where: { $0.key == parts[0] }) else { continue }
                let client = CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL).applying(config)
                // `-qaSeedEpisode N` seeds the line's Nth episode (from 0) instead, for the episode tiles' watched marks.
                let place = UserDefaults.standard.integer(forKey: "qaSeedEpisode")
                if let video = try? await client.detail(parts[1]), let episode = video.episodes.indices.contains(place) ? video.episodes[place] : video.episodes.first {
                    store.playbackHistory.record(PlaybackHistoryContext(origin: config.origin, site: site, video: video, episode: episode),
                                                 position: 30 + Double(index * 11 % 80), duration: 120)
                }
            }
        }
        // `-qaNovelImport <file>` puts that TXT, EPUB or PDF on an empty bookshelf, with a one-source list so Novels shows;
        // `-qaNovelShelfTap 1` then taps the shelf's first book, which opens the reader (#7132).
        if let path = UserDefaults.standard.string(forKey: "qaNovelImport") {
            let novels = NovelStore.shared
            if novels.lists.isEmpty {
                let list = #"[{"bookSourceUrl":"https://qa.invalid","bookSourceName":"QA","searchUrl":"https://qa.invalid/s?k={{key}}","ruleSearch":{"bookList":"a","name":"a","bookUrl":"a@href"}}]"#
                try? novels.addList(URL(string: "https://qa.invalid/novel-sources.json")!, data: Data(list.utf8), name: "QA")
            }
            if novels.shelf.isEmpty { _ = await novels.importLocalBooks(urls: [URL(fileURLWithPath: path)]) }
        }
        // `-qaFakeHistory 1` records three made-up titles at the end, two thirds and a quarter, without a source, for
        // Continue Watching's covers.
        if UserDefaults.standard.integer(forKey: "qaFakeHistory") > 0 {
            let origin = URL(string: "https://qa.invalid/sub.json")!
            // More than 3 fills the History page, for scrolling it.
            for index in 0..<max(3, UserDefaults.standard.integer(forKey: "qaFakeHistory")) {
                let fraction = [1.0, 0.64, 0.27][index % 3]
                let context = PlaybackHistoryContext(origin: origin, sourceKey: "qa", sourceName: "QA", videoID: "qa\(index)",
                                                     videoName: ["Northern Lights", "Harbor Days", "The Long Road"][index % 3] + (index < 3 ? "" : " of " + String(UnicodeScalar(UInt8(65 + index % 26))) + String(UnicodeScalar(UInt8(97 + index / 26 % 26)))),
                                                     poster: URL(string: "https://picsum.photos/seed/yingxia\(index)/800/450"),
                                                     episodeID: "e1", episodeName: "Episode 1", episodeFlag: "qa")
                store.playbackHistory.record(context, position: 1200 * fraction, duration: 1200, now: Date().addingTimeInterval(Double(-index * 60)))
            }
        }
        // `-qaWatchNowSources <key>,<key>` adds those sources' home rows to Watch Now, after the sections (#3808).
        if let keys = UserDefaults.standard.string(forKey: "qaWatchNowSources"), let config = store.subscription {
            for key in keys.split(separator: ",") {
                guard let site = config.sites.first(where: { $0.key == key }), !store.watchNowLayout.contains(site, origin: config.origin) else { continue }
                store.watchNowLayout.toggle(site, origin: config.origin, sections: HomeSection.rowIDs)
            }
        }
        // `-qaSeedDiscoverFavorites 1` favorites a movie and a series in Discover, for Watch Now's Favorites row.
        if UserDefaults.standard.bool(forKey: "qaSeedDiscoverFavorites") {
            for (id, kind, name, year) in [(603, TMDBMatch.MediaType.movie, "The Matrix", 1999), (1399, .tv, "Game of Thrones", 2011)] {
                store.followedTitles.favorite(.init(id: id, mediaType: kind, name: name, originalName: name, year: year, overview: "",
                                                    poster: URL(string: "http://127.0.0.1:8856/poster.png"), backdrop: nil, rating: nil, genreIDs: []))
            }
        }
        // `-qaSeedFavorites <source key>:<video id>,...` adds those videos to Favorites, for the Top Shelf's second row (#3686).
        if let seeds = UserDefaults.standard.string(forKey: "qaSeedFavorites"), let config = store.subscription {
            for seed in seeds.split(separator: ",") {
                let parts = seed.split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2, let site = config.sites.first(where: { $0.key == parts[0] }) else { continue }
                let client = CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL).applying(config)
                guard let video = try? await client.detail(parts[1]) else { continue }
                let item = FavoriteItem.video(FavoriteVideo(origin: config.origin, site: site, video: video))
                if !store.favorites.contains(item) { store.favorites.toggle(item) }
            }
        }
        // `-qaFavoriteFolder <name>` files the two oldest favorites in a new folder (`-qaFavoriteFolderOpen 1` opens it on
        // the Favorites page); `-qaFavoritePin 1` pins the oldest one (#1540, #7190).
        if let name = UserDefaults.standard.string(forKey: "qaFavoriteFolder"), store.favorites.folders.isEmpty,
           let id = store.favorites.createFolder(named: name, with: Array(store.favorites.items.suffix(2))),
           UserDefaults.standard.bool(forKey: "qaFavoriteFolderOpen") {
            UserDefaults.standard.set("folder:" + id, forKey: "favoritesFilter")
        }
        if UserDefaults.standard.bool(forKey: "qaFavoritePin"), let oldest = store.favorites.items.last { store.favorites.pin(oldest) }
        #if os(iOS)
        // `-qaAutoScroll <delay>` scrolls the open page's biggest list up and down for 20 s after that many seconds and
        // writes the late frames to Library/Caches/qa-scroll.txt (the Novels meter, `QAScroller`, for any page).
        let scrollDelay = UserDefaults.standard.double(forKey: "qaAutoScroll")
        if scrollDelay > 0 { Task { try? await Task.sleep(for: .seconds(scrollDelay)); QAScroller.shared.start() } }
        #endif
        // `-qaSection rss`: RSS lives on the Sources page, so Sources opens with RSS pushed, as its row there does.
        if section == .rss {
            Task { try? await AgentNavigator.push(Route { AnyView(FeedView()) }, in: .sites, store: store) }
        } else if let section { store.section = section }
        if let page, page.hasPrefix("search:") {
            // Let the tab settle first: switching sections suspends a search that is already running.
            try? await Task.sleep(for: .seconds(2))
            store.searchVideos(String(page.dropFirst(7)))
        }
        // `-qaPlayLive [<platform>:]<room>` opens a live room (Bilibili by default) in the player.
        if let target = UserDefaults.standard.string(forKey: "qaPlayLive") {
            let parts = target.split(separator: ":", maxSplits: 1).map(String.init)
            if let platform = LivePlatform(rawValue: parts.count == 2 ? parts[0] : "bilibili"), let room = parts.last,
               let url = URL(string: "\(platform.scheme)://room/\(room)") {
                store.playing = Channel(name: "Live \(room)", group: platform.name, url: url)
            }
        }
        // `-qaSubtitleSource <address>` adds that subtitle-source script (#576 M2) before anything plays, and
        // `-qaSubtitleSourceKeys '{apiKey=value;}'` gives it its keys (a property-list dictionary: the argument domain
        // drops a JSON object it can't read).
        if let address = UserDefaults.standard.string(forKey: "qaSubtitleSource"), let url = URL(string: address) {
            do {
                let item = try await SubtitleSourceLibrary.shared.add(address: url)
                let keys = UserDefaults.standard.dictionary(forKey: "qaSubtitleSourceKeys") as? [String: String]
                if let keys { await SubtitleSourceLibrary.shared.setValues(keys, for: item.id) }
                let stored = await SubtitleSourceLibrary.shared.values(for: item.id).count
                Diagnostics.shared.record(.info, "qa", "subtitle source \(item.id) keys given=\(keys?.count ?? -1) stored=\(stored)")
            } catch {
                Diagnostics.shared.record(.warning, "qa", "subtitle source not added: \(error.localizedDescription)")
            }
        }
        // `-qaPlayURL <address>` plays a media link as it is (an MKV on a local server, say); with `-qaResume <seconds>`,
        // from there, as a saved position resumes. `-qaSubtitleURLs <a,b,...>` are its source's subtitle files, as a
        // cloud-drive plugin's `subs` would be (#576). `-qaPlayHeaders <JSON object>` are its source's request headers.
        if let address = UserDefaults.standard.string(forKey: "qaPlayURL"), var url = URL(string: address) {
            // `-qaPlayCloud <bytes>`: the file streams as a drive file of that size does (`CloudStreams`), for stalls
            // and renewals with a local server (#2109).
            let cloudLength = UserDefaults.standard.integer(forKey: "qaPlayCloud")
            if cloudLength > 0 {
                let source = CloudStreams.Source(url: url, headers: [:], length: cloudLength, name: url.lastPathComponent)
                url = CloudStreams.register(source) { source }
                // `-qaDriveCopy <drive's answer>`: and it plays as a drive's transcoded copy, the original refused with
                // that answer ("download file size limit"), for the player's notice and Playback Info.
                if let answer = UserDefaults.standard.string(forKey: "qaDriveCopy") {
                    url = CloudStreams.markCopy(url, CloudStreams.DriveCopy(drive: L10n.text("Quark"), refusal: answer))
                }
            }
            let resume = UserDefaults.standard.double(forKey: "qaResume")
            let subtitles = (UserDefaults.standard.string(forKey: "qaSubtitleURLs") ?? "").split(separator: ",").compactMap { URL(string: String($0)) }
                .map { ExternalSubtitle(name: $0.lastPathComponent, url: $0) }
            // A launch argument that looks like a property list arrives as a dictionary; JSON arrives as text.
            let headers = UserDefaults.standard.dictionary(forKey: "qaPlayHeaders") as? [String: String]
                ?? UserDefaults.standard.string(forKey: "qaPlayHeaders").flatMap { try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)) } ?? [:]
            // `-qaPlayTitle <title|episode>`: the link plays as that episode, for what goes by names (viewers' danmaku); `-qaPlayPoster <address>` is its cover.
            let names = (UserDefaults.standard.string(forKey: "qaPlayTitle") ?? "").split(separator: "|").map(String.init)
            let context = names.count == 2 ? PlaybackHistoryContext(origin: URL(string: "https://qa.invalid")!, sourceKey: "qa", sourceName: "QA", videoID: names[0],
                                                                    videoName: names[0], poster: UserDefaults.standard.string(forKey: "qaPlayPoster").flatMap(URL.init), episodeID: names[1], episodeName: names[1], episodeFlag: "QA") : nil
            store.playing = Channel(name: url.lastPathComponent, group: "QA", url: url, headers: headers, historyContext: context,
                                    resumePosition: resume > 0 ? resume : nil, subtitles: subtitles)
        }
        // `-qaReplayLive <address> -qaReplaySource <catchup-source> -qaReplayStart <epoch> [-qaReplayLength <seconds>]`
        // plays a catch-up programme of a channel declared `catchup="append"`, as picking it in the guide does.
        if let address = UserDefaults.standard.string(forKey: "qaReplayLive"),
           let source = UserDefaults.standard.string(forKey: "qaReplaySource") {
            let start = Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: "qaReplayStart"))
            let length = max(60, UserDefaults.standard.double(forKey: "qaReplayLength"))
            let list = "#EXTM3U\n#EXTINF:-1 catchup=\"append\" catchup-source=\"\(source)\",QA Replay\n\(address)"
            if let live = try? Playlist.parse(list, origin: nil).first,
               let replay = ProgramCatchup.replay(live, programme: Programme(title: "QA Programme", start: start, end: start.addingTimeInterval(length))) {
                store.playing = replay
            } else {
                Diagnostics.shared.record(.warning, "qa", "replay not started: no catch-up address for \(address)")
            }
        }
        // `-qaLiveCheck 1` loads every live playlist of the subscription, as the Live tab does, and logs each result.
        if UserDefaults.standard.bool(forKey: "qaLiveCheck") {
            for source in store.liveSources where !source.isBuiltIn {
                do {
                    let playlist = try await HTTPClient().playlist(source)
                    Diagnostics.shared.record(.info, "qa", "live-check \(source.name): \(playlist.channels.count) channels, first=\(playlist.channels.first?.name ?? "-")")
                } catch {
                    Diagnostics.shared.record(.warning, "qa", "live-check \(source.name): \(error.localizedDescription)")
                }
            }
        }
        // `-qaPlayChannel <index>` plays that channel of the subscription's first live playlist, picked from its list as
        // the Live tab does: Previous and Next Channel and the channel list go through the playlist (#1010).
        if let index = UserDefaults.standard.string(forKey: "qaPlayChannel").flatMap(Int.init),
           let source = store.liveSources.first(where: { !$0.isBuiltIn }) {
            do {
                let playlist = try await HTTPClient().playlist(source)
                let channels = playlist.channels
                let guide = LiveGuide(addresses: LiveGuide.addresses(for: source, playlist: playlist.guide, in: store),
                                      context: GuideRequestContext(sourceID: source.id, origin: source.url, headers: source.headers))
                guide?.load(channels)
                if channels.indices.contains(index) {
                    store.watch(channels[index], in: LiveLineup(title: source.name, channels: channels), guide: guide)
                }
            } catch {
                Diagnostics.shared.record(.warning, "qa", "playlist not loaded: \(error.localizedDescription)")
            }
        }
        // `-qaPlay <site key>:<video id>[:<episode index>]` opens that source's video in the player.
        if let target = UserDefaults.standard.string(forKey: "qaPlay"), let config = store.subscription {
            let parts = target.split(separator: ":", maxSplits: 2).map(String.init)
            if parts.count >= 2, let site = config.sites.first(where: { $0.key == parts[0] }) {
                let client = CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL)
                do {
                    let video = try await client.detail(parts[1])
                    let index = min(parts.count > 2 ? Int(parts[2]) ?? 0 : 0, max(0, video.episodes.count - 1))
                    if video.episodes.indices.contains(index) {
                        let episode = video.episodes[index]
                        store.playing = store.catalogChannel(try await client.playback(episode), video: video, episode: episode, client: client)
                    }
                } catch { store.error = error.localizedDescription }
            }
        }
        // `-qaResumeHistory 1` resumes the latest watched title, as Continue Watching does (#5856).
        if UserDefaults.standard.bool(forKey: "qaResumeHistory"), let entry = store.playbackHistory.entries.first { store.resume(entry) }
        // `-qaDownload <site key>:<video id>[:<count>]` queues that video's first episodes (2 by default).
        if let target = UserDefaults.standard.string(forKey: "qaDownload"), let config = store.subscription {
            let parts = target.split(separator: ":", maxSplits: 2).map(String.init)
            if parts.count >= 2, let site = config.sites.first(where: { $0.key == parts[0] }) {
                do {
                    let video = try await CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL).detail(parts[1])
                    for episode in video.episodes.prefix(parts.count > 2 ? Int(parts[2]) ?? 2 : 2) {
                        DownloadLibrary.shared.download(DownloadSource(site: site, videoID: parts[1], episode: episode), title: video.name,
                                                        poster: video.poster, posterHeaders: video.posterHeaders)
                    }
                } catch { store.error = error.localizedDescription }
            }
        }
        // `-qaPlayCaching <seconds>` plays, that long after launch, the first video still being cached that can play
        // meanwhile (#1264); `-qaPlayCachingEpisode <text>` picks the one whose episode name contains it.
        if let wait = Double(UserDefaults.standard.string(forKey: "qaPlayCaching") ?? "") {
            let wanted = UserDefaults.standard.string(forKey: "qaPlayCachingEpisode")
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(wait))
                if let item = DownloadLibrary.shared.items.first(where: { $0.playsWhileCaching && (wanted == nil || $0.episode.contains(wanted!)) }) {
                    store.playing = store.savedChannel(item)
                }
            }
        }
        // `-qaPlayCached <text>` plays the cached video whose episode name contains it.
        if let wanted = UserDefaults.standard.string(forKey: "qaPlayCached"),
           let item = DownloadLibrary.shared.items.first(where: { $0.status == .completed && $0.episode.contains(wanted) }) {
            store.playing = store.savedChannel(item)
        }
        if let page, page.hasPrefix("play-source:"), let config = store.subscription {
            // `-qaPlaySourceAfter <seconds>` waits first, as a viewer picking something would (`PluginWarmUp`).
            let after = UserDefaults.standard.double(forKey: "qaPlaySourceAfter")
            if after > 0 { try? await Task.sleep(for: .seconds(after)) }
            let key = String(page.dropFirst("play-source:".count))
            do {
                guard let site = config.sites.first(where: { $0.key == key }) else { throw QASweep.Failure(message: "Source not found") }
                let client = CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL).applying(config)
                var videos: [Video]
                if let query = UserDefaults.standard.string(forKey: "qaVideoQuery") {
                    videos = try await QASweep.limit(60) { try await client.list(category: nil, query: query, page: 1).videos }
                } else {
                    let home = try await QASweep.limit(60) { try await client.home() }
                    videos = home.videos
                    if videos.isEmpty, let category = home.categories.first {
                        videos = try await QASweep.limit(60) { try await client.list(category: category.id, query: "", page: 1).videos }
                    }
                }
                let videoID = UserDefaults.standard.string(forKey: "qaVideoID")
                guard let first = videoID.flatMap({ id in videos.first { $0.id == id } }) ?? videos.first else { throw QASweep.Failure(message: "No videos") }
                let video = try await QASweep.limit(60) { try await client.detail(first.id) }
                let selectedEpisode = UserDefaults.standard.string(forKey: "qaEpisodeName")
                // `-qaEpisodeFlag <text>` keeps to lines whose name contains it (嘟嘟 for Baidu).
                let line = UserDefaults.standard.string(forKey: "qaEpisodeFlag")
                let episodes = line.map { line in video.episodes.filter { $0.flag.contains(line) } } ?? video.episodes
                guard let episode = selectedEpisode.flatMap({ name in episodes.first { $0.name == name } ?? episodes.first { $0.name.contains(name) } })
                    ?? (selectedEpisode == nil ? episodes.first : nil) else { throw QASweep.Failure(message: "No episodes") }
                // Long enough for a Baidu or Aliyun line's sign-in code to be scanned (PluginSignIn).
                let channel = try await QASweep.limit(240) { try await client.playback(episode) }
                let start = UserDefaults.standard.object(forKey: "qaStartAt") == nil ? nil : UserDefaults.standard.double(forKey: "qaStartAt")
                store.playing = store.catalogChannel(channel, video: video, episode: episode, client: client, resumePosition: start)
            } catch {
                store.error = error.localizedDescription
                let file = URL.cachesDirectory.appending(path: "qa-playback.json")
                try? JSONSerialization.data(withJSONObject: ["source": key, "stage": "resolve", "error": error.localizedDescription]).write(to: file, options: .atomic)
            }
        }
        // `-qaPage play-file:<quark|uc|alist|drive key>:<folder>` plays the folder's first video, or with
        // `-qaFileName <text>` the first whose name contains it, as choosing it in Cloud Files does.
        if let page, page.hasPrefix("play-file:") {
            let parts = page.split(separator: ":", maxSplits: 2).map(String.init)
            if parts.count == 3, let drive = filesDrive(parts[1]) {
                do {
                    let files = try await CloudFiles.list(drive, folder: parts[2])
                    let wanted = UserDefaults.standard.string(forKey: "qaFileName")
                    guard let file = files.first(where: { drive.plays($0) && (wanted == nil || $0.name.contains(wanted!)) }) else { throw QASweep.Failure(message: "No file") }
                    store.playFile(file, in: CloudFilesFolder(drive: drive, id: parts[2], name: folderName(parts[2], drive),
                                                              files: files.filter { $0.kind == file.kind && drive.plays($0) },
                                                              subtitles: CloudFiles.subtitles(files, in: drive)))
                } catch { store.error = error.localizedDescription }
            }
        }
        if page == "resume-last", let entry = store.playbackHistory.entries.first {
            await store.resumeHistory(entry)
        }
        if page == "player", let url = URL(string: "http://127.0.0.1:8765/clip.mp4") {
            store.playing = Channel(name: "测试频道 01", url: url)
        }
        if page == "player-error", let url = URL(string: "http://127.0.0.1:8765/missing.mp4") {
            store.playing = Channel(name: "无法播放的频道", url: url)
        }
        // A live channel whose stream never answers, from Scripts/test-tv-ui.sh's server.
        if page == "player-stall", let url = URL(string: "http://127.0.0.1:8776/stall.m3u8") {
            store.playing = Channel(name: "卡住的直播", url: url)
        }
        // `-qaPage player-live:<qa-server address>` plays the fifth of 30 live channels in three groups, for the channel list.
        if let page, page.hasPrefix("player-live:") {
            let channels = (1...30).compactMap { number in
                URL(string: page.dropFirst(12) + "/live/\(number)/index.m3u8").map {
                    Channel(name: "Channel \(number)", group: ["News", "Films", "Sports"][(number - 1) / 10], url: $0)
                }
            }
            if channels.count == 30 { store.watch(channels[4], in: LiveLineup(title: "QA Live", channels: channels)) }
        }
    }

    /// `alist` is the first server in Cloud Files, `plex` and `emby` the first of that kind; anything else (`quark`, `uc`, ...), a drive's key.
    static func filesDrive(_ spec: String) -> CloudFilesDrive? {
        guard ["alist", "plex", "emby"].contains(spec) else { return CloudFiles.drive(key: spec) }
        return CloudFiles.drives().first { drive in
            guard case .alist(let server) = drive else { return false }
            return spec == "plex" ? server.isPlex : spec == "emby" ? server.isEmby : true
        }
    }

    static func folderName(_ folder: String, _ drive: CloudFilesDrive) -> String {
        folder == drive.root ? drive.name : (folder as NSString).lastPathComponent
    }

    /// `-qaPage app-icon`: Settings › App Icon. `-qaPage color-theme`: Settings › Color Theme;
    /// `-colorTheme <name>` starts in that theme.
    @MainActor @ViewBuilder private static var appIconPage: some View {
        AppIconSettingsView()
    }

    /// `-qaPage appearance`: iPhone and iPad's Settings › Appearance & Tab Bar, where Media Badges is switched.
    @MainActor @ViewBuilder private static var appearancePage: some View {
        #if os(iOS)
        AppearanceSettingsView()
        #endif
    }

    static let sampleConfig = "https://example.com/tvbox/sub.json"

    private static func seedSourceVariables() async {
        try? SourceVariables.save([
            SourceVariable(key: "bili_cookie", value: "SESSDATA=8f2c1a9e%2C1767225600%2C7b3d4*c1; bili_jct=5e6f7081", config: nil),
            SourceVariable(key: "douban_cookie", value: "dbcl2=183920451:Vb8sQx0pHk4; ck=Yk3d", config: nil),
            SourceVariable(key: "bili_cookie", value: "SESSDATA=1c0de2f3a4b5c6d7e8f9; bili_jct=0a1b2c3d", config: sampleConfig),
            SourceVariable(key: "site_token", value: "tk_4b1f9c2e7a6d5c4b3a29180f", config: sampleConfig),
        ])
        try? SourceCookies.save([
            SourceCookie(domain: "haijiao.com", name: "uid", value: "8812034", config: nil),
            SourceCookie(domain: "haijiao.com", name: "token", value: "hj_7d0c9e1f2a3b4c5d6e7f8091a2b3", config: nil),
            SourceCookie(domain: "bilibili.com", name: "SESSDATA", value: "8f2c1a9e%2C1767225600%2C7b3d4*c1", config: nil),
            SourceCookie(domain: "example.com", name: "session", value: "abc123def456ghi789", config: sampleConfig),
        ])
        var accounts = (try? CloudDriveAccounts.load()) ?? CloudDriveAccounts()
        accounts.quarkCookie = "__pus=a1b2c3d4e5f60718293a4b5c6d7e8f90; __puus=0f9e8d7c6b5a4938271605f4e3d2c1b0"
        accounts.ucCookie = "__pus=9a8b7c6d5e4f30211203f4e5d6c7b8a9; __puus=11aa22bb33cc44dd"
        try? accounts.save()
        await DriveAccess.shared.set(config: sampleConfig, drive: .quark, to: .allowed)
        await DriveAccess.shared.set(config: sampleConfig, drive: .uc, to: .denied)
    }

    /// The pushed page to show as the section's root, so detail screens can be captured without taps.
    @MainActor @ViewBuilder static func page(for section: AppSection, store: Store) -> some View {
        // Pages that need no subscription, so an App Store build (`-qaAppStore 1`) can show them before one is added.
        if section == self.section, page == "open-empty" {
            // No controls to take focus after the push, as on an empty source page.
            RouteLink { Text("Empty page") } label: { Text("Open empty page") }
        } else if section == self.section, page == "open-vanishing" {
            // The pushed page's only control removes itself, as a refresh removing the focused row does.
            RouteLink { QAVanishingPage() } label: { Text("Open vanishing page") }
        } else if section == self.section, page == "bangumi" {
            // `-qaPage bangumi`: Settings › Bangumi, against `-qaBangumi http://127.0.0.1:<port>`; `-qaBangumiUser <name>` signs in.
            BangumiAccountView()
        } else if section == self.section, store.subscription == nil, page == "cloud-accounts" {
            CloudDriveView()
        } else if section == self.section, store.subscription == nil, let page, page.hasPrefix("cloud-login:"),
                  let drive = CloudDriveQRLogin.Drive(rawValue: String(page.dropFirst("cloud-login:".count))) {
            CloudQRLoginView(drive: drive) {}
        } else if section == self.section, store.subscription == nil, let page, page.hasPrefix("folder:"),
                  case let parts = page.split(separator: ":", maxSplits: 2).map(String.init), parts.count == 3 {
            // Cloud Files needs no subscription either: `-qaPage folder:<drive>:<folder>` (comic reading QA, App/CloudComicViews.swift).
            QAFolderPage(spec: parts[1], folder: parts[2])
        } else if section == self.section, page == "source-variables" {
            // Sources › Manage › Source Variables, with `-qaSourceVariables 1` for something to list.
            SourceVariablesView()
        } else if section == self.section, page == "source-variables-sub" {
            SubscriptionVariablesView(config: sampleConfig)
        } else if section == self.section, page == "source-variable-new" {
            SourceVariableEditor(original: nil, config: sampleConfig)
        } else if section == self.section, page == "source-cookies-site" {
            SourceCookieSiteView(site: "haijiao.com", config: nil)
        } else if section == self.section, page == "source-cookies-new" {
            SourceCookiesEditor(config: nil, site: nil, original: nil)
        } else if section == self.section, page == "plex-link" {
            // Nor does adding a Plex server with a link code: `-qaPage plex-link -qaPlexTV <local plex.tv>`.
            QASheet { AListServerForm(server: AListServer(name: "", address: ""), saved: {}, linking: true) }
        } else if section == self.section, page == "music-sound" {
            // Music Settings › Sound: `-qaSection settings -qaPage music-sound [-qaSound '<json>']`.
            #if os(iOS)
            MusicSoundForm().navigationTitle(L10n.text("Sound")).navigationBarTitleDisplayMode(.inline)
            #else
            MusicSoundView()
            #endif
        } else if section == self.section, page == "radio" {
            // Music › Radio: `-qaSection live -qaPage radio [-qaRadio <playlist address>] [-qaRadioPlay 1]`.
            RadioView().task {
                if let list = UserDefaults.standard.string(forKey: "qaRadio") { _ = try? await RadioStations.shared.add(name: "", address: list) }
                if UserDefaults.standard.bool(forKey: "qaRadioPlay"), let station = RadioStations.shared.all.first {
                    store.music.play(MusicQueue(tracks: [station.track], start: 0, source: L10n.text("Radio")))
                }
            }
        } else if section == self.section, page == "loading-animation" {
            // Settings › Playback › Loading Animation.
            LoadingAnimationSettingsView()
        } else if section == self.section, page == "subtitle-style" {
            SubtitleStyleView()
        } else if section == self.section, page == "subtitle-languages" {
            // Settings › Playback › Subtitle Languages (#6262).
            SubtitleLanguagesView()
        } else if section == self.section, page == "tag-style" {
            // Settings › Playback › Video Tag Style (#3935).
            PlaybackTagStyleView()
        } else if section == self.section, page == "danmaku-style" {
            DanmakuSettingsView()
        } else if section == self.section, let page, page.hasPrefix("danmaku-server:") {
            // `-qaPage danmaku-server:<address>` (Apple TV): that server's own page, to see where focus lands (#4492).
            QADanmakuServerPage(address: String(page.dropFirst("danmaku-server:".count)))
        } else if section == self.section, page == "book-sources" {
            NovelSourcesView()
        } else if section == self.section, page == "app-icon" {
            appIconPage
        } else if section == self.section, page == "color-theme" {
            ColorThemeSettingsView()
        } else if section == self.section, page == "appearance" {
            appearancePage
        } else if section == self.section, let page, page.hasPrefix("downloads-show:") {
            // `-qaPage downloads-show:<site key>:<video id>`: that cached show's page, its Continue and progress (#4484).
            let parts = page.dropFirst("downloads-show:".count).split(separator: ":", maxSplits: 1).map(String.init)
            DownloadShowPage(id: parts.joined(separator: "\u{1F}"))
        } else if section == self.section, page == "cache" {
            // `-qaPage cache`: Settings › Local Cache (cached comics among it), with or without a subscription.
            CacheSettingsView()
        } else if section == self.section, page == "ai-models" {
            // `-qaPage ai-models`: Settings › Advanced › Downloaded Models.
            AIModelsView()
        } else if section == self.section, page == "store" {
            // `-qaPage store`: Settings › Store as the Mac and Apple TV open it; `-qaWishes <url>` for a local server.
            StoreView()
        } else if section == self.section, page == "app-lock" {
            // `-qaPage app-lock`: App Lock's settings on a page of their own (#2978), with or without a subscription.
            SettingsPage(title: L10n.text("App Lock"), symbol: "lock.fill", glassCards: true) { AppLockSettingsSection() }
        } else if section == self.section, let page, page.hasPrefix("backup") || page.hasPrefix("subscriptions-") {
            // `-qaPage backup`, `backup-webdav`, `backup-restore`, `backup-file:<path>`, `subscriptions-export|import`:
            // Settings › Backup & Restore and its pages (App/BackupViews.swift).
            QABackup.page(page)
        } else if section == self.section, page == "profiles" {
            // `-qaPage profiles`: Settings › Profiles (#1456).
            ProfilesView()
        } else if section == self.section, page == "account" {
            // `-qaPage account`: Settings › Account; `-qaAccounts <url>` for a local server (yingxia-accounts test/serve.mjs).
            AccountView()
        } else if section == self.section, page == "layouts" {
            // `-qaPage layouts`: Sources › Layouts, with `-qaAccounts` and `-qaAccountToken` for a store of its own.
            #if os(iOS)
            PlayerLayoutsView()
            #endif
        } else if section == self.section, page == "layout-shots" {
            // `-qaPage layout-shots -qaLayoutShots <folder>`: takes the pictures of every layout project in that folder, into its `shots`.
            #if os(iOS) && DEBUG
            QALayoutShots()
            #endif
        } else if section == self.section, page == "account-feedback" {
            // `-qaPage account-feedback`: Settings › Account › Your Feedback (with `-qaAccounts` and `-qaAccountToken`).
            QAAccountFeedback()
        } else if section == self.section, page == "pro-testflight" {
            // `-qaPage pro-testflight`: Settings › Account › Join Yingxia Pro on TestFlight (with `-qaAccounts` and `-qaAccountToken`).
            #if !os(tvOS)
            ProTestFlightView()
            #endif
        } else if section == self.section, page == "trakt" {
            // `-qaPage trakt`: Settings › Trakt (#2957), against a local server with `-qaTrakt http://127.0.0.1:<port>` and a
            // build with TRAKT_CLIENT_ID set; `-qaTraktSignIn 1` opens the sign-in sheet.
            // `-qaTraktItem movie:<tmdb id>` makes a played video count as that movie, for scrobbles without a TMDB match.
            TraktAccountView()
        } else if section == self.section, page == "leaderboard" {
            // `-qaPage leaderboard`: Settings › Points Leaderboard (#6855), with `-qaAccounts` (yingxia-accounts test/serve.mjs)
            // and `-qaAccountToken` for the viewer's own rank; `-qaLeaderboardPeriod 30d` opens the last 30 days.
            PointsLeaderboardView()
        } else if section == self.section, page == "points" {
            // `-qaPage points`: How Points Work.
            PointsGuideView()
        } else if section == self.section, page == "config-center" {
            QAConfigCenter()
        } else if section == self.section, page == "lan-add" {
            // `-qaPage lan-add [-qaLANCode 123456] [-qaLANAnswer add|decline]`: Add from Another Device (#3719), with a
            // known code to post to and the received address answered without a remote.
            LANAddView()
        } else if section == self.section, page == "private-script" {
            // `-qaPage private-script [-qaSealScript <path> [-qaSealScriptAdd 1]]`: Add a Source › Encrypt a Script (#6264).
            #if !os(tvOS)
            PrivateScriptMakerView()
            #endif
        } else if section == self.section, page == "add-source" {
            // `-qaPage add-source` (Apple TV): Add a Source, with Add from Another Device on it.
            #if os(tvOS)
            TVAddSourcePage()
            #endif
        } else if section == self.section, let page, page.hasPrefix("audience-profile:") {
            // `-qaPage audience-profile:<id>`: that person's profile (with `-qaAccounts`); `-qaShareProfile 1` opens Share
            // on the viewer's own.
            let id = String(page.dropFirst("audience-profile:".count))
            AudienceProfileView(id: id, person: Audience.Person(id: id, name: "", avatar: nil))
        } else if section == self.section, let page, page.hasPrefix("title:") {
            // `-qaPage title:<movie|tv>:<TMDB id>`: the title's page; `-qaRecommend 1` opens Recommend on it.
            QATitlePage(work: String(page.dropFirst("title:".count)))
        } else if section == self.section, page == "tv-sidebar" {
            // `-qaPage tv-sidebar` (Apple TV): Settings › Sidebar (#5975), with or without a subscription.
            #if os(tvOS)
            TVSidebarSettingsView()
            #endif
        } else if section == self.section, page == "feedback" {
            // `-qaPage feedback`: Send Feedback, with or without a subscription.
            FeedbackView()
        } else if section == self.section, let page, let config = store.subscription {
            let parts = page.split(separator: ":", maxSplits: 2).map(String.init)
            switch parts.first {
            case "site":
                if let site = config.sites.first(where: { $0.key == parts.dropFirst().first }) {
                    SiteView(site: site, origin: config.origin, jarURL: config.spiderURL, initialQuery: UserDefaults.standard.string(forKey: "qaQuery") ?? "")
                }
            case "detail":
                if parts.count == 3, let site = config.sites.first(where: { $0.key == parts[1] }),
                   // `-qaVideoName`, `-qaVideoPoster` and `-qaVideoRemarks` stand in for the list card a real video opens from.
                   let video = Video(json: ["vod_id": .string(parts[2]), "vod_name": .string(UserDefaults.standard.string(forKey: "qaVideoName") ?? "测试影片 \(parts[2])"),
                                            "vod_pic": .string(UserDefaults.standard.string(forKey: "qaVideoPoster") ?? "http://127.0.0.1:8765/poster.png"),
                                            "vod_remarks": .string(UserDefaults.standard.string(forKey: "qaVideoRemarks") ?? "更新至 36 集")],
                                     origin: config.origin) {
                    VideoDetailView(video: video, client: CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL))
                }
            // `-qaPage setting:<source key>:<action>` runs one of a plugin's listed settings (`Video.action`).
            case "setting":
                if parts.count == 3, let site = config.sites.first(where: { $0.key == parts[1] }),
                   let video = Video(json: ["vod_id": .string(parts[2]), "vod_name": .string(UserDefaults.standard.string(forKey: "qaVideoName") ?? parts[2]), "action": .string(parts[2])], origin: config.origin) {
                    PluginActionPage(video: video, client: CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL), action: parts[2])
                }
            case "open-detail":
                if parts.count == 3, let site = config.sites.first(where: { $0.key == parts[1] }),
                   let video = Video(json: ["vod_id": .string(parts[2]), "vod_name": .string("测试影片 \(parts[2])")], origin: config.origin) {
                    RouteLink { VideoDetailView(video: video, client: CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL)) } label: {
                        Text("Open video").font(.title2).padding(24)
                    }
                    .accessibilityIdentifier("qa.open-detail")
                }
            // `-qaPage up:<source key>:<mid>` opens a Bilibili UP主's space; `-qaPage comments:<aid>:<total>` a video's comments.
            case "up":
                if parts.count == 3, let site = config.sites.first(where: { $0.key == parts[1] }), let mid = Int(parts[2]) {
                    bilibiliSpace(mid: mid, name: UserDefaults.standard.string(forKey: "qaVideoName") ?? "UP主",
                                  client: CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL))
                }
            case "comments":
                if parts.count == 3, let aid = Int(parts[1]) {
                    BilibiliCommentsView(aid: aid, total: Int(parts[2]) ?? 0,
                                         cover: UserDefaults.standard.string(forKey: "qaVideoPoster").flatMap(URL.init(string:)),
                                         coverHeaders: Bilibili.imageHeaders)
                }
            #if os(tvOS)
            // `-qaPage chapters:<aid>_<cid>` shows a Bilibili part's Chapters tab as the player's info panel does.
            case "chapters":
                QABilibiliChapters(part: parts.dropFirst().first.flatMap(BilibiliAPI.Part.init(address:)))
            #endif
            case "channels":
                if let index = Int(parts.dropFirst().first ?? ""), config.lives.indices.contains(index) {
                    ChannelListView(source: config.lives[index])
                }
            // `-qaPage folder:<quark|uc|alist|drive key>:<folder>` opens that Cloud Files folder; `-qaFilesPosters 1` as posters.
            case "folder":
                if parts.count == 3, let drive = filesDrive(parts[1]) {
                    CloudFolderView(drive: drive, folder: parts[2], name: folderName(parts[2], drive),
                                    inheritsPosters: UserDefaults.standard.bool(forKey: "qaFilesPosters"))
                }
            // `-qaPage files-title:<quark|uc|alist|drive key>:<folder>` opens that folder as a title, as its poster does (#880).
            case "files-title":
                if parts.count == 3, let drive = filesDrive(parts[1]) {
                    VideoDetailView(video: CloudFilesSource.titleVideo(CloudFile(id: parts[2], name: folderName(parts[2], drive), isFolder: true)),
                                    client: CloudFilesSource.client(drive, origin: config.origin))
                }
            case "alist-add": QASheet { AListServerForm(server: AListServer(name: "", address: "")) {} }
            case "runtime": RuntimeView()
            case "watchnow-edit":
                #if os(iOS)
                // With `-qaEditing 1`, in Edit: the rows' drag handles and delete buttons (#4506).
                if UserDefaults.standard.bool(forKey: "qaEditing") { WatchNowEditor().environment(\.editMode, .constant(.active)) }
                else { WatchNowEditor() }
                #else
                WatchNowEditor()
                #endif
            #if !os(tvOS)
            // `-qaPage arrange-subscriptions`: Settings › Arrange Subscriptions.
            case "arrange-subscriptions": ArrangeSubscriptionsView()
            #endif
            // `-qaPage subscription:<n>`: Settings › the nth subscription (from 0).
            case "subscription":
                if let entry = store.subscriptions.dropFirst(Int(parts.dropFirst().first ?? "") ?? 0).first {
                    #if os(tvOS)
                    TVSubscriptionPage(entry: entry)
                    #else
                    SubscriptionDetailView(entry: entry)
                    #endif
                }
            // `-qaPage novel-list:<n>`: Sources › Book Sources › the nth list (from 0).
            case "novel-list":
                if let list = NovelStore.shared.lists.dropFirst(Int(parts.dropFirst().first ?? "") ?? 0).first { NovelListView(url: list.address) }
            case "logs": DiagnosticsView()
            #if os(tvOS)
            case "telegram": TelegramGroupView()
            #endif
            #if os(iOS)
            case "playback": PlaybackSettingsView()
            case "privacy": PrivacySettingsView()
            #endif
            case "licenses": LicensesView()
            case "bilibili-account": BilibiliAccountView(opensSource: true)
            case "douyin-account": DouyinAccountView()
            #if !os(tvOS)
            case "douyin-login": DouyinLoginView { _ in }
            #endif
            #if os(iOS)
            // The sheet a scanned Apple TV code opens, for a TV at a made-up address.
            case "douyin-handoff":
                if let link = DouyinHandoff.Link(URL(string: "yingxia://douyin-login?host=192.168.1.20&port=50000&key=" + String(repeating: "A", count: 43))!) {
                    DouyinHandoffView(link: link)
                }
            #endif
            case "bilibili-live": if let platform = LivePlatform(rawValue: "bilibili") { LivePlatformView(platform: platform) }
            // `-qaPage live:<douyu|huya|douyin|bilibili>`, with `-qaQuery <text>` to show its search.
            case "live":
                if let platform = parts.dropFirst().first.flatMap(LivePlatform.init(rawValue:)) {
                    LivePlatformView(platform: platform, initialQuery: UserDefaults.standard.string(forKey: "qaQuery") ?? "")
                }
            // `-qaPage live-plugins` (`-qaQuery <source key>` adds that source), `-qaPage live-plugin:<pluginId>`.
            case "live-plugins": LivePluginsView(initialSource: UserDefaults.standard.string(forKey: "qaQuery"))
            case "live-plugin":
                if let plugin = parts.dropFirst().first.flatMap({ LivePlugins.shared.installed($0) }) { LivePluginPage(plugin: plugin) }
            #if !os(tvOS)
            // `-qaPage live-plugin-sign-in:<pluginId>`: the plugin's web sign-in sheet.
            case "live-plugin-sign-in":
                if let plugin = parts.dropFirst().first.flatMap({ LivePlugins.shared.installed($0) }) { QALivePluginSignIn(plugin: plugin) }
            #endif
            // `-qaPage live-plugin-qr:<pluginId>`: the plugin's QR sign-in, in the page itself.
            case "live-plugin-qr":
                if let plugin = parts.dropFirst().first.flatMap({ LivePlugins.shared.installed($0) }) { QALivePluginQR(plugin: plugin) }
            // `-qaPage music-sources:<channels|lx|extensions|spiders|radio|servers|local>`: a kind of music source's page, from Sources › Music.
            case "music-sources":
                if let kind = parts.dropFirst().first.flatMap(MusicSourceKind.init(rawValue:)) { MusicSourcesPage(kind: kind) }
            #if !os(tvOS)
            // `-qaPage music-lx-detail`: the first LX Music source's own page.
            case "music-lx-detail":
                if let first = LXSourceLibrary.shared.sources.first { MusicLXSourceDetail(model: MusicLXSourcesModel(), id: first.id) }
            // `-qaPage music-extension-detail`: the first music extension's own page.
            case "music-extension-detail":
                if let first = MusicExtensionLibrary.shared.extensions.first { MusicExtensionDetail(model: MusicExtensionsModel(), id: first.id) }
            #endif
            case "danmaku-list": QADanmakuList()
            case "danmaku-settings": QADanmakuSettings()
            case "danmaku-panel": QADanmakuPanel()
            // `-qaPage cloud-login:<quark|uc|baidu|aliyun|pan115|tianyi|pan123|guangya>`; `cloud-accounts` shows the accounts page.
            case "cloud-login": CloudQRLoginView(drive: parts.dropFirst().first.flatMap(CloudDriveQRLogin.Drive.init(rawValue:)) ?? .quark) {}
            case "cloud-accounts": CloudDriveView()
            #if os(macOS)
            // `-qaPage drive-sign-in:<quark|uc|yun139>`: the Mac's sign-in sheet on the drive's own page.
            case "drive-sign-in":
                if let provider = parts.dropFirst().first.flatMap(CloudProvider.init(rawValue:)), provider.signsInOnWeb {
                    QASheet { CloudLoginView(provider: provider) { _, _ in } }
                }
            #endif
            #if os(iOS)
            // `-qaPage web-sign-in:<bilibili|quark|uc|baidu|aliyun|yun139>`: the service's sign-in sheet; with
            // `-qaShowCode 1` it opens on the code for another phone.
            case "web-sign-in":
                if let service = parts.dropFirst().first.flatMap(WebSignIn.init(rawValue:)) {
                    QASheet {
                        WebSignInView(service: service, showingCode: UserDefaults.standard.bool(forKey: "qaShowCode"), signedIn: {}) {
                            if let drive = CloudDriveQRLogin.Drive(rawValue: service.rawValue) { CloudQRLoginView(drive: drive) {} }
                            else { ScrollView { BilibiliCodeSignIn { _ in }.padding(24) }.screenBackdrop() }
                        }
                    }
                }
            #endif
            #if DEBUG
            // `-qaPage plugin-sign-in:<baidu|aliyun>`: a source's sign-in prompt with a made-up code.
            case "plugin-sign-in":
                if let prompt = PluginSignIn.Prompt.sample(drive: parts.dropFirst().first ?? "baidu") { QASheet { PluginSignInView(prompt: prompt) } }
            // `-qaPage catpaw-sign-in -qaCatPawBundle <index.js address> -qaCatPawSource /spider/<key>/3 [-qaCatPawProvider quark]`:
            // the bundle's own sign-in sheet (UC's TV token unless a provider is given), on a simulator with NodeMobile.
            case "catpaw-sign-in":
                let bundle = UserDefaults.standard.string(forKey: "qaCatPawBundle") ?? ""
                let source = UserDefaults.standard.string(forKey: "qaCatPawSource") ?? "/spider/wogg/3"
                let entry = try? JSONSerialization.data(withJSONObject: ["sites": [["key": "qa_catpaw", "name": "CatPawOpen", "type": 3, "api": bundle, "catPawOpen": source]]])
                if let origin = URL(string: bundle), let entry, let site = (try? Subscription.parse(entry, origin: origin))?.sites.first {
                    let provider = UserDefaults.standard.string(forKey: "qaCatPawProvider") ?? "ucToken"
                    QASheet { CatPawSignInView(client: CatalogClient(site: site, origin: origin), provider: provider) {} }
                }
            #endif
            default: EmptyView()
            }
        }
    }

    static func overrides(_ section: AppSection) -> Bool {
        guard section == self.section, let page else { return false }
        if page.hasPrefix("backup") || page.hasPrefix("subscriptions-") { return true }
        if page == "open-empty" || page.hasPrefix("downloads-show:") { return true }
        return ["store", "site", "setting", "detail", "open-detail", "channels", "runtime", "subscription", "novel-list", "arrange-subscriptions", "logs", "feedback", "telegram", "tv-sidebar", "cache", "playback", "loading-animation", "music-sound", "radio", "privacy", "app-lock", "licenses", "app-icon", "ai-models", "color-theme", "appearance", "profiles", "account", "account-feedback", "pro-testflight", "points", "leaderboard", "layouts", "layout-shots", "trakt", "bangumi", "cloud-login", "cloud-accounts", "subtitle-style", "subtitle-languages", "tag-style", "danmaku-style", "danmaku-server", "book-sources", "drive-sign-in", "bilibili-account", "douyin-account", "douyin-login", "douyin-handoff", "bilibili-live", "live", "danmaku-list", "danmaku-settings", "danmaku-panel", "web-sign-in", "plugin-sign-in", "catpaw-sign-in", "config-center", "folder", "files-title", "alist-add", "plex-link", "up", "comments", "chapters", "live-plugins", "live-plugin", "live-plugin-sign-in", "live-plugin-qr", "lan-add", "add-source", "private-script", "source-variables", "source-variables-sub", "source-variable-new", "source-cookies-site", "source-cookies-new", "watchnow-edit", "audience-profile", "title", "music-sources", "music-lx-detail", "music-extension-detail"].contains(page.split(separator: ":").first.map(String.init) ?? "")
    }
}

/// `-qaPage folder:<drive>:<folder>` once its drive is there: a server a launch flag adds (`-qaEmbyServer`) is saved a moment
/// after the first page is drawn.
private struct QAFolderPage: View {
    let spec: String
    let folder: String
    @State private var drive: CloudFilesDrive?
    var body: some View {
        Group {
            if let drive { CloudFolderView(drive: drive, folder: folder, name: QALaunch.folderName(folder, drive)) } else { ProgressView() }
        }
        .task { drive = QALaunch.filesDrive(spec) }
        .onReceive(NotificationCenter.default.publisher(for: CloudFiles.drivesChanged)) { _ in drive = drive ?? QALaunch.filesDrive(spec) }
    }
}

/// `-qaPage config-center -qaConfigCenterURL <address>` (iPhone and iPad debug builds): a source's config center on that
/// address, with the address shown above the page (#3458).
private struct QAConfigCenter: View {
    var body: some View {
        #if os(iOS) && DEBUG
        if let address = UserDefaults.standard.string(forKey: "qaConfigCenterURL").flatMap(URL.init(string:)) {
            QASheet { ConfigCenterView { address } }
        }
        #else
        EmptyView()
        #endif
    }
}

/// Shows a page the app presents as a sheet the same way, over an empty page.
private struct QASheet<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var shown = false
    var body: some View {
        Color.clear.task { shown = true }.sheet(isPresented: $shown) { content() }
    }
}

/// Debug-only on-device source sweep: `-qaSection settings -qaSweep 1 [-qaSweepWorkers 1] [-qaSweepFresh 1] [-qaSweepHomeTimeout 60] [-qaSweepRuntime javascript] [-qaSweepPorted 1]`.
/// `-qaSweepPorted 1` runs only sources with a bundled lite port; each record then says whether the port or the JAR answered.
/// Use one worker for JAR sources: the embedded runtime keeps two plugin runtimes, so parallel sources evict each other.
/// Runs every source the platform can run through the app's own CatalogClient
/// (home -> category -> detail -> playback -> first media bytes) and writes
/// Library/Caches/qa-sweep/results.json after each source, so a relaunch resumes where it stopped.
enum QASweep {
    struct Record: Codable, Sendable {
        var key: String, name: String, type: Int, api: String, runtime: String, hidden: Bool
        var ok = false
        var stage = "home"
        var error: String?
        var steps: [String] = []
        var seconds = 0.0
    }
    struct Timeout: LocalizedError { let seconds: Double; var errorDescription: String? { "timed out after \(Int(seconds))s" } }
    struct Failure: LocalizedError { let message: String; var errorDescription: String? { message } }

    static var enabled: Bool { UserDefaults.standard.bool(forKey: "qaSweep") }
    static let folder = URL.cachesDirectory.appending(path: "qa-sweep")

    static func run(_ config: Subscription) async {
        await PluginLocator.shared.use(config.pluginArchives)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "results.json")
        let fresh = UserDefaults.standard.bool(forKey: "qaSweepFresh")
        let previous = fresh ? [] : ((try? JSONDecoder().decode([Record].self, from: Data(contentsOf: file))) ?? [])
        let recorder = Recorder(file: file, records: previous)
        let done = Set(previous.map(\.key))
        let only = UserDefaults.standard.string(forKey: "qaSweepRuntime")
        let ported = UserDefaults.standard.bool(forKey: "qaSweepPorted")
        let sites = config.sites.filter { !done.contains($0.key) && (only == nil || "\($0.runtime)" == only) && (!ported || $0.runsLitePort) }
        let workers = max(1, UserDefaults.standard.integer(forKey: "qaSweepWorkers").nonZero ?? 3)
        await recorder.status("running \(sites.count) of \(config.sites.count) sources, \(done.count) already done")
        await withTaskGroup(of: Void.self) { group in
            var iterator = sites.makeIterator()
            for _ in 0..<workers { if let site = iterator.next() { group.addTask { await recorder.add(test(site, config)) } } }
            while await group.next() != nil {
                if let site = iterator.next() { group.addTask { await recorder.add(test(site, config)) } }
            }
        }
        await recorder.status("finished")
    }

    static func test(_ site: Site, _ config: Subscription) async -> Record {
        var record = Record(key: site.key, name: site.name, type: site.type, api: site.api, runtime: "\(site.runtime)", hidden: site.hidden)
        let started = Date()
        defer { record.seconds = Date().timeIntervalSince(started) }
        guard site.canBrowse(jarURL: config.spiderURL) else {
            record.stage = "support"; record.error = site.compatibility
            return record
        }
        let client = CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL).applying(config)
        do {
            let homeLimit = UserDefaults.standard.double(forKey: "qaSweepHomeTimeout")
            let home = try await limit(homeLimit > 0 ? homeLimit : 120) { try await client.home() }
            record.steps.append("home: \(home.categories.count) categories, \(home.videos.count) videos")
            var videos = home.videos
            if videos.isEmpty {
                record.stage = "category"
                for category in home.categories.prefix(3) {
                    do {
                        videos = try await limit(60) { try await client.list(category: category.id, query: "", page: 1) }.videos
                        record.steps.append("category \(category.name): \(videos.count) videos")
                    } catch { record.steps.append("category \(category.name): \(describe(error))") }
                    if !videos.isEmpty { break }
                }
            }
            if videos.isEmpty, site.searchable {
                record.stage = "search"
                videos = try await limit(60) { try await client.list(category: nil, query: "我的", page: 1) }.videos
                record.steps.append("search: \(videos.count) videos")
            }
            guard let first = videos.first else { throw Failure(message: "no videos from home, categories or search") }
            record.stage = "detail"
            let video = try await limit(60) { try await client.detail(first.id) }
            record.steps.append("detail \(video.name): \(video.episodes.count) episodes")
            guard let episode = video.episodes.first else { throw Failure(message: "detail has no episodes") }
            record.stage = "play"
            let channel = try await limit(60) { try await client.playback(episode) }
            record.steps.append("play: \(channel.url.absoluteString.prefix(160))")
            record.stage = "media"
            record.steps.append("media: " + (try await limit(30) { try await probe(channel) }))
            record.ok = true
            record.stage = "done"
        } catch { record.error = describe(error) }
        if site.runsLitePort {
            let fallbacks = await Diagnostics.shared.snapshot().entries.filter { $0.category == "lite.fallback" && $0.message.hasPrefix(site.key + " ") }
            record.steps.append(fallbacks.isEmpty ? "runtime: lite port" : "runtime: JAR fallback (\(fallbacks.last!.message))")
        }
        return record
    }

    /// Reads the first bytes of the media and names what it looks like.
    static func probe(_ channel: Channel) async throws -> String {
        var request = URLRequest(url: channel.url, timeoutInterval: 20)
        for (field, value) in channel.headers { request.setValue(value, forHTTPHeaderField: field) }
        request.setValue("bytes=0-4095", forHTTPHeaderField: "Range")
        let (bytes, response) = try await URLSession.shared.httpBytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        var head: [UInt8] = []
        for try await byte in bytes { head.append(byte); if head.count >= 512 { break } }
        guard (200..<300).contains(status) else { throw Failure(message: "media HTTP \(status)") }
        let text = String(decoding: head, as: UTF8.self)
        let page = response.mimeType == "text/html" || ["<html", "<!doctype", "<head"].contains { text.lowercased().contains($0) }
        let kind = text.hasPrefix("#EXTM3U") ? "m3u8" : head.count > 8 && String(decoding: head[4..<8], as: UTF8.self) == "ftyp" ? "mp4"
            : head.first == 0x47 ? "mpeg-ts" : page ? "HTML page" : "unknown"
        if kind == "HTML page" { throw Failure(message: "media URL returned an HTML page") }
        return "HTTP \(status) \(response.mimeType ?? "?") \(kind)"
    }

    static func describe(_ error: Error) -> String {
        let text = error.localizedDescription
        let detail = String(describing: error)
        return (text == detail ? text : text + " | " + detail).prefix(400).description
    }

    /// A stuck plugin call cannot be cancelled, so the caller stops waiting instead.
    static func limit<T: Sendable>(_ seconds: Double, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let gate = Gate()
        return try await withCheckedThrowingContinuation { continuation in
            let work = Task {
                do { let value = try await operation(); if gate.claim() { continuation.resume(returning: value) } }
                catch { if gate.claim() { continuation.resume(throwing: error) } }
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                if gate.claim() { work.cancel(); continuation.resume(throwing: Timeout(seconds: seconds)) }
            }
        }
    }
    final class Gate: @unchecked Sendable {
        private let lock = NSLock(); private var claimed = false
        func claim() -> Bool { lock.withLock { defer { claimed = true }; return !claimed } }
    }
    actor Recorder {
        let file: URL
        var records: [Record]
        init(file: URL, records: [Record]) { self.file = file; self.records = records }
        func add(_ record: Record) {
            records.append(record)
            try? JSONEncoder().encode(records).write(to: file, options: .atomic)
            status("\(records.count) done, \(records.filter(\.ok).count) ok, last \(record.key)")
        }
        func status(_ text: String) {
            try? Data(text.utf8).write(to: file.deletingLastPathComponent().appending(path: "status.txt"), options: .atomic)
        }
    }
}

private extension Int { var nonZero: Int? { self == 0 ? nil : self } }

/// `-qaPage danmaku-settings`: the player's Danmaku sheet over a page's player, which makes only its own views dark.
/// On Apple TV it covers the screen, as the player's Danmaku menu presents it (#1089). `-qaDanmakuName <title · episode>`
/// is the video it stands over.
private struct QADanmakuSettings: View {
    static var name: String { UserDefaults.standard.string(forKey: "qaDanmakuName") ?? "仙逆 · 第01集" }
    @State private var model = CatalogDanmakuModel()
    var body: some View {
        #if os(tvOS)
        Color.black.ignoresSafeArea()
            .fullScreenCover(isPresented: .constant(true)) { CatalogDanmakuSettingsView(model: model, channelName: QADanmakuSettings.name) }
        #else
        Color.black.ignoresSafeArea()
            .sheet(isPresented: .constant(true)) {
                CatalogDanmakuSettingsView(model: model, channelName: QADanmakuSettings.name).playerSheet()
            }
            .environment(\.colorScheme, .dark)
        #endif
    }
}

/// `-qaPage danmaku-panel`: the same view where the TV player's Find Danmaku tab has it, at the foot of the screen.
private struct QADanmakuPanel: View {
    @State private var model = CatalogDanmakuModel()
    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            CatalogDanmakuSettingsView(model: model, channelName: QADanmakuSettings.name)
        }
        .background(Color.black.ignoresSafeArea())
    }
}

/// `-qaPage danmaku-list`: the player's 弹幕 tab with sample comments, to check the focused row.
private struct QADanmakuList: View {
    /// `-qaDanmakuPlayer <hls url>` gives the list a real clock (paused at 2:20) for the now-highlight and the strip.
    @State private var player: AVPlayer = {
        guard let address = UserDefaults.standard.string(forKey: "qaDanmakuPlayer"), let url = URL(string: address) else { return AVPlayer() }
        let player = AVPlayer(url: url)
        player.seek(to: CMTime(seconds: 140, preferredTimescale: 600))
        return player
    }()
    private let comments: [Danmaku] = {
        let texts = ["失恋模式", "有用的小玩意增加了", "见缝插针属于是", "我曾经有一部手机", "这个好", "直击要害", "前方高能",
                     "哈哈哈哈哈哈哈", "这一段的配乐真的绝了，建议单曲循环", "第一次看到这里的人举个手", "细节拉满", "泪目", "打卡", "这个镜头太美了"]
        let colors: [UInt32] = [0xFFFFFF, 0xFFFFFF, 0xFFFFFF, 0xFFD700, 0xFE0302, 0x00CD00, 0x4266BE, 0xFFFFFF, 0xCC0273]
        var list: [Danmaku] = []
        for index in 0..<300 {
            // Clusters around 1:00, 2:20 and 7:30, like a real episode's busy moments.
            let centre = [60.0, 140.0, 450.0, Double(index % 600)][index % 4]
            let time = max(1, min(599, centre + Double((index * 37) % 41) - 20))
            list.append(Danmaku(time: time, position: .scroll, color: colors[index % colors.count], text: texts[(index * 5 + index / 14) % texts.count]))
        }
        return list.sorted { $0.time < $1.time }
    }()
    var body: some View {
        #if os(tvOS)
        // A cover so focus starts on the first row instead of the tab bar.
        Color.clear.fullScreenCover(isPresented: .constant(true)) { DanmakuListView(player: player, comments: comments) }
        #else
        // The list as the player shows it: a sheet over the picture.
        LinearGradient(colors: [Color(red: 0.1, green: 0.16, blue: 0.3), .black], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
            .sheet(isPresented: .constant(true)) { DanmakuListView(player: player, comments: comments).danmakuListPresentation() }
        #endif
    }
}
#endif

#if DEBUG && os(tvOS)
private struct QABilibiliChapters: View {
    let part: BilibiliAPI.Part?
    @State private var chapters: [PlaybackChapter] = []
    @State private var failure: String?
    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            if !chapters.isEmpty { PlayerChaptersView(player: AVPlayer(), chapters: chapters).frame(height: 330).background(.thinMaterial) }
        }
        .overlay { if let failure { Text(failure).foregroundStyle(.white) } }
        .task {
            guard let part else { failure = "no part"; return }
            do { chapters = try await BilibiliAPI.playerInfo(part).chapters; if chapters.isEmpty { failure = "no chapters" } }
            catch { failure = "\(error)" }
        }
    }
}
#endif

#if DEBUG && !os(tvOS)
/// A live plugin's web sign-in sheet, once its manifest is read.
private struct QALivePluginSignIn: View {
    let plugin: LivePlugins.Installed
    @State private var flow: LivePluginLoginFlow?
    var body: some View {
        Color.clear
            .task { flow = await LivePlugins.shared.loginFlow(plugin.pluginId) }
            .sheet(isPresented: .constant(flow != nil)) { if let flow { LivePluginWebSignIn(plugin: plugin, flow: flow) } }
    }
}
#endif

#if DEBUG

/// A live plugin's QR sign-in, once its manifest is read.
private struct QALivePluginQR: View {
    let plugin: LivePlugins.Installed
    @State private var plan: LivePluginQRPlan?
    @State private var device = false
    var body: some View {
        ZStack {
            if let plan { LivePluginQRPage(plugin: plugin, plan: plan, useWebPage: {}) }
            else if device { LivePluginDevicePage(plugin: plugin) }
        }
        .task {
            plan = await LivePlugins.shared.qrLogin(plugin.pluginId)
            device = await LivePlugins.shared.signsInByDeviceCode(plugin.pluginId)
        }
    }
}
#endif

#if DEBUG && !os(macOS)
/// `-qaFrameLog 1`: prints the main thread's frame pacing every 5 seconds: frames, hitches (a frame half an interval or
/// more late), the time they lost and the worst frame, for before and after numbers on a page's scrolling (#3412).
@MainActor final class QAFramePacing: NSObject {
    static let shared = QAFramePacing()
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0, start: CFTimeInterval = 0, lost: CFTimeInterval = 0, worst: CFTimeInterval = 0
    private var frames = 0, hitches = 0

    static func startIfAsked() {
        guard UserDefaults.standard.bool(forKey: "qaFrameLog"), shared.link == nil else { return }
        let link = CADisplayLink(target: shared, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        shared.link = link
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = link.timestamp, expected = link.targetTimestamp - link.timestamp
        if last == 0 { start = now } else {
            let interval = now - last
            frames += 1
            if interval > expected * 1.5 { hitches += 1; lost += interval - expected; worst = max(worst, interval) }
        }
        last = now
        guard now - start >= 5 else { return }
        print(String(format: "qaFrameLog frames=%d hitches=%d lost=%.0fms worst=%.0fms", frames, hitches, lost * 1000, worst * 1000))
        // Launched with its output in a file (`simctl launch --stdout`), stdout is block-buffered: show each line now.
        fflush(stdout)
        frames = 0; hitches = 0; lost = 0; worst = 0; start = now
    }
}
#endif

#if DEBUG
/// `-qaFakeChat <n>`: n made-up chat lines a second on whatever plays, arriving one by one as a live room's chat does,
/// to check what each new comment redraws (#4501, #5041, #5010).
final class QAFakeChat: LiveChat, @unchecked Sendable {
    static var rate: Double { UserDefaults.standard.double(forKey: "qaFakeChat") }
    private var timer: Timer?
    private var count = 0

    func start(_ handler: @escaping LiveChatHandler) {
        let words = ["哈哈哈哈", "666", "前方高能", "主播加油", "awsl"]
        DispatchQueue.main.async {
            self.timer = Timer.scheduledTimer(withTimeInterval: 1 / Self.rate, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.count += 1
                handler(words[self.count % words.count], 0xFFFFFF, .scroll)
            }
        }
    }

    func stop() { DispatchQueue.main.async { self.timer?.invalidate(); self.timer = nil } }
}

/// `-qaDanmakuRate <n>`: n made-up comments a second over the first hour of any video, mixed lengths, colours and a few
/// top and bottom ones, to load and time the danmaku layer without a danmaku server (#3612).
enum QADanmaku {
    static var rate: Double { UserDefaults.standard.double(forKey: "qaDanmakuRate") }
    static func comments(rate: Double, length: Double = 3600) -> [Danmaku] {
        let words = ["哈哈哈哈", "前方高能", "这段太好看了吧", "666", "awsl", "弹幕护体", "名场面来了！！！", "第一次看，好紧张", "泪目", "这配乐绝了，单曲循环中"]
        let colors: [UInt32] = [0xFFFFFF, 0xFFFFFF, 0xFFFFFF, 0xFE0302, 0x00CD00, 0xFFFF00, 0x00A1D6]
        let count = Int(length * rate)
        return (0..<count).map { index in
            let position: Danmaku.Position = index % 23 == 0 ? .top : index % 29 == 0 ? .bottom : .scroll
            return Danmaku(time: Double(index) / rate, position: position, color: colors[index % colors.count], text: words[(index * 7) % words.count])
        }
    }
}
#endif


#if DEBUG
/// `-qaPage title:<work>`: looks the title up on TMDB, then shows its page.
private struct QATitlePage: View {
    let work: String
    @State private var item: TMDBCatalog.Item?
    var body: some View {
        Group {
            if let item { DiscoverDetailView(item: item) } else { ProgressView() }
        }
        .task { item = await WorkTitles.shared.load(work) }
    }
}
#endif

#if DEBUG
/// `-qaPage open-vanishing`: a pushed page whose only control removes itself when chosen,
/// leaving nothing focused, as a refresh removing the focused row does (#11357).
private struct QAVanishingPage: View {
    @State private var gone = false
    var body: some View {
        if gone {
            Text("Vanishing page")
        } else {
            Button("Remove this button") { gone = true }
        }
    }
}
#endif
