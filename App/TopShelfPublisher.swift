#if os(tvOS)
import CryptoKit
import ImageIO
import SwiftUI
import TVCore
import TVServices
import UniformTypeIdentifiers

/// Apple TV's Top Shelf (#3686): the open profile's Continue Watching and favorite videos, written into the App Group
/// container for the Top Shelf extension (TopShelf/), which shows them while Yingxia is in the Home Screen's top row.
/// The Top Shelf only shows while the app is in the background, so the rows are written as it leaves; and after a
/// title closes, the history or a favorite changes or the subscription loads, so the posters are saved by then and
/// a cleared history is already gone from the rows before the app leaves (#10455).
@MainActor enum TopShelfPublisher {
    static let carouselKey = "topShelf.discoverCarousel"
    /// Posters per row.
    static let rowLimit = 12
    private static let storage = TopShelfStorage.appGroup()
    private static var writing: Task<Void, Never>?

    /// Writes the rows `delay` from now; a newer call replaces one still waiting.
    static func publish(_ store: Store, delay: Duration = .seconds(2)) {
        guard let storage else { return }
        writing?.cancel()
        writing = Task {
            // Leaving the app gives a few seconds to finish: enough for the posters, which are mostly cached.
            let background = UIApplication.shared.beginBackgroundTask(withName: "Top Shelf")
            defer { UIApplication.shared.endBackgroundTask(background) }
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await write(store, to: storage)
        }
    }

    private static func write(_ store: Store, to storage: TopShelfStorage) async {
        let rule = TopShelfSnapshot.write(incognito: !Incognito.remembers, locked: AppLock.shared.settings.guards(store.profile),
                                          gated: Distribution.isAppStore && !store.extrasUnlocked)
        let snapshot: TopShelfSnapshot
        switch rule {
        case .nothing: return
        case .empty: snapshot = TopShelfSnapshot(profile: store.profile.id, sections: [])
        case .rows:
            // Before the subscription has loaded every title would look gone: keep the rows written last.
            guard store.subscription != nil || store.subscriptions.isEmpty else { return }
            snapshot = await rows(store, storage: storage)
        }
        guard !Task.isCancelled, !snapshot.sameContent(as: storage.read()) else { return }
        do {
            try storage.write(snapshot)
            storage.removeImages(keeping: snapshot.images)
            TVTopShelfContentProvider.topShelfContentDidChange()
            Diagnostics.shared.record(.info, "topshelf", "wrote rows=\(snapshot.sections.map { "\($0.id):\($0.items.count)" }.joined(separator: ","))")
        } catch {
            Diagnostics.shared.failure("topshelf", "write", error)
        }
    }

    private static func rows(_ store: Store, storage: TopShelfStorage) async -> TopShelfSnapshot {
        let profile = store.profile.id
        if UserDefaults.standard.bool(forKey: carouselKey), !store.hiddenSections.contains(.discover) {
            var slides: [TopShelfItem] = []
            var seen = Set<String>()
            for item in DiscoverPreload.featured where seen.insert(item.key).inserted {
                guard !Task.isCancelled, slides.count < 6 else { break }
                guard let backdrop = item.backdrop,
                      let image = await save(backdrop, headers: [:], in: storage, wide: true) else { continue }
                slides.append(TopShelfItem(id: item.key, title: item.displayName, subtitle: item.displayOverview,
                                           image: image, link: .discover(id: item.key, profile: profile)))
            }
            if !slides.isEmpty { return TopShelfSnapshot(profile: profile, sections: [], carousel: slides) }
        }
        var watching: [TopShelfItem] = []
        for entry in store.visibleHistory.prefix(rowLimit) {
            let context = entry.context
            var poster = context.poster
            // A Cloud Files folder's entry carries no poster: the one its title was matched to, as its card shows.
            if poster == nil, context.sourceKey == CloudFiles.sourceKey {
                let name = MediaName(context.videoName, isFile: false)
                if name.isTitle { poster = await CloudPosters.shared.work(for: name)?.poster }
            }
            var image = await save(poster, headers: context.posterHeaders ?? [:], in: storage)
            // The card in the app falls back to the library's cover when the source's poster is missing or won't
            // load (#5042); without the same fallback the Top Shelf kept a blank tile for a title whose poster
            // shows fine in the app (#11263). The known match only, never a new search, as the card does.
            if image == nil, let found = await WatchNowHeroState.knownDetails(context) {
                image = await save(found.poster ?? found.heroPoster ?? found.backdrop, headers: [:], in: storage)
            }
            // Select and Play both resume it, as its card in the app does.
            watching.append(TopShelfItem(id: entry.id, title: context.videoName, subtitle: context.episodeName,
                                         progress: entry.completed ? nil : entry.progress, image: image,
                                         link: .watch(id: entry.id, profile: profile)))
        }
        var favorites: [TopShelfItem] = []
        for item in store.visibleFavorites(.video).prefix(rowLimit) {
            guard case .video(let video) = item else { continue }
            let image = await save(video.poster, headers: video.posterHeaders, in: storage)
            favorites.append(TopShelfItem(id: item.key, title: video.videoName, subtitle: video.sourceName, image: image,
                                          link: .favorite(id: item.key, profile: profile)))
        }
        return TopShelfSnapshot(profile: profile, sections: [
            TopShelfSection(id: "watching", title: L10n.text("Continue Watching"), items: watching),
            TopShelfSection(id: "favorites", title: L10n.text("Favorites"), items: favorites),
        ])
    }

