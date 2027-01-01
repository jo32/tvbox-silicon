import SwiftUI
import TVCore

struct CacheSettingsView: View {
    // Measured in the task below, off the main thread: `summary()` prunes the index and sweeps the
    // cache folder, and running it here froze or killed the app as this page opened (#11663).
    @State private var summary = MediaCache.Summary.empty
    @State private var confirmsClear = false
    @State private var clearing = false
    @State private var pluginBytes: Int64 = 0
    @State private var pluginKeptBytes: Int64 = 0
    @State private var pluginBreakdown: [PluginCache.BreakdownItem] = []
    @State private var songs = SongCacheSummary()
    @State private var confirmsPlugins = false
    @State private var clearingPlugins = false
    @State private var preparedBytes: Int64 = 0
    @State private var preparedPending = PluginCache.preparedPending
    @State private var confirmsPrepared = false
    @State private var profileBytes: Int64 = 0
    @State private var profilesPending = PluginCache.profilesPending
    @State private var confirmsProfiles = false
    #if !os(tvOS)
    @State private var confirmsComics = false
    @State private var confirmsBooks = false
    @State private var books = (chapters: 0, bytes: Int64(0))
    #endif
    @AppStorage(MusicEnhancer.key) private var enhances = false
    @State private var models: Int64 = 0
    var body: some View {
        SettingsPage(title: L10n.text("Local Cache"), symbol: "internaldrive", glassCards: true) {
            SettingsGroup(title: L10n.text("Storage Cleanup"), footer: L10n.text("Choose what to remove. Only the items you check are cleared; everything else stays on this device.")) {
                SettingsLinkRow(symbol: "internaldrive", tint: Brand.cyan, title: L10n.text("Storage Cleanup")) {
                    StorageCleanupView()
                }
                .accessibilityIdentifier("cache.storageCleanup")
                // Only what they take; they are kept and deleted in Settings › Advanced (#11006).
                SettingsRow(symbol: "cpu", tint: .teal, title: L10n.text("Downloaded Models")) {
                    Text(AIModelsView.bytes(models)).foregroundStyle(.secondary).monospacedDigit()
                }
                .task {
                    models = await Task.detached(priority: .utility) { AIModelFeature.allCases.reduce(0) { $0 + $1.storedSize() } }.value
                }
            }
            SettingsGroup(title: L10n.text("Cached Content"), footer: L10n.text("Artwork is kept for 30 days, danmaku for 7 days and episode lists for 6 hours, up to 256 MB. History titles are prioritized. Only the latest 20 successful work address mappings are retained.")) {
                SettingsRow(symbol: "internaldrive", tint: Brand.cyan, title: ByteCountFormatter.string(fromByteCount: Int64(summary.bytes), countStyle: .file))
                SettingsRow(symbol: "photo", tint: .orange, title: L10n.text("Artwork: %lld", summary.artwork))
                SettingsRow(symbol: "text.bubble", tint: .blue, title: L10n.text("Episode danmaku: %lld", summary.danmaku))
                SettingsRow(symbol: "list.bullet", tint: .purple, title: L10n.text("Episode lists: %lld", summary.catalogs))
                SettingsRow(symbol: "link", tint: .gray, title: L10n.text("Recent work mappings: %lld / 20", summary.lookups))
            }
            SettingsGroup(footer: L10n.text("Clears artwork, episode lists, danmaku, address mappings, the song cache, downloaded subtitles and read-aloud voices. Playback history, subscriptions, pinned sources, skip settings and generated subtitles are kept.")) {
                SettingsActionRow(symbol: "trash", title: L10n.text(clearing ? "Clearing…" : "Clear local cache"), destructive: true) { confirmsClear = true }
                    .disabled(clearing).accessibilityIdentifier("cache.clear")
                    .cacheClearConfirmation(isPresented: $confirmsClear, perform: clearCache)
            }
            songCache
            if MusicEnhancer.isAvailable { songEnhancement }
            pluginCache
            #if !os(tvOS)
            comics
            cachedBooks
            #endif
        }
        .task {
            summary = await Task.detached { MediaCache.shared.summary() }.value
            pluginBytes = await Task.detached { await PluginCache.bytes() }.value
            preparedBytes = await Task.detached { PluginCache.preparedBytes() }.value
            await measurePlugins()
            profileBytes = await Task.detached { PluginCache.profileBytes() }.value
            #if !os(tvOS)
            books = await Task.detached { NovelBooks.savedText() }.value
            #endif
        }
        #if os(tvOS)
        .cacheClearConfirmation(isPresented: $confirmsClear, perform: clearCache)
        .pluginCacheConfirmation(isPresented: $confirmsPlugins, perform: clearPlugins)
        .preparedPluginsConfirmation(isPresented: $confirmsPrepared, perform: clearPrepared)
        .pluginProfilesConfirmation(isPresented: $confirmsProfiles, perform: clearProfiles)
        #endif
    }

