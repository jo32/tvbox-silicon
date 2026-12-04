import SwiftUI
import TVCore

struct CacheSettingsView: View {
    @State private var summary = MediaCache.shared.summary()
    @State private var confirmsClear = false
    @State private var clearing = false
    #if !os(tvOS)
    @State private var confirmsComics = false
    #endif
    var body: some View {
        SettingsPage(title: L10n.text("Local Cache"), symbol: "internaldrive", glassCards: true) {
            SettingsGroup(title: L10n.text("Cached Content"), footer: L10n.text("Artwork is kept for 30 days, danmaku for 7 days and episode lists for 6 hours, up to 256 MB. History titles are prioritized. Only the latest 20 successful work address mappings are retained.")) {
                SettingsRow(symbol: "internaldrive", tint: Brand.cyan, title: ByteCountFormatter.string(fromByteCount: Int64(summary.bytes), countStyle: .file))
                    .settingsCardRow()
                SettingsCardDivider()
                SettingsRow(symbol: "photo", tint: .orange, title: L10n.text("Artwork: %lld", summary.artwork))
                    .settingsCardRow()
                SettingsCardDivider()
                SettingsRow(symbol: "text.bubble", tint: .blue, title: L10n.text("Episode danmaku: %lld", summary.danmaku))
                    .settingsCardRow()
                SettingsCardDivider()
                SettingsRow(symbol: "list.bullet", tint: .purple, title: L10n.text("Episode lists: %lld", summary.catalogs))
                    .settingsCardRow()
                SettingsCardDivider()
                SettingsRow(symbol: "link", tint: .gray, title: L10n.text("Recent work mappings: %lld / 20", summary.lookups))
                    .settingsCardRow()
            }
            SettingsGroup(footer: L10n.text("Clears artwork, episode lists, danmaku and address mappings. Playback history, subscriptions, pinned sources and skip settings are kept.")) {
                SettingsActionRow(symbol: "trash", title: L10n.text(clearing ? "Clearing…" : "Clear local cache"), destructive: true) { confirmsClear = true }
                    .disabled(clearing).accessibilityIdentifier("cache.clear")
                    .cacheClearConfirmation(isPresented: $confirmsClear, perform: clearCache)
                    .settingsCardRow()
            }
            #if !os(tvOS)
            comics
            #endif
        }
        .task { summary = await Task.detached { MediaCache.shared.summary() }.value }
        #if os(tvOS)
        .cacheClearConfirmation(isPresented: $confirmsClear, perform: clearCache)
        #endif
    }

    #if !os(tvOS)
    /// Comic chapters cached to read offline (#3700): kept apart from the cache above, which they outlive.
    private var comics: some View {
        let library = ComicDownloadLibrary.shared
        return SettingsGroup(title: L10n.text("Cached Comics"), footer: L10n.text("Chapters cached from a comic's page to read without a connection. They stay until you delete them.")) {
            SettingsRow(symbol: "books.vertical", tint: .orange,
                        title: [L10n.text("%lld chapters", library.completed.count), ByteCountFormatter.string(fromByteCount: library.size, countStyle: .file)].joined(separator: " · "))
                .settingsCardRow()
            SettingsCardDivider()
            SettingsActionRow(symbol: "trash", title: L10n.text("Delete Cached Comics"), destructive: true) { confirmsComics = true }
                .disabled(library.items.isEmpty).accessibilityIdentifier("cache.clearComics")
                .confirmationDialog(L10n.text("Delete all cached comics?"), isPresented: $confirmsComics, titleVisibility: .visible) {
                    Button(L10n.text("Delete Cached Comics"), role: .destructive) { library.removeAll() }
                    Button(L10n.text("Cancel"), role: .cancel) {}
                }
                .settingsCardRow()
        }
    }
    #endif

    private func clearCache() {
        clearing = true
        Task {
            await Task.detached { MediaCache.shared.clear(); URLCache.shared.removeAllCachedResponses() }.value
            summary = MediaCache.shared.summary(); clearing = false
        }
    }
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
}