    /// The poster's file in the container, saved from the app's poster cache the first time; nil without one. The Top
    /// Shelf draws a poster about 400 points wide, and the cache's 720 pixels cover a 4K TV's 2x.
    private static func save(_ url: URL?, headers: [String: String], in storage: TopShelfStorage, wide: Bool = false) async -> String? {
        guard let url else { return nil }
        let key = (wide ? "wide:" : "") + url.absoluteString + headers.sorted { $0.key < $1.key }.map { "\n\($0.key):\($0.value)" }.joined()
        let name = SHA256.hash(data: Data(key.utf8)).prefix(20).map { String(format: "%02x", $0) }.joined()
        if storage.hasImage(name) { return name }
        guard let image = await PosterPalette.image(url, headers: headers, pixels: wide ? 1920 : 720), let data = jpeg(image) else { return nil }
        do { try storage.saveImage(data, name: name) } catch { return nil }
        return name
    }

    private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

/// What a Top Shelf poster opens (`TopShelfLink`): a title resumes, a favorite's page opens. A poster of another profile
/// (it changed since the rows were written) opens that profile first, asking for its passcode when it is locked.
@MainActor enum TopShelfLinks {
    private static var following: Task<Void, Never>?

    static func open(_ url: URL, store: Store) {
        guard let link = TopShelfLink(url: url) else { return }
        Diagnostics.shared.record(.info, "topshelf", "open \(url.path)")
        following?.cancel()
        following = Task { await follow(link, store: store) }
    }

    private static func follow(_ link: TopShelfLink, store: Store) async {
        if let id = link.profile, id != store.profile.id {
            guard let profile = Profiles.shared.all.first(where: { $0.id == id }) else { return }
            await AppLock.shared.open(profile, in: store)
            guard store.profile.id == id else { return }
        }
        // Opened from the Home Screen at launch: the lock screen first, then the subscription, which titles play from.
        let start = Date()
        while AppLock.shared.hidesContent || store.subscription == nil && !store.subscriptions.isEmpty && Date().timeIntervalSince(start) < 20 {
            try? await Task.sleep(for: .milliseconds(250))
            if Task.isCancelled || Date().timeIntervalSince(start) > 600 { return }
        }
        guard !Task.isCancelled, link.profile == nil || link.profile == store.profile.id else { return }
        switch link {
        case .discover(let id, _):
            guard !store.hiddenSections.contains(.discover) else { return }
            let item = await DiscoverPreload.featuredItem(id)
            guard !Task.isCancelled, link.profile == store.profile.id else { return }
            // No longer featured: Discover itself.
            guard let item else { store.section = .discover; return }
            try? await AgentNavigator.push(Route { AnyView(DiscoverDetailView(item: item)) }, in: .discover, store: store)
        case .watch:
            guard let entry = link.watchEntry(in: store.visibleHistory) else { return }
            store.resume(entry)
        case .favorite(let id, _):
            guard case .video(let video)? = store.favorites.items.first(where: { $0.key == id }) else { return }
            guard let listing = video.listingVideo(), let client = store.catalogClient(for: video) else { return store.searchMissingFavoriteSource(video.videoName) }
            try? await AgentNavigator.push(Route { AnyView(VideoDetailView(video: listing, client: client)) }, in: .home, store: store)
        }
    }
}

extension View {
    /// Keeps the Top Shelf's rows current and follows its posters' links.
    func topShelf(_ store: Store) -> some View { modifier(TopShelfHost(store: store)) }
}

private struct TopShelfHost: ViewModifier {
    let store: Store
    @StoredSetting(TopShelfPublisher.carouselKey) private var carousel = false
    @Environment(\.scenePhase) private var scenePhase
    func body(content: Content) -> some View {
        content
            .onChange(of: carousel) { TopShelfPublisher.publish(store, delay: .zero) }
            .onChange(of: carousel && !store.hiddenSections.contains(.discover) ? DiscoverPreload.featured : []) { TopShelfPublisher.publish(store) }
            .onChange(of: scenePhase) { _, phase in if phase == .background { TopShelfPublisher.publish(store, delay: .zero) } }
            .onChange(of: store.playing == nil) { _, closed in if closed { TopShelfPublisher.publish(store) } }
            // A history line removed or cleared while the app is open (#10455): written now, not left to the
            // background write racing suspension. While a title plays its progress bumps the revision every few
            // seconds, so those wait for the close above.
            .onChange(of: store.playbackHistory.revision) { if store.playing == nil { TopShelfPublisher.publish(store) } }
            .onChange(of: store.hiddenHistorySources.revision) { TopShelfPublisher.publish(store) }
            .onChange(of: store.historyMergingRevision) { TopShelfPublisher.publish(store) }
            .onChange(of: store.hiddenSources.revision) { TopShelfPublisher.publish(store) }
            .onChange(of: store.favorites.items.count) { TopShelfPublisher.publish(store) }
            // The first load, a refresh and another profile's.
            .onChange(of: store.subscription?.importedAt, initial: true) { TopShelfPublisher.publish(store) }
            .onOpenURL { TopShelfLinks.open($0, store: store) }
            #if DEBUG
            // `-qaOpenURL <yingxia://widget/...>`: follows a poster's link as the Top Shelf would open it (simctl openurl
            // asks first, and the Simulator has no remote to answer).
            .task {
                if let link = UserDefaults.standard.string(forKey: "qaOpenURL"), let url = URL(string: link) { TopShelfLinks.open(url, store: store) }
            }
            #endif
    }
}
#endif