    /// Songs played lately, kept so they play again at once and offline (#7151): their size, how much they may take, and Clear.
    private var songCache: some View {
        SettingsGroup(title: L10n.text("Song Cache"), footer: L10n.text("Songs you play for a while are kept on this device, so they start at once next time and play without a connection. They are fetched over Wi-Fi only, and the songs played longest ago make room for new ones. Songs downloaded for offline aren't counted here.")) {
            SettingsRow(symbol: "music.note", tint: .pink,
                        title: [L10n.text("%lld songs", songs.count), ByteCountFormatter.string(fromByteCount: songs.bytes, countStyle: .file)].joined(separator: " · "))
            #if os(tvOS)
            // The remote steps through the sizes: no picker page to push.
            SettingsActionRow(symbol: "internaldrive", title: L10n.text("Song Cache Size: %@", Self.title(songs.megabytes))) {
                let choices = MusicSongCache.choices
                setSongLimit(choices[((choices.firstIndex(of: songs.megabytes) ?? 0) + 1) % choices.count])
            }
            .accessibilityIdentifier("cache.songCacheSize")
            #else
            Picker(selection: Binding(get: { songs.megabytes }, set: setSongLimit)) {
                ForEach(MusicSongCache.choices, id: \.self) { Text(Self.title($0)).tag($0) }
            } label: {
                FormLabel(symbol: "internaldrive", tint: .gray, title: L10n.text("Song Cache Size"))
            }
            .accessibilityIdentifier("cache.songCacheSize")
            #endif
            SettingsActionRow(symbol: "trash", title: L10n.text("Clear Song Cache"), destructive: true) {
                MusicSongCache.shared.clear()
                songs = SongCacheSummary()
            }
            .disabled(songs.count == 0).accessibilityIdentifier("cache.clearSongs")
        }
    }

    /// Low-bitrate kept songs get an enhanced copy (#10307, `MusicEnhancer`).
    private var songEnhancement: some View {
        SettingsGroup(footer: L10n.text("Enhancing estimates the sound MP3 compression removed; it doesn't bring back the original. It is for kept songs of 128 kbps or less, runs in the background, and pauses when this device is hot, in Low Power Mode or short of memory. The original files aren't changed, and switching this off deletes the enhanced copies.")) {
            #if os(tvOS)
            TVSettingsToggle(title: L10n.text("Enhance Low-Bitrate Songs"), detail: enhancementStatus.text, isOn: enhancesSongs)
                .accessibilityIdentifier("cache.enhanceSongs")
            #else
            Toggle(isOn: enhancesSongs) {
                FormLabel(symbol: "waveform", tint: .pink, title: L10n.text("Enhance Low-Bitrate Songs"), subtitle: enhancementStatus.text, warning: enhancementStatus.problem)
            }
            .settingsSwitch()
            .accessibilityIdentifier("cache.enhanceSongs")
            .settingsAnchor(.enhanceSongs)
            #endif
        }
    }

    private var enhancesSongs: Binding<Bool> {
        Binding(get: { enhances }, set: { on in
            enhances = on
            MusicEnhancer.shared.settingChanged()
            songs = SongCacheSummary()
        })
    }

    /// What it is doing now, or why it can't.
    private var enhancementStatus: (text: String?, problem: Bool) {
        guard enhances else { return (nil, false) }
        let enhancer = MusicEnhancer.shared
        if enhancer.isTooSlow { return (L10n.text("This device is too slow for it."), true) }
        switch AIUpscaleModels.shared.state(MusicEnhanceModel.modelID) {
        case .downloading(let done): return (L10n.text("Downloading the model… %@", done.formatted(.percent.precision(.fractionLength(0)))), false)
        case .failed(let message): return (message, true)
        case .missing, .ready: break
        }
        _ = enhancer.changes
        let songs = MusicSongCache.shared.enhancement
        return (L10n.text("%1$lld of %2$lld low-bitrate songs enhanced", songs.done, songs.of), false)
    }

    private func setSongLimit(_ megabytes: Int) {
        MusicSongCache.shared.megabytes = megabytes
        songs = SongCacheSummary()
    }

    /// "Off", "512 MB", "1 GB" …
    private static func title(_ megabytes: Int) -> String {
        megabytes <= 0 ? L10n.text("Off") : ByteCountFormatter.string(fromByteCount: Int64(megabytes) << 20, countStyle: .memory)
    }

