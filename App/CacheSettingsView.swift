import SwiftUI
import TVCore

struct CacheSettingsView: View {
    @State private var summary = MediaCache.shared.summary()
    @State private var confirmsClear = false
    @State private var clearing = false
    @State private var pluginBytes: Int64 = 0
    @State private var songs = SongCacheSummary()
    @State private var confirmsPlugins = false
    @State private var clearingPlugins = false
    #if !os(tvOS)
    @State private var confirmsComics = false
    @State private var confirmsBooks = false
    @State private var books = (chapters: 0, bytes: Int64(0))
    #endif
    var body: some View {
        SettingsPage(title: L10n.text("Local Cache"), symbol: "internaldrive", glassCards: true) {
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
            pluginCache
            #if !os(tvOS)
            comics
            cachedBooks
            #endif
        }
        .task {
            summary = await Task.detached { MediaCache.shared.summary() }.value
            pluginBytes = await Task.detached { await PluginCache.bytes() }.value
            #if !os(tvOS)
            books = await Task.detached { NovelBooks.savedText() }.value
            #endif
        }
        #if os(tvOS)
        .cacheClearConfirmation(isPresented: $confirmsClear, perform: clearCache)
        .pluginCacheConfirmation(isPresented: $confirmsPlugins, perform: clearPlugins)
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
            clearingPlugins = false
        }
    }

    /// Downloaded plugin packages, and on the Mac the folders stopped plugin sessions left (#4721, #4890): counted as
    /// Plugins on the storage card, but no page showed or freed them. What `PluginCache` never clears: a running plugin's
    /// files, prepared plugins, plugin profiles (their sign-ins) and music scripts.
    private var pluginCache: some View {
        SettingsGroup(title: L10n.text("Plugin Cache"), footer: L10n.text("Plugin packages downloaded for your sources, and files left by plugins that have stopped. Packages download again when a source next needs them. Running and prepared plugins, music sources and sign-ins are kept.")) {
            SettingsRow(symbol: "puzzlepiece.extension", tint: .purple,
                        title: ByteCountFormatter.string(fromByteCount: pluginBytes, countStyle: .file))
            SettingsActionRow(symbol: "trash", title: L10n.text(clearingPlugins ? "Clearing…" : "Clear plugin cache"), destructive: true) { confirmsPlugins = true }
                .disabled(clearingPlugins || pluginBytes == 0).accessibilityIdentifier("cache.clearPlugins")
                #if !os(tvOS)
                .pluginCacheConfirmation(isPresented: $confirmsPlugins, perform: clearPlugins)
                #endif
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
                MangaImages.clearCache()
                // Not generated subtitle tracks (SpeechSubtitleCache): they take a long time to make again.
                NovelSpeechCache.removeAll()
            }.value
            await SubtitleResourceCache.shared.clear()
            MusicSongCache.shared.clear()
            summary = MediaCache.shared.summary(); songs = SongCacheSummary(); clearing = false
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
}