    private func clearPlugins() {
        clearingPlugins = true
        Task {
            pluginBytes = await Task.detached { await PluginCache.clear() }.value
            await measurePlugins()
            clearingPlugins = false
        }
    }

    /// What each kind of plugin takes, and from that what clearing leaves.
    private func measurePlugins() async {
        (pluginBreakdown, pluginKeptBytes) = await Task.detached {
            let items = PluginCache.breakdown()
            return (items, await PluginCache.keptBytes(of: items))
        }.value
    }

    private func clearPrepared() {
        clearingPlugins = true
        Task {
            preparedBytes = await Task.detached { PluginCache.clearPrepared(); return PluginCache.preparedBytes() }.value
            preparedPending = PluginCache.preparedPending
            await measurePlugins()
            clearingPlugins = false
        }
    }

    private func clearProfiles() {
        PluginCache.clearProfiles()
        withAnimation(ContinuousMotion.settle) { profilesPending = PluginCache.profilesPending }
    }

    /// Downloaded plugin packages, and on the Mac the folders stopped plugin sessions left (#4721, #4890): counted as
    /// Plugins on the storage card, but no page showed or freed them. Prepared plugins have a button of their own: they
    /// take minutes to make again. What `PluginCache` never clears: plugin profiles (their sign-ins) and music scripts.
    private var pluginCache: some View {
        SettingsGroup(title: L10n.text("Plugin Cache"), footer: L10n.text("Plugin packages download again when a source next needs them. Prepared plugins are what your sources run from: after clearing them, each source takes longer to open the first time. Music sources and sign-ins are kept.")) {
            SettingsRow(symbol: "puzzlepiece.extension", tint: .purple,
                        title: ByteCountFormatter.string(fromByteCount: pluginBytes, countStyle: .file))
            SettingsActionRow(symbol: "trash", title: L10n.text(clearingPlugins ? "Clearing…" : "Clear plugin cache"), destructive: true) { confirmsPlugins = true }
                .disabled(clearingPlugins || pluginBytes == 0).accessibilityIdentifier("cache.clearPlugins")
                #if !os(tvOS)
                .pluginCacheConfirmation(isPresented: $confirmsPlugins, perform: clearPlugins)
                #endif
            if preparedBytes > 0 {
                SettingsRow(symbol: "shippingbox", tint: .purple,
                            title: L10n.text(preparedPending ? "In use, cleared when the app next opens: %@" : "Prepared plugins: %@",
                                             ByteCountFormatter.string(fromByteCount: preparedBytes, countStyle: .file)))
                SettingsActionRow(symbol: "trash", title: L10n.text(clearingPlugins ? "Clearing…" : "Clear prepared plugins"), destructive: true) { confirmsPrepared = true }
                    .disabled(clearingPlugins || preparedPending).accessibilityIdentifier("cache.clearPrepared")
                    #if !os(tvOS)
                    .preparedPluginsConfirmation(isPresented: $confirmsPrepared, perform: clearPrepared)
                    #endif
            }
            // The rest of the storage card's Plugins slice, which clearing never touches (#8063): shown so the
            // two numbers add up instead of the kept gigabyte being invisible.
            if pluginKeptBytes > 0 {
                SettingsRow(symbol: "lock", tint: .purple,
                            title: L10n.text("Plugin sign-ins & data — kept: %@",
                                             ByteCountFormatter.string(fromByteCount: pluginKeptBytes, countStyle: .file)))
            }
            if !pluginBreakdown.isEmpty {
                #if os(tvOS)
                ForEach(pluginBreakdown) { item in
                    SettingsRow(symbol: item.component.symbol, tint: .purple,
                                title: "\(item.component.title): \(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))")
                }
                #else
                DisclosureGroup {
                    ForEach(pluginBreakdown) { item in
                        SettingsRow(symbol: item.component.symbol, tint: .purple, title: item.component.title) {
                            Text(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))
                                .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                } label: {
                    SettingsRow(symbol: "list.bullet", tint: .purple, title: L10n.text("Storage by Plugin Type")) {
                        Text(L10n.text("%lld items", Int64(pluginBreakdown.count)))
                            .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("cache.pluginBreakdown")
                #endif
            }
            if profilesPending {
                SettingsRow(symbol: "clock.fill", tint: .gray, title: L10n.text("Sign-ins clear when the app next opens"))
                SettingsActionRow(symbol: "arrow.uturn.backward", title: L10n.text("Keep Sign-Ins")) {
                    PluginCache.keepProfiles()
                    withAnimation(ContinuousMotion.settle) { profilesPending = PluginCache.profilesPending }
                }
                .accessibilityIdentifier("cache.keepProfiles")
            } else if profileBytes > 0 {
                SettingsActionRow(symbol: "trash", title: L10n.text("Clear plugin sign-ins & data"), destructive: true) { confirmsProfiles = true }
                    .disabled(clearingPlugins).accessibilityIdentifier("cache.clearProfiles")
                    #if !os(tvOS)
                    .pluginProfilesConfirmation(isPresented: $confirmsProfiles, perform: clearProfiles)
                    #endif
            }
        }
    }

    #if !os(tvOS)
    /// Comic chapters cached to read offline (#3700): kept apart from the cache above, which they outlive.
    private var comics: some View {
        let library = ComicDownloadLibrary.shared
        return SettingsGroup(title: L10n.text("Cached Comics"), footer: L10n.text("Chapters cached from a comic's page to read without a connection. They stay until you delete them.")) {
            SettingsRow(symbol: "books.vertical", tint: .orange,
                        title: [L10n.text("%lld chapters", library.completed.count), ByteCountFormatter.string(fromByteCount: library.size, countStyle: .file)].joined(separator: " · "))
            SettingsActionRow(symbol: "trash", title: L10n.text("Delete Cached Comics"), destructive: true) { confirmsComics = true }
                .disabled(library.items.isEmpty).accessibilityIdentifier("cache.clearComics")
                .confirmationDialog(L10n.text("Delete all cached comics?"), isPresented: $confirmsComics, titleVisibility: .visible) {
                    Button(L10n.text("Delete Cached Comics"), role: .destructive) { library.removeAll() }
                    Button(L10n.text("Cancel"), role: .cancel) {}
                }
        }
    }

    /// Book chapters saved while reading (#4387): the storage bar counts them as Comics & Books, but this
    /// page listed only comics, so the space could be neither seen nor freed here.
    private var cachedBooks: some View {
        SettingsGroup(title: L10n.text("Cached Books"), footer: L10n.text("Chapter text saved as you read, so a book still opens without a connection. The books touched longest ago give way once it passes 256 MB.")) {
            SettingsRow(symbol: "book", tint: .orange,
                        title: [L10n.text("%lld chapters", books.chapters), ByteCountFormatter.string(fromByteCount: books.bytes, countStyle: .file)].joined(separator: " · "))
            SettingsActionRow(symbol: "trash", title: L10n.text("Delete Cached Books"), destructive: true) { confirmsBooks = true }
                .disabled(books.chapters == 0 && books.bytes == 0).accessibilityIdentifier("cache.clearBooks")
                .confirmationDialog(L10n.text("Delete all cached books?"), isPresented: $confirmsBooks, titleVisibility: .visible) {
                    Button(L10n.text("Delete Cached Books"), role: .destructive) {
                        Task {
                            // Off the main thread both ways: a full folder is thousands of files.
                            books = await Task.detached { NovelBooks.clearSavedText(); return NovelBooks.savedText() }.value
                        }
                    }
                    Button(L10n.text("Cancel"), role: .cancel) {}
                }
        }
    }
    #endif

    private func clearCache() {
        clearing = true
        Task {
            // The comic reader's cached pages too (#4985); chapters cached to read offline live elsewhere and stay.
            await Task.detached {
                MediaCache.shared.clear(); URLCache.shared.removeAllCachedResponses(); PlaybackRescue.removeLeftoverCopies()
                BufferAhead.removeLeftovers()
                MangaColoredPages.device.clear()
                MangaImages.clearCache()
                // Not generated subtitle tracks (SpeechSubtitleCache): they take a long time to make again.
                NovelSpeechCache.removeAll()
                FingerprintSkipStore.shared.clear()
            }.value
            await SubtitleResourceCache.shared.clear()
            MusicSongCache.shared.clear()
            // Off the main thread, like the first measure: `summary()` sweeps the folder (#11663).
            summary = await Task.detached { MediaCache.shared.summary() }.value
            songs = SongCacheSummary(); clearing = false
        }
    }
}

/// What the song cache holds, read once per change (`MusicSongCache` isn't observed).
@MainActor private struct SongCacheSummary {
    var count = MusicSongCache.shared.count
    var bytes = MusicSongCache.shared.size
    var megabytes = MusicSongCache.shared.megabytes
}

private extension View {
    /// Asks before clearing the local cache. Off Apple TV it hangs on the button that asked: an iPad shows it as
    /// a popover pointing at its source, and hung on the whole page it pointed at the top edge, under the tab bar,
    /// its title cut off and its message gone (#3609, same failure as #3446).
    func cacheClearConfirmation(isPresented: Binding<Bool>, perform: @escaping () -> Void) -> some View {
        confirmationDialog(L10n.text("Clear all local cached content?"), isPresented: isPresented, titleVisibility: .visible) {
            Button(L10n.text("Clear local cache"), role: .destructive, action: perform)
                .accessibilityIdentifier("cache.confirmClear")
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
    }

    /// Asks before clearing the plugin cache: placed like the local cache's, on its button, and on Apple TV on the page.
    func pluginCacheConfirmation(isPresented: Binding<Bool>, perform: @escaping () -> Void) -> some View {
        confirmationDialog(L10n.text("Clear the plugin cache?"), isPresented: isPresented, titleVisibility: .visible) {
            Button(L10n.text("Clear plugin cache"), role: .destructive, action: perform)
                .accessibilityIdentifier("cache.confirmClearPlugins")
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
    }

    /// Asks before clearing the prepared plugins, saying what it costs; placed like the plugin cache's.
    func preparedPluginsConfirmation(isPresented: Binding<Bool>, perform: @escaping () -> Void) -> some View {
        confirmationDialog(L10n.text("Clear the prepared plugins?"), isPresented: isPresented, titleVisibility: .visible) {
            Button(L10n.text("Clear prepared plugins"), role: .destructive, action: perform)
                .accessibilityIdentifier("cache.confirmClearPrepared")
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("Each source prepares its plugin again when you next open it, which can take a few minutes. Plugins in use are cleared when the app next opens. Sign-ins are kept."))
        }
    }

    /// Asks before clearing the plugin profiles, saying plainly that sign-ins are lost; placed like the others.
    func pluginProfilesConfirmation(isPresented: Binding<Bool>, perform: @escaping () -> Void) -> some View {
        confirmationDialog(L10n.text("Clear plugin sign-ins & data?"), isPresented: isPresented, titleVisibility: .visible) {
            Button(L10n.text("Clear plugin sign-ins & data"), role: .destructive, action: perform)
                .accessibilityIdentifier("cache.confirmClearProfiles")
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("Every plugin sign-in and its settings are deleted when the app next opens, and you will have to sign in again. Music sources are kept. This cannot be undone."))
        }
    }
}

// MARK: Storage Cleanup

/// One thing Storage Cleanup can free. Every case owns its own measure and its own clear action, so running a
/// clean never has to touch a category the viewer left unchecked.
private enum StorageCleanupItem: String, CaseIterable, Identifiable, Sendable {
    case artwork, danmaku, catalogs, lookups, songs, comicPages, urlCache, plugins, bufferAhead, rescueCopies, comics, books, voices, models

    var id: String { rawValue }

    /// The rows this page can offer on this platform. Cached comics and book chapters are stored elsewhere on
    /// Apple TV, as the Local Cache page's own comic and book sections are.
    static var available: [StorageCleanupItem] {
        #if os(tvOS)
        allCases.filter { $0 != .comics && $0 != .books && $0 != .voices }
        #else
        allCases.filter { $0 != .voices || Kokoro.isAvailable }
        #endif
    }

    var category: StorageCleanupCategory {
        switch self {
        case .artwork, .danmaku, .catalogs, .lookups, .songs, .comicPages, .urlCache, .plugins: .cache
        case .bufferAhead, .rescueCopies: .temporary
        case .comics, .books, .voices, .models: .offline
        }
    }

    var title: String {
        switch self {
        case .artwork: L10n.text("Artwork")
        case .danmaku: L10n.text("Episode Danmaku")
        case .catalogs: L10n.text("Episode Lists")
        case .lookups: L10n.text("Recent Work Mappings")
        case .songs: L10n.text("Song Cache")
        case .comicPages: L10n.text("Comic Page Cache")
        case .urlCache: L10n.text("URL Cache")
        case .plugins: L10n.text("Plugin Cache")
        case .bufferAhead: L10n.text("Buffer Ahead")
        case .rescueCopies: L10n.text("Playback Rescue Copies")
        case .comics: L10n.text("Cached Comics")
        case .books: L10n.text("Cached Books")
        case .voices: L10n.text("Read-Aloud Voices")
        case .models: L10n.text("Picture Models")
        }
    }

    /// What clearing this one item does, shown under its name before anything is removed.
    var note: String {
        switch self {
        case .artwork: L10n.text("Posters and covers downloaded for lists and details. They load again when needed.")
        case .danmaku: L10n.text("Comments saved for episodes. They are fetched again when the episode is opened.")
        case .catalogs: L10n.text("Episode lists kept for a few hours. They are requested again when a work is opened.")
        case .lookups: L10n.text("The last 20 successful work address mappings. A work is resolved again when played.")
        case .songs: L10n.text("Songs kept so they start at once and play offline. They download again when played.")
        case .comicPages: L10n.text("Pages the comic reader cached. They are fetched again as you read.")
        case .urlCache: L10n.text("Responses the system URL cache stored. They are requested again as needed.")
        case .plugins: L10n.text("Plugin packages and idle script copies, which download again when a source needs them. Running plugins and sign-ins are kept.")
        case .bufferAhead: L10n.text("Video read-ahead files left by a player that stopped. A playing video's own files are kept.")
        case .rescueCopies: L10n.text("Temporary copies from stalled playbacks that nothing is reading. Copies in use are kept.")
        case .comics: L10n.text("Chapters saved to read offline. They need to be cached again after removal.")
        case .books: L10n.text("Chapter text saved as you read. It is fetched again when the chapter is opened.")
        case .voices: L10n.text("The natural voices that read novels aloud, and the sound they made. They need to be downloaded again after removal.")
        case .models: L10n.text("The models behind Anime4K, Waifu2x and AI Coloring. They download again when used.")
        }
    }

    /// The four media cache kinds are files named by a hash in one folder, so their sizes come from the index
    /// rather than from the folder walk.
    var mediaKind: MediaCache.Kind? {
        switch self {
        case .artwork: .artwork
        case .danmaku: .danmaku
        case .catalogs: .catalog
        case .lookups: .lookup
        default: nil
        }
    }

    init?(mediaKind: MediaCache.Kind) {
        switch mediaKind {
        case .artwork: self = .artwork
        case .danmaku: self = .danmaku
        case .catalog: self = .catalogs
        case .lookup: self = .lookups
        }
    }
}

/// The three groups the rows are shown in, from disposable to content the viewer saved on purpose.
private enum StorageCleanupCategory: String, CaseIterable, Identifiable, Sendable {
    case cache, temporary, offline
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cache: L10n.text("Cached Content")
        case .temporary: L10n.text("Temporary Files")
        case .offline: L10n.text("Offline Content")
        }
    }
    var items: [StorageCleanupItem] { StorageCleanupItem.available.filter { $0.category == self } }
}

private struct StorageCleanupResult: Identifiable {
    let id = UUID()
    let freed: Int64
    let cleared: Int
    let kept: Int64
    var message: String {
        freed > 0
            ? L10n.text("Freed %@ from %lld items. %@ is kept.", StorageCleanupView.format(freed), Int64(cleared), StorageCleanupView.format(kept))
            : L10n.text("Nothing could be cleaned. The selected items were already empty, or their files are in use.")
    }
}

/// Storage Cleanup: the app's disposable storage by category and by item, each with its size, what clearing it
/// does, and what choosing it would free. Only the checked items are cleared; everything else is left on disk,
/// and the follow-up alert reports the space actually freed.
struct StorageCleanupView: View {
    @State private var sizes: [StorageCleanupItem: Int64] = [:]
    @State private var selection: Set<StorageCleanupItem> = []
    @State private var confirming = false
    @State private var cleaning = false
    @State private var result: StorageCleanupResult?

    /// The estimate for the checked rows alone.
    private var selectedBytes: Int64 { selection.reduce(Int64(0)) { $0 + (sizes[$1] ?? 0) } }
    /// What the unchecked rows still hold, so the result can say what was kept.
    private var keptBytes: Int64 { sizes.filter { !selection.contains($0.key) }.values.reduce(Int64(0), +) }
    /// Space held by downloaded videos, managed individually in Offline Cache (#9113).
    private var downloadsBytes: Int64 { DownloadLibrary.shared.usage.downloads }

    private var showingResult: Binding<Bool> {
        Binding(get: { result != nil }, set: { if !$0 { result = nil } })
    }

    var body: some View {
        SettingsPage(title: L10n.text("Storage Cleanup"), symbol: "internaldrive", glassCards: true) {
            Section {
                HStack {
                    Label(L10n.text("Estimated to Free"), systemImage: "internaldrive")
                    Spacer(minLength: 8)
                    Text(Self.format(selectedBytes)).font(.body.weight(.semibold)).monospacedDigit()
                }
                HStack {
                    Label(L10n.text("%lld items", selection.count), systemImage: "checkmark.circle")
                    Spacer(minLength: 8)
                    Text(Self.format(keptBytes)).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                }
            } footer: {
                Text(L10n.text("Choose what to remove. Only the items you check are cleared; everything else stays on this device."))
            }
            ForEach(StorageCleanupCategory.allCases) { category in
                if !category.items.isEmpty {
                    Section {
                        ForEach(category.items) { item in
                            StorageCleanupItemRow(item: item, bytes: sizes[item] ?? 0, selected: selection.contains(item)) {
                                toggle(item)
                            }
                        }
                    } header: {
                        Text(category.title)
                    }
                }
            }
            #if !os(tvOS)
            Section {
                SettingsLinkRow(symbol: "arrow.down.circle", tint: .blue, title: L10n.text("Offline Cache"),
                                subtitle: Self.format(downloadsBytes)) {
                    DownloadsView()
                }
                .accessibilityIdentifier("cleanup.downloads")
            } header: {
                Text(L10n.text("Downloaded Videos"))
            } footer: {
                Text(L10n.text("Downloaded videos are kept out of bulk cleanup so you do not remove them by mistake. Open Offline Cache to manage them."))
            }
            #endif
            Section {
                SettingsActionRow(symbol: selection.count == StorageCleanupItem.available.count ? "circle" : "checkmark.circle",
                                  title: L10n.text(selection.count == StorageCleanupItem.available.count ? "Deselect All" : "Select All")) {
                    if selection.count == StorageCleanupItem.available.count {
                        selection = []
                    } else {
                        selection = Set(StorageCleanupItem.available)
                    }
                }
                .accessibilityIdentifier("cleanup.selectAll")
                SettingsActionRow(symbol: "trash", title: L10n.text(cleaning ? "Clearing…" : "Clean Selected"), destructive: true) {
                    confirming = true
                }
                .disabled(cleaning || selection.isEmpty)
                .accessibilityIdentifier("cleanup.clean")
            }
        }
        .task { await reload() }
        .alert(L10n.text("Clean %lld Items?", selection.count), isPresented: $confirming) {
            Button(L10n.text("Clean Selected"), role: .destructive) { Task { await clean() } }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("%@ can be freed. Unchecked items are kept.", Self.format(selectedBytes)))
        }
        .alert(L10n.text("Cleanup Complete"), isPresented: showingResult) {
            Button(L10n.text("OK"), role: .cancel) { result = nil }
        } message: {
            Text(result?.message ?? L10n.text("Nothing could be cleaned. The selected items were already empty, or their files are in use."))
        }
    }

    private func toggle(_ item: StorageCleanupItem) {
        if selection.contains(item) { selection.remove(item) } else { selection.insert(item) }
    }

    @MainActor private func reload() async {
        sizes = await Self.measure()
        await DownloadLibrary.shared.measure()
    }

    /// Runs only the checked items' own clear actions, then measures again: the freed number is the difference,
    /// not an estimate, and the unchecked rows' sizes are read back to show what was kept.
    @MainActor private func clean() async {
        guard !selection.isEmpty else { return }
        cleaning = true
        defer { cleaning = false }
        let chosen = selection
        let before = chosen.reduce(Int64(0)) { $0 + (sizes[$1] ?? 0) }
        for item in StorageCleanupItem.available where chosen.contains(item) {
            await Self.clear(item)
        }
        let after = await Self.measure()
        let left = chosen.reduce(Int64(0)) { $0 + (after[$1] ?? 0) }
        let kept = after.filter { !chosen.contains($0.key) }.values.reduce(Int64(0), +)
        sizes = after
        selection.subtract(chosen)
        result = StorageCleanupResult(freed: max(0, before - left), cleared: chosen.count, kept: kept)
    }

    /// One walk of the container for the folders that can be told apart by path, then the APIs that report
    /// their own sizes. Everything is read, nothing is removed.
    @MainActor private static func measure() async -> [StorageCleanupItem: Int64] {
        var result: [StorageCleanupItem: Int64] = [:]
        let onDisk = await Task.detached(priority: .utility) { Self.diskBytes() }.value
        for (item, bytes) in onDisk { result[item, default: 0] += bytes }
        for (kind, bytes) in MediaCache.shared.bytesByKind() {
            if let item = StorageCleanupItem(mediaKind: kind) { result[item, default: 0] += bytes }
        }
        result[.songs, default: 0] += MusicSongCache.shared.size
        result[.plugins, default: 0] += await PluginCache.bytes()
        result[.models, default: 0] += await Task.detached(priority: .utility) { AIUpscaleModels.size() }.value
        #if !os(tvOS)
        result[.comics, default: 0] += ComicDownloadLibrary.shared.size
        // Off the main actor: a full folder is thousands of chapter files, and this ran on it.
        result[.books, default: 0] += await Task.detached(priority: .utility) { NovelBooks.savedText().bytes }.value
        result[.voices, default: 0] += await Task.detached(priority: .utility) { KokoroModel.size() + NovelSpeechCache.size() }.value
        #endif
        return result
    }

    /// Sizes of the items whose files sit in their own folder, using the same path rules as the storage card
    /// (`LocalCacheFiles`) so the numbers on this page and on that card agree.
    nonisolated private static func diskBytes() -> [StorageCleanupItem: Int64] {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        var result: [StorageCleanupItem: Int64] = [:]
        guard let walker = FileManager.default.enumerator(at: home, includingPropertiesForKeys: keys, options: [],
                                                          errorHandler: { _, _ in true }) else { return result }
        while let url = walker.nextObject() as? URL {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            guard let item = item(of: url.path, bundleID: bundleID) else { continue }
            result[item, default: 0] += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return result
    }

    nonisolated private static func item(of path: String, bundleID: String) -> StorageCleanupItem? {
        if path.contains("/Library/Caches/BufferAhead/") { return .bufferAhead }
        if path.contains("/tmp/"), LocalCacheFiles.clears(path) { return .rescueCopies }
        if path.contains("/com.tvbox.yingxia/MangaImages/") { return .comicPages }
        if !bundleID.isEmpty, let range = path.range(of: "/Library/Caches/" + bundleID + "/") {
            let inside = path[range.upperBound...]
            if inside.hasPrefix("Cache.db") || inside.hasPrefix("fsCachedData/") { return .urlCache }
        }
        return nil
    }

    /// The one action belonging to one item. Nothing here clears a second category: the media cache is removed
    /// by kind, and every other call is the same one the Local Cache page uses for that section.
    @MainActor private static func clear(_ item: StorageCleanupItem) async {
        switch item {
        case .artwork, .danmaku, .catalogs, .lookups:
            guard let kind = item.mediaKind else { return }
            await Task.detached { MediaCache.shared.remove(kind: kind) }.value
        case .songs:
            MusicSongCache.shared.clear()
        case .comicPages:
            await Task.detached { MangaImages.clearCache() }.value
        case .urlCache:
            await Task.detached { URLCache.shared.removeAllCachedResponses() }.value
        case .plugins:
            _ = await PluginCache.clear()
        case .bufferAhead:
            await Task.detached { BufferAhead.removeLeftovers() }.value
        case .rescueCopies:
            await Task.detached { PlaybackRescue.removeLeftoverCopies() }.value
        case .comics:
            #if !os(tvOS)
            ComicDownloadLibrary.shared.removeAll()
            #endif
        case .books:
            #if !os(tvOS)
            await Task.detached { NovelBooks.clearSavedText() }.value
            #endif
        case .voices:
            #if !os(tvOS)
            NovelReadAloud.shared.deleteVoices()
            #endif
        case .models:
            await MangaColorModel.shared.close()
            await MangaTextModel.shared.close()
            AIUpscaleModels.shared.removeAll()
        }
    }

    fileprivate static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private struct StorageCleanupItemRow: View {
    let item: StorageCleanupItem
    let bytes: Int64
    let selected: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: toggle) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.title)
            .accessibilityValue(selected ? L10n.text("Selected") : "")
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                Text(item.note).font(.footnote).foregroundStyle(.secondary)
                Text(L10n.text("Estimated to Free") + " " + StorageCleanupView.format(bytes))
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 4)
            Text(StorageCleanupView.format(bytes))
                .font(.subheadline.weight(.medium)).monospacedDigit()
                .foregroundStyle(bytes > 0 ? Color.primary : Color.secondary)
        }
        .padding(.vertical, 4)
    }
}

private extension PluginCache.Component {
    var title: String {
        switch self {
        case .javaPlugins: L10n.text("Java Plugins")
        case .nodeRuntime: L10n.text("Node.js Runtime")
        case .pythonRuntime: L10n.text("Python Runtime")
        case .lxMusic: L10n.text("LX Music Scripts")
        case .musicExtensions: L10n.text("Music Extensions")
        case .downloads: L10n.text("Downloaded Packages")
        case .scripts: L10n.text("Script Module Cache")
        case .jarHost: L10n.text("Plugin Host Sessions")
        }
    }

    var symbol: String {
        switch self {
        case .javaPlugins: "shippingbox"
        case .nodeRuntime: "network"
        case .pythonRuntime: "character.textbox"
        case .lxMusic: "music.note"
        case .musicExtensions: "puzzlepiece.extension"
        case .downloads: "arrow.down.circle"
        case .scripts: "doc.text"
        case .jarHost: "desktopcomputer"
        }
    }
}
