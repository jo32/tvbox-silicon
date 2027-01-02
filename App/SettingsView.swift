import SwiftUI
import TVCore
import UniformTypeIdentifiers

// MARK: Settings building blocks
// The pages under Settings are built from these, so they match the Settings page itself: the
// system's grouped form on iPhone, iPad and Mac, and on Apple TV a page like the TV's own Settings
// subpages, with a symbol and title on the left and sections of rows on the right.

/// A titled run of rows with an optional note under it.
struct SettingsGroup<Content: View>: View {
    var title: String? = nil
    var footer: String? = nil
    @ViewBuilder var content: Content
    var body: some View {
        #if os(tvOS)
        TVSettingsSection(title: title, footer: footer) { content }
        #else
        SettingsCardSection {
            content
        } header: {
            if let title { Text(title) }
        } footer: {
            if let footer { Text(footer) }
        }
        #endif
    }
}

/// A section of a Settings page. On pages drawn as frosted cards (`settingsGlassCards`, #4506) each row stays a row of
/// the list on a glass background, so search still scrolls to it, Edit still moves it and links keep their chevrons;
/// the list rounds the section's first and last rows, so the rows read as one card.
struct SettingsCardSection<Content: View, Header: View, Footer: View>: View {
    @Environment(\.settingsGlassCards) private var usesGlassCards
    private let content: Content
    private let header: Header
    private let footer: Footer

    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header, @ViewBuilder footer: () -> Footer) {
        self.content = content()
        self.header = header()
        self.footer = footer()
    }

    var body: some View {
        Section {
            #if os(iOS)
            if usesGlassCards { content.listRowBackground(SettingsStyle.glassRow) } else { content }
            #else
            content
            #endif
        } header: {
            header
        } footer: {
            footer
        }
    }
}

extension EnvironmentValues {
    /// Whether the Settings page draws its groups as frosted cards (#4506). Read on every platform; only iPhone and
    /// iPad draw it.
    @Entry var settingsGlassCards = false
}

/// Icon tile, title, optional subtitle and a trailing accessory. On Apple TV the row goes without
/// the tile, as rows do in the TV's own Settings.
struct SettingsRow<Trailing: View>: View {
    let symbol: String
    var tint: Color = .gray
    let title: String
    var subtitle: String? = nil
    /// The Pro or Core tag after the subtitle: a Pro or Core member's feedback, which is taken first.
    var tag: MemberTag.Kind? = nil
    @ViewBuilder var trailing: Trailing
    var body: some View {
        #if os(tvOS)
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 29, weight: .medium)).lineLimit(2)
                if let subtitle, !subtitle.isEmpty {
                    HStack(spacing: 10) {
                        Text(subtitle).font(.system(size: 23)).foregroundStyle(.secondary).lineLimit(3)
                        if let tag { MemberTag(kind: tag) }
                    }
                } else if let tag {
                    MemberTag(kind: tag)
                }
            }
            Spacer(minLength: 32)
            trailing
        }
        // The insets of a `glassRow()`, so static rows line up with the rows that can be selected.
        .padding(.horizontal, 28).padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
        #else
        LabeledContent { trailing } label: { FormLabel(symbol: symbol, tint: tint, title: title, subtitle: subtitle, tag: tag) }
        #endif
    }
}

#if os(tvOS)
/// A row that is only read, as on the licences page and How Points Work. A tvOS page needs something the remote can focus:
/// with nothing focused, the arrows do nothing and Back leaves the app. So each row is a button that does nothing, showing
/// focus as a glass row does but in a rounded rectangle (a capsule around a tall paragraph looked odd) and with no
/// pressed state, so it doesn't look like something to press.
struct TVReadingRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Plate(configuration: configuration) }
    private struct Plate: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .padding(.horizontal, 28).padding(.vertical, 14)
                .glassSurface(focused ? .regular.tint(.white.opacity(0.12)) : .identity, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}
#endif

extension SettingsRow where Trailing == EmptyView {
    init(symbol: String, tint: Color = .gray, title: String, subtitle: String? = nil) {
        self.init(symbol: symbol, tint: tint, title: title, subtitle: subtitle) { EmptyView() }
    }
}

#if os(iOS)
/// A settings row's press highlight (#6192): the glass row background replaced the list's own selection colour, so a
/// tapped row gave no sign it was pressed. The label tints while a finger rests on the row.
private struct SettingsPressHighlight: ViewModifier {
    @State private var pressed = false
    func body(content: Content) -> some View {
        content.background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Brand.accent.opacity(pressed ? 0.18 : 0))
                .padding(.horizontal, -8).padding(.vertical, -6)
                .allowsHitTesting(false)
                .animation(.easeOut(duration: pressed ? 0.08 : 0.25), value: pressed)
            RowPressWatcher { pressed = $0 }
        }
    }
}

/// Says when a finger rests on the list row this is in. It only watches: a SwiftUI drag that starts at once competes with
/// the list's scrolling and the row's own tap, and is never told when the list takes the touch over.
private struct RowPressWatcher: UIViewRepresentable {
    let changed: (Bool) -> Void

    func makeUIView(context: Context) -> Marker { Marker() }
    func updateUIView(_ marker: Marker, context: Context) { marker.changed = changed }
    static func dismantleUIView(_ marker: Marker, coordinator: ()) { marker.detach() }

    final class Marker: UIView, UIGestureRecognizerDelegate {
        var changed: (Bool) -> Void = { _ in }
        private var press: UILongPressGestureRecognizer?
        private var start = CGPoint.zero
        private var shown = false

        /// Only marks the row; touches go to it.
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard window != nil else { return }
            var view = superview
            while let current = view, !(current is UICollectionViewCell) { view = current.superview }
            guard let cell = view else { return }
            let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed))
            // Long enough that a scroll that starts on the row doesn't light it.
            press.minimumPressDuration = 0.08
            press.cancelsTouchesInView = false
            press.delaysTouchesEnded = false
            press.delegate = self
            cell.addGestureRecognizer(press)
            self.press = press
        }

        func detach() {
            if let press { press.view?.removeGestureRecognizer(press) }
            press = nil
            show(false)
        }

        @objc private func pressed(_ press: UILongPressGestureRecognizer) {
            let point = press.location(in: window)
            switch press.state {
            case .began: start = point; show(true)
            case .changed: if hypot(point.x - start.x, point.y - start.y) > 10 { show(false) }
            default: show(false)
            }
        }

        private func show(_ on: Bool) {
            guard shown != on else { return }
            shown = on
            changed(on)
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
#endif

extension View {
    @ViewBuilder func settingsPressHighlight() -> some View {
        #if os(iOS)
        modifier(SettingsPressHighlight())
        #else
        self
        #endif
    }
}

/// A row that opens a subpage.
struct SettingsLinkRow<Destination: View>: View {
    let symbol: String
    var tint: Color = .gray
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var destination: () -> Destination
    var body: some View {
        #if os(tvOS)
        TVSettingsLink(title: title, value: subtitle, destination: destination)
        #else
        RouteLink(destination: destination) { FormLabel(symbol: symbol, tint: tint, title: title, subtitle: subtitle).settingsPressHighlight() }
        #endif
    }
}

#if !os(tvOS)
private struct HeroTintSettingRow: View {
    @StoredSetting(HeroTintPreference.key) private var usesPosterTint = HeroTintPreference.standard
    var body: some View {
        Toggle(isOn: $usesPosterTint) {
            FormLabel(symbol: "swatchpalette.fill", tint: .purple, title: L10n.text("Cover-Tinted Backgrounds"),
                      subtitle: L10n.text("Let the featured cover color the background of Discover and Watch Now. Turn off to use the app's color theme."))
        }
        .settingsSwitch()
        .accessibilityIdentifier("settings.heroTint")
        .settingsAnchor(.heroTint)
    }
}
#endif

private struct HomeHeroPosterSettingRow: View {
    @StoredSetting(HomeHeroPosterPreference.key) private var showsHomeHeroPoster = HomeHeroPosterPreference.standard
    var body: some View {
        #if os(tvOS)
        TVSettingsToggle(title: L10n.text("Show Home Hero Poster"), isOn: $showsHomeHeroPoster)
            .accessibilityIdentifier("settings.homeHeroPoster")
        #else
        Toggle(isOn: $showsHomeHeroPoster) {
            FormLabel(symbol: "rectangle.portrait.fill", tint: .orange, title: L10n.text("Show Home Hero Poster"))
        }
        .settingsSwitch()
        .accessibilityIdentifier("settings.homeHeroPoster")
        .settingsAnchor(.homeHeroPoster)
        #endif
    }
}

/// A row that does something in place, such as clearing the cache: the whole row is the button, led by its icon like
/// every other row.
struct SettingsActionRow: View {
    let symbol: String
    var tint: Color = .blue
    let title: String
    var destructive = false
    var busy = false
    let action: () -> Void
    var body: some View {
        #if os(tvOS)
        TVSettingsAction(title: title, busy: busy, destructive: destructive, action: action)
        #else
        Button(role: destructive ? .destructive : nil, action: action) {
            FormActionLabel(symbol: symbol, tint: destructive ? .red : tint, title: title, destructive: destructive, busy: busy)
        }
        .formRowButton()
        #endif
    }
}

#if !os(tvOS)
/// The label of a button row: its icon, then its title in the button's colour (red when it removes something), and a
/// spinner while it works. On the Mac the row is a plain button, which doesn't colour its title by role.
struct FormActionLabel: View {
    let symbol: String
    var tint: Color = .blue
    let title: String
    var destructive = false
    var busy = false
    var body: some View {
        HStack(spacing: 8) {
            FormLabel(symbol: symbol, tint: tint, title: title)
            Spacer(minLength: 0)
            if busy { ProgressView().appControlSize(.small) }
        }
        #if os(macOS)
        .foregroundStyle(destructive ? AnyShapeStyle(Color.red) : AnyShapeStyle(.primary))
        #endif
        .contentShape(Rectangle())
    }
}
#endif

extension View {
    /// Buttons inside settings rows: the TV's control style, and the system's bordered buttons in
    /// the system accent elsewhere, as in System Settings and the Settings app.
    @ViewBuilder func settingsButton(prominent: Bool = false) -> some View {
        #if os(tvOS)
        controlButton(prominent: prominent)
        #elseif os(iOS)
        if prominent { buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(systemAccent) }
        else { buttonStyle(.bordered).buttonBorderShape(.capsule).tint(systemAccent) }
        #else
        if prominent { buttonStyle(.borderedProminent).tint(systemAccent) } else { buttonStyle(.bordered) }
        #endif
    }
}

extension View {
    /// Switches in the system's own colour: green on iPhone and iPad, the accent on the Mac. Every switch on
    /// iPhone and iPad takes it: the neutral accent is near-white in Dark Mode, so a switch tinted with it turned white.
    @ViewBuilder func settingsSwitch() -> some View {
        #if os(iOS)
        tint(.green)
        #elseif os(macOS)
        tint(systemAccent)
        #else
        self
        #endif
    }
}

extension View {
    /// A filled button outside a settings row, in the system accent. `.borderedProminent` always labels its fill in white,
    /// and the Classic theme's tint is a light grey in Dark Mode, so a button in the app-wide tint read white on grey (#1097).
    @ViewBuilder func prominentButton() -> some View {
        #if os(tvOS)
        buttonStyle(.borderedProminent)
        #else
        buttonStyle(.borderedProminent).tint(systemAccent)
        #endif
    }
}

#if !os(tvOS)
/// The system's accent, not the app's: `Color.accentColor` follows the app-wide tint here.
var systemAccent: Color {
    #if os(macOS)
    Color(nsColor: .controlAccentColor)
    #else
    Color(uiColor: .systemBlue)
    #endif
}
#endif

/// A page under Settings. `symbol` and `subtitle` lead the page on Apple TV.
struct SettingsPage<Content: View>: View {
    let title: String
    var symbol = "gearshape"
    var subtitle: String? = nil
    var glassCards = false
    /// A long list: on Apple TV a header across the top and rows across the screen (`TVSettingsListPage`).
    var wide = false
    @ViewBuilder var content: Content
    #if !os(tvOS)
    /// A search result can point at a row on this pushed page; scroll to it and mark it once it lands
    /// (#3098). The jump request is injected on this route by the search result that opened it.
    @Environment(\.settingsJumpRequest) private var jumpRequest
    @State private var highlight: String?
    #endif
    var body: some View {
        #if os(tvOS)
        if wide { TVSettingsListPage(symbol: symbol, title: title, subtitle: subtitle) { content } }
        else { TVSettingsSubpage(symbol: symbol, title: title, subtitle: subtitle) { content } }
        #else
        ScrollViewReader { proxy in
            Form { Group { content }.settingsRows(glass: glassCards) }.settingsForm(title)
                .environment(\.settingsHighlight, highlight)
                .onChange(of: jumpRequest, initial: true) { _, request in
                    guard let request else { return }
                    Task {
                        try? await Task.sleep(for: .milliseconds(120))
                        withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(request.anchor, anchor: .center) }
                        try? await Task.sleep(for: .milliseconds(160))
                        withAnimation(.easeIn(duration: 0.2)) { highlight = request.anchor }
                        try? await Task.sleep(for: .milliseconds(750))
                        withAnimation(.easeOut(duration: 0.55)) { highlight = nil }
                    }
                }
                #if DEBUG
                // `-qaScrollTo <anchor>` opens a pushed page at that row for screenshots, as on Settings itself
                // (`settings.search playback.doubleTap`, say).
                .task {
                    guard let target = UserDefaults.standard.string(forKey: "qaScrollTo") else { return }
                    for _ in 0..<2 {
                        try? await Task.sleep(for: .seconds(1))
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
                #endif
        }
        #endif
    }
}

/// The panel around the diagnostic log list.
enum SettingsStyle {
    static let radius: CGFloat = 12
    static let groupFill = Color.primary.opacity(0.05)
    /// Row fill on the app's canvas on iPhone and iPad: in dark mode the colour theme's panel (Classic: the navy of the
    /// More tab's tiles).
    static var rowFill: Color { ColorThemes.shared.current.palette.rowFill }
}

/// A custom view (the contributors' grid) as one frosted card of its own, in a single row of the list.
struct SettingsCardContainer<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        #if os(iOS)
        VStack(spacing: 0) { content }
            .buttonStyle(PressableStyle())
            .settingsCard()
            .settingsCardRow()
        #else
        content
        #endif
    }
}

// MARK: Settings

struct SettingsView: View {
    var body: some View {
        #if os(tvOS)
        TVSettingsView()
        #else
        FormSettingsView()
        #endif
    }
}

#if os(macOS)
/// The groups of the Mac Settings sidebar: short, focused pages instead of one long form.
/// A row's group here and in `macSettingsContent` must agree.
enum MacSettingsCategory: String, CaseIterable, Identifiable {
    case account, appearance, playback, player, subtitles, liveTV, picture, advanced, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .account: L10n.text("Account & Sync")
        case .appearance: L10n.text("Appearance")
        case .playback: L10n.text("Playback")
        case .player: L10n.text("Player")
        case .subtitles: L10n.text("Subtitles")
        case .liveTV: L10n.text("Live TV")
        case .picture: L10n.text("Picture")
        case .advanced: L10n.text("Advanced")
        case .about: L10n.text("About")
        }
    }

    /// Its line icon in the Mac's sidebar (App/Assets.xcassets/KubaiMenu).
    var kubai: String {
        switch self {
        case .account: "users"
        case .appearance: "palette"
        case .playback: "play"
        case .player: "rectangle-horizontal-play"
        case .subtitles: "subtitles"
        case .liveTV: "radio-tower"
        case .picture: "sparkles"
        case .advanced: "sliders"
        case .about: "info"
        }
    }

    /// The category that owns a search result's row, so a jump opens the right page straight away.
    static func `for`(_ target: SettingsSearchTarget) -> MacSettingsCategory {
        switch target {
        case .feedback, .telegram, .softwareUpdate, .autoInstallUpdates, .releaseNotes, .website, .shareApp, .licenses:
            .about
        case .watchNow, .followAlerts, .appIcon, .colorTheme,
             .appearance, .heroTint, .homeHeroPoster, .iconStyle, .mediaBadges, .categoryFilterRows, .coverShape, .fullPosterTitles, .watchNowHeroTitle,
             .ratingSources, .editTabBar, .hiddenSections, .launchPage, .backStaysInApp,
             .tabBarLabels, .collapseTabBar, .language, .contentScript, .detailScript, .holdToQuit, .hideStore:
            .appearance
        case .playback, .playURL, .showDanmaku, .danmakuSettings, .bilibiliCast, .playOn,
             .startSpeed, .skipIntroOutro:
            .playback
        case .subtitleStyle, .subtitleSources, .subtitleLanguages, .subtitlePriority, .translationEngine:
            .subtitles
        case .showVideoInfo, .playerWindowSize:
            .player
        case .videoQuality, .sharperPicture, .smoothMotion, .sdrToHDR:
            .picture
        case .playbackRow(let key):
            switch key {
            case "liveLastChannel", "liveOnAirBadges", "liveSortLines", "liveMergePlaylists", "liveLogoAddress": .liveTV
            case "videoInfo", "infoHideAfter", "networkSpeed", "networkSpeedAlways", "dataSaver", "tagStyle",
                 "controlsStyle", "menuBarStyle", "keepControls", "controlsHideDelay": .player
            case "dolbyVisionFEL", "objectAudio", "headphoneSurround": .picture
            case "subtitleStyle", "subtitleSources", "subtitleLanguages", "subtitlePriority", "translationEngine": .subtitles
            default: .playback
            }
        // The assistant is an AI/agent feature, not appearance (#10943); subtitle translation leads to it.
        case .assistant, .subtitleTranslation, .localCache, .aiModels, .enhanceSongs, .jarRuntime, .diagnostics, .privacy, .errorReports, .tmdbLookup,
             .metadataProxy, .keepSourceIntro:
            .advanced
        default:
            // Accounts, profiles, backup, iCloud, Trakt, App Lock; Sources-tab targets open that tab.
            .account
        }
    }
}
#endif


extension Store {
    /// What a subscription row shows before its chevron.
    fileprivate func subscriptionValue(_ entry: SubscriptionEntry) -> String {
        if subscriptionErrors[entry.address] != nil { return L10n.text("Couldn't refresh") }
        if !entry.enabled { return L10n.text("Off") }
        guard let copy = documents[entry.address] else { return L10n.text("Not loaded yet") }
        // A lone M3U / TXT playlist has no sources of its own; count what it brings instead.
        if copy.sites.isEmpty, !copy.lives.isEmpty { return L10n.text("%lld live playlists", copy.lives.count) }
        return L10n.text("%lld sources", copy.sites.count)
    }
}

/// What Settings › Subscriptions lists besides the subscriptions: comic and book source lists, LX Music sources and live
/// plugins. Add Subscription adds most of them too, so each is managed and removed there as well: its row's menu, its page,
/// or Remove Subscriptions with the subscriptions.
enum SubscriptionExtra: Identifiable, Hashable {
    case manga(URL)
    case novel(URL)
    case lxSource(LXSource)
    case livePlugin(LivePlugins.Installed)

    @MainActor static func all(_ store: Store) -> [SubscriptionExtra] {
        MangaStore.shared.repositories.map(SubscriptionExtra.manga) + NovelStore.shared.lists.map { .novel($0.address) }
            + store.lxSources.map(SubscriptionExtra.lxSource) + store.livePlugins.map(SubscriptionExtra.livePlugin)
    }

    /// Removes the subscriptions (by address) and the other entries (by `id`) among `keys`.
    @MainActor static func remove(_ keys: Set<String>, from store: Store) {
        let addresses = Set(store.subscriptions.map(\.address)).intersection(keys)
        if !addresses.isEmpty { store.removeSubscriptions(addresses) }
        all(store).filter { keys.contains($0.id) }.forEach { $0.remove() }
    }

    var id: String {
        switch self {
        case .manga(let url): "manga " + url.absoluteString
        case .novel(let url): "novel " + url.absoluteString
        case .lxSource(let source): "lx " + source.id
        case .livePlugin(let plugin): "plugin " + plugin.pluginId
        }
    }
    @MainActor var title: String {
        switch self {
        case .manga(let url): MangaSources.title(of: url)
        case .novel(let url): NovelStore.shared.title(of: url)
        case .lxSource(let source): source.info.name
        case .livePlugin(let plugin): plugin.name
        }
    }
    /// What it feeds, as a subscription's row shows its count, or Off.
    var value: String {
        switch self {
        case .manga: L10n.text("Manga")
        case .novel: L10n.text("Novels")
        case .lxSource(let source): source.enabled ? L10n.text("Music") : L10n.text("Off")
        case .livePlugin: L10n.text("Live Plugins")
        }
    }
    /// The value in its kind's section, where the kind goes without saying (#1261): a book list's size, or Off.
    @MainActor var sectionValue: String? {
        switch self {
        case .novel(let url): NovelStore.shared.lists.first { $0.address == url }.map { L10n.text("%lld sources", $0.count) }
        case .lxSource(let source): source.enabled ? nil : L10n.text("Off")
        case .manga, .livePlugin: nil
        }
    }
    var symbol: String {
        switch self {
        case .manga: "books.vertical.fill"
        case .novel: "text.book.closed.fill"
        case .lxSource: "music.note"
        case .livePlugin: "puzzlepiece.extension.fill"
        }
    }
    var tint: Color {
        switch self {
        case .manga: .orange
        case .novel: .green
        case .lxSource(let source): source.enabled ? .pink : .gray
        case .livePlugin: .purple
        }
    }
    var lxSource: LXSource? {
        switch self {
        case .lxSource(let source): source
        default: nil
        }
    }
    var isOff: Bool { lxSource.map { !$0.enabled } ?? false }

    @MainActor @ViewBuilder var page: some View {
        switch self {
        case .manga(let url): MangaRepositoryView(url: url)
        case .novel(let url): NovelListView(url: url)
        case .lxSource(let source): LXSourcePage(source: source)
        case .livePlugin(let plugin): LivePluginPage(plugin: plugin)
        }
    }

    @MainActor func remove() {
        switch self {
        case .manga(let url): MangaStore.shared.removeRepository(url)
        case .novel(let url): NovelStore.shared.removeList(url)
        case .lxSource(let source): LXSourceLibrary.shared.remove(source.id)
        case .livePlugin(let plugin): LivePlugins.shared.uninstall(plugin.pluginId)
        }
    }
}

/// One LX Music source, opened from Settings › Subscriptions: on or off, what it plays, where it came from, and Remove.
struct LXSourcePage: View {
    let source: LXSource
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsRemoval = false
    /// Until when this source is asked after the others, having failed or timed out lately (#1374).
    @State private var coolingUntil: Date?
    @State private var updating = false
    /// What the last Update did, or why it failed (#1436).
    @State private var updateStatus: String?
    var body: some View {
        let current = store.lxSources.first { $0.id == source.id } ?? source
        let enabled = Binding(get: { current.enabled }, set: { LXSourceLibrary.shared.setEnabled(source.id, $0) })
        page(current, enabled: enabled)
            .confirmationDialog(L10n.text("Remove “%@”", current.info.name), isPresented: $confirmsRemoval) {
                Button(L10n.text("Remove"), role: .destructive) { LXSourceLibrary.shared.remove(source.id); dismiss() }
            }
            .task { coolingUntil = await MusicHealth.shared.coolingUntil(prefix: LXMusicProvider.upstream(source) + "|") }
    }

    /// What the source's row says: its version and catalogs, and whether it has stopped answering lately.
    private func detail(_ current: LXSource) -> String {
        let base = MusicLXSourcesModel.detail(current)
        guard let coolingUntil else { return base }
        let status = L10n.text("Not answering lately, so other sources are asked first until %@.", coolingUntil.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: L10n.locale)))
        return base.isEmpty ? status : base + "\n" + status
    }

    /// Fetches the source's script again from its address and replaces it in place (#1436). The page shows the new
    /// version and catalogs when the store's sources refresh.
    private func updateSource() {
        guard !updating else { return }
        updating = true
        updateStatus = nil
        Task {
            defer { updating = false }
            do {
                updateStatus = MusicLXSourcesModel.updateMessage(try await LXSourceLibrary.shared.update(source.id))
            } catch {
                updateStatus = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    @ViewBuilder private func page(_ current: LXSource, enabled: Binding<Bool>) -> some View {
        #if os(tvOS)
        TVSettingsSubpage(symbol: "music.note", title: current.info.name, subtitle: current.origin?.absoluteString) {
            TVSettingsSection(title: L10n.text("LX Music Sources"), footer: MusicLXSourcesModel.note) {
                TVSettingsToggle(title: L10n.text("Use This Source"), detail: detail(current), isOn: enabled)
            }
            TVSettingsSection(footer: updateStatus) {
                if current.origin != nil {
                    TVSettingsAction(title: L10n.text("Update Source"), busy: updating) { updateSource() }
                }
                TVSettingsAction(title: L10n.text("Remove Source"), destructive: true) { confirmsRemoval = true }
            }
        }
        #else
        Form { Group {
            Section {
                Toggle(isOn: enabled) {
                    FormLabel(symbol: "music.note", tint: current.enabled ? .pink : .gray, title: L10n.text("Use This Source"))
                }
                .settingsSwitch()
            } footer: {
                Text(detail(current))
            }
            if let origin = current.origin {
                Section {
                    LabeledContent {
                        Text(origin.absoluteString).lineLimit(3).multilineTextAlignment(.trailing).textSelection(.enabled)
                    } label: {
                        FormLabel(symbol: "link", tint: .blue, title: L10n.text("Address"))
                    }
                    SettingsActionRow(symbol: "arrow.clockwise", title: L10n.text("Update Source"), busy: updating) { updateSource() }
                        .disabled(updating)
                } footer: {
                    if let updateStatus { Text(updateStatus) }
                }
            }
            Section {
                SettingsActionRow(symbol: "trash", title: L10n.text("Remove Source"), destructive: true) { confirmsRemoval = true }
            } footer: {
                Text(MusicLXSourcesModel.note)
            }
        }.settingsRows() }
        .settingsForm(current.info.name)
        #endif
    }
}

/// A Kubai still in place of a card's SF Symbol, drawn as Settings rows draw theirs: a little larger than the symbol's
/// `side`-point box, with no plate behind it. `fallback` is the symbol as the card drew it, for the System Symbols icon
/// style and on Apple TV, whose Settings keep the TV's own symbols.
struct KubaiArt<Fallback: View>: View {
    let artwork: String
    let side: CGFloat
    @ViewBuilder var fallback: Fallback
    @AppStorage(IconStyle.key) private var style = IconStyle.kubai
    var body: some View {
        #if os(tvOS)
        fallback
        #else
        if style == .kubai {
            Image(artwork).resizable().interpolation(.high).scaledToFit()
                .frame(width: side * 1.12, height: side * 1.12)
                .frame(width: side, height: side)
                .accessibilityHidden(true)
        } else {
            fallback
        }
        #endif
    }
}

#if !os(tvOS)
// MARK: Settings on iPhone, iPad and Mac
// A native grouped form, as in the Settings app and System Settings: the app as the first card,
// icon-led rows that show their current value, switches in place, and subpages for the rest.

private enum FormMetrics {
    #if os(macOS)
    static let icon: CGFloat = 22, symbol: CGFloat = 11, hero: CGFloat = 52
    #else
    static let icon: CGFloat = 30, symbol: CGFloat = 14, hero: CGFloat = 64
    #endif
}

/// The Kubai artwork (Assets.xcassets/Kubai, a still of kubai-icons in one colour) standing for each SF Symbol that
/// Settings rows use. A symbol missing here keeps the SF Symbol. Made from build/sm/kubai/settings-map.py.
enum KubaiSymbols {
    static let settings: [String: String] = [
        // Rows that came in after the table was made (Start Muted, Play Series Automatically, Show Source Text, Note, music source pages).
        // Rows that came in after that (Points Leaderboard, Picture Aspect Ratio, Check Sources' Stop, a novel source's Save).
        "trophy.fill": "k-trophy-amber",
        // The store (App/StoreView.swift).
        "bag.fill": "k-shopping-bag-orange",
        // The Music page's My Library chips and tiles (#7951): Liked Albums & Playlists, Liked Artists.
        "square.stack.fill": "k-library-orange",
        "music.mic": "k-users-teal",
        "headphones": "k-headphones-purple",
        // The player panel's rows and tiles (Sleep Timer, Audio, Previous Episode).
        "moon.zzz": "k-moon-cyan",
        "speaker.wave.2": "k-volume-pink",
        "backward.end.fill": "k-arrow-left-blue",
        "aspectratio": "k-crop-indigo",
        "stop.circle": "k-stop-red",
        "checkmark": "k-circle-check-green",
        "speaker.slash.fill": "k-volume-off-orange",
        "play.rectangle.on.rectangle.fill": "k-skip-forward-red",
        "character.textbox": "k-file-code-blue",
        "note.text": "k-sticky-note-gray",
        "doc.fill": "k-file-plus-orange",
        "music.note.list": "k-music-pink",
        "power": "k-power-green",
        "checklist": "k-list-checks-purple",
        "123.rectangle.fill": "k-hash-indigo",
        "4k.tv.fill": "k-tv-star-orange",
        "airplane": "k-plane-amber",
        "airplayvideo": "k-cast-blue",
        "app.badge": "k-bell-red",
        "app.badge.fill": "k-bell-red",
        "apple.logo": "k-apple-gray",
        "appletv.fill": "k-tv-gray",
        "archivebox.fill": "k-archive-orange",
        "arrow.clockwise": "k-rotate-cw-green",
        "arrow.counterclockwise": "k-rotate-ccw-orange",
        "arrow.counterclockwise.circle": "k-rotate-ccw-orange",
        "arrow.down.circle": "k-download-blue",
        "arrow.down.circle.fill": "k-download-blue",
        "arrow.down.right.and.arrow.up.left": "k-minimize-gray",
        "arrow.down.to.line": "k-arrow-down-blue",
        "arrow.left": "k-arrow-left-blue",
        "arrow.left.arrow.right": "k-arrow-left-right-gray",
        "arrow.right.to.line": "k-arrow-right-mint",
        "arrow.triangle.2.circlepath": "k-repeat-gray",
        "repeat.1": "k-repeat-teal",
        "arrow.triangle.merge": "k-merge-indigo",
        "arrow.up.and.down": "k-move-orange",
        "arrow.up.arrow.down": "k-arrow-up-down-indigo",
        "arrow.up.circle.fill": "k-cloud-upload-blue",
        "arrow.up.left.and.arrow.down.right": "k-maximize-indigo",
        "arrow.up.to.line": "k-arrow-up-blue",
        "arrow.uturn.backward": "k-undo-orange",
        "aspectratio.fill": "k-shrink-indigo",
        "bell.badge.fill": "k-bell-alert-red",
        "bell.fill": "k-bell-red",
        "bell.slash.fill": "k-bell-red",
        "rectangle.portrait.fill": "k-image-blue",
        "bold": "k-bold-pink",
        "bold.italic.underline": "k-bold-pink",
        "bolt.fill": "k-zap-yellow",
        "book": "k-book-green",
        "book.closed.fill": "k-book-orange",
        "book.fill": "k-book-open-orange",
        "book.pages.fill": "k-book-open-orange",
        "books.vertical": "k-library-orange",
        "books.vertical.fill": "k-library-orange",
        "bubble.left.and.text.bubble.right": "k-messages-square-indigo",
        "bubble.left.and.text.bubble.right.fill": "k-messages-square-indigo",
        "calendar": "k-calendar-red",
        "calendar.badge.clock": "k-calendar-clock-purple",
        "calendar.circle.fill": "k-calendar-purple",
        "camera.fill": "k-camera-gray",
        "captions.bubble": "k-subtitles-orange",
        "captions.bubble.fill": "k-subtitles-orange",
        "character.book.closed": "k-languages-brown",
        "character.bubble": "k-languages-blue",
        "character.cursor.ibeam": "k-text-cursor-gray",
        "checkmark.circle": "k-circle-check-green",
        "checkmark.circle.fill": "k-circle-check-green",
        "checkmark.seal.fill": "k-badge-verified-green",
        "circle": "k-circle-gray",
        "circle.circle": "k-circle-dot-indigo",
        "circle.dotted": "k-circle-gray",
        "circle.fill": "k-circle-gray",
        "circle.lefthalf.filled": "k-moon-gray",
        "clock.arrow.circlepath": "k-history-orange",
        "clock.fill": "k-clock-gray",
        "cloud.circle.fill": "k-cloud-teal",
        "cloud.fill": "k-cloud-blue",
        "cloud.sun.fill": "k-cloud-sun-orange",
        "cpu": "k-cpu-teal",
        "cpu.fill": "k-cpu-teal",
        "desktopcomputer": "k-monitor-blue",
        "dial.medium": "k-gauge-orange",
        "doc.badge.plus": "k-file-plus-orange",
        "doc.on.doc": "k-copy-blue",
        "doc.plaintext": "k-file-text-gray",
        "doc.plaintext.fill": "k-file-text-gray",
        "doc.text": "k-file-text-blue",
        "doc.text.fill": "k-file-text-blue",
        "doc.text.magnifyingglass": "k-file-search-gray",
        "doc.zipper": "k-file-archive-orange",
        "dock.rectangle": "k-panel-bottom-gray",
        "antenna.radiowaves.left.and.right": "k-radio-tower-coral",
        "dot.radiowaves.left.and.right": "k-radio-tower-red",
        "ellipsis.bubble.fill": "k-message-circle-teal",
        "envelope.badge": "k-mail-blue",
        "envelope.fill": "k-mail-blue",
        "exclamationmark.triangle": "k-triangle-alert-orange",
        "exclamationmark.triangle.fill": "k-triangle-alert-orange",
        "externaldrive": "k-hard-drive-gray",
        "externaldrive.badge.timemachine": "k-hard-drive-indigo",
        "externaldrive.fill": "k-hard-drive-gray",
        "eye": "k-eye-blue",
        "eye.fill": "k-eye-blue",
        "eye.slash": "k-eye-off-teal",
        "eye.slash.fill": "k-eye-off-violet",
        "film": "k-film-indigo",
        "film.fill": "k-film-blue",
        "film.stack": "k-film-indigo",
        "film.stack.fill": "k-film-teal",
        "folder": "k-folder-blue",
        "folder.fill": "k-folder-blue",
        "forward.end.fill": "k-skip-forward-red",
        "forward.fill": "k-fast-forward-orange",
        "gauge.with.dots.needle.67percent": "k-gauge-blue",
        "gearshape": "k-settings-gray",
        "gift.fill": "k-gift-cyan",
        "globe": "k-globe-mint",
        "goforward.10": "k-rotate-cw-blue",
        "goforward.15": "k-rotate-cw-blue",
        "goforward.30": "k-rotate-cw-blue",
        "goforward.45": "k-rotate-cw-blue",
        "goforward.5": "k-rotate-cw-blue",
        "goforward.60": "k-rotate-cw-blue",
        "goforward.75": "k-rotate-cw-blue",
        "goforward.90": "k-rotate-cw-blue",
        "hand.raised.fill": "k-hand-orange",
        "hand.tap": "k-pointer-green",
        "hand.tap.fill": "k-pointer-green",
        "hare.fill": "k-rabbit-orange",
        "heart": "k-heart-pink",
        "heart.fill": "k-heart-amber",
        "house.fill": "k-home-gray",
        "icloud.fill": "k-cloud-blue",
        "info.circle": "k-info-blue",
        "info.circle.fill": "k-info-blue",
        "internaldrive": "k-hard-drive-gray",
        "internaldrive.fill": "k-hard-drive-indigo",
        "ipad": "k-tablet-blue",
        "iphone": "k-smartphone-blue",
        "italic": "k-italic-pink",
        "key": "k-key-orange",
        "key.fill": "k-key-orange",
        "key.slash": "k-key-x-red",
        "ladybug.fill": "k-bug-red",
        "lightbulb.fill": "k-lightbulb-yellow",
        "line.3.horizontal.decrease": "k-filter-teal",
        "link": "k-link-blue",
        "list.and.film": "k-playlist-indigo",
        "list.bullet": "k-list-blue",
        "list.bullet.rectangle": "k-scroll-blue",
        "list.bullet.rectangle.fill": "k-scroll-blue",
        "lock": "k-lock-gray",
        "lock.fill": "k-lock-blue",
        "lock.iphone": "k-lock-orange",
        "lock.open": "k-lock-open-green",
        "lock.rotation": "k-lock-orange",
        "macwindow": "k-app-window-blue",
        "magnifyingglass": "k-search-blue",
        "megaphone.fill": "k-megaphone-orange",
        "minus.circle.fill": "k-circle-minus-red",
        "music.note": "k-music-pink",
        "network": "k-network-indigo",
        "nosign": "k-ban-red",
        "number": "k-hash-gray",
        "number.circle.fill": "k-hash-indigo",
        "paintbrush.fill": "k-paintbrush-purple",
        "paintpalette.fill": "k-palette-purple",
        "paperclip": "k-paperclip-gray",
        "paperplane": "k-send-cyan",
        "paperplane.circle.fill": "k-send-cyan",
        "paperplane.fill": "k-send-cyan",
        "pause.circle": "k-pause-orange",
        "pencil": "k-pencil-gray",
        "person.2": "k-users-teal",
        "person.2.fill": "k-users-teal",
        "person.badge.key": "k-key-round-orange",
        "person.crop.circle": "k-user-round-blue",
        "person.crop.circle.badge.checkmark": "k-user-check-green",
        "person.crop.circle.badge.plus": "k-user-plus-green",
        "person.crop.circle.badge.questionmark": "k-user-search-orange",
        "person.crop.circle.badge.xmark": "k-user-x-red",
        "person.crop.circle.fill": "k-user-round-indigo",
        "person.crop.circle.fill.badge.checkmark": "k-user-check-green",
        "person.fill": "k-user-gray",
        "photo": "k-image-blue",
        "photo.fill": "k-image-blue",
        "photo.on.rectangle": "k-images-indigo",
        "pin.fill": "k-pin-purple",
        "pip": "k-picture-in-picture-purple",
        "pip.exit": "k-picture-in-picture-purple",
        "pip.fill": "k-picture-in-picture-purple",
        "play.circle": "k-play-green",
        "play.circle.fill": "k-play-cyan",
        "play.fill": "k-play-pink",
        "play.rectangle": "k-play-red",
        "play.rectangle.fill": "k-play-cyan",
        "play.tv": "k-tv-indigo",
        "play.tv.fill": "k-tv-indigo",
        "plus": "k-circle-plus-green",
        "plus.circle.fill": "k-circle-plus-green",
        "plus.rectangle.on.rectangle": "k-copy-plus-blue",
        "plus.square.on.square": "k-copy-plus-blue",
        "point.3.connected.trianglepath.dotted": "k-plug-indigo",
        "puzzlepiece.extension": "k-puzzle-purple",
        "puzzlepiece.extension.fill": "k-puzzle-purple",
        "qrcode": "k-scan-qr-gray",
        "rectangle.bottomthird.inset.filled": "k-panel-bottom-teal",
        "rectangle.expand.vertical": "k-expand-indigo",
        "rectangle.fill": "k-square-gray",
        "rectangle.landscape.rotate": "k-smartphone-sync-orange",
        "rectangle.on.rectangle": "k-copy-indigo",
        "rectangle.portrait": "k-smartphone-purple",
        "rectangle.portrait.and.arrow.right": "k-log-out-red",
        "rectangle.stack.fill": "k-layers-indigo",
        "rectangle.tophalf.inset.filled": "k-app-window-teal",
        "safari": "k-compass-blue",
        "safari.fill": "k-compass-violet",
        "server.rack": "k-server-blue",
        "shadow": "k-layers-gray",
        "shippingbox": "k-package-orange",
        "shippingbox.fill": "k-package-orange",
        "sidebar.left": "k-sidebar-gray",
        "slider.horizontal.3": "k-sliders-gray",
        "slider.horizontal.below.rectangle": "k-sliders-indigo",
        "sparkles": "k-sparkles-purple",
        "sparkles.tv": "k-monitor-sparkle-purple",
        "speaker.wave.2.fill": "k-volume-pink",
        "speedometer": "k-gauge-orange",
        "square.and.arrow.down": "k-download-green",
        "square.and.arrow.up": "k-share-blue",
        "square.bottomhalf.filled": "k-panel-bottom-gray",
        "square.grid.2x2": "k-grid-indigo",
        "square.grid.2x2.fill": "k-grid-indigo",
        "square.tophalf.filled": "k-app-window-gray",
        "star.circle": "k-star-amber",
        "star.circle.fill": "k-star-amber",
        "star.fill": "k-star-orange",
        "sun.max": "k-sun-orange",
        "sun.max.fill": "k-sun-yellow",
        "swatchpalette": "k-palette-purple",
        "swatchpalette.fill": "k-paintbrush-purple",
        "switch.2": "k-toggle-green",
        "tag.fill": "k-tag-blue",
        "text.alignleft": "k-align-left-teal",
        "text.badge.plus": "k-playlist-plus-teal",
        "text.book.closed": "k-book-green",
        "text.book.closed.fill": "k-book-green",
        "text.bubble": "k-message-square-teal",
        "text.bubble.fill": "k-message-square-teal",
        "text.cursor": "k-text-cursor-gray",
        "text.magnifyingglass": "k-scan-text-blue",
        "textformat": "k-type-indigo",
        "textformat.size": "k-type-orange",
        "textformat.size.larger": "k-type-orange",
        "textformat.size.smaller": "k-type-orange",
        "timer": "k-timer-blue",
        "tortoise.fill": "k-turtle-green",
        "translate": "k-languages-orange",
        "trash": "k-trash-red",
        "trash.fill": "k-trash-red",
        "tray": "k-inbox-blue",
        "tv.and.mediabox.fill": "k-tv-cyan",
        "wand.and.sparkles": "k-wand-purple",
        "wand.and.stars": "k-wand-purple",
        "waveform": "k-audio-lines-pink",
        "waveform.path": "k-audio-lines-pink",
        "wifi": "k-wifi-blue",
        "xmark.circle": "k-circle-x-red"
    ]

    /// A symbol's artwork in a colour of its own for the rows that ask for that tint; any other tint gets the one above.
    /// Appearance & Tab Bar's rows (#5307): their artwork was grey, or indigo like Icon Style's on the same page.
    static let tinted: [String: [Color: String]] = [
        // The Music page's My Library (#7951): each place in a colour of its own.
        "heart.fill": [.red: "k-heart-rose"],
        "music.note.list": [.cyan: "k-playlist-indigo"],
        "arrow.down.circle.fill": [.green: "k-download-green"],
        "arrow.down.right.and.arrow.up.left": [.yellow: "k-minimize-yellow"],
        "arrow.up.arrow.down": [.teal: "k-arrow-up-down-teal"],
        "camera.fill": [.green: "k-camera-green"],
        "character.bubble": [.orange: "k-languages-orange"],
        "circle.dotted": [.indigo: "k-circle-indigo"],
        "circle.lefthalf.filled": [.cyan: "k-moon-cyan"],
        "dock.rectangle": [.mint: "k-panel-bottom-mint"],
        "house.fill": [.green: "k-home-green"],
        "lock.fill": [.blue: "k-lock-blue"],
        "slider.horizontal.3": [.orange: "k-sliders-orange", .teal: "k-sliders-teal"]
    ]

    static func artwork(_ symbol: String, tint: Color) -> String? { tinted[symbol]?[tint] ?? settings[symbol] }
}

/// The tile that leads a row: its Kubai artwork where `KubaiSymbols` has one (grey when the row is off, a grey tint on
/// artwork that has a colour of its own); otherwise a coloured symbol on grey on iPhone and iPad, white on colour on the Mac.
struct SettingsIcon: View {
    let symbol: String
    var tint: Color = .gray
    /// The tile's side; the rows' own size unless given (the player panel's compact tiles).
    var size: CGFloat? = nil
    @AppStorage(IconStyle.key) private var style = IconStyle.kubai
    private var side: CGFloat { size ?? FormMetrics.icon }
    var body: some View {
        if style == .kubai, let artwork = KubaiSymbols.artwork(symbol, tint: tint) {
            Image(artwork).resizable().interpolation(.high).scaledToFit()
                .frame(width: side * 1.12, height: side * 1.12)
                .grayscale(tint == .gray && !artwork.hasSuffix("-gray") ? 1 : 0)
                .frame(width: side, height: side)
                .accessibilityHidden(true)
        } else {
            symbolTile
        }
    }
    @ViewBuilder private var symbolTile: some View {
        #if os(iOS)
        // Black (Douyin) would vanish in dark mode, so it follows the text colour.
        Image(systemName: symbol)
            .font(.system(size: FormMetrics.symbol * side / FormMetrics.icon, weight: .semibold)).foregroundStyle(tint == .black ? Color.primary : tint)
            .frame(width: side, height: side)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: side * 0.26, style: .continuous))
            .accessibilityHidden(true)
        #else
        Image(systemName: symbol)
            .font(.system(size: FormMetrics.symbol * side / FormMetrics.icon, weight: .semibold)).foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: side * 0.26, style: .continuous))
            .accessibilityHidden(true)
        #endif
    }
}

/// Icon tile, title and an optional second line.
struct FormLabel: View {
    let symbol: String
    var tint: Color = .gray
    let title: String
    var subtitle: String? = nil
    /// The subtitle says what went wrong (in amber).
    var warning = false
    /// The Pro or Core tag after the subtitle (SettingsRow.tag).
    var tag: MemberTag.Kind? = nil
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle, !subtitle.isEmpty {
                    HStack(spacing: 6) {
                        Text(subtitle).font(.caption).foregroundStyle(warning ? AnyShapeStyle(Brand.amber) : AnyShapeStyle(.secondary))
                        if let tag { MemberTag(kind: tag) }
                    }
                } else if let tag {
                    MemberTag(kind: tag)
                }
            }
        } icon: { SettingsIcon(symbol: symbol, tint: tint) }
    }
}

/// Appearance › Icon Style (#3698): Kubai artwork or plain system symbols, wherever the app draws Kubai art.
struct IconStylePicker: View {
    @AppStorage(IconStyle.key) private var style = IconStyle.kubai
    var body: some View {
        Picker(selection: $style) {
            ForEach(IconStyle.allCases) { Text($0.title).tag($0) }
        } label: {
            FormLabel(symbol: "square.grid.2x2.fill", tint: .indigo, title: L10n.text("Icon Style"))
        }
        .accessibilityIdentifier("settings.iconStyle")
        .settingsAnchor(.iconStyle)
    }
}

/// Appearance › Cover Shape (#4948): a source's lists lay out their covers as the source and its covers say, or wide.
struct CoverShapePicker: View {
    @StoredSetting(CoverShapePreference.key) private var choice = CoverShapePreference.automatic
    var body: some View {
        Picker(selection: $choice) {
            ForEach(CoverShapePreference.allCases, id: \.self) { Text($0.title()).tag($0) }
        } label: {
            FormLabel(symbol: "aspectratio", tint: .teal, title: L10n.text("Cover Shape"),
                      subtitle: L10n.text("Landscape shows the covers in a source's lists wide, for sources whose covers are video stills. Automatic follows the source, or the shape of its first covers."))
        }
        .accessibilityIdentifier("settings.coverShape")
        .settingsAnchor(.coverShape)
    }
}

#if !os(tvOS)
/// Appearance › Show Full Poster Titles (#1753), for scrollable source and search poster grids.
struct FullPosterTitlesToggle: View {
    @StoredSetting(PosterTitlePreference.key) private var showsFullTitles = PosterTitlePreference.standard
    var body: some View {
        Toggle(isOn: $showsFullTitles) {
            FormLabel(symbol: "text.alignleft", tint: .teal, title: L10n.text("Show Full Poster Titles"),
                      subtitle: L10n.text("Show the whole title under posters in source and search grids. Rows can grow taller."))
        }
        .settingsSwitch()
        .accessibilityIdentifier("settings.fullPosterTitles")
        .settingsAnchor(.fullPosterTitles)
    }
}

/// Watch Now › featured title artwork or plain text (#6131).
private struct WatchNowHeroTitlePicker: View {
    @StoredSetting(WatchNowHeroTitle.key) private var choice = WatchNowHeroTitle.logo
    var body: some View {
        Picker(selection: $choice) {
            ForEach(WatchNowHeroTitle.allCases, id: \.self) { Text($0.title()).tag($0) }
        } label: {
            FormLabel(symbol: "character.textbox", tint: .blue, title: L10n.text("Watch Now Hero Title"),
                      subtitle: L10n.text("Use the title logo when available, or always show the title as text on Watch Now's featured cover."))
        }
        .accessibilityIdentifier("settings.watchNowHeroTitle")
        .settingsAnchor(.watchNowHeroTitle)
    }
}
#endif

/// A row that opens a page, with its current value before the chevron.
struct FormLink<Destination: View>: View {
    let symbol: String
    var tint: Color = .gray
    let title: String
    var value: String? = nil
    var warning = false
    @ViewBuilder var destination: () -> Destination
    var body: some View {
        RouteLink(destination: destination) {
            #if os(iOS)
            // One line, as in the Settings app: the title keeps its width and a long value is cut
            // short; LabeledContent dropped the value under the title instead.
            HStack(spacing: 8) {
                FormLabel(symbol: symbol, tint: tint, title: title).lineLimit(1).layoutPriority(1)
                Spacer(minLength: 0)
                if let value, !value.isEmpty { valueText(value) }
            }
            #else
            LabeledContent {
                if let value, !value.isEmpty { valueText(value) }
            } label: { FormLabel(symbol: symbol, tint: tint, title: title) }
            #endif
        }
        .settingsPressHighlight()
    }
    private func valueText(_ value: String) -> some View {
        Text(value).lineLimit(1).foregroundStyle(warning ? AnyShapeStyle(Brand.amber) : AnyShapeStyle(.secondary))
    }
}

/// A row that opens a web page outside the app, with an arrow where other rows have a chevron.
struct SettingsWebRow: View {
    let symbol: String
    var tint: Color = .gray
    let title: String
    var subtitle: String? = nil
    let url: URL
    @Environment(\.openURL) private var openURL
    var body: some View {
        Button { openURL(url) } label: {
            HStack(spacing: 8) {
                FormLabel(symbol: symbol, tint: tint, title: title, subtitle: subtitle).foregroundStyle(.primary)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        #if os(macOS)
        .buttonStyle(.plain)
        #else
        // A button in a list draws its title in the tint; this one reads like the rows around it.
        .tint(.primary)
        #endif
    }
}

extension View {
    /// A button that fills its row: tinted text on iPhone, a plain clickable row on the Mac, where a
    /// form would otherwise draw a push button around the whole label.
    @ViewBuilder func formRowButton() -> some View {
        #if os(macOS)
        buttonStyle(.plain).contentShape(Rectangle())
        #else
        self
        #endif
    }
    /// Settings as the system draws them, like System Settings and the Settings app: the system's
    /// grouped background and row fills, and the system accent on switches and buttons instead of
    /// the app's neutral one. The scroll view spans the page and margins centre the rows; a narrowed
    /// frame left the toolbar's scroll edge as a band over the middle column only.
    /// `glow`: the soft light behind the main Settings page on iPhone and iPad.
    func settingsForm(_ title: String, glow: Bool = false) -> some View {
        #if os(iOS)
        // iPadOS 26 lays the page out at the window's full width and keeps the sidebar as a leading
        // safe-area inset. GeometryReader takes that full width, so the form was centred on the
        // screen and its left side sat under the open sidebar (#9431). The form fills the page
        // without it, as Send Feedback already does. The canvas still draws under the sidebar.
        formStyle(.grouped).tint(systemAccent)
            // The app's navy canvas, as on every other page, instead of the system's black.
            .scrollContentBackground(.hidden)
            // On iPad the grouped Form fills the whole detail column and contentMargins on
            // .scrollContent does not reliably narrow it, leaving the rows stuck to the left (#2900).
            // Cap the form at the reading width and centre it over a full-bleed canvas - the same
            // frame+backdrop pattern the More page uses. iPhone is already narrower, so unchanged.
            .environment(\.settingsGlow, glow)
            .frame(maxWidth: Layout.settingsWidth)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                Backdrop()
                if glow { SettingsGlow() }
            }
            .screenTitle(title, width: Layout.settingsWidth)
        #else
        GeometryReader { proxy in
            let form = formStyle(.grouped).tint(systemAccent)
                #if os(macOS)
                .modifier(ThemedFormBackground())
                #endif
            let extra = (proxy.size.width - Layout.settingsWidth) / 2
            // Only when there is room to spare: a zero margin would replace the system's own insets.
            #if os(macOS)
            // The toolbar's title has nothing behind it: macOS 26 blurs what scrolls under the toolbar's buttons, not
            // under the title, and a grouped form takes no scroll edge style. In a window narrow enough that the rows
            // pass under the title, the toolbar leaves the title out (the window keeps it, and the sidebar or the
            // back button says where you are), so rows never run through it (#7403).
            // Only Settings itself (`glow`), whose toolbar draws no backing. On a page pushed from it the title keeps the
            // backing there: without one macOS 26 drew it only while the pointer was up there, and rows ran sharp under
            // the Back button (#9194, #9308).
            Group { if extra > 0 { form.contentMargins(.horizontal, extra, for: .scrollContent) } else { form } }
                .toolbarTitleLeftOut(glow && extra < Self.titleRoom(title))
            #else
            if extra > 0 { form.contentMargins(.horizontal, extra, for: .scrollContent) } else { form }
            #endif
        }
        .screenTitle(title, width: Layout.settingsWidth)
        #endif
    }
    #if os(macOS)
    @ViewBuilder fileprivate func toolbarTitleLeftOut(_ leftOut: Bool) -> some View {
        if leftOut { toolbar(removing: .title) } else { self }
    }
    /// How far from the page's leading edge its toolbar title reaches: the title in the toolbar's bold face, after a
    /// back button on pages under Settings. Wider side margins keep the rows clear of it.
    fileprivate static func titleRoom(_ title: String) -> CGFloat {
        (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 15, weight: .bold)]).width + 70
    }
    #endif
    /// Rows in the app's fill on iPhone and iPad; the Mac keeps System Settings' own.
    /// `glass`: rows on frosted glass, as on the main Settings page over its glow and pages drawn as cards (#4506).
    @ViewBuilder func settingsRows(glass: Bool = false) -> some View {
        #if os(iOS)
        if glass {
            listRowBackground(SettingsStyle.glassRow)
                .environment(\.settingsGlassCards, true)
        } else {
            listRowBackground(SettingsStyle.rowFill)
        }
        #else
        self
        #endif
    }
}

/// The notes under settings switches, shared by Settings and the pages under it.
enum SettingsNote {
    static var playbackInfo: String { L10n.text("Shows the video's format, resolution, frame rate and bitrate in a corner of the player.") }
    static var danmaku: String { L10n.text("Bilibili's bullet comments, drawn over the video. You can also switch them in the player.") }
    /// Where a title's intro and outro times are set: in the player, not here (#1284, #1488).
    static var introOutro: String {
        L10n.text("Each series and audiobook keeps its own times. While one plays, choose Skip intro / outro in the player's settings menu, or in an audiobook's More menu.")
    }
    static var tmdb: String {
        L10n.text("Shows cast, artwork and episode details from TMDB on video pages. Sends the video's title, its details from the source and the source's name to Yingxia's lookup service, never your accounts or subscription addresses.")
    }
    static var metadataProxy: String {
        L10n.text("Gets TMDB and Douban pictures, and Douban and IMDb details, through Yingxia's server on Cloudflare, so they load on networks that block those sites. When the server can't be reached, they load directly. Videos always play directly.")
    }
    static var cloudflareChecks: String {
        L10n.text("Opens a window when a source's website asks you to pass Cloudflare's human check. When this is off, no window opens, and sources whose check doesn't pass by itself may not load.")
    }
    static var errorReports: String {
        L10n.text("Sends errors to the developer a few times a day so they can be fixed: the error text with web addresses cut to the server name, the app and system versions, and a random ID. Never your accounts, passwords or viewing history.")
    }
    static var iCloud: String {
        L10n.text("Keeps favorites, Continue Watching, subscriptions, the sources you pinned, hid or ordered, your music, comic, book and live sources, bookshelf and reading places, and your sign-ins the same on devices signed in to the same iCloud account. Sign-ins go through iCloud Keychain, end-to-end encrypted. Downloads stay on each device.")
    }
    static var support: String {
        L10n.text("Supports TVBox JSON subscriptions, M3U / TXT live playlists, and standard type 1 / type 4 JSON APIs. Media formats depend on the device. Local JavaScript and Python plugins are experimental on Mac, and JAR plugins are experimental on every platform; compatibility varies by source.")
    }
}

struct FormSettingsView: View {
    @Environment(Store.self) private var store
    @Environment(Updates.self) private var updates
    @State private var cloudSummary = ""
    @State private var bilibiliSummary = ""
    @State private var douyinSummary = ""
    /// The recommended sources that take a sign-in, each with its row's subtitle.
    @State private var sourceSignIns: [(signIn: SourceSignIn, summary: String)] = []
    @AppStorage(DanmakuPreference.key) private var showsDanmaku = true
    @AppStorage(VideoEnhancement.upscaleKey) private var upscalesVideo = false
    @AppStorage(VideoEnhancement.smoothKey) private var smoothsVideo = false
    @AppStorage(VideoEnhancement.hdrKey) private var convertsToHDR = false
    @AppStorage(ErrorReports.key) private var sendsErrorReports = true
    @AppStorage(TMDBMatch.key) private var looksUpTMDB = true
    @AppStorage(TMDBMatch.introKey) private var keepsSourceIntro = false
    @AppStorage(MetadataProxy.key) private var proxiesMetadata = true
    // The Mac picks it here (the iOS picker lives on the Appearance & Tab Bar page now).
    @StoredSetting("app.appearance") private var appearance = "system"
    @AppStorage(MediaBadgeSetting.key) private var showsMediaBadges = true
    @StoredSetting(StoreEntry.key) private var hidesStore = false
    @StoredSetting(CloudSync.enabledKey) private var syncsWithICloud = true
    @StoredSetting(AgentSettings.enabledKey) private var assistantOn = false
    private var openSection = SectionOpener()
    #if os(iOS)
    @Environment(\.openRoute) private var openRoute
    @Environment(\.openURL) private var openURL
    #endif
    #if os(macOS)
    @AppStorage(BilibiliCastController.key) private var receivesCasts = true
    @AppStorage(PlayOnController.key) private var receivesPlayOn = true
    @AppStorage(PlaybackInfo.key) private var showsPlaybackInfo = false
    @StoredSetting(LastLiveChannel.resumeKey) private var playsLastChannel = false
    @StoredSetting(LastLiveChannel.quickKey) private var startsWithoutWaiting = false
    @StoredSetting(LiveStatusProbe.enabledKey) private var showsOnAirBadges = true
    @StoredSetting(LiveLineIndex.enabledKey) private var mergesPlaylists = false
    @StoredSetting(LiveLineRanking.sortsKey) private var sortsLines = false
    @StoredSetting(PageAutoPlay.key) private var autoPlays = PageAutoPlay.standard
    @StoredSetting(PageAutoPlay.seriesKey) private var autoPlaysSeries = PageAutoPlay.seriesStandard
    @StoredSetting(PlaybackEndReturn.key) private var returnsToPageAtEnd = PlaybackEndReturn.standard
    @AppStorage(MacPlayerWindowSize.key) private var playerWindowSize = MacPlayerWindowSize.keep.rawValue
    #if os(macOS)
    /// Hold ⌘Q to Quit (#6078): off unless turned on.
    @AppStorage(MacHoldToQuit.key) private var holdsToQuit = false
    @StoredSetting(MacMenuBarStyle.key) private var menuBarStyle = MacMenuBarStyle.off
    #endif
    @StoredSetting(PlaybackInfoHide.key) private var infoHideAfter = 0.0
    @StoredSetting(NetworkSpeedReadout.key) private var showsNetworkSpeed = false
    @StoredSetting(NetworkSpeedReadout.alwaysKey) private var alwaysShowsNetworkSpeed = NetworkSpeedReadout.alwaysStandard
    @StoredSetting(DataSaver.key) private var dataSaver = false
    @StoredSetting(BufferAhead.key) private var bufferAhead = 0
    @StoredSetting(BufferAhead.capKey) private var bufferCap = 0
    @StoredSetting(PlayerControlsStyle.key) private var controlsStyle = PlayerControlsStyle.glass.rawValue
    @StoredSetting(QualityDefault.key) private var qualityDefault = QualityDefault.standard.rawValue
    @State private var startSpeed = PlaybackSpeed.load()
    @StoredSetting(PlaybackSpeed.fineControlKey) private var fineSpeedControl = false
    @State private var skipsIntros = false
    @StoredSetting(PlaybackSkipLookup.enabledKey) private var looksUpSkipTimes = false
    @StoredSetting(FingerprintSkip.enabledKey) private var detectsSkipTimes = false
    @StoredSetting(DolbyVisionFEL.key) private var composesDolbyVisionFEL = true
    @StoredSetting(ObjectAudio.key) private var rendersObjectAudio = false
    @StoredSetting(HeadphoneSurround.key) private var surroundsHeadphones = false
    // Settings the desktop player already obeys but this page never showed: ad skipping runs in the
    // HLS proxy, and the controls, skip buttons and held-arrow boost read the rest.
    @StoredSetting(AdSkip.key) private var skipsAds = true
    @StoredSetting(PlayerButtons.skipKey) private var showsSkipButton = false
    @StoredSetting(CloudflareCheckWindows.key) private var showsCloudflareChecks = true
    @StoredSetting(PlayerControlsVisibility.key) private var keepsControlsVisible = false
    @StoredSetting(PlayerControlsHideDelay.key) private var controlsHideDelay = 0.0
    // Hides recognized fast lines when another line remains (#4447).
    @StoredSetting(PlaybackLineFilter.hideFastKey) private var hideFastLines = false
    @StoredSetting(PictureAspect.byOrientationKey) private var aspectByOrientation = false
    @StoredSetting(PreferredCloudLine.key) private var preferredCloudLine = PreferredCloudLine.standard.rawValue
    @StoredSetting(SkipInterval.key) private var skipInterval = SkipInterval.standard
    @StoredSetting(SpeedBoost.key) private var holdSpeed = SpeedBoost.standard
    /// The language picked here, "" for the system's; choosing one shows at once (#9171).
    @State private var language = AppLanguage.chosen
    @StoredSetting(ContentText.key) private var showsContentInAppScript = false
    @StoredSetting(DetailScript.key) private var detailDescriptionScript = false
    #endif
    #if os(iOS)
    /// Whether Trakt has a sign-in, for its tile; read again whenever Settings shows.
    @State private var traktSignedIn = false
    @State private var bangumiSignedIn = false
    #endif
    @State private var searchQuery = ""
    @State private var searching = false
    /// The drawer the catalog pages search from (`catalogSearchable`), whose field is glass on iOS 26;
    /// automatic placement drew Settings' field flat at the top (#4122).
    private var searchPlacement: SearchFieldPlacement {
        #if os(iOS)
        .navigationBarDrawer(displayMode: .always)
        #else
        .automatic
        #endif
    }
    /// The row a search result asked for, scrolled to once the page shows again.
    @State private var jumpRequest: SettingsJumpRequest?
    /// Temporarily highlights the jumped-to row and clears automatically.
    @State private var highlightedTarget: String?

    /// The pointer row's line: what the Sources tab holds.
    private var sourcesSummary: String {
        let count = store.subscriptions.count
        let subscriptions = count == 1 ? L10n.text("1 subscription") : L10n.text("%lld subscriptions", count)
        // The drives only once one is signed in: "Not Signed In" beside a count read as the subscriptions' state.
        return cloudSummary.isEmpty || cloudSummary == L10n.text("Not Signed In") ? subscriptions : subscriptions + " · " + cloudSummary
    }
    private var version: String? {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap { $0.isEmpty ? nil : L10n.text("Version %@", $0) }
    }
    #if os(macOS)
    private var pageTitle: String { store.macSettingsCategory.title }
    /// Whether a section belongs to the category picked in the Mac Settings sidebar.
    private func showing(_ category: MacSettingsCategory) -> Bool {
        store.macSettingsCategory == category
    }
    /// Selects the sidebar category that owns `anchor`, so a search result, the assistant or QA lands on the right page.
    private func selectMacCategory(forAnchor anchor: String) {
        guard let target = SettingsRowAnchor.target(of: anchor) ?? searchItems.first(where: { $0.id.anchor == anchor })?.id else { return }
        let category = MacSettingsCategory.for(target)
        guard store.macSettingsCategory != category else { return }
        withAnimation(ContinuousMotion.settle) { store.macSettingsCategory = category }
    }
    #else
    private var pageTitle: String { L10n.text("Settings") }
    #endif

    @StoredSetting(DownloadLibrary.cachesNextKey) private var cachesNext = false
    var body: some View {
        @Bindable var store = store
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        ZStack {
            ScrollViewReader { proxy in
            Form { Group {
                #if os(macOS)
                macSettingsContent
                #else
                iosSettingsContent
                #endif
            }.settingsRows(glass: true)
                #if os(macOS)
                // Each category is a short page of its own: start at its top and settle in place.
                .id(store.macSettingsCategory)
                .transition(ContinuousMotion.panelTransition)
                #endif
            }
        #if os(iOS)
        // Cards a little closer together than the system's spacing, as the page now leads with cards.
        .listSectionSpacing(20)
        // Room between the search field and the account card (the system's top inset left them almost touching).
        .contentMargins(.top, 14, for: .scrollContent)
        #endif
        .environment(\.settingsHighlight, highlightedTarget)
        .environment(\.settingsJumpRequest, jumpRequest)
        .task(id: jumpRequest) {
            guard let request = jumpRequest else { return }
            let target = request.anchor
            defer {
                if highlightedTarget == target {
                    withAnimation(.easeOut(duration: 0.35)) { highlightedTarget = nil }
                }
            }
            // Wait a tick for the search overlay to dismiss and toolbar search focus to settle.
            try? await Task.sleep(for: .milliseconds(60))
            #if !os(macOS)
            withAnimation(.easeInOut(duration: 0.25)) {
                proxy.scrollTo(target, anchor: .center)
            }
            #endif
            try? await Task.sleep(for: .milliseconds(160))
            withAnimation(.easeIn(duration: 0.20)) {
                highlightedTarget = target
            }
            try? await Task.sleep(for: .milliseconds(750))
            withAnimation(.easeOut(duration: 0.55)) {
                highlightedTarget = nil
            }
            if jumpRequest == request {
                jumpRequest = nil
            }
        }
        // A row the assistant opened (`settings_open`), as a search result opens it.
        .onChange(of: store.agentSettingsAnchor, initial: true) { _, anchor in
            guard let anchor else { return }
            store.agentSettingsAnchor = nil
            #if os(macOS)
            selectMacCategory(forAnchor: anchor)
            #endif
            jumpRequest = SettingsJumpRequest(anchor: anchor)
        }
        #if DEBUG
        // `-qaScrollBottom 1` opens Settings at its end for screenshots; `-qaScrollTo <id>` at a group with that id.
        // `-qaSettingsJump <anchor>` opens a row as a search result or the assistant does (#4506).
        .task {
            let defaults = UserDefaults.standard
            if let anchor = defaults.string(forKey: "qaSettingsJump") {
                try? await Task.sleep(for: .seconds(2))
                store.agentSettingsAnchor = anchor
                return
            }
            guard let target = defaults.string(forKey: "qaScrollTo") ?? (defaults.bool(forKey: "qaScrollBottom") ? "settings.end" : nil)
            else { return }
            #if os(macOS)
            selectMacCategory(forAnchor: target)
            #endif
            // Twice: the first lands by estimated row heights, the second once the rows on the way are laid out.
            for _ in 0..<2 {
                try? await Task.sleep(for: .seconds(1))
                proxy.scrollTo(target, anchor: target == "settings.end" ? .bottom : .center)
            }
        }
        #endif
        }
        .opacity(trimmedQuery.isEmpty ? 1 : 0)
        .allowsHitTesting(trimmedQuery.isEmpty)
        if !trimmedQuery.isEmpty {
            Form {
                searchResultsContent(query: trimmedQuery)
            }
            .settingsRows()
        }
        }
        .settingsForm(pageTitle, glow: true)
        .pageSearchable(text: $searchQuery, isPresented: $searching, placement: searchPlacement, prompt: L10n.text("Search settings"))
        // Refreshed whenever Settings reappears, so a sign-in on the account page shows here.
        #if os(iOS)
        .task(id: store.profile.id) { traktSignedIn = await TraktAccount.shared.tokens != nil; bangumiSignedIn = await BangumiClient.shared.user != nil }
        .onAppear { Task { traktSignedIn = await TraktAccount.shared.tokens != nil; bangumiSignedIn = await BangumiClient.shared.user != nil } }
        #endif
        .onAppear { bilibiliSummary = BilibiliAccount.load().summary; douyinSummary = DouyinAccount.load().summary; sourceSignIns = SourceSignIn.all.map { ($0, SourceAccount.load($0.id).summary) }; cloudSummary = CloudProvider.summary() }
        .task(id: store.extrasUnlocked) {
            guard store.extrasUnlocked else { return }
            await ContributorList.shared.check()
            if AccountStore.shared.proAvailable { await SupporterList.shared.check() }
        }
    }


    // MARK: Settings groups

    #if os(macOS)
    /// The sections for the category picked in the Mac sidebar.
    @ViewBuilder private var macSettingsContent: some View {
        if showing(.about) {
            heroSection
            Section {
                SettingsLinkRow(symbol: "bubble.left.and.text.bubble.right.fill", tint: Brand.indigo, title: L10n.text("Send Feedback"),
                    subtitle: L10n.text("Report a problem or share an idea")) { FeedbackView() }
                .settingsAnchor(.feedback)
                SettingsWebRow(symbol: "paperplane.fill", tint: Brand.cyan, title: L10n.text("Telegram Group"),
                    subtitle: L10n.text("Chat with the developer and other users"), url: Support.telegram)
                .settingsAnchor(.telegram)
            }
            Section {
                HStack(spacing: 14) {
                    AppMark(size: FormMetrics.hero)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.text("Yingxia")).font(.title3.weight(.semibold))
                        if let version { Text(version).font(.subheadline).foregroundStyle(.secondary) }
                        Text(Brand.copyright).font(.caption).foregroundStyle(.tertiary)
                    }
                    .lineLimit(1)
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
                if updates.available.isEmpty, Updates.channel != .none {
                    LabeledContent {
                        Button { Task { await updates.check(manual: true) } } label: {
                            if updates.checking { ProgressView().appControlSize(.small) } else { Text(L10n.text("Check Now")) }
                        }
                        .disabled(updates.checking)
                    } label: {
                        FormLabel(symbol: "checkmark.circle.fill", tint: .green, title: L10n.text("Yingxia is up to date"),
                            subtitle: updates.lastChecked.map { L10n.text("Last checked %@", $0.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: L10n.locale))) })
                    }
                    .settingsAnchor(.softwareUpdate)
                }
                if let installer = updates.installer {
                    Toggle(isOn: Binding(get: { installer.automaticallyInstalls }, set: { installer.automaticallyInstalls = $0 })) {
                        FormLabel(symbol: "arrow.down.circle.fill", tint: .blue, title: L10n.text("Install Updates Automatically"),
                            subtitle: L10n.text("Yingxia downloads updates in the background and installs them the next time it quits."))
                    }
                    .settingsSwitch()
                    .settingsAnchor(.autoInstallUpdates)
                }
                if !updates.currentNotes.isEmpty {
                    Button(action: updates.showCurrentNotes) {
                        FormLabel(symbol: "sparkles", tint: .purple, title: L10n.text("What's New in Version %@", updates.displayVersion))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }.formRowButton()
                    .settingsAnchor(.releaseNotes)
                }
                if !updates.history.isEmpty {
                    FormLink(symbol: "clock.arrow.circlepath", tint: .indigo, title: L10n.text("What's New in Earlier Versions")) { ReleaseHistoryView(releases: updates.history) }
                }
                // The official site where About readers look for it, and one tap to pass it on (#7572).
                Link(destination: Brand.website) {
                    FormLabel(symbol: "globe", tint: .blue, title: L10n.text("Official Website"), subtitle: "www.getmegaportal.com")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .formRowButton()
                .accessibilityIdentifier("settings.website")
                .settingsAnchor(.website)
                ShareLink(item: Brand.website) {
                    FormLabel(symbol: "square.and.arrow.up", tint: .green, title: L10n.text("Share Yingxia"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .formRowButton()
                .accessibilityIdentifier("settings.share")
                .settingsAnchor(.shareApp)
                FormLink(symbol: "doc.plaintext.fill", tint: .gray, title: L10n.text("Open Source Licenses")) { LicensesView() }
                .settingsAnchor(.licenses)
            } header: {
                Text(L10n.text("About"))
            } footer: {
                if store.extrasUnlocked { Text(supportNote) }
            }
            // The thanks read as an appendix: under About, after the version and the licence, so the page
            // leads with the settings and ends with the credit.
            if store.extrasUnlocked { ContributorsSection() }
            if store.extrasUnlocked, AccountStore.shared.proAvailable { SupportersSection() }
        }
        if showing(.account) {
            // Who is signed in: their feedback points, and Pro.
            Section {
                AccountSettingsRow().settingsAnchor(.account)
                // Shown where Supporters is (#6855): not in App Store builds, and with extras unlocked.
                if store.extrasUnlocked, AccountStore.shared.proAvailable { PointsLeaderboardRow() }
                if !hidesStore {
                    SettingsLinkRow(symbol: "bag.fill", tint: .orange, title: L10n.text("Store"), subtitle: L10n.text("T-shirts and Pro")) { StoreView() }
                        .settingsAnchor(.store)
                }
            }
            // Subscriptions, their live plugins and music, comic and book lists, cloud drives and platform sign-ins are
            // added and managed on the Sources tab; this row takes you there.
            Section {
                Button { openSection(.sites) } label: {
                    HStack(spacing: 8) {
                        FormLabel(symbol: "square.grid.2x2.fill", tint: .indigo, title: L10n.text("Sources & Accounts"), subtitle: sourcesSummary)
                        .foregroundStyle(.primary)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .formRowButton()
                .tint(.primary)
                .accessibilityIdentifier("settings.sources")
                .settingsAnchor(.sources)
            } footer: {
                Text(L10n.text("Subscriptions, cloud drives, platform sign-ins and live plugins are added and managed on the Sources tab."))
            }

            Section {
                FormLink(symbol: "person.2.fill", tint: .teal, title: L10n.text("Profiles"), value: store.profile.title) { ProfilesView() }
                .settingsAnchor(.profiles)
                // Every profile and the sources added for the whole app, in a file or on a WebDAV server (#3049, #3057).
                FormLink(symbol: "externaldrive.badge.timemachine", tint: .indigo, title: L10n.text("Backup & Restore"),
                    value: BackupCenter.shared.lastSuccess.map(BackupNote.when)) { BackupSettingsView() }
                .accessibilityIdentifier("settings.backup")
                .settingsAnchor(.backup)
            }
            // On iPhone and iPad it is in Privacy, with the other switches about who sees what.
            AppLockSettingsSection()
            // Only the main profile's library syncs (#1456).
            if store.profile.isMain {
                ICloudSyncSection(anchored: true)
                // Next to the other sync: what's watched, checked in on Trakt (#2957). Builds without a Trakt app ID
                // used to hide the entry entirely; it now shows greyed out with why, instead of vanishing (#3116).
                // Hiding it may have been deliberate — a keyless entry does nothing — but a missing entry reads as a bug.
                Section {
                    FormLink(symbol: "list.and.film", tint: .red, title: L10n.text("Trakt"),
                        value: Trakt.isAvailable ? nil : L10n.text("Not Available")) { TraktAccountView() }
                    .disabled(!Trakt.isAvailable)
                    .settingsAnchor(.trakt)
                    .accessibilityIdentifier("settings.trakt")
                } footer: {
                    if !Trakt.isAvailable { Text(L10n.text("This build has no Trakt key, so Trakt sign-in is unavailable.")) }
                }
                // Comics and novels: their scores, and what was read.
                Section {
                    FormLink(symbol: "books.vertical", tint: .pink, title: L10n.text("Bangumi")) { BangumiAccountView() }
                        .settingsAnchor(.bangumi)
                        .accessibilityIdentifier("settings.bangumi")
                }
            }

        }
        if showing(.appearance) {
            Section {
                FormLink(symbol: AppSection.home.icon, tint: Brand.cyan, title: L10n.text("Watch Now")) { WatchNowSettingsView() }
                .settingsAnchor(.watchNow)
                if AppIcons.isAvailable {
                    FormLink(symbol: "paintpalette.fill", tint: .pink, title: L10n.text("App Icon"), value: AppIcons.shared.title) { AppIconSettingsView() }
                    .accessibilityIdentifier("settings.appIcon")
                    .settingsAnchor(.appIcon)
                }
                FormLink(symbol: "swatchpalette.fill", tint: .purple, title: L10n.text("Color Theme"), value: ColorThemes.shared.current.title) {
                    ColorThemeSettingsView()
                }
                .accessibilityIdentifier("settings.colorTheme")
                .settingsAnchor(.colorTheme)
                Picker(selection: $appearance) {
                    Text(L10n.text("System")).tag("system")
                    Text(L10n.text("Light")).tag("light")
                    Text(L10n.text("Dark")).tag("dark")
                } label: {
                    FormLabel(symbol: "circle.lefthalf.filled", tint: .gray, title: L10n.text("Appearance"))
                }
                .accessibilityIdentifier("settings.appearance")
                .settingsAnchor(.appearance)
                HeroTintSettingRow()
                HomeHeroPosterSettingRow()
                IconStylePicker()
                // Which sites' scores a title shows (#5393): all of them until some are turned off.
                FormLink(symbol: "star.circle.fill", tint: .yellow, title: L10n.text("Rating Sources")) { RatingSitesView() }
                .accessibilityIdentifier("settings.ratingSources")
                .settingsAnchor(.ratingSources)
                FormLink(symbol: "4k.tv.fill", tint: .orange, title: L10n.text("Media Badges"),
                    value: L10n.text(showsMediaBadges ? "On" : "Off")) { MediaBadgesView() }
                .accessibilityIdentifier("settings.mediaBadges")
                .settingsAnchor(.mediaBadges)
                Toggle(isOn: $hidesStore) {
                    FormLabel(symbol: "bag.fill", tint: .orange, title: L10n.text("Hide Store"),
                              subtitle: L10n.text("Takes the store entry out of Settings."))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.hideStore")
                .settingsAnchor(.hideStore)
                CoverShapePicker()
                FullPosterTitlesToggle()
                WatchNowHeroTitlePicker()
                Picker(selection: Binding<AppSection?>(get: { store.launchesOnLastPage ? nil : store.launchSection ?? .home },
                                                   set: { if let section = $0 { store.launchSection = section } else { store.launchOnLastPage() } })) {
                    ForEach(AppSection.launchChoices.filter { !store.hiddenSections.contains($0) }) { Text($0.title).tag(Optional($0)) }
                    Text(L10n.text("Last Opened Page")).tag(AppSection?.none)
                } label: {
                    FormLabel(symbol: "house.fill", tint: .gray, title: L10n.text("Launch Page"))
                }
                .accessibilityIdentifier("settings.launchPage")
                .settingsAnchor(.launchPage)
                LaunchRecommendationSetting()
                // As Chrome's Warn Before Quitting: a stray ⌘Q doesn't close the app (#6078).
                Toggle(isOn: $holdsToQuit) {
                    FormLabel(symbol: "power", tint: .red, title: L10n.text("Hold ⌘Q to Quit"),
                        subtitle: L10n.text("A quick ⌘Q only says to hold it; holding it for a moment quits. Quit in the menu bar quits at once."))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.holdToQuit")
                .settingsAnchor(.holdToQuit)
                // iPhone and iPad list the app's language in the Settings app; on the Mac it is hidden deep in System
                // Settings, so it is picked here.
                languagePickerRows
            }
        }
        if showing(.playback) {
            Section {
                if store.extrasUnlocked {
                    Toggle(isOn: $showsDanmaku) {
                        FormLabel(symbol: "text.bubble.fill", tint: .teal, title: L10n.text("Show Danmaku"), subtitle: danmakuNote)
                    }
                    .settingsSwitch()
                    .settingsAnchor(.showDanmaku)
                    FormLink(symbol: "slider.horizontal.3", tint: .teal, title: L10n.text("Danmaku Settings")) { DanmakuSettingsView() }
                    .accessibilityIdentifier("settings.danmakuSettings")
                    .settingsAnchor(.danmakuSettings)
                    Toggle(isOn: $receivesCasts) {
                        FormLabel(symbol: "tv.and.mediabox.fill", tint: BilibiliMark.blue, title: L10n.text("Cast from the Bilibili App"),
                            subtitle: L10n.text("With your phone on the same network, tap the TV button in a Bilibili video and choose %@.", L10n.text("Yingxia")))
                    }
                    .settingsSwitch()
                    .onChange(of: receivesCasts) { _, on in
                        if on { BilibiliCastController.shared.start(store) } else { BilibiliCastController.shared.stop() }
                    }
                    .settingsAnchor(.bilibiliCast)
                }
                Toggle(isOn: $receivesPlayOn) {
                    FormLabel(symbol: "play.tv.fill", tint: Brand.indigo, title: L10n.text("Play from Other Devices"),
                        subtitle: L10n.text("With Yingxia open here, your other devices on the same network can send it what they play: tap Play On in their player."))
                }
                .settingsSwitch()
                .onChange(of: receivesPlayOn) { _, on in
                    if on { PlayOnController.shared.start(store) } else { PlayOnController.shared.stop() }
                }
                .settingsAnchor(.playOn)
                // Minutes of the playing video read ahead to storage, never memory (#7218, #6700, #1522, #6231).
                Picker(selection: $bufferAhead) {
                    ForEach(BufferAhead.choices, id: \.self) { Text(BufferAhead.label($0)).tag($0) }
                } label: {
                    FormLabel(symbol: "internaldrive.fill", tint: .indigo, title: L10n.text("Buffer Ahead"),
                              subtitle: BufferAhead.note(cap: BufferAhead.diskCap(for: bufferCap)))
                }
                .settingsAnchor(.playbackRow("bufferAhead"))
                // The most storage those minutes may take (#11014).
                Picker(selection: $bufferCap) {
                    ForEach(BufferAhead.capChoices, id: \.self) { Text(BufferAhead.capLabel($0)).tag($0) }
                } label: {
                    FormLabel(symbol: "internaldrive.fill", tint: .indigo, title: L10n.text("Buffer Storage Limit"))
                }
                .disabled(bufferAhead == 0)
                .settingsAnchor(.playbackRow("bufferCap"))
                // A video's page plays by itself (#6671), as on iPhone and iPad; off unless turned on here.
                Toggle(isOn: $autoPlays) {
                    FormLabel(symbol: "play.fill", tint: .pink, title: L10n.text("Play Automatically"),
                        subtitle: L10n.text("With Play Automatically on, a video of one episode starts as soon as its page opens."))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.watchAutoPlay")
                .settingsAnchor(.playbackRow("autoPlay"))
                // Needs Play Automatically: reads off while that is off, and keeps the choice for when it is on again (#9601).
                Toggle(isOn: Binding(get: { autoPlays && autoPlaysSeries }, set: { autoPlaysSeries = $0 })) {
                    FormLabel(symbol: "play.rectangle.on.rectangle.fill", tint: .pink, title: L10n.text("Play Series Automatically"),
                        subtitle: L10n.text("With Play Series Automatically on, a series also starts as soon as its page opens, at the episode you stopped at or its first episode."))
                }
                .settingsSwitch()
                .disabled(!autoPlays)
                .accessibilityIdentifier("settings.watchAutoPlaySeries")
                .settingsAnchor(.playbackRow("autoPlaySeries"))
                // The last episode or a film ended: the player window closes, as Apple TV's player does (#1827, #8293).
                Toggle(isOn: $returnsToPageAtEnd) {
                    FormLabel(symbol: "arrow.uturn.backward", tint: .teal, title: L10n.text("Return to Video Page at End"),
                        subtitle: PlaybackEndReturn.note)
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.returnsToPageAtEnd")
                .settingsAnchor(.playbackRow("returnsAtEnd"))
                // Optional 0.1× steps for people who find the standard speeds too far apart (#4032).
                Toggle(isOn: $fineSpeedControl) {
                    FormLabel(symbol: "slider.horizontal.3", tint: .orange, title: L10n.text("Fine Playback Speed"),
                        subtitle: L10n.text("Offer 0.1× steps from 0.5× to 2× in the player and here."))
                }
                .settingsSwitch()
                // Turning fine steps off can leave the picker below showing a speed its menu no longer offers.
                .onChange(of: fineSpeedControl) { _, _ in startSpeed = PlaybackSpeed.load() }
                .settingsAnchor(.playbackRow("fineSpeed"))
                // The speed every new title starts at, as on iPhone and iPad (the player's own menu changes this title's).
                Picker(selection: Binding(get: { startSpeed }, set: { startSpeed = $0; PlaybackSpeed.save($0) })) {
                    ForEach(PlaybackSpeed.menuSpeeds(), id: \.self) { Text(PlaybackSpeed.speedLabel($0)).tag($0) }
                } label: {
                    FormLabel(symbol: "speedometer", tint: .orange, title: L10n.text("Start Speed"),
                        subtitle: L10n.text("Each new title starts at this speed. A speed you pick in the player is remembered for that title and its episodes."))
                }
                .onAppear { startSpeed = PlaybackSpeed.load() }
                .accessibilityIdentifier("settings.playbackSpeed")
                .settingsAnchor(.startSpeed)
                // Hides recognized fast lines when another line remains (#4447).
                Toggle(isOn: $hideFastLines) {
                    FormLabel(symbol: "speedometer", tint: .orange, title: L10n.text("Hide Fast Lines"),
                        subtitle: L10n.text("Hides lines labeled as fast, such as 极速 or 流畅, when another line remains. Unrecognized labels stay visible."))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.hideFastLines")
                .settingsAnchor(.playbackRow("hideFastLines"))
                // A ratio for landscape videos and another for portrait ones (#10776).
                Toggle(isOn: $aspectByOrientation) {
                    FormLabel(symbol: "rectangle.landscape.rotate", tint: .indigo, title: L10n.text("Aspect Ratio by Orientation"),
                        subtitle: L10n.text("Remember a picture aspect ratio for landscape videos and another for portrait videos."))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.aspectByOrientation")
                .settingsAnchor(.playbackRow("aspectByOrientation"))
                PreferredCloudLineRow()
                    .accessibilityIdentifier("settings.preferredCloudLine")
                    .settingsAnchor(.playbackRow("preferredCloudLine"))
                Toggle(isOn: $showsSkipButton) {
                    FormLabel(symbol: "arrow.right.to.line", tint: .mint, title: L10n.text("Skip intro / outro"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.button.skip")
                .settingsAnchor(.playbackRow("buttonSkip"))
                // The desktop player's skip buttons step by this much.
                Picker(selection: Binding(get: { SkipInterval.seconds(skipInterval) }, set: { skipInterval = $0 })) {
                    ForEach(SkipInterval.choices, id: \.self) { Text(L10n.text("%lld s", Int($0))).tag($0) }
                } label: {
                    FormLabel(symbol: SkipInterval.symbol(forward: true, seconds: skipInterval), tint: .blue,
                        title: L10n.text("Skip Interval"))
                }
                .accessibilityIdentifier("settings.skipInterval")
                .settingsAnchor(.playbackRow("skipInterval"))
                // Holding the right arrow key plays at this speed until it is let go. No Off here: the key still
                // speeds up when the iPhone's touch-and-hold is off (#1149), so an Off set there reads as the standard.
                Picker(selection: Binding(get: { SpeedBoost.isOn(holdSpeed) ? holdSpeed : SpeedBoost.standard },
                        set: { holdSpeed = $0 })) {
                    ForEach(SpeedBoost.startRates, id: \.self) { Text($0.formatted(.number.precision(.fractionLength(0...2))) + "×").tag($0) }
                } label: {
                    FormLabel(symbol: "forward.fill", tint: .orange, title: L10n.text("Touch and Hold Speed"),
                        subtitle: L10n.text("Hold the right arrow key to play at this speed."))
                }
                .accessibilityIdentifier("settings.holdSpeed")
                .settingsAnchor(.playbackRow("holdSpeed"))
                // Ad segments are cut in the proxy unless this is off, as on iPhone and iPad; a source
                // cut wrongly can be let through here instead of on another device.
                Toggle(isOn: $skipsAds) {
                    FormLabel(symbol: "forward.end.fill", tint: .red, title: L10n.text("Skip Ad Segments"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.skipAds")
                .settingsAnchor(.playbackRow("skipAds"))
                Toggle(isOn: $showsCloudflareChecks) {
                    FormLabel(symbol: "person.crop.circle.badge.checkmark", tint: .green, title: L10n.text("Show Cloudflare Checks"), subtitle: SettingsNote.cloudflareChecks)
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.cloudflareChecks")
                .settingsAnchor(.playbackRow("cloudflareChecks"))
                // Cached episodes (Library › Offline Cache) keep one ahead (#2492).
                Toggle(isOn: $cachesNext) {
                    FormLabel(symbol: "arrow.down.circle.fill", tint: .blue, title: L10n.text("Cache the Next Episode Automatically"), subtitle: L10n.text("Halfway through a cached episode, the next one is cached too."))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.cachesNext")
                .settingsAnchor(.playbackRow("cachesNext"))
                // Where people look for it first (#1488): the switch, and where each title's times are set.
                Toggle(isOn: $skipsIntros) {
                    FormLabel(symbol: "arrow.right.to.line", tint: .mint, title: L10n.text("Automatically skip intro and outro"), subtitle: SettingsNote.introOutro)
                }
                .settingsSwitch()
                .onAppear { skipsIntros = EpisodeSkipSettings.isAutomatic(defaults: store.playbackDefaults) }
                .onChange(of: skipsIntros) { _, on in EpisodeSkipSettings.setAutomatic(on, defaults: store.playbackDefaults) }
                .settingsAnchor(.skipIntroOutro)
                // Off unless chosen: each lookup tells three outside services what plays (#2653).
                Toggle(isOn: $looksUpSkipTimes) {
                    FormLabel(symbol: "globe", tint: .mint, title: L10n.text("Look Up Intro and Outro Times Online"), subtitle: L10n.text("Looks up a TV episode's or movie's intro and outro times in TheIntroDB, IntroDB and TheOtherDB, which then learn what you play. Their times show a Skip button; they don't skip by themselves."))
                }
                .settingsSwitch()
                .settingsAnchor(.playbackRow("lookUpSkipTimes"))
                // Off unless chosen: recognising reads each episode's opening and ending sound again.
                Toggle(isOn: $detectsSkipTimes) {
                    FormLabel(symbol: "waveform", tint: .mint, title: L10n.text("Detect Repeated Intros and Outros"), subtitle: L10n.text("Compares the sound of each episode's opening and ending on this device to find the part that repeats, from the second episode on, then skips it or shows a Skip button. Nothing is uploaded. Each episode's ends are read from the source once more, which uses extra data, so it doesn't run on cellular."))
                }
                .settingsSwitch()
                .settingsAnchor(.playbackRow("fingerprintSkip"))
                FormLink(symbol: "circle.dotted", tint: .indigo, title: L10n.text("Loading Animation")) { LoadingAnimationSettingsView() }
                .settingsAnchor(.playbackRow("loadingAnimation"))
                FormLink(symbol: "play.fill", tint: Brand.indigo, title: L10n.text("Play a URL")) { PlayURLView() }
                .settingsAnchor(.playURL)
            } header: {
                Text(L10n.text("Playback"))
            }
        }

        if showing(.player) {
            Section {
                Toggle(isOn: $showsPlaybackInfo) {
                    FormLabel(symbol: "info.circle.fill", tint: .blue, title: L10n.text("Show Video Info"), subtitle: SettingsNote.playbackInfo)
                }
                .settingsSwitch()
                .settingsAnchor(.showVideoInfo)
                // Each time it shows, it goes again after this long (#3035).
                if showsPlaybackInfo {
                    Picker(selection: $infoHideAfter) {
                        Text(L10n.text("Never")).tag(0.0)
                        ForEach(PlaybackInfoHide.choices, id: \.self) { Text(L10n.text("%g s", $0)).tag($0) }
                    } label: {
                        FormLabel(symbol: "timer", tint: .blue, title: L10n.text("Hide Video Info After"))
                    }
                    .settingsAnchor(.playbackRow("infoHideAfter"))
                }
                // Just the speed, apart from the full info (#2261, #6831).
                Toggle(isOn: $showsNetworkSpeed) {
                    FormLabel(symbol: "speedometer", tint: .orange, title: L10n.text("Show Network Speed"), subtitle: L10n.text("Shows the download speed and the video's bitrate on one small line in a corner of the player."))
                }
                .settingsSwitch()
                .settingsAnchor(.playbackRow("networkSpeed"))
                // Off, the line comes and goes with the controls (#7642).
                if showsNetworkSpeed {
                    Toggle(isOn: $alwaysShowsNetworkSpeed) {
                        FormLabel(symbol: "pin.fill", tint: .orange, title: L10n.text("Always Show"))
                    }
                    .settingsSwitch()
                    .settingsAnchor(.playbackRow("networkSpeedAlways"))
                }
                // Smaller artwork on cellular data (#5855); Wi-Fi keeps the full size.
                Toggle(isOn: $dataSaver) {
                    FormLabel(symbol: "antenna.radiowaves.left.and.right", tint: .green, title: L10n.text("Data Saver"),
                              subtitle: L10n.text("On cellular or other expensive networks, TMDB pictures load at a lower size. Wi-Fi keeps full quality."))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.dataSaver")
                .settingsAnchor(.playbackRow("dataSaver"))
                // How the tags over the seek bar look, and which show (#3935); the player's menu turns them off.
                FormLink(symbol: "tag.fill", tint: .blue, title: L10n.text("Video Tag Style")) { PlaybackTagStyleView() }
                .settingsAnchor(.playbackRow("tagStyle"))
                Picker(selection: Binding(get: { MacPlayerWindowSize(rawValue: playerWindowSize) ?? .keep },
                        set: { playerWindowSize = $0.rawValue })) {
                    ForEach(MacPlayerWindowSize.allCases, id: \.self) { Text($0.title).tag($0) }
                } label: {
                    FormLabel(symbol: "rectangle.expand.vertical", tint: .indigo,
                        title: L10n.text("Default Window Size"),
                        subtitle: L10n.text("The size a new player window opens at: the size it had last time, a multiple of the video's own pixel size, or the largest size that fits the screen."))
                }
                .accessibilityIdentifier("settings.playerWindowSize")
                .settingsAnchor(.playerWindowSize)
                Picker(selection: $menuBarStyle) {
                    ForEach(MacMenuBarStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                } label: {
                    FormLabel(symbol: "rectangle.tophalf.inset.filled", tint: .teal, title: L10n.text("Menu Bar Playback Style"),
                        subtitle: MacMenuBarStyle.note)
                }
                .accessibilityIdentifier("settings.menuBarStyle")
                .settingsAnchor(.playbackRow("menuBarStyle"))
                // The player's buttons on Liquid Glass, or Classic with none (#3453). Liquid Glass unless chosen.
                Picker(selection: $controlsStyle) {
                    ForEach(PlayerControlsStyle.allCases) { Text($0.title).tag($0.rawValue) }
                } label: {
                    FormLabel(symbol: "circle.circle", tint: .indigo, title: L10n.text("Controls Style"),
                        subtitle: L10n.text("Classic draws the player's buttons without Liquid Glass."))
                }
                .accessibilityIdentifier("settings.controlsStyle")
                .settingsAnchor(.playbackRow("controlsStyle"))
                // The controls stay up instead of fading while a video plays, as on iPhone and iPad.
                Toggle(isOn: $keepsControlsVisible) {
                    FormLabel(symbol: "eye.fill", tint: .blue, title: L10n.text("Keep Controls Visible"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.keepControlsVisible")
                .settingsAnchor(.playbackRow("keepControls"))
                // How long the controls stay up after the last interaction. 0 is the desktop's own delay.
                // A 3.5 s value saved before that choice was removed reads as 3 s (#6873).
                Picker(selection: Binding(get: { PlayerControlsHideDelay.normalized(controlsHideDelay) }, set: { controlsHideDelay = $0 })) {
                    Text(L10n.text("Default")).tag(0.0)
                    ForEach(PlayerControlsHideDelay.choices, id: \.self) { Text(L10n.text("%g s", $0)).tag($0) }
                } label: {
                    FormLabel(symbol: "timer", tint: .blue, title: L10n.text("Controls Hide After"))
                }
                .accessibilityIdentifier("settings.controlsHideDelay")
                .settingsAnchor(.playbackRow("controlsHideDelay"))
                .onAppear { PlayerControlsHideDelay.migrate() }
            } header: {
                Text(L10n.text("Player"))
            }
        }
        if showing(.subtitles) {
            Section {
                FormLink(symbol: "captions.bubble.fill", tint: .orange, title: L10n.text("Subtitle Style")) { SubtitleStyleView() }
                .settingsAnchor(.subtitleStyle)
                FormLink(symbol: "text.magnifyingglass", tint: .orange, title: L10n.text("Subtitle Sources")) { SubtitleSourcesView() }
                .settingsAnchor(.subtitleSources)
                // Which languages online subtitle search shows, in what order (#6262).
                FormLink(symbol: "character.bubble", tint: .orange, title: L10n.text("Subtitle Languages")) { SubtitleLanguagesView() }
                .settingsAnchor(.subtitleLanguages)
                // The subtitle kinds automatic picking tries, in the viewer's order (#8289).
                FormLink(symbol: "list.bullet", tint: .orange, title: L10n.text("Subtitle Priority")) { SubtitlePriorityView() }
                .settingsAnchor(.subtitlePriority)
                SubtitleTranslationEnginePicker()
                .settingsAnchor(.translationEngine)
            } header: {
                Text(L10n.text("Subtitles"))
            }
        }
        if showing(.liveTV) {
            Section {
                // Live TV opens on the channel watched last (#3985).
                Toggle(isOn: $playsLastChannel) {
                    FormLabel(symbol: "dot.radiowaves.left.and.right", tint: .red, title: L10n.text("Play Last Channel"), subtitle: L10n.text("With Play Last Channel on, opening Live TV plays the channel you watched last, from the same playlist."))
                }
                .settingsSwitch()
                .settingsAnchor(.playbackRow("liveLastChannel"))
                if playsLastChannel {
                    Toggle(isOn: $startsWithoutWaiting) {
                        FormLabel(symbol: "bolt.fill", tint: .orange, title: L10n.text("Start Without Waiting"), subtitle: L10n.text("With Start Without Waiting on, the channel starts after four seconds even if its playlist is still loading. The other channels appear once it has."))
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.liveLastChannelQuick")
                }
                // Whether favorited live rooms are on the air, on the Favorites page.
                Toggle(isOn: $showsOnAirBadges) {
                    FormLabel(symbol: "checkmark.seal.fill", tint: .green, title: L10n.text("On-Air Badges"), subtitle: L10n.text("With On-Air Badges on, favorited live rooms show whether they are broadcasting."))
                }
                .settingsSwitch()
                .settingsAnchor(.playbackRow("liveOnAirBadges"))
                // A channel's lines quickest first, in the player's list (#5516).
                Toggle(isOn: $sortsLines) {
                    FormLabel(symbol: "speedometer", tint: .blue, title: L10n.text("Sort Lines by Response Time"), subtitle: L10n.text("With Sort Lines by Response Time on, a channel's lines are listed quickest first. Lines not measured in the last five minutes are measured when the channel opens."))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.liveSortLines")
                .settingsAnchor(.playbackRow("liveSortLines"))
                // Same-named channels of different playlists as one channel with all their lines (#5947, #5516).
                Toggle(isOn: $mergesPlaylists) {
                    FormLabel(symbol: "arrow.triangle.merge", tint: .indigo, title: L10n.text("Merge Channels Across Playlists"), subtitle: L10n.text("With Merge Channels Across Playlists on, a channel also gets the lines of channels with the same name in your other playlists, and the player moves to the next line when one fails."))
                }
                .settingsSwitch()
                .onChange(of: mergesPlaylists) { _, _ in store.refreshLiveLineIndex() }
                .settingsAnchor(.playbackRow("liveMergePlaylists"))
                ChannelLogoAddressRow().settingsAnchor(.playbackRow("liveLogoAddress"))
            } header: {
                Text(L10n.text("Live TV"))
            }
        }
        if showing(.picture) {
            Section {
                // What plays when a source offers several qualities, instead of asking on every new source (#2609, #1708).
                Picker(selection: Binding(get: { QualityDefault(rawValue: qualityDefault) ?? .standard }, set: { qualityDefault = $0.rawValue })) {
                    ForEach(QualityDefault.allCases, id: \.self) { Text($0.title).tag($0) }
                } label: {
                    FormLabel(symbol: "sparkles.tv", tint: .purple, title: L10n.text("Default Quality"), subtitle: QualityDefault.note)
                }
                .accessibilityIdentifier("settings.qualityDefault")
                .settingsAnchor(.videoQuality)
                // Dolby Vision 7 with a full enhancement layer: both layers composed in AetherEngine (Docs/dolby-vision-fel.md).
                if DolbyVisionFEL.offered(aetherRuns: AetherEngineLoader.isAvailable) {
                    Toggle(isOn: $composesDolbyVisionFEL) {
                        FormLabel(symbol: "rectangle.stack.fill", tint: .indigo, title: L10n.text("Full Dolby Vision (FEL)"),
                            subtitle: DolbyVisionFEL.note)
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.dolbyVisionFEL")
                    .settingsAnchor(.playbackRow("dolbyVisionFEL"))
                }
                // TrueHD Atmos and DTS:X with their heights, in AetherEngine (Docs/object-audio.md).
                if ObjectAudio.offered(aetherRuns: AetherEngineLoader.isAvailable) {
                    Toggle(isOn: $rendersObjectAudio) {
                        FormLabel(symbol: "waveform", tint: .pink, title: L10n.text("Lossless Atmos & DTS:X"), subtitle: ObjectAudio.note)
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.objectAudio")
                    .settingsAnchor(.playbackRow("objectAudio"))
                }
                // Surround as binaural stereo on headphones, in AetherEngine (Docs/object-audio.md).
                if AetherEngineLoader.isAvailable {
                    Toggle(isOn: $surroundsHeadphones) {
                        FormLabel(symbol: "headphones", tint: .purple, title: L10n.text("Surround on Headphones"), subtitle: HeadphoneSurround.note)
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.headphoneSurround")
                    .settingsAnchor(.playbackRow("headphoneSurround"))
                }
            } header: {
                Text(L10n.text("Picture"))
            }
            if VideoEnhancement.offered {
                Section {
                    if VideoEnhancement.canUpscale {
                        Toggle(isOn: $upscalesVideo) {
                            FormLabel(symbol: "wand.and.sparkles", tint: .purple, title: L10n.text("Sharper Picture"), subtitle: upscaleNote)
                        }
                        .settingsSwitch()
                        .settingsAnchor(.sharperPicture)
                        if upscalesVideo { VideoUpscalerPicker() }
                    }
                    if VideoEnhancement.canSmooth {
                        Toggle(isOn: $smoothsVideo) {
                            FormLabel(symbol: "film.stack", tint: .indigo, title: L10n.text("Smooth Motion (60 fps)"), subtitle: smoothNote)
                        }
                        .settingsSwitch()
                        .settingsAnchor(.smoothMotion)
                    }
                    if VideoEnhancement.canConvertHDR {
                        Toggle(isOn: $convertsToHDR) {
                            FormLabel(symbol: "sun.max", tint: .orange, title: L10n.text("SDR to HDR"), subtitle: hdrNote)
                        }
                        .settingsSwitch()
                        .settingsAnchor(.sdrToHDR)
                        if convertsToHDR { HDRStrengthPicker(note: VideoEnhancement.hdrStrengthNote) }
                    }
                } header: {
                    Text(L10n.text("Picture"))
                } footer: {
                    EnhancementPausedNote()
                }
            }
        }
        if showing(.advanced) {
            Section {
                // An AI/agent feature, not appearance (#10943): it sits with the other advanced tools.
                FormLink(symbol: "sparkles", tint: Brand.cyan, title: L10n.text("Assistant"), value: L10n.text(assistantOn ? "On" : "Off")) {
                    AssistantSettingsView()
                }
                .accessibilityIdentifier("settings.assistant")
                .settingsAnchor(.assistant)
                FormLink(symbol: "internaldrive", tint: .blue, title: L10n.text("Local Cache")) { CacheSettingsView() }
                .settingsAnchor(.localCache)
                // Files that stay until they are deleted, so not part of the cache (#11006).
                FormLink(symbol: "cpu", tint: .teal, title: L10n.text("Downloaded Models")) { AIModelsView() }
                .accessibilityIdentifier("settings.aiModels")
                .settingsAnchor(.aiModels)
                if store.extrasUnlocked {
                    FormLink(symbol: "cpu.fill", tint: .orange, title: L10n.text("JAR Runtime and Compatibility")) { RuntimeView() }
                    .settingsAnchor(.jarRuntime)
                }
                FormLink(symbol: "doc.text.magnifyingglass", tint: .gray, title: L10n.text("Diagnostic Logs")) { DiagnosticsView() }
                .settingsAnchor(.diagnostics)
                Toggle(isOn: $sendsErrorReports) {
                    FormLabel(symbol: "ladybug.fill", tint: .red, title: L10n.text("Send Error Reports"), subtitle: errorReportsNote)
                }
                .settingsSwitch()
                .onChange(of: sendsErrorReports) { _, on in if !on { ErrorReports.shared.discard() } }
                .settingsAnchor(.errorReports)
                Toggle(isOn: $looksUpTMDB) {
                    FormLabel(symbol: "film.stack.fill", tint: .teal, title: L10n.text("Look Up Titles on TMDB"), subtitle: tmdbNote)
                }
                .settingsSwitch()
                .settingsAnchor(.tmdbLookup)
                Toggle(isOn: $keepsSourceIntro) {
                    FormLabel(symbol: "text.alignleft", tint: .teal, title: L10n.text("Keep the Source's Own Intro"))
                }
                .settingsSwitch()
                .settingsAnchor(.keepSourceIntro)
                Toggle(isOn: $proxiesMetadata) {
                    FormLabel(symbol: "network", tint: .indigo, title: L10n.text("Load Pictures and Info Through Yingxia"), subtitle: metadataProxyNote)
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.metadataProxy")
                .settingsAnchor(.metadataProxy)
            } header: {
                Text(L10n.text("Advanced"))
            }
        }
    }
    #else
    @ViewBuilder private var iosSettingsContent: some View {
        heroSection
        // The library and where it lives, one line each with its state on the right, as in the Settings app.
        Section {
            Button { openSection(.sites) } label: {
                HStack(spacing: 8) {
                    FormLabel(symbol: "square.grid.2x2.fill", tint: .indigo, title: L10n.text("Sources & Accounts"))
                        .foregroundStyle(.primary).lineLimit(1).layoutPriority(1)
                    Spacer(minLength: 8)
                    // The count alone, as the Settings app's values are: the row's name says what it counts.
                    if !store.subscriptions.isEmpty {
                        Text(store.subscriptions.count, format: .number).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .formRowButton()
            .tint(.primary)
            .accessibilityIdentifier("settings.sources")
            .settingsAnchor(.sources)
            FormLink(symbol: "person.2.fill", tint: .teal, title: L10n.text("Profiles"), value: store.profile.title) { ProfilesView() }
                .settingsAnchor(.profiles)
            FormLink(symbol: "externaldrive.badge.timemachine", tint: .indigo, title: L10n.text("Backup & Restore"),
                     value: BackupCenter.shared.lastSuccess.map(BackupNote.when)) { BackupSettingsView() }
                .accessibilityIdentifier("settings.backup")
                .settingsAnchor(.backup)
        } header: {
            Text(L10n.text("Library"))
        }
        // Two tiles side by side, so the way to the developer reads as a place, not two more rows.
        Section {
            HStack(spacing: 12) {
                // Pushed onto the stack's path via `openRoute`, not `navigationDestination(isPresented:)`: on
                // iOS 17 a boolean destination on a pushed Settings page inside a path-bound NavigationStack
                // loops layout/updates forever until jetsam kills the app (#2527).
                Button { openRoute?(Route { AnyView(FeedbackView()) }) } label: {
                    SettingsTile(symbol: "bubble.left.and.text.bubble.right.fill", tint: Brand.indigo, title: L10n.text("Send Feedback"),
                                 subtitle: L10n.text("Report a problem or share an idea"))
                }
                Button { openURL(Support.telegram) } label: {
                    SettingsTile(symbol: "paperplane.fill", tint: Brand.cyan, title: L10n.text("Telegram Group"),
                                 subtitle: L10n.text("Chat with the developer and other users"), external: true)
                }
            }
            // Its own style per button, so each tile takes its own taps rather than the row's.
            .buttonStyle(SettingsCardButtonStyle())
            .settingsCardRow()
            .settingsAnchor(.feedback)
        } header: {
            Text(L10n.text("Help & Feedback"))
        }
        Section {
            // Local Cache is the storage card at the top; the downloaded models sit here with the
            // other advanced tools, not inside it (#11006).
            FormLink(symbol: "cpu", tint: .teal, title: L10n.text("Downloaded Models")) { AIModelsView() }
                .accessibilityIdentifier("settings.aiModels")
                .settingsAnchor(.aiModels)
            FormLink(symbol: "play.fill", tint: Brand.indigo, title: L10n.text("Play a URL")) { PlayURLView() }
                .settingsAnchor(.playURL)
            if store.extrasUnlocked {
                FormLink(symbol: "cpu.fill", tint: .orange, title: L10n.text("JAR Runtime and Compatibility")) { RuntimeView() }
                    .settingsAnchor(.jarRuntime)
            }
            FormLink(symbol: "doc.text.magnifyingglass", tint: .gray, title: L10n.text("Diagnostic Logs")) { DiagnosticsView() }
                .settingsAnchor(.diagnostics)
            // The two switches that send something off the device, with their notes, on a page of their own.
            FormLink(symbol: "hand.raised.fill", tint: .blue, title: L10n.text("Privacy")) { PrivacySettingsView() }
                .settingsAnchor(.privacy)
        } header: {
            Text(L10n.text("Advanced"))
        }
        // As in the Settings app: one-line rows with their state on the right, and the notes under
        // each group instead of a second line and a small link inside the row.
        Section {
            // The app itself: its icon, name and version, and the update state on the right; a tap checks for an
            // update, or shows the one that's waiting. Builds without an update channel show the app alone.
            if Updates.channel != .none {
                Button {
                    if updates.available.isEmpty { Task { await updates.check(manual: true) } } else { updates.show() }
                } label: { appRow(status: true) }
                // Rows that act in place still read like the rows around them, not like links.
                .tint(.primary)
                .disabled(updates.checking)
                .settingsAnchor(.softwareUpdate)
            } else {
                appRow(status: false)
            }
            if !updates.currentNotes.isEmpty {
                Button(action: updates.showCurrentNotes) {
                    HStack(spacing: 8) {
                        FormLabel(symbol: "sparkles", tint: .purple, title: L10n.text("What's New in Version %@", updates.displayVersion))
                            .foregroundStyle(.primary).lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                }
                .tint(.primary)
                .settingsAnchor(.releaseNotes)
            }
            if !updates.history.isEmpty {
                FormLink(symbol: "clock.arrow.circlepath", tint: .indigo, title: L10n.text("What's New in Earlier Versions")) { ReleaseHistoryView(releases: updates.history) }
            }
            // The official site where About readers look for it, and one tap to pass it on (#7572).
            Link(destination: Brand.website) {
                FormLabel(symbol: "globe", tint: .blue, title: L10n.text("Official Website"), subtitle: "www.getmegaportal.com")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .tint(.primary)
            .accessibilityIdentifier("settings.website")
            .settingsAnchor(.website)
            ShareLink(item: Brand.website) {
                FormLabel(symbol: "square.and.arrow.up", tint: .green, title: L10n.text("Share Yingxia"))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .tint(.primary)
            .accessibilityIdentifier("settings.share")
            .settingsAnchor(.shareApp)
            FormLink(symbol: "doc.plaintext.fill", tint: .gray, title: L10n.text("Open Source Licenses")) { LicensesView() }
                .settingsAnchor(.licenses)
        } header: {
            Text(L10n.text("About"))
        } footer: {
            VStack(alignment: .leading, spacing: 0) {
                if Updates.channel != .none {
                    if let title = updates.availableTitle { Text(title) }
                    else if let checked = updates.lastChecked { Text(L10n.text("Last checked %@", checked.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: L10n.locale)))) }
                }
                // The page ends on the copyright, centred, as the hero no longer carries it.
                Text(Brand.copyright).font(.caption2).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity).padding(.top, 28)
            }
        }
        // The thanks read as an appendix: under About, after the version and the licence, so the page
        // leads with the settings and ends with the credit.
        if store.extrasUnlocked { ContributorsSection() }
        if store.extrasUnlocked, AccountStore.shared.proAvailable { SupportersSection() }
    }
    #endif


    @ViewBuilder private var heroSection: some View {
        #if os(iOS)
        // Who is signed in leads, large, like the account card at the top of the Settings app; the app's own name and
        // version are the first row of About. A waiting release is a banner right under the account.
        Section {
            AccountHeaderRow().settingsAnchor(.account)
            // Shown where Supporters is (#6855): not in App Store builds, and with extras unlocked.
            if store.extrasUnlocked, AccountStore.shared.proAvailable { PointsLeaderboardRow() }
        }
        if !hidesStore {
            Section {
                StoreBanner()
                    .buttonStyle(SettingsCardButtonStyle())
                    .settingsCardRow()
                    .settingsAnchor(.store)
            }
        }
        if let title = updates.availableTitle {
            Section {
                Button(action: updates.show) {
                    HStack(spacing: 12) {
                        SettingsIcon(symbol: "gift.fill", tint: Brand.cyan)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).font(.body.weight(.semibold)).foregroundStyle(.primary)
                            Text(L10n.text("New features are waiting for you.")).font(.subheadline).foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(L10n.text("Update")).font(.subheadline.weight(.semibold)).foregroundStyle(Brand.onAccent)
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(Brand.accent, in: Capsule())
                    }
                    .padding(.vertical, 4)
                }
                .tint(.primary)
            }
        }
        // What the app keeps on this device; opens Local Cache.
        Section {
            Button { openRoute?(Route { AnyView(CacheSettingsView()) }) } label: { StorageUsageCard() }
                .buttonStyle(SettingsCardButtonStyle())
                .settingsCardRow()
                .accessibilityIdentifier("settings.storage")
                .settingsAnchor(.localCache)
        }
        // Only the main profile's library syncs (#1456): iCloud and Trakt side by side, each with its state.
        if store.profile.isMain {
            Section {
                HStack(spacing: 12) {
                    Button { openRoute?(Route { AnyView(ICloudSyncSettingsView()) }) } label: {
                        StatusTile(artwork: "k-cloud-blue", title: L10n.text("iCloud Sync"),
                                   status: L10n.text(syncsWithICloud ? "On" : "Off"), on: syncsWithICloud)
                    }
                    .accessibilityIdentifier("settings.iCloud")
                    .settingsAnchor(.iCloudSync)
                    // Builds without a Trakt app ID show it greyed out with why, instead of hiding it (#3116).
                    Button { openRoute?(Route { AnyView(TraktAccountView()) }) } label: {
                        StatusTile(artwork: "k-clapperboard-indigo", title: L10n.text("Trakt"),
                                   status: !Trakt.isAvailable ? L10n.text("Not Available") : L10n.text(traktSignedIn ? "Signed In" : "Not Signed In"),
                                   on: Trakt.isAvailable && traktSignedIn)
                    }
                    .disabled(!Trakt.isAvailable)
                    .accessibilityIdentifier("settings.trakt")
                    .settingsAnchor(.trakt)
                    Button { openRoute?(Route { AnyView(BangumiAccountView()) }) } label: {
                        StatusTile(artwork: "k-library-orange", title: L10n.text("Bangumi"), status: L10n.text(bangumiSignedIn ? "Signed In" : "Not Signed In"), on: bangumiSignedIn)
                    }
                    .accessibilityIdentifier("settings.bangumi")
                    .settingsAnchor(.bangumi)
                }
                .buttonStyle(SettingsCardButtonStyle())
                .settingsCardRow()
            }
        }
        // The app's own pages as a grid of tiles, as a place rather than four more rows.
        Section {
            HStack(spacing: 10) {
                shortcut("k-play-cyan", L10n.text("Watch Now"), id: "settings.watchNow", anchor: .watchNow) { WatchNowSettingsView() }
                shortcut("k-sliders-indigo", L10n.text("Playback"), id: "settings.playback", anchor: .playback) { PlaybackSettingsView() }
                shortcut("k-palette-purple", L10n.text("Appearance"), id: "settings.appearance", anchor: .appearance) { AppearanceSettingsView() }
                shortcut("k-sparkles-indigo", L10n.text("Assistant"), id: "settings.assistant", anchor: .assistant) { AssistantSettingsView() }
            }
            .buttonStyle(SettingsCardButtonStyle())
            .settingsCardRow()
        } header: {
            Text(L10n.text("General"))
        }
        #else
        // As on iOS, the app's name and version sit in About at the bottom (#5511); only a waiting
        // release leads here.
        if let title = updates.availableTitle {
            Section {
                Button(action: updates.show) {
                    LabeledContent {
                        NewBadge()
                    } label: {
                        FormLabel(symbol: "gift.fill", tint: Brand.cyan, title: title,
                                  subtitle: L10n.text("New features are waiting for you."))
                    }
                }.formRowButton()
            }
        }
        #endif
    }

    #if os(iOS)
    /// A tile in the grid of the app's own pages, pushed on the stack like the feedback tile (#2527).
    private func shortcut<Page: View>(_ artwork: String, _ title: String, id: String, anchor: SettingsSearchTarget,
                                      @ViewBuilder page: @escaping @MainActor () -> Page) -> some View {
        Button { openRoute?(Route { AnyView(page()) }) } label: { ShortcutTile(artwork: artwork, title: title) }
            .accessibilityIdentifier(id)
            .settingsAnchor(anchor)
    }

    /// About's first row: the app's icon, name and version, and with `status` the update state on the right.
    private func appRow(status: Bool) -> some View {
        HStack(spacing: 12) {
            AppMark(size: 44)
            VStack(alignment: .leading, spacing: 1) {
                Text(L10n.text("Yingxia")).font(.body.weight(.semibold)).foregroundStyle(.primary)
                if let version { Text(version).font(.subheadline).foregroundStyle(.secondary).monospacedDigit() }
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            if status {
                if updates.checking { ProgressView() }
                else if !updates.available.isEmpty { NewBadge() }
                else if updates.lastChecked == nil { Text(L10n.text("Check Now")).foregroundStyle(.secondary).lineLimit(1) }
                else {
                    Label(L10n.text("Up to Date"), systemImage: "checkmark.seal.fill")
                        .labelStyle(UpToDateLabel()).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
    #endif

    private var danmakuNote: String { SettingsNote.danmaku }
    private var upscaleNote: String { VideoEnhancement.upscaleNote }
    private var smoothNote: String { VideoEnhancement.smoothNote }
    private var hdrNote: String { VideoEnhancement.hdrNote }
    private var tmdbNote: String { SettingsNote.tmdb }
    private var metadataProxyNote: String { SettingsNote.metadataProxy }
    private var supportNote: String { SettingsNote.support }
    private var errorReportsNote: String { SettingsNote.errorReports }

}

enum SettingsSearchTarget: Hashable, Sendable {
    case account
    case store
    /// Hide Store, on the Appearance page (#10968); the switch that hides the store entry above.
    case hideStore
    case appLock
    case feedback
    case telegram
    /// The row that opens the Sources tab, where everything below up to `cloudDrive` now lives.
    case sources
    case subscription(String)
    case hiddenSources
    case hiddenLive
    case arrangeSubscriptions
    case removeSubscriptions
    case addSubscription
    case livePlugins
    case comicSources
    case bookSources
    case extra(SubscriptionExtra)
    case bilibili
    case douyin
    case sourceSignIn(String)
    case cloudDrive
    case sourceVariables
    case profiles
    case backup
    case iCloudSync
    case trakt
    case bangumi
    case watchNow
    /// New Episode Alerts, on the Watch Now page (#3875).
    case followAlerts
    case assistant
    /// Translate with Assistant lives in the player's Subtitles menu; a search for it leads to the Assistant (#3875).
    case subtitleTranslation
    case appIcon
    case colorTheme
    case appearance
    case heroTint
    case homeHeroPoster
    case iconStyle
    case mediaBadges
    /// Expand Category Filters, on the Appearance page (#2113).
    case categoryFilterRows
    /// Cover Shape, on the Appearance page (#4948); not on Apple TV.
    case coverShape
    /// Full titles in scrollable poster grids (#1753); not on Apple TV.
    case fullPosterTitles
    case watchNowHeroTitle
    case contentScript
    case detailScript
    /// Which sites' scores show (#5393), on the Appearance page.
    case ratingSources
    case playback
    case playURL
    case editTabBar
    /// Hide or Show Sections, on the Appearance page (#8740).
    case hiddenSections
    case launchPage
    case backStaysInApp
    case tabBarLabels
    case collapseTabBar
    case language
    case showDanmaku
    case danmakuSettings
    case bilibiliCast
    case playOn
    case showVideoInfo
    case startSpeed
    case videoQuality
    case playerWindowSize
    case skipIntroOutro
    case subtitleStyle
    case subtitleSources
    case subtitleLanguages
    case subtitlePriority
    case translationEngine
    case sharperPicture
    case smoothMotion
    case sdrToHDR
    case localCache
    case aiModels
    case enhanceSongs
    case jarRuntime
    case diagnostics
    case privacy
    case errorReports
    case tmdbLookup
    case keepSourceIntro
    case metadataProxy
    case holdToQuit
    case softwareUpdate
    case autoInstallUpdates
    case releaseNotes
    case website
    case shareApp
    case licenses
    /// A row that lives on the Playback subpage on iPhone/iPad (#3098). The key is its stable identity.
    case playbackRow(String)

    /// The id of its row on the page, which a search result scrolls to. Each setting is drawn once, on the page;
    /// results only point at it. Rows that already had an id for `-qaScrollTo` keep it.
    var anchor: String {
        switch self {
        case .subscription(let address): return "settings.subscription " + address
        case .extra(let extra): return "settings.extra " + extra.id
        case .sourceSignIn(let id): return "settings.signIn " + id
        case .language: return "settings.language"
        case .livePlugins: return "settings.livePlugins"
        case .profiles: return "settings.profiles"
        case .licenses: return "settings.end"
        #if os(iOS)
        // One row of two tiles on iPhone and iPad.
        case .telegram: return Self.feedback.anchor
        #else
        // Rows of pages the Mac's search can't open: their page's row instead.
        case .followAlerts: return Self.watchNow.anchor
        case .subtitleTranslation: return Self.assistant.anchor
        case .enhanceSongs: return Self.localCache.anchor
        #endif
        case .playbackRow(let key): return "settings.search playback." + key
        default: return "settings.search \(self)"
        }
    }
}

#if os(iOS)
// PlaybackSettingsView and openRoute exist only on iPhone and iPad.
/// The subpage a search result must open before its row can be scrolled to (#3098).
private enum SettingsSubpage {
    case playback
    case appearanceTabs
    case watchNow
    case assistant
    case localCache

    @MainActor @ViewBuilder var page: some View {
        switch self {
        case .playback: PlaybackSettingsView()
        case .appearanceTabs: AppearanceSettingsView()
        case .watchNow: WatchNowSettingsView()
        case .assistant: AssistantSettingsView()
        case .localCache: CacheSettingsView()
        }
    }
}

private extension SettingsSearchTarget {
    /// Non-nil when the result's row is on a pushed page rather than the main Settings form.
    var subpage: SettingsSubpage? {
        if case .playbackRow = self { return .playback }
        switch self {
        case .appIcon, .colorTheme, .appearance, .heroTint, .homeHeroPoster, .iconStyle, .ratingSources, .language, .contentScript, .detailScript, .mediaBadges, .categoryFilterRows, .coverShape, .fullPosterTitles, .launchPage, .editTabBar, .hiddenSections, .tabBarLabels, .collapseTabBar, .hideStore: return .appearanceTabs
        case .followAlerts: return .watchNow
        case .subtitleTranslation: return .assistant
        case .enhanceSongs: return .localCache
        case .watchNowHeroTitle: return .appearanceTabs
        default: return nil
        }
    }
}
#endif

extension SettingsSearchTarget {
    /// Managed on the Sources tab: a search result for it opens that tab.
    var inSourcesTab: Bool {
        switch self {
        case .subscription, .hiddenSources, .hiddenLive, .arrangeSubscriptions, .removeSubscriptions, .addSubscription,
             .livePlugins, .comicSources, .bookSources, .extra, .bilibili, .douyin, .sourceSignIn, .cloudDrive, .sourceVariables: true
        default: false
        }
    }
}

/// A Settings row's anchor by the name of its search target (`"playOn"`, `"iCloudSync"`), for the assistant's
/// `settings_open` (App/Agent/Tools/SettingsCatalog.swift); nil for a name with no row.
enum SettingsRowAnchor {
    private static var targets: [SettingsSearchTarget] {
        [
            .account, .store, .hideStore, .appLock, .feedback, .telegram, .sources, .profiles, .backup,
            .iCloudSync, .trakt, .bangumi, .watchNow, .followAlerts, .appIcon, .colorTheme, .appearance, .heroTint, .homeHeroPoster, .iconStyle, .mediaBadges, .categoryFilterRows, .coverShape, .fullPosterTitles, .watchNowHeroTitle, .ratingSources, .playback, .playURL, .editTabBar, .hiddenSections, .launchPage, .backStaysInApp,
            .tabBarLabels, .collapseTabBar, .language, .contentScript, .detailScript, .showDanmaku, .danmakuSettings, .bilibiliCast, .playOn,
            .showVideoInfo, .startSpeed, .videoQuality, .playerWindowSize, .skipIntroOutro, .subtitleStyle, .subtitleSources, .subtitleLanguages, .subtitlePriority, .translationEngine, .sharperPicture,
            .smoothMotion, .sdrToHDR, .localCache, .aiModels, .enhanceSongs, .jarRuntime, .diagnostics, .privacy, .errorReports, .tmdbLookup, .keepSourceIntro, .metadataProxy, .holdToQuit,
            .softwareUpdate, .autoInstallUpdates, .releaseNotes, .website, .shareApp, .licenses,
        ]
    }

    /// The row an anchor belongs to, also when the search leaves it out.
    static func target(of anchor: String) -> SettingsSearchTarget? {
        let playback = SettingsSearchTarget.playbackRow("").anchor
        if anchor.hasPrefix(playback) { return .playbackRow(String(anchor.dropFirst(playback.count))) }
        return targets.first { $0.anchor == anchor }
    }

    static func named(_ name: String) -> String? {
        // A row of the Playback rows by its key ("playback.liveOnAirBadges"), where the Mac's form draws it.
        if name.hasPrefix("playback.") { return SettingsSearchTarget.playbackRow(String(name.dropFirst(9))).anchor }
        return targets.first { "\($0)" == name }?.anchor
    }
}

private struct SettingsJumpRequest: Equatable {
    let id = UUID()
    let anchor: String
}

private extension EnvironmentValues {
    @Entry var settingsHighlight: String? = nil
    @Entry var settingsJumpRequest: SettingsJumpRequest? = nil
}

#if os(macOS)
/// Scrolls the enclosing grouped Form's NSScrollView directly to center the anchored row.
/// SwiftUI's ScrollViewProxy.scrollTo can be ignored or overridden when dismissing a toolbar search field on macOS.
private struct SettingsRowScrollAnchor: NSViewRepresentable {
    let anchor: String
    let request: SettingsJumpRequest?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let request, request.anchor == anchor, context.coordinator.lastHandled != request.id else { return }
        context.coordinator.lastHandled = request.id
        // Delay briefly so the search field finishes resigning first responder before we center the target row.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            guard let scroll = view.enclosingScrollView, let doc = scroll.documentView else { return }
            if anchor != SettingsSearchTarget.addSubscription.anchor {
                view.window?.makeFirstResponder(nil)
            }
            let rectInDoc = view.convert(view.bounds, to: doc)
            let insets = scroll.contentInsets
            let visibleHeight = scroll.contentView.bounds.height - insets.top - insets.bottom
            let minOriginY = -insets.top
            let maxOriginY = max(minOriginY, doc.bounds.height - scroll.contentView.bounds.height + insets.bottom)
            let targetY = min(maxOriginY, max(minOriginY, rectInDoc.midY - insets.top - visibleHeight / 2))
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.28
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                scroll.contentView.animator().setBoundsOrigin(NSPoint(x: scroll.contentView.bounds.origin.x, y: targetY))
            }, completionHandler: {
                MainActor.assumeIsolated {
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
            })
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var lastHandled: UUID? }
}
#endif

private struct SettingsAnchorModifier: ViewModifier {
    let anchor: String
    @Environment(\.settingsHighlight) private var highlighted
    @Environment(\.settingsJumpRequest) private var jumpRequest

    func body(content: Content) -> some View {
        let active = highlighted == anchor
        #if os(macOS)
        content
            .background {
                ZStack {
                    SettingsRowScrollAnchor(anchor: anchor, request: jumpRequest)
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.accentColor.opacity(active ? 0.24 : 0))
                        .padding(.horizontal, -8)
                        .padding(.vertical, -6)
                }
                .allowsHitTesting(false)
            }
            .animation(.easeInOut(duration: 0.3), value: active)
        #else
        content
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Brand.accent.opacity(active ? 0.18 : 0))
                    .padding(.horizontal, -8)
                    .padding(.vertical, -4)
                    .allowsHitTesting(false)
            }
            .animation(.easeInOut(duration: 0.3), value: active)
        #endif
    }
}

extension View {
    /// Marks the row a search result for `target` scrolls to and gently highlights when jumped to.
    func settingsAnchor(_ target: SettingsSearchTarget) -> some View {
        modifier(SettingsAnchorModifier(anchor: target.anchor))
            .id(target.anchor)
    }
}

private extension FormSettingsView {
    #if os(macOS)
    @ViewBuilder var languagePickerRows: some View {
        Picker(selection: $language) {
            Text(L10n.text("System Language")).tag("")
            ForEach(AppLanguage.choices, id: \.code) { Text($0.name).tag($0.code) }
        } label: {
            FormLabel(symbol: "globe", tint: .blue, title: L10n.text("Language"))
        }
        .onChange(of: language) { _, code in AppLanguage.choose(code) }
        .accessibilityIdentifier("settings.language")
        .settingsAnchor(.language)
        #if os(macOS)
        if L10n.resolvedLanguage() != L10n.launchedLanguage {
            HStack {
                Text(L10n.text("The menu bar and system buttons change after a restart.")).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button(L10n.text("Restart Now")) { AppLanguage.relaunch() }
            }
        }
        #endif
        if ContentText.offered { contentScriptToggle }
        if DetailScript.offered() { detailScriptToggle }
    }

    var contentScriptToggle: some View {
        Toggle(isOn: $showsContentInAppScript) {
            FormLabel(symbol: "character.textbox", tint: .blue, title: L10n.text("Show Source Text in the App's Script"),
                      subtitle: L10n.text("Titles, synopses and other text from sources are converted between Simplified and Traditional Chinese to match the app's language."))
        }
        .settingsSwitch()
        .accessibilityIdentifier("settings.contentScript")
        .settingsAnchor(.contentScript)
    }

    /// Optional conversion for the synopsis alone (#8290, #8291). When `showsContentInAppScript` is already on,
    /// synopses are converted along with all other source text, so show the switch as on and explain why it is locked (#9233).
    var detailScriptToggle: some View {
        Toggle(isOn: Binding(get: { showsContentInAppScript || detailDescriptionScript }, set: { detailDescriptionScript = $0 })) {
            FormLabel(symbol: "text.alignleft", tint: .blue, title: L10n.text("Detail Description Follows the App's Language"),
                      subtitle: L10n.text(showsContentInAppScript
                                          ? "Already included while Show Source Text in the App's Script is on."
                                          : "A film's description on its detail page is converted between Simplified and Traditional Chinese to match the app's language."))
        }
        .settingsSwitch()
        .disabled(showsContentInAppScript)
        .accessibilityIdentifier("settings.detailScript")
        .settingsAnchor(.detailScript)
    }
    #endif

    @ViewBuilder func searchResultsContent(query: String) -> some View {
        let matches = SettingsSearchEngine.search(query: query, in: searchItems)
        if matches.isEmpty {
            ContentUnavailableView.search(text: query)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
        } else {
            Section {
                ForEach(matches) { item in
                    // The result takes you to the setting itself, as System Settings does: the page shows again,
                    // scrolled to that row, so a setting has one row to keep up to date, not a second copy here.
                    Button { jump(to: item.id) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).foregroundStyle(.primary).lineLimit(1)
                            #if os(macOS)
                            Text(item.id.inSourcesTab ? L10n.text("Sources") : MacSettingsCategory.for(item.id).title)
                                .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            #else
                            Text(item.section).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            #endif
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .formRowButton()
                    .tint(.primary)
                }
            }
        }
    }

    /// Leaves the search and scrolls the page to `target`'s row.
    func jump(to target: SettingsSearchTarget) {
        searching = false
        searchQuery = ""
        if target.inSourcesTab {
            openSection(.sites)
            return
        }
        #if os(macOS)
        let category = MacSettingsCategory.for(target)
        if store.macSettingsCategory != category {
            withAnimation(ContinuousMotion.settle) { store.macSettingsCategory = category }
        }
        #endif
        let request = SettingsJumpRequest(anchor: target.anchor)
        jumpRequest = request
        // A row on a pushed page isn't in this form's scroll view. Open that page and carry the request
        // explicitly: a pushed route is built outside this form's environment tree (#3098).
        #if os(iOS)
        if let subpage = target.subpage {
            openRoute?(Route { AnyView(subpage.page.environment(\.settingsJumpRequest, request)) })
        }
        #endif
    }

    var searchItems: [SettingsSearchItem<SettingsSearchTarget>] {
        var items: [SettingsSearchItem<SettingsSearchTarget>] = []
        var order = 0
        func add(_ id: SettingsSearchTarget, title: String, section: String, subtitle: String = "", keywords: [String] = []) {
            items.append(SettingsSearchItem(id: id, title: title, section: section, subtitle: subtitle, keywords: keywords, order: order))
            order += 1
        }

        let secGeneral = L10n.text("Settings")
        let secSubs = L10n.text("Sources")
        let secAccounts = L10n.text("Accounts")
        let secPlayback = L10n.text("Playback")
        let secPicture = L10n.text("Picture")
        let secAdvanced = L10n.text("Advanced")
        let secAbout = L10n.text("About")

        add(.account, title: L10n.text("Sign In"), section: secAccounts, subtitle: L10n.text("Feedback points and Pro codes"),
            keywords: ["account", "pro", "points", "login", "账号", "登录", "积分", "会员"])
        if !StoreEntry.isHidden() {
            add(.store, title: L10n.text("Store"), section: secGeneral, subtitle: L10n.text("T-shirts and Pro"),
                keywords: ["store", "shop", "buy", "t-shirt", "tshirt", "merch", "pro", "商店", "购买", "T恤", "周边"])
        }
        add(.hideStore, title: L10n.text("Hide Store"), section: secGeneral,
            subtitle: L10n.text("Takes the store entry out of Settings."),
            keywords: ["store", "shop", "hide", "show", "商店", "隐藏", "显示"])
        add(.feedback, title: L10n.text("Send Feedback"), section: secGeneral, subtitle: L10n.text("Report a problem or share an idea"),
            keywords: ["feedback", "bug", "issue", "report", "反馈", "建议"])
        add(.telegram, title: L10n.text("Telegram Group"), section: secGeneral, subtitle: L10n.text("Chat with the developer and other users"),
            keywords: ["telegram", "tg", "group", "chat", "电报", "群组"])

        add(.sources, title: L10n.text("Sources & Accounts"), section: secGeneral, subtitle: sourcesSummary,
            keywords: ["sources", "subscriptions", "accounts", "cloud", "drive", "片源", "订阅", "账号", "网盘"])
        for entry in store.subscriptions {
            add(.subscription(entry.address), title: entry.title, section: secSubs, subtitle: store.subscriptionValue(entry),
                keywords: ["subscription", "source", "tvbox", "m3u", "订阅", "源", entry.address])
        }
        if store.subscription != nil {
            add(.hiddenSources, title: L10n.text("Hide or Show Sources"), section: secSubs,
                keywords: ["hide", "show", "sources", "隐藏", "显示", "片源"])
        }
        if !store.allLiveSources.isEmpty {
            add(.hiddenLive, title: L10n.text("Hide or Show Live TV"), section: secSubs,
                keywords: ["live", "tv", "hide", "直播", "频道"])
        }
        if store.subscriptions.count > 1 {
            add(.arrangeSubscriptions, title: L10n.text("Arrange Subscriptions"), section: secSubs,
                keywords: ["arrange", "reorder", "sort", "排序", "订阅"])
        }
        if store.subscriptions.count + SubscriptionExtra.all(store).count >= 1 {
            add(.removeSubscriptions, title: L10n.text("Remove Subscriptions"), section: secSubs,
                keywords: ["remove", "delete", "删除", "移除", "订阅"])
        }
        add(.addSubscription, title: L10n.text("Add Subscription"), section: secSubs,
            keywords: ["add", "url", "import", "tvbox", "m3u", "txt", "添加", "导入", "订阅"])

        if store.extrasUnlocked || !store.livePlugins.isEmpty {
            for plugin in store.livePlugins {
                add(.extra(.livePlugin(plugin)), title: plugin.name, section: L10n.text("Live Plugins"),
                    keywords: ["live", "plugin", "直播", "插件"])
            }
            add(.livePlugins, title: L10n.text("Live Plugins"), section: L10n.text("Live Plugins"),
                keywords: ["live", "plugin", "angellive", "直播", "插件"])
        }
        for source in store.lxSources {
            add(.extra(.lxSource(source)), title: source.info.name, section: L10n.text("Music"),
                keywords: ["music", "lx", "洛雪", "音乐"])
        }
        if !MangaStore.shared.repositories.isEmpty || !MangaStore.shared.sources.isEmpty {
            for repo in MangaStore.shared.repositories {
                add(.extra(.manga(repo)), title: MangaSources.title(of: repo), section: L10n.text("Manga"),
                    keywords: ["manga", "comic", "漫画"])
            }
            add(.comicSources, title: L10n.text("Comic Sources"), section: L10n.text("Manga"),
                keywords: ["manga", "comic", "venera", "漫画", "书源", "Manga Page", "漫画页", "继续阅读", "收藏"])
        }
        if !NovelStore.shared.lists.isEmpty || !NovelStore.shared.offers.isEmpty {
            for list in NovelStore.shared.lists {
                add(.extra(.novel(list.address)), title: NovelStore.shared.title(of: list.address), section: L10n.text("Novels"),
                    keywords: ["novel", "book", "小说", "书源"])
            }
            add(.bookSources, title: L10n.text("Book Sources"), section: L10n.text("Novels"),
                keywords: ["novel", "book", "legado", "小说", "书源"])
        }

        if store.extrasUnlocked {
            add(.bilibili, title: L10n.text("Bilibili"), section: secSubs, subtitle: bilibiliSummary,
                keywords: ["bilibili", "b站", "哔哩哔哩", "大会员"])
            add(.douyin, title: L10n.text("Douyin"), section: secSubs, subtitle: douyinSummary,
                keywords: ["douyin", "抖音", "直播"])
            for entry in sourceSignIns {
                add(.sourceSignIn(entry.signIn.id), title: entry.signIn.name, section: secSubs, subtitle: entry.summary,
                    keywords: ["account", "sign in", "登录", "账号"])
            }
        }
        add(.cloudDrive, title: L10n.text("Cloud Drive Accounts"), section: secSubs, subtitle: cloudSummary,
            keywords: ["cloud", "drive", "quark", "baidu", "aliyun", "uc", "115", "webdav", "alist", "网盘", "云盘", "夸克", "百度", "阿里",
                       "baidu quality", "百度画质"])
        if let subscription = store.subscription, subscription.sites.contains(where: DriveAccess.applies(to:)) {
            add(.sourceVariables, title: L10n.text("Source Variables"), section: secSubs, subtitle: L10n.text("Cookies and sign-ins for sources"),
                keywords: ["cookie", "env", "variable", "token", "变量", "环境变量"])
        }

        add(.profiles, title: L10n.text("Profiles"), section: secGeneral, subtitle: store.profile.title,
            keywords: ["profile", "user", "switch", "多用户", "档案", "切换"])
        add(.backup, title: L10n.text("Backup & Restore"), section: secGeneral, subtitle: BackupNote.contents,
            keywords: ["backup", "restore", "export", "import", "webdav", "jianguoyun", "备份", "恢复", "导出", "导入", "坚果云", "迁移", "バックアップ"])

        if store.profile.isMain {
            add(.iCloudSync, title: L10n.text("iCloud Sync"), section: secGeneral, subtitle: SettingsNote.iCloud,
                keywords: ["icloud", "sync", "cloudkit", "同步"])
            if Trakt.isAvailable {
                add(.trakt, title: L10n.text("Trakt"), section: secGeneral,
                    keywords: ["trakt", "scrobble", "watched", "sync", "同步", "观看记录", "看过"])
            }
            add(.bangumi, title: L10n.text("Bangumi"), section: secGeneral,
                keywords: ["bangumi", "bgm.tv", "番组计划", "班古米", "评分", "漫画", "小说", "动画", "动漫", "番剧", "同步", "rating", "manga", "novel", "anime", "sync"])
        }

        add(.watchNow, title: L10n.text("Watch Now"), section: secGeneral,
            keywords: ["home", "watch now", "recommendations", "首页", "推荐", "立即观看"])
        add(.assistant, title: L10n.text("Assistant"), section: secGeneral, subtitle: L10n.text(assistantOn ? "On" : "Off"),
            keywords: ["assistant", "ai", "chatgpt", "openai", "gpt", "chat", "api key", "model", "mcp", "agent", "claude code", "codex", "智能体", "助手", "智能", "人工智能", "聊天", "助理", "アシスタント"])
        #if !os(tvOS)
        // Two features What's New sent people to Settings for (#3875): the alerts' switch, and the Assistant that
        // subtitle translation needs (the switch itself is in the player's Subtitles menu).
        add(.followAlerts, title: L10n.text("New Episode Alerts"), section: L10n.text("Watch Now"),
            keywords: ["new episode", "alert", "notification", "follow", "calendar", "新集", "提醒", "通知", "追剧", "关注", "更新", "新集提醒"])
        add(.subtitleTranslation, title: L10n.text("Translate with Assistant"), section: L10n.text("Assistant"),
            keywords: ["translate", "translation", "subtitle", "subtitles", "caption", "翻译", "字幕", "边看边翻译", "边看边译", "翻译字幕", "翻訳", "字幕翻訳", "번역", "자막"])
        #endif
        if AppIcons.isAvailable {
            add(.appIcon, title: L10n.text("App Icon"), section: secGeneral, subtitle: AppIcons.shared.title,
                keywords: ["icon", "logo", "图标"])
        }
        add(.colorTheme, title: L10n.text("Color Theme"), section: secGeneral, subtitle: ColorThemes.shared.current.title,
            keywords: ["color", "theme", "appearance", "dark", "主题", "配色", "外观"])
        add(.appearance, title: L10n.text("Appearance"), section: secGeneral,
            keywords: ["appearance", "light", "dark", "mode", "外观", "深色", "浅色", "夜间"])
        add(.homeHeroPoster, title: L10n.text("Show Home Hero Poster"), section: secGeneral,
            subtitle: L10n.text(HomeHeroPosterPreference.current() ? "On" : "Off"),
            keywords: ["home", "hero", "poster", "hide", "watch now", "主页", "大海报", "首页", "现在观看"])
        #if !os(tvOS)
        add(.heroTint, title: L10n.text("Cover-Tinted Backgrounds"), section: secGeneral,
            keywords: ["cover", "poster", "background", "tint", "discover", "watch now", "appearance", "沉浸色", "封面", "背景", "发现", "现在观看"])
        #endif
        add(.iconStyle, title: L10n.text("Icon Style"), section: secGeneral, subtitle: IconStyle.current.title,
            keywords: ["icon", "icons", "kubai", "symbols", "sf symbols", "图标", "图标样式", "圖示", "アイコン", "아이콘"])
        add(.mediaBadges, title: L10n.text("Media Badges"), section: secGeneral,
            keywords: ["badge", "badges", "4k", "hdr", "dolby", "atmos", "徽章", "媒体徽章", "杜比", "バッジ", "배지"])
        #if os(iOS)
        add(.categoryFilterRows, title: L10n.text("Expand Category Filters"), section: secGeneral,
            keywords: ["filter", "filters", "category", "expand", "rows", "筛选", "分类筛选", "多级筛选", "展开", "篩選", "フィルター", "필터"])
        #endif
        #if !os(tvOS)
        add(.coverShape, title: L10n.text("Cover Shape"), section: secGeneral, subtitle: CoverShapePreference.current().title(),
            keywords: ["cover", "covers", "poster", "landscape", "wide", "16:9", "thumbnail", "封面", "封面形状", "横版", "横屏", "竖版", "海报",
                       "封面形狀", "橫版", "カバー", "サムネイル", "커버", "표지"])
        add(.fullPosterTitles, title: L10n.text("Show Full Poster Titles"), section: secGeneral,
            subtitle: L10n.text(PosterTitlePreference.current() ? "On" : "Off"),
            keywords: ["poster", "title", "name", "full", "long", "海报", "片名", "完整", "标题", "完整片名", "標題"])
        add(.watchNowHeroTitle, title: L10n.text("Watch Now Hero Title"), section: secGeneral, subtitle: WatchNowHeroTitle.current().title(),
            keywords: ["watch now", "hero", "title", "logo", "text", "poster", "剧名", "标题", "图标", "现在观看", "劇名", "標題", "立即觀看"])
        #endif
        add(.ratingSources, title: L10n.text("Rating Sources"), section: secGeneral,
            keywords: ["rating", "ratings", "score", "scores", "douban", "imdb", "tmdb", "trakt", "metacritic", "letterboxd",
                       "评分", "评分来源", "豆瓣", "評分", "評価", "평점", "background", "capsule", "背景", "胶囊"])

        #if os(iOS)
        add(.playback, title: L10n.text("Playback"), section: secPlayback,
            keywords: ["playback", "player", "pip", "danmaku", "subtitle", "skip", "intro", "outro", "speed", "播放", "弹幕", "字幕", "画中画", "倍速", "跳过", "片头", "片尾"])
        // Rows of the Playback subpage: on iPhone/iPad these are not on this form, so index them too (#3098).
        add(.playbackRow("skipIntros"), title: L10n.text("Automatically skip intro and outro"), section: secPlayback,
            keywords: ["skip", "intro", "outro", "跳过", "片头", "片尾"])
        add(.playbackRow("lookUpTimes"), title: L10n.text("Look Up Intro and Outro Times Online"), section: secPlayback,
            keywords: ["intro", "outro", "online", "lookup", "片头", "片尾", "在线"])
        add(.playbackRow("fingerprintSkip"), title: L10n.text("Detect Repeated Intros and Outros"), section: secPlayback,
            keywords: ["intro", "outro", "detect", "recognise", "fingerprint", "片头", "片尾", "识别"])
        if DolbyVisionFEL.offered(aetherRuns: AetherEngineLoader.isAvailable) {
            add(.playbackRow("dolbyVisionFEL"), title: L10n.text("Full Dolby Vision (FEL)"), section: secPlayback,
                keywords: ["dolby vision", "dv", "fel", "profile 7", "hdr", "aetherengine", "杜比视界", "杜比", "双层"])
        }
        if ObjectAudio.offered(aetherRuns: AetherEngineLoader.isAvailable) {
            add(.playbackRow("objectAudio"), title: L10n.text("Lossless Atmos & DTS:X"), section: secPlayback,
                keywords: ["truehd", "atmos", "dts:x", "dtsx", "spatial audio", "passthrough", "全景声", "空间音频", "源码", "直通", "音效"])
        }
        if AetherEngineLoader.isAvailable {
            add(.playbackRow("headphoneSurround"), title: L10n.text("Surround on Headphones"), section: secPlayback,
                keywords: ["headphones", "binaural", "surround", "atmos", "spatial audio", "耳机", "双耳", "双耳渲染", "环绕声", "空间音频"])
        }
        if UIDevice.current.userInterfaceIdiom == .phone {
            add(.playbackRow("fullScreenOrientation"), title: L10n.text("Full Screen Orientation"), section: secPlayback,
                keywords: ["full screen", "orientation", "portrait", "landscape", "rotate", "vertical", "全屏", "方向", "竖屏", "横屏", "旋转"])
            add(.playbackRow("downloadsPortrait"), title: L10n.text("Portrait Playback for Offline Downloads"), section: secPlayback,
                keywords: ["download", "offline", "portrait", "vertical", "离线", "缓存", "竖屏"])
        }
        add(.playbackRow("holdSpeed"), title: L10n.text("Touch and Hold Speed"), section: secPlayback,
            keywords: ["hold", "speed", "长按", "倍速"])
        add(.playbackRow("skipInterval"), title: L10n.text("Skip Interval"), section: secPlayback,
            keywords: ["skip", "interval", "sec", "跳过", "秒"])
        add(.playbackRow("slideSeekSpan"), title: L10n.text("Slide Seek Span"), section: secPlayback,
            subtitle: L10n.text("How much time a slow swipe across the width of the video moves. Faster swipes still move farther."),
            keywords: ["slide", "swipe", "seek", "span", "快进", "快退", "滑动", "步长", "跨度"])
        add(.playbackRow("doubleTap"), title: L10n.text("Double-Tap"), section: secPlayback,
            keywords: ["double", "tap", "skip", "seek", "full screen", "双击", "跳过", "快进", "全屏"])
        add(.playbackRow("brightness"), title: L10n.text("Slide Up or Down"), section: secPlayback,
            keywords: ["brightness", "volume", "swipe", "episode", "next", "亮度", "音量", "上滑", "下滑", "滑动", "下一集", "短剧"])
        add(.playbackRow("startMuted"), title: L10n.text("Start Muted"), section: secPlayback,
            keywords: ["mute", "muted", "silent", "sound", "volume", "静音", "无声", "声音", "音量"])
        add(.playbackRow("controlsStyle"), title: L10n.text("Controls Style"), section: secPlayback,
            subtitle: L10n.text("Classic draws the player's buttons without Liquid Glass."),
            keywords: ["controls", "style", "glass", "liquid glass", "classic", "theme", "控件", "样式", "玻璃", "液态玻璃", "经典", "主题"])
        add(.playbackRow("loadingAnimation"), title: L10n.text("Loading Animation"), section: secPlayback,
            keywords: ["loading", "animation", "spinner", "dots", "加载", "动画", "加载动画"])
        add(.playbackRow("scrubThumbnails"), title: L10n.text("Scrub Preview Thumbnails"), section: secPlayback,
            keywords: ["scrub", "preview", "thumbnail", "seek", "预览", "缩略图", "进度"])
        add(.playbackRow("startSpeed"), title: L10n.text("Start Speed"), section: secPlayback,
            keywords: ["start", "speed", "默认", "倍速"])
        add(.playbackRow("videoQuality"), title: L10n.text("Default Quality"), section: secPlayback,
            keywords: ["quality", "resolution", "original", "proxy", "清晰度", "画质", "原画", "代理"])
        add(.playbackRow("autoPlay"), title: L10n.text("Play Automatically"), section: secPlayback,
            keywords: ["auto", "play", "next", "自动", "播放", "下一集"])
        add(.playbackRow("autoPlaySeries"), title: L10n.text("Play Series Automatically"), section: secPlayback,
            keywords: ["auto", "play", "series", "episode", "自动", "播放", "剧集", "选集"])
        add(.playbackRow("fullScreen"), title: L10n.text("Start in Full Screen"), section: secPlayback,
            keywords: ["full", "screen", "全屏", "启动"])
        add(.playbackRow("returnsAtEnd"), title: L10n.text("Return to Video Page at End"), section: secPlayback,
            subtitle: PlaybackEndReturn.note, keywords: ["end", "finish", "return", "back", "detail", "page", "last episode", "播完", "结束", "返回", "详情页", "最后一集", "播放完毕"])
        add(.playbackRow("liveLastChannel"), title: L10n.text("Play Last Channel"), section: secPlayback,
            keywords: ["live", "channel", "last", "resume", "直播", "频道", "上次", "自动播放"])
        add(.playbackRow("liveSortLines"), title: L10n.text("Sort Lines by Response Time"), section: secPlayback,
            keywords: ["live", "line", "sort", "speed", "response", "直播", "线路", "排序", "响应", "速度"])
        add(.playbackRow("liveOnAirBadges"), title: L10n.text("On-Air Badges"), section: secPlayback,
            keywords: ["live", "on air", "off air", "badge", "favorites", "broadcasting", "直播", "开播", "未开播", "收藏"])
        add(.playbackRow("liveLogoAddress"), title: L10n.text("Channel Logo Address"), section: secPlayback,
            keywords: ["live", "channel", "logo", "icon", "直播", "频道", "台标", "图标"])
        add(.playbackRow("lockSide"), title: L10n.text("Lock Button"), section: secPlayback,
            keywords: ["lock", "button", "side", "锁定", "按钮"])
        add(.playbackRow("pip"), title: L10n.text("Picture in Picture"), section: secPlayback,
            keywords: ["pip", "picture", "画中画", "小窗"])
        add(.playbackRow("backgroundSound"), title: L10n.text("Play Sound in Background"), section: secPlayback,
            keywords: ["background", "audio", "sound", "后台", "音频", "声音"])
        add(.playbackRow("pipReturnsFullScreen"), title: L10n.text("Return to Full Screen"), section: secPlayback,
            keywords: ["pip", "picture in picture", "full screen", "return", "画中画", "全屏", "返回"])
        add(.playbackRow("pauseOnLock"), title: L10n.text("Pause When Locked"), section: secPlayback,
            keywords: ["lock", "locked", "screen", "pause", "sleep", "锁屏", "锁定", "暂停", "鎖定", "ロック", "잠금"])
        add(.playbackRow("pauseOnSettings"), title: L10n.text("Pause While Settings Open"), section: secPlayback,
            keywords: ["settings", "panel", "pause", "设置", "暂停", "設定", "설정"])
        add(.playbackRow("silentSwitch"), title: L10n.text("Respect Silent Switch"), section: secPlayback,
            keywords: ["silent", "switch", "ring", "mute", "quiet", "静音", "靜音", "サイレント", "무음"])
        add(.playbackRow("buttonSource"), title: L10n.text("Change Source"), section: secPlayback,
            keywords: ["source", "line", "switch", "button", "换源", "线路", "按钮"])
        add(.playbackRow("buttonSkip"), title: L10n.text("Skip intro / outro"), section: secPlayback,
            keywords: ["intro", "outro", "skip", "button", "片头", "片尾", "按钮"])
        add(.playbackRow("buttonAudio"), title: L10n.text("Audio"), section: secPlayback,
            keywords: ["audio", "track", "language", "button", "音轨", "音频", "按钮", "配音"])
        add(.playbackRow("buttonAirPlay"), title: L10n.text("Player Buttons"), section: secPlayback,
            keywords: ["buttons", "airplay", "picture size", "rotate", "screenshot", "save frame", "favorite", "heart", "按钮", "投屏", "画面尺寸", "旋转", "截图", "收藏", "speed", "episodes", "倍速", "选集"])
        add(.playbackRow("keepControls"), title: L10n.text("Keep Controls Visible"), section: secPlayback,
            keywords: ["controls", "visible", "控制", "常显"])
        add(.playbackRow("controlsHideDelay"), title: L10n.text("Controls Hide After"), section: secPlayback,
            keywords: ["controls", "hide", "delay", "timer", "控制", "隐藏", "延迟"])
        add(.playbackRow("miniProgress"), title: L10n.text("Mini Progress Bar"), section: secPlayback,
            keywords: ["progress", "bar", "line", "进度", "进度条", "迷你"])
        add(.playbackRow("timeBesideBar"), title: L10n.text("Time Beside the Progress Bar"), section: secPlayback,
            keywords: ["progress", "bar", "time", "remaining", "进度条", "时间", "剩余"])
        add(.playbackRow("finishTime"), title: L10n.text("Show Finish Time"), section: secPlayback,
            keywords: ["finish", "ends", "end time", "clock", "progress", "bar", "播完", "结束时间", "进度条", "时间"])
        add(.playbackRow("hideFastLines"), title: L10n.text("Hide Fast Lines"), section: secPlayback,
            keywords: ["fast", "line", "lines", "hide", "original", "极速", "线路", "隐藏", "原画"])
        add(.playbackRow("aspectByOrientation"), title: L10n.text("Aspect Ratio by Orientation"), section: secPlayback,
            subtitle: L10n.text("Remember a picture aspect ratio for landscape videos and another for portrait videos."),
            keywords: ["aspect", "ratio", "portrait", "landscape", "orientation", "画面比例", "横屏", "竖屏", "比例"])
        add(.playbackRow("preferredCloudLine"), title: L10n.text("Preferred Cloud Line"), section: secPlayback,
            subtitle: PreferredCloudLine.note, keywords: ["cloud", "drive", "line", "preferred", "网盘", "线路", "首选"])
        add(.playbackRow("subtitleStyle"), title: L10n.text("Subtitle Style"), section: secPlayback,
            keywords: ["subtitle", "style", "font", "字幕", "样式"])
        add(.playbackRow("subtitleSources"), title: L10n.text("Subtitle Sources"), section: secPlayback,
            keywords: ["subtitle", "source", "search", "字幕", "来源"])
        add(.playbackRow("subtitleLanguages"), title: L10n.text("Subtitle Languages"), section: secPlayback,
            keywords: ["subtitle", "language", "order", "字幕", "语言", "繁体", "简体"])
        add(.playbackRow("subtitlePriority"), title: L10n.text("Subtitle Priority"), section: secPlayback,
            keywords: ["subtitle", "priority", "order", "bilingual", "translated", "字幕", "优先", "优先级", "双语", "繁体", "简体"])
        if SubtitleTranslationEngine.onDeviceAvailable {
            add(.playbackRow("translationEngine"), title: L10n.text("Translation Engine"), section: secPlayback, subtitle: SubtitleTranslationEngine.note,
                keywords: ["translate", "translation", "on-device", "offline", "subtitle", "翻译", "本地", "离线", "字幕", "边看边译", "边看边翻译"])
        }
        add(.playbackRow("videoInfo"), title: L10n.text("Show Video Info"), section: secPlayback,
            keywords: ["info", "bitrate", "fps", "视频信息", "码率", "帧率"])
        add(.playbackRow("infoHideAfter"), title: L10n.text("Hide Video Info After"), section: secPlayback,
            keywords: ["info", "hide", "timer", "视频信息", "隐藏", "自动"])
        add(.playbackRow("dataSaver"), title: L10n.text("Data Saver"), section: secPlayback,
            keywords: ["data", "cellular", "traffic", "picture", "poster", "省流量", "流量", "蜂窝", "海报"])
        add(.playbackRow("networkSpeed"), title: L10n.text("Show Network Speed"), section: secPlayback,
            subtitle: L10n.text("Shows the download speed and the video's bitrate on one small line in a corner of the player."),
            keywords: ["network", "speed", "bitrate", "download", "网速", "速度", "码率", "下载"])
        add(.playbackRow("bufferAhead"), title: L10n.text("Buffer Ahead"), section: secPlayback, subtitle: BufferAhead.note(),
            keywords: ["buffer", "cache", "preload", "seek", "缓冲", "缓存", "预加载", "卡顿", "快进"])
        add(.playbackRow("bufferCap"), title: L10n.text("Buffer Storage Limit"), section: secPlayback,
            keywords: ["buffer", "cache", "limit", "cap", "storage", "size", "gb", "缓存", "上限", "缓冲", "空间", "大小"])
        add(.playbackRow("videoTags"), title: L10n.text("Show Video Tags"), section: secPlayback,
            keywords: ["tags", "4k", "h265", "标签"])
        add(.playbackRow("tagStyle"), title: L10n.text("Video Tag Style"), section: secPlayback,
            keywords: ["tags", "badges", "style", "color", "size", "标签", "勋章", "样式", "颜色"])
        add(.playbackRow("skipAds"), title: L10n.text("Skip Ad Segments"), section: secPlayback,
            keywords: ["skip", "ad", "广告", "跳过"])
        add(.playbackRow("cloudflareChecks"), title: L10n.text("Show Cloudflare Checks"), section: secPlayback, subtitle: SettingsNote.cloudflareChecks,
            keywords: ["cloudflare", "cf", "captcha", "verify", "human", "popup", "验证", "人机验证", "弹窗", "盾"])
        if store.extrasUnlocked {
            add(.playbackRow("showDanmaku"), title: L10n.text("Show Danmaku"), section: secPlayback,
                keywords: ["danmaku", "show", "弹幕"])
            add(.playbackRow("danmakuSettings"), title: L10n.text("Danmaku Settings"), section: secPlayback,
                keywords: ["danmaku", "settings", "弹幕", "设置"])
        }
        add(.playbackRow("wifiOnly"), title: L10n.text("Cache on Wi-Fi Only"), section: secPlayback,
            keywords: ["wifi", "cache", "download", "缓存", "流量"])
        add(.playbackRow("cachesNext"), title: L10n.text("Cache the Next Episode Automatically"), section: secPlayback, subtitle: L10n.text("Halfway through a cached episode, the next one is cached too."),
            keywords: ["cache", "download", "next", "episode", "offline", "缓存", "下载", "下一集", "自动"])
        add(.playbackRow("autoDelete"), title: L10n.text("Delete Cached Items After"), section: secPlayback,
            keywords: ["cache", "download", "delete", "storage", "缓存", "下载", "删除", "空间"])
        add(.playbackRow("sharper"), title: L10n.text("Sharper Picture"), section: secPlayback,
            keywords: ["upscale", "sharp", "画质", "超分"])
        add(.playbackRow("smooth"), title: L10n.text("Smooth Motion (60 fps)"), section: secPlayback,
            keywords: ["smooth", "fps", "补帧", "流畅"])
        if VideoEnhancement.canConvertHDR {
            add(.playbackRow("hdr"), title: L10n.text("SDR to HDR"), section: secPlayback,
                keywords: ["hdr", "sdr", "hlg", "brightness", "strength", "高动态", "亮度", "强度"])
        }
        add(.playURL, title: L10n.text("Play a URL"), section: secPlayback,
            keywords: ["url", "stream", "link", "播放链接", "串流"])
        add(.editTabBar, title: L10n.text("Edit Tab Bar"), section: secGeneral, subtitle: L10n.text("Choose your tabs and their order."),
            keywords: ["tab", "tabs", "order", "标签栏", "底部", "菜单"])
        add(.hiddenSections, title: L10n.text("Hide or Show Sections"), section: secGeneral,
            keywords: ["hide", "show", "sections", "music", "manga", "novels", "隐藏", "显示", "栏目", "小说", "音乐", "漫画"])
        add(.launchPage, title: L10n.text("Launch Page"), section: secGeneral,
            keywords: ["launch", "start", "open on", "home", "tab", "last opened", "启动", "打开", "首页", "默认页", "上次"])
        add(.tabBarLabels, title: L10n.text("Tab Bar Labels"), section: secGeneral,
            keywords: ["tab", "labels", "标签栏", "文字"])
        add(.language, title: L10n.text("Language"), section: secGeneral,
            keywords: ["language", "locale", "chinese", "english", "japanese", "korean", "语言", "語言", "中文", "英文", "繁體", "简体"])
        if ContentText.offered {
            add(.contentScript, title: L10n.text("Show Source Text in the App's Script"), section: secGeneral,
                keywords: ["simplified", "traditional", "script", "convert", "简体", "繁体", "繁體", "简繁", "繁簡", "转换", "轉換"])
        }
        if DetailScript.offered() {
            add(.detailScript, title: L10n.text("Detail Description Follows the App's Language"), section: secGeneral,
                keywords: ["detail", "description", "synopsis", "overview", "simplified", "traditional", "script", "convert", "简介", "詳情", "详情", "繁简", "简体", "繁体", "轉換", "转换"])
        }
        if #available(iOS 26, *) {
            add(.collapseTabBar, title: L10n.text("Collapse Tab Bar When Scrolling"), section: secGeneral,
                keywords: ["tab", "collapse", "scroll", "标签栏", "收起", "滚动"])
        }
        #else
        add(.language, title: L10n.text("Language"), section: secGeneral,
            keywords: ["language", "locale", "chinese", "english", "japanese", "语言", "中文", "英文"])
        if ContentText.offered {
            add(.contentScript, title: L10n.text("Show Source Text in the App's Script"), section: secGeneral,
                keywords: ["simplified", "traditional", "script", "convert", "简体", "繁体", "繁體", "简繁", "繁簡", "转换", "轉換"])
        }
        if DetailScript.offered() {
            add(.detailScript, title: L10n.text("Detail Description Follows the App's Language"), section: secGeneral,
                keywords: ["detail", "description", "synopsis", "overview", "simplified", "traditional", "script", "convert", "简介", "詳情", "详情", "繁简", "简体", "繁体", "轉換", "转换"])
        }
        add(.launchPage, title: L10n.text("Launch Page"), section: secGeneral,
            keywords: ["launch", "start", "open on", "home", "tab", "last opened", "启动", "打开", "首页", "默认页", "上次"])
        #endif
        #if os(macOS)
        // On iPhone and iPad it is a row of Privacy.
        add(.appLock, title: L10n.text("App Lock"), section: secGeneral,
            keywords: ["lock", "passcode", "password", "touch id", "应用锁", "密码", "锁定", "隐私"])
        add(.holdToQuit, title: L10n.text("Hold ⌘Q to Quit"), section: secGeneral,
            keywords: ["quit", "cmd q", "cmdq", "cmd+q", "command q", "commandq", "⌘q", "hold", "退出", "长按"])
        #endif

        #if os(macOS)
        if store.extrasUnlocked {
            add(.showDanmaku, title: L10n.text("Show Danmaku"), section: secPlayback, subtitle: danmakuNote,
                keywords: ["danmaku", "bullet", "comments", "弹幕"])
            add(.danmakuSettings, title: L10n.text("Danmaku Settings"), section: secPlayback,
                keywords: ["danmaku", "font", "opacity", "speed", "area", "弹幕", "透明度", "速度", "区域"])
            add(.bilibiliCast, title: L10n.text("Cast from the Bilibili App"), section: secPlayback,
                keywords: ["bilibili", "cast", "tv", "b站", "投屏"])
        }
        add(.playOn, title: L10n.text("Play from Other Devices"), section: secPlayback,
            keywords: ["play on", "handoff", "cast", "dlna", "接力", "投屏", "设备"])
        add(.showVideoInfo, title: L10n.text("Show Video Info"), section: secPlayback, subtitle: SettingsNote.playbackInfo,
            keywords: ["info", "fps", "bitrate", "codec", "resolution", "信息", "码率", "帧率", "分辨率"])
        // Rows that only show under another one (Always Show, Hide Video Info After) are left out: they may not be there.
        add(.playbackRow("dataSaver"), title: L10n.text("Data Saver"), section: secPlayback,
            keywords: ["data", "cellular", "traffic", "picture", "poster", "省流量", "流量", "蜂窝", "海报"])
        add(.playbackRow("networkSpeed"), title: L10n.text("Show Network Speed"), section: secPlayback,
            keywords: ["network", "speed", "bitrate", "download", "网速", "速度", "码率", "下载"])
        add(.playbackRow("bufferAhead"), title: L10n.text("Buffer Ahead"), section: secPlayback, subtitle: BufferAhead.note(),
            keywords: ["buffer", "cache", "preload", "seek", "缓冲", "缓存", "预加载", "卡顿", "快进"])
        add(.playbackRow("bufferCap"), title: L10n.text("Buffer Storage Limit"), section: secPlayback,
            keywords: ["buffer", "cache", "limit", "cap", "storage", "size", "gb", "缓存", "上限", "缓冲", "空间", "大小"])
        add(.playbackRow("tagStyle"), title: L10n.text("Video Tag Style"), section: secPlayback,
            keywords: ["tags", "badges", "style", "color", "size", "标签", "勋章", "样式", "颜色"])
        add(.playbackRow("fineSpeed"), title: L10n.text("Fine Playback Speed"), section: secPlayback,
            keywords: ["speed", "step", "0.1", "倍速", "速度", "微调"])
        add(.playbackRow("lookUpSkipTimes"), title: L10n.text("Look Up Intro and Outro Times Online"), section: secPlayback,
            keywords: ["intro", "outro", "online", "lookup", "片头", "片尾", "在线"])
        add(.playbackRow("fingerprintSkip"), title: L10n.text("Detect Repeated Intros and Outros"), section: secPlayback,
            keywords: ["intro", "outro", "detect", "recognise", "fingerprint", "片头", "片尾", "识别"])
        add(.playbackRow("loadingAnimation"), title: L10n.text("Loading Animation"), section: secPlayback,
            keywords: ["loading", "spinner", "animation", "加载", "动画"])
        add(.playbackRow("liveLastChannel"), title: L10n.text("Play Last Channel"), section: secPlayback,
            keywords: ["live", "last channel", "resume", "直播", "上次频道"])
        add(.playbackRow("liveMergePlaylists"), title: L10n.text("Merge Channels Across Playlists"), section: secPlayback,
            keywords: ["live", "merge", "playlists", "lines", "直播", "合并", "线路", "播放列表"])
        if DolbyVisionFEL.offered(aetherRuns: AetherEngineLoader.isAvailable) {
            add(.playbackRow("dolbyVisionFEL"), title: L10n.text("Full Dolby Vision (FEL)"), section: secPlayback,
                keywords: ["dolby vision", "dv", "fel", "profile 7", "hdr", "杜比视界", "杜比", "双层"])
        }
        if ObjectAudio.offered(aetherRuns: AetherEngineLoader.isAvailable) {
            add(.playbackRow("objectAudio"), title: L10n.text("Lossless Atmos & DTS:X"), section: secPlayback,
                keywords: ["truehd", "atmos", "dts:x", "dtsx", "spatial audio", "passthrough", "全景声", "空间音频", "源码", "直通", "音效"])
        }
        if AetherEngineLoader.isAvailable {
            add(.playbackRow("headphoneSurround"), title: L10n.text("Surround on Headphones"), section: secPlayback,
                keywords: ["headphones", "binaural", "surround", "atmos", "spatial audio", "耳机", "双耳", "双耳渲染", "环绕声", "空间音频"])
        }
        add(.playbackRow("autoPlay"), title: L10n.text("Play Automatically"), section: secPlayback,
            subtitle: L10n.text("With Play Automatically on, a video of one episode starts as soon as its page opens."),
            keywords: ["auto", "play", "next", "自动", "播放", "下一集"])
        add(.playbackRow("autoPlaySeries"), title: L10n.text("Play Series Automatically"), section: secPlayback,
            keywords: ["auto", "play", "series", "episode", "自动", "播放", "剧集", "选集"])
        add(.playbackRow("returnsAtEnd"), title: L10n.text("Return to Video Page at End"), section: secPlayback,
            subtitle: PlaybackEndReturn.note, keywords: ["end", "finish", "return", "back", "detail", "page", "last episode", "播完", "结束", "返回", "详情页", "最后一集", "播放完毕"])
        add(.playbackRow("liveSortLines"), title: L10n.text("Sort Lines by Response Time"), section: secPlayback,
            keywords: ["live", "line", "sort", "speed", "response", "直播", "线路", "排序", "响应", "速度"])
        add(.playbackRow("liveOnAirBadges"), title: L10n.text("On-Air Badges"), section: secPlayback,
            subtitle: L10n.text("With On-Air Badges on, favorited live rooms show whether they are broadcasting."), keywords: ["live", "on air", "off air", "badge", "favorites", "broadcasting", "直播", "开播", "未开播", "收藏"])
        add(.playbackRow("liveLogoAddress"), title: L10n.text("Channel Logo Address"), section: secPlayback,
            keywords: ["live", "channel", "logo", "icon", "直播", "频道", "台标", "图标"])
        add(.startSpeed, title: L10n.text("Start Speed"), section: secPlayback,
            keywords: ["speed", "playback speed", "rate", "倍速", "速度", "播放速度"])
        add(.videoQuality, title: L10n.text("Default Quality"), section: secPlayback, subtitle: QualityDefault.note,
            keywords: ["quality", "resolution", "original", "proxy", "清晰度", "画质", "原画", "代理"])
        add(.playbackRow("controlsStyle"), title: L10n.text("Controls Style"), section: secPlayback,
            subtitle: L10n.text("Classic draws the player's buttons without Liquid Glass."),
            keywords: ["controls", "style", "glass", "liquid glass", "classic", "theme", "控件", "样式", "玻璃", "液态玻璃", "经典", "主题"])
        add(.playbackRow("keepControls"), title: L10n.text("Keep Controls Visible"), section: secPlayback,
            keywords: ["controls", "visible", "hide", "控件", "常显"])
        add(.playbackRow("controlsHideDelay"), title: L10n.text("Controls Hide After"), section: secPlayback,
            keywords: ["controls", "hide", "delay", "timer", "控件", "隐藏", "延迟"])
        add(.playbackRow("hideFastLines"), title: L10n.text("Hide Fast Lines"), section: secPlayback,
            keywords: ["fast", "line", "lines", "hide", "original", "极速", "线路", "隐藏", "原画"])
        add(.playbackRow("aspectByOrientation"), title: L10n.text("Aspect Ratio by Orientation"), section: secPlayback,
            subtitle: L10n.text("Remember a picture aspect ratio for landscape videos and another for portrait videos."),
            keywords: ["aspect", "ratio", "portrait", "landscape", "orientation", "画面比例", "横屏", "竖屏", "比例"])
        add(.playbackRow("preferredCloudLine"), title: L10n.text("Preferred Cloud Line"), section: secPlayback,
            subtitle: PreferredCloudLine.note, keywords: ["cloud", "drive", "line", "preferred", "网盘", "线路", "首选"])
        add(.playbackRow("buttonSkip"), title: L10n.text("Skip intro / outro"), section: secPlayback,
            keywords: ["intro", "outro", "skip", "button", "片头", "片尾", "按钮"])
        add(.playbackRow("skipInterval"), title: L10n.text("Skip Interval"), section: secPlayback,
            keywords: ["skip", "seek", "interval", "快进", "快退", "间隔"])
        add(.playbackRow("holdSpeed"), title: L10n.text("Touch and Hold Speed"), section: secPlayback,
            keywords: ["hold", "arrow", "speed", "boost", "长按", "倍速"])
        add(.playbackRow("skipAds"), title: L10n.text("Skip Ad Segments"), section: secPlayback,
            keywords: ["ads", "advert", "skip", "广告", "跳过"])
        add(.playbackRow("cloudflareChecks"), title: L10n.text("Show Cloudflare Checks"), section: secPlayback, subtitle: SettingsNote.cloudflareChecks,
            keywords: ["cloudflare", "cf", "captcha", "verify", "human", "popup", "验证", "人机验证", "弹窗", "盾"])
        add(.playerWindowSize, title: L10n.text("Default Window Size"), section: secPlayback,
            keywords: ["window", "size", "default", "resize", "窗口", "大小", "默认尺寸"])
        add(.playbackRow("menuBarStyle"), title: L10n.text("Menu Bar Playback Style"), section: secPlayback,
            subtitle: MacMenuBarStyle.note, keywords: ["menu bar", "minimal", "waveform", "菜单栏", "状态栏", "极简", "声波"])
        add(.skipIntroOutro, title: L10n.text("Automatically skip intro and outro"), section: secPlayback, subtitle: SettingsNote.introOutro,
            keywords: ["skip", "intro", "outro", "跳过", "片头", "片尾"])
        add(.subtitleStyle, title: L10n.text("Subtitle Style"), section: secPlayback,
            keywords: ["subtitle", "font", "size", "color", "ass", "srt", "字幕", "样式", "字体"])
        add(.subtitleSources, title: L10n.text("Subtitle Sources"), section: secPlayback,
            keywords: ["subtitle", "search", "shooter", "opensubtitles", "字幕", "刮削", "搜索"])
        add(.subtitleLanguages, title: L10n.text("Subtitle Languages"), section: secPlayback,
            keywords: ["subtitle", "language", "order", "字幕", "语言", "繁体", "简体"])
        add(.subtitlePriority, title: L10n.text("Subtitle Priority"), section: secPlayback,
            keywords: ["subtitle", "priority", "order", "bilingual", "translated", "字幕", "优先", "优先级", "双语", "繁体", "简体"])
        if SubtitleTranslationEngine.onDeviceAvailable {
            add(.translationEngine, title: L10n.text("Translation Engine"), section: secPlayback, subtitle: SubtitleTranslationEngine.note,
                keywords: ["translate", "translation", "on-device", "offline", "subtitle", "翻译", "本地", "离线", "字幕", "边看边译", "边看边翻译"])
        }
        add(.playURL, title: L10n.text("Play a URL"), section: secPlayback,
            keywords: ["url", "stream", "link", "播放链接", "串流"])

        if VideoEnhancement.canUpscale {
            add(.sharperPicture, title: L10n.text("Sharper Picture"), section: secPicture, subtitle: upscaleNote,
                keywords: ["upscale", "sharp", "metal", "ai", "anime4k", "waifu2x", "超分", "锐化", "画质"])
        }
        if VideoEnhancement.canSmooth {
            add(.smoothMotion, title: L10n.text("Smooth Motion (60 fps)"), section: secPicture, subtitle: smoothNote,
                keywords: ["smooth", "60", "fps", "motion", "interpolation", "补帧", "流畅", "帧率"])
        }
        if VideoEnhancement.canConvertHDR {
            add(.sdrToHDR, title: L10n.text("SDR to HDR"), section: secPicture, subtitle: hdrNote,
                keywords: ["hdr", "sdr", "hlg", "brightness", "highlight", "strength", "高动态", "亮度", "转换", "强度"])
        }
        #endif

        add(.localCache, title: L10n.text("Local Cache"), section: secAdvanced,
            keywords: ["cache", "storage", "clear", "clean", "disk", "缓存", "清理", "空间"])
        add(.aiModels, title: L10n.text("Downloaded Models"), section: secAdvanced,
            keywords: ["ai", "model", "download", "delete", "anime4k", "waifu2x", "模型", "下载", "上色", "语音"])
        if MusicEnhancer.isAvailable {
            add(.enhanceSongs, title: L10n.text("Enhance Low-Bitrate Songs"), section: secAdvanced,
                keywords: ["music", "song", "mp3", "enhance", "quality", "音乐", "歌曲", "音质", "增强"])
        }
        if store.extrasUnlocked {
            add(.jarRuntime, title: L10n.text("JAR Runtime and Compatibility"), section: secAdvanced,
                keywords: ["jar", "java", "jvm", "python", "node", "js", "runtime", "运行时", "兼容"])
        }
        add(.diagnostics, title: L10n.text("Diagnostic Logs"), section: secAdvanced,
            keywords: ["log", "diagnostic", "debug", "日志", "诊断"])
        #if os(iOS)
        add(.privacy, title: L10n.text("Privacy"), section: secAdvanced,
            keywords: ["privacy", "error", "tmdb", "proxy", "cloudflare", "代理", "lock", "passcode", "face id", "touch id", "隐私", "报错", "刮削", "应用锁", "密码", "面容"])
        #else
        add(.errorReports, title: L10n.text("Send Error Reports"), section: secAdvanced, subtitle: errorReportsNote,
            keywords: ["error", "crash", "report", "privacy", "错误报告", "崩溃", "隐私"])
        add(.tmdbLookup, title: L10n.text("Look Up Titles on TMDB"), section: secAdvanced, subtitle: tmdbNote,
            keywords: ["tmdb", "metadata", "poster", "cast", "刮削", "海报", "演员"])
        add(.keepSourceIntro, title: L10n.text("Keep the Source's Own Intro"), section: secAdvanced,
            keywords: ["intro", "description", "synopsis", "简介", "介绍", "源"])
        add(.metadataProxy, title: L10n.text("Load Pictures and Info Through Yingxia"), section: secAdvanced, subtitle: metadataProxyNote,
            keywords: ["proxy", "cloudflare", "tmdb", "douban", "poster", "image", "代理", "豆瓣", "海报", "图片"])
        #endif

        if Updates.channel != .none {
            add(.softwareUpdate, title: L10n.text("Software Update"), section: secAbout,
                keywords: ["update", "version", "check", "升级", "更新", "版本"])
            #if os(macOS)
            if updates.installer != nil {
                add(.autoInstallUpdates, title: L10n.text("Install Updates Automatically"), section: secAbout,
                    keywords: ["auto", "update", "install", "自动更新", "自动安装"])
            }
            #endif
        }
        if !updates.currentNotes.isEmpty {
            add(.releaseNotes, title: L10n.text("What's New in Version %@", updates.displayVersion), section: secAbout,
                keywords: ["release", "notes", "changelog", "what's new", "更新日志"])
        }
        add(.website, title: L10n.text("Official Website"), section: secAbout,
            keywords: ["website", "site", "homepage", "官网", "网站"])
        add(.shareApp, title: L10n.text("Share Yingxia"), section: secAbout,
            keywords: ["share", "recommend", "分享", "推荐"])
        add(.licenses, title: L10n.text("Open Source Licenses"), section: secAbout,
            keywords: ["license", "open source", "third party", "开源", "协议", "许可"])

        return items
    }
}

#if os(iOS)
/// The hero card's fill: the row colour lit from above by the icon's cyan and indigo.
private struct SettingsHeroGlow: View {
    var body: some View {
        ZStack {
            SettingsStyle.rowFill
            RadialGradient(colors: [Brand.cyan.opacity(0.32), .clear], center: .top, startRadius: 0, endRadius: 230)
            RadialGradient(colors: [Brand.indigo.opacity(0.22), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 260)
        }
    }
}

/// A tile at the top of Settings: a symbol on a grey disc and the way out in the corner, then the title and one line
/// about it. Drawn in the rows' fill and corner, so it reads as part of the same form.
private struct SettingsTile: View {
    let symbol: String
    let tint: Color
    let title: String
    let subtitle: String
    var external = false
    @AppStorage(IconStyle.key) private var style = IconStyle.kubai
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                if style == .kubai, let artwork = KubaiSymbols.settings[symbol] {
                    Image(artwork).resizable().interpolation(.high).scaledToFit().frame(width: 44, height: 44)
                        .frame(width: 40, height: 40)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 17, weight: .semibold)).foregroundStyle(tint)
                        .frame(width: 40, height: 40)
                        .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                }
                Spacer(minLength: 0)
                Image(systemName: external ? "arrow.up.right" : "chevron.forward")
                    .font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard()
    }
}

#if os(iOS)
/// "Up to Date" with a green seal before it.
private struct UpToDateLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.foregroundStyle(.green).imageScale(.small)
            configuration.title
        }
    }
}
#endif

/// Answers the press itself, not the release: a slight sink on a critically damped spring, so a quick tap still shows.
private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 1), value: configuration.isPressed)
    }
}

/// Playback on iPhone and iPad: the player's gestures, danmaku and picture, each note under the group it explains.
struct PlaybackSettingsView: View {
    @Environment(Store.self) private var store
    @AppStorage(DanmakuPreference.key) private var showsDanmaku = true
    @StoredSetting(SpeedBoost.key) private var holdSpeed = SpeedBoost.standard
    @StoredSetting(PictureLevel.key) private var slidesLevels = true
    @StoredSetting(PictureSlide.episodesKey) private var slidesEpisodes = false
    @StoredSetting(PictureSlide.rightEpisodesKey) private var slidesRightEpisodes = false
    @StoredSetting(ScrubPreview.thumbnailsKey) private var scrubThumbnails = true
    @StoredSetting(PlayerControlsStyle.key) private var controlsStyle = PlayerControlsStyle.glass.rawValue
    #if os(iOS)
    @StoredSetting(NewPlayerControls.key) private var newPlayerControls = NewPlayerControls.standard
    #endif
    @StoredSetting(PictureDoubleTap.key) private var doubleTap = PictureDoubleTap.standard()
    @StoredSetting(BackgroundSound.key) private var playsSoundInBackground = false
    @StoredSetting(LockPause.key) private var pausesOnLock = false
    @StoredSetting(SilentSwitch.key) private var respectsSilentSwitch = false
    @StoredSetting("player.pauseOnSettings") private var pausesOnSettings = false
    @StoredSetting(PlayerStartMuted.key) private var startsMuted = false
    @StoredSetting(PlayerButtons.airPlayKey) private var showsAirPlayButton = true
    @StoredSetting(PlayerButtons.pictureSizeKey) private var showsPictureSizeButton = false
    @StoredSetting(PlayerButtons.pictureAspectKey) private var showsPictureAspectButton = false
    @StoredSetting(PictureAspect.byOrientationKey) private var aspectByOrientation = false
    @StoredSetting(PlayerButtons.danmakuKey) private var showsDanmakuButton = true
    @StoredSetting(PlayerButtons.subtitlesKey) private var showsSubtitlesButton = true
    @StoredSetting(PlayerButtons.speedKey) private var showsSpeedButton = true
    @StoredSetting(PlayerButtons.episodesKey) private var showsEpisodesButton = true
    @StoredSetting(PlayerButtons.rotateKey) private var showsRotateButton = true
    #if os(iOS)
    @StoredSetting(PlayerButtons.sourceKey) private var showsSourceButton = false
    #endif
    @StoredSetting(PlayerButtons.saveFrameKey) private var showsSaveFrameButton = false
    @StoredSetting(PlayerButtons.favoriteKey) private var showsFavoriteButton = false
    #if os(iOS)
    @StoredSetting(MiniProgress.key) private var showsMiniProgress = false
    @StoredSetting(TimeBesideBar.key) private var timeBesideBar = false
    @StoredSetting(FinishTime.key) private var showsFinishTime = false
    #endif
    @StoredSetting(PlayerButtons.skipKey) private var showsSkipButton = false
    @StoredSetting(PlayerButtons.audioKey) private var showsAudioButton = false
    @StoredSetting(LockButtonSide.key) private var lockSide = LockButtonSide.left.rawValue
    @StoredSetting(PlaybackTags.key) private var showsTags = true
    @StoredSetting(PictureInPicturePreference.key) private var allowsPictureInPicture = true
    #if os(iOS)
    @StoredSetting(PictureInPicturePreference.returnsFullScreenKey) private var returnsFullScreen = false
    #endif
    @StoredSetting(PlayerControlsVisibility.key) private var keepsControlsVisible = false
    @StoredSetting(PlayerControlsHideDelay.key) private var controlsHideDelay = 0.0
    // Hides recognized fast lines when another line remains (#4447).
    @StoredSetting(PlaybackLineFilter.hideFastKey) private var hideFastLines = false
    @StoredSetting(PreferredCloudLine.key) private var preferredCloudLine = PreferredCloudLine.standard.rawValue
    @StoredSetting(SkipInterval.key) private var skipInterval = SkipInterval.standard
    @StoredSetting(PictureSeek.spanKey) private var slideSeekSpan = PictureSeek.span
    @AppStorage(VideoEnhancement.upscaleKey) private var upscalesVideo = false
    @AppStorage(VideoEnhancement.smoothKey) private var smoothsVideo = false
    @AppStorage(VideoEnhancement.hdrKey) private var convertsToHDR = false
    @AppStorage(PlaybackInfo.key) private var showsPlaybackInfo = false
    @StoredSetting(PlaybackInfoHide.key) private var infoHideAfter = 0.0
    @StoredSetting(NetworkSpeedReadout.key) private var showsNetworkSpeed = false
    @StoredSetting(NetworkSpeedReadout.alwaysKey) private var alwaysShowsNetworkSpeed = NetworkSpeedReadout.alwaysStandard
    @StoredSetting(DataSaver.key) private var dataSaver = false
    @StoredSetting(BufferAhead.key) private var bufferAhead = 0
    @StoredSetting(BufferAhead.capKey) private var bufferCap = 0
    @StoredSetting(LastLiveChannel.resumeKey) private var playsLastChannel = false
    @StoredSetting(LastLiveChannel.quickKey) private var startsWithoutWaiting = false
    @StoredSetting(LiveStatusProbe.enabledKey) private var showsOnAirBadges = true
    @StoredSetting(LiveLineIndex.enabledKey) private var mergesPlaylists = false
    @StoredSetting(LiveLineRanking.sortsKey) private var sortsLines = false
    @StoredSetting(AdSkip.key) private var skipsAds = true
    @StoredSetting(CloudflareCheckWindows.key) private var showsCloudflareChecks = true
    @StoredSetting(PageAutoPlay.key) private var autoPlays = PageAutoPlay.standard
    @StoredSetting(PageAutoPlay.seriesKey) private var autoPlaysSeries = PageAutoPlay.seriesStandard
    @StoredSetting(WatchPage.fullScreenKey) private var startsFullScreen = false
    @StoredSetting(PlaybackEndReturn.key) private var returnsToPageAtEnd = PlaybackEndReturn.standard
    @StoredSetting(DownloadPortraitPlayback.key) private var portraitOfflinePlayback = false
    @StoredSetting(FullScreenOrientation.key) private var fullScreenOrientation = FullScreenOrientation.standard.rawValue
    @StoredSetting(QualityDefault.key) private var qualityDefault = QualityDefault.standard.rawValue
    /// The profile's switch for intros and outros, kept with its times rather than in the app's own defaults.
    @State private var skipsIntros = false
    @StoredSetting(PlaybackSkipLookup.enabledKey) private var looksUpSkipTimes = false
    @StoredSetting(FingerprintSkip.enabledKey) private var detectsSkipTimes = false
    @StoredSetting(DolbyVisionFEL.key) private var composesDolbyVisionFEL = true
    @StoredSetting(ObjectAudio.key) private var rendersObjectAudio = false
    @StoredSetting(HeadphoneSurround.key) private var surroundsHeadphones = false
    /// The speed every video starts at (Settings › Playback), saved on change.
    @State private var playbackSpeed = PlaybackSpeed.standard
    @StoredSetting(PlaybackSpeed.fineControlKey) private var fineSpeedControl = false
    @StoredSetting(DownloadLibrary.cachesNextKey) private var cachesNext = false
    var body: some View {
        SettingsPage(title: L10n.text("Playback"), symbol: "slider.horizontal.below.rectangle", glassCards: true) {
            // Where people look for it first (#1488): the switch, and where each title's times are set.
            SettingsGroup(footer: SettingsNote.introOutro) {
                Toggle(isOn: $skipsIntros) {
                    FormLabel(symbol: "arrow.right.to.line", tint: .mint, title: L10n.text("Automatically skip intro and outro"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.skipIntros")
                .onAppear { skipsIntros = EpisodeSkipSettings.isAutomatic(defaults: store.playbackDefaults) }
                .onChange(of: skipsIntros) { _, on in EpisodeSkipSettings.setAutomatic(on, defaults: store.playbackDefaults) }
                .settingsAnchor(.playbackRow("skipIntros"))
            }
            // Off unless chosen: each lookup tells three outside services what plays (#2653).
            SettingsGroup(footer: L10n.text("Looks up a TV episode's or movie's intro and outro times in TheIntroDB, IntroDB and TheOtherDB, which then learn what you play. Their times show a Skip button; they don't skip by themselves.")) {
                Toggle(isOn: $looksUpSkipTimes) {
                    FormLabel(symbol: "globe", tint: .mint, title: L10n.text("Look Up Intro and Outro Times Online"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.onlineSkipTimes")
                .settingsAnchor(.playbackRow("lookUpTimes"))
            }
            // Off unless chosen: recognising reads each episode's opening and ending sound again.
            SettingsGroup(footer: L10n.text("Compares the sound of each episode's opening and ending on this device to find the part that repeats, from the second episode on, then skips it or shows a Skip button. Nothing is uploaded. Each episode's ends are read from the source once more, which uses extra data, so it doesn't run on cellular.")) {
                Toggle(isOn: $detectsSkipTimes) {
                    FormLabel(symbol: "waveform", tint: .mint, title: L10n.text("Detect Repeated Intros and Outros"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.fingerprintSkip")
                .settingsAnchor(.playbackRow("fingerprintSkip"))
            }
            // Dolby Vision 7 with a full enhancement layer: both layers composed in AetherEngine (Docs/dolby-vision-fel.md).
            if DolbyVisionFEL.offered(aetherRuns: AetherEngineLoader.isAvailable) {
                SettingsGroup(footer: DolbyVisionFEL.note) {
                    Toggle(isOn: $composesDolbyVisionFEL) {
                        FormLabel(symbol: "rectangle.stack.fill", tint: .indigo, title: L10n.text("Full Dolby Vision (FEL)"))
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.dolbyVisionFEL")
                    .settingsAnchor(.playbackRow("dolbyVisionFEL"))
                }
            }
            // TrueHD Atmos and DTS:X with their heights, in AetherEngine (Docs/object-audio.md).
            if ObjectAudio.offered(aetherRuns: AetherEngineLoader.isAvailable) {
                SettingsGroup(footer: ObjectAudio.note) {
                    Toggle(isOn: $rendersObjectAudio) {
                        FormLabel(symbol: "waveform", tint: .pink, title: L10n.text("Lossless Atmos & DTS:X"))
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.objectAudio")
                    .settingsAnchor(.playbackRow("objectAudio"))
                }
            }
            // Surround as binaural stereo on headphones, in AetherEngine (Docs/object-audio.md).
            if AetherEngineLoader.isAvailable {
                SettingsGroup(footer: HeadphoneSurround.note) {
                    Toggle(isOn: $surroundsHeadphones) {
                        FormLabel(symbol: "headphones", tint: .purple, title: L10n.text("Surround on Headphones"))
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.headphoneSurround")
                    .settingsAnchor(.playbackRow("headphoneSurround"))
                }
            }
            // iPhone only: the player turns the screen only there (`PlayerOrientation.available`).
            if UIDevice.current.userInterfaceIdiom == .phone {
                // Which way Full Screen turns (#6813), beside the downloads' own switch, which still opens every
                // download upright whatever is chosen here.
                SettingsGroup(footer: FullScreenOrientation.note + " " + L10n.text("With Portrait Playback for Offline Downloads on, downloaded videos always open upright.")) {
                    Picker(selection: Binding(get: { FullScreenOrientation(rawValue: fullScreenOrientation) ?? .standard },
                                              set: { fullScreenOrientation = $0.rawValue })) {
                        ForEach(FullScreenOrientation.allCases, id: \.self) { Text($0.title).tag($0) }
                    } label: {
                        FormLabel(symbol: "rectangle.landscape.rotate", tint: .orange, title: L10n.text("Full Screen Orientation"))
                    }
                    .accessibilityIdentifier("settings.fullScreenOrientation")
                    .settingsAnchor(.playbackRow("fullScreenOrientation"))
                    Toggle(isOn: $portraitOfflinePlayback) {
                        FormLabel(symbol: "rectangle.portrait", tint: .purple,
                                  title: L10n.text("Portrait Playback for Offline Downloads"))
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.downloadsPortraitPlayback")
                    .settingsAnchor(.playbackRow("downloadsPortrait"))
                }
            }
            // Few groups with short rows: one card per switch, each with its own long note, read as a stack of
            // fragments, and a long title pushed the switch's row to two lines.
            SettingsGroup(title: L10n.text("Gestures"), footer: L10n.text("Touch and hold the video to play at this speed. Slide sideways to change it, or slide down to keep it after you let go.")
                          + " " + L10n.text("Slide up or down on the left of the video to change the brightness, or on the right to change the volume.")
                          + " " + L10n.text("With Switch Episodes, slide up for the next episode or live channel, or down for the previous one; movies keep the brightness and the volume.")
                          + " " + L10n.text("With Double-Tap set to Seek, a double tap on the left or right of the video skips back or forward, and one in the middle plays or pauses.")
                          + " " + L10n.text("On live TV there is nothing to skip, so a double tap set to Seek does nothing.")
                          + (UIDevice.current.userInterfaceIdiom == .phone ? " " + L10n.text("Full Screen switches a video page's player in and out of full screen; elsewhere, as on live TV, it turns the picture.") : "")
                          + " " + L10n.text("With Off, a tap shows or hides the controls at once.")) {
                // Off for those who'd rather a hold did nothing (#1149).
                Picker(selection: $holdSpeed) {
                    Text(L10n.text("Off")).tag(SpeedBoost.off)
                    ForEach(SpeedBoost.startRates, id: \.self) { Text($0.formatted(.number.precision(.fractionLength(0...2))) + "×").tag($0) }
                } label: {
                    FormLabel(symbol: "forward.fill", tint: .orange, title: L10n.text("Touch and Hold Speed"))
                }
                .settingsAnchor(.playbackRow("holdSpeed"))
                // The skip buttons and a double tap on a side (#929).
                Picker(selection: Binding(get: { SkipInterval.seconds(skipInterval) }, set: { skipInterval = $0 })) {
                    ForEach(SkipInterval.choices, id: \.self) { Text(L10n.text("%lld s", Int($0))).tag($0) }
                } label: {
                    FormLabel(symbol: SkipInterval.symbol(forward: true, seconds: skipInterval), tint: .blue, title: L10n.text("Skip Interval"))
                }
                .accessibilityIdentifier("settings.skipInterval")
                .settingsAnchor(.playbackRow("skipInterval"))
                // The span of a swipe across the picture, separate from skip buttons and the seek bar (#8286).
                Picker(selection: Binding(get: { PictureSeek.normalizedSpan(slideSeekSpan) }, set: { slideSeekSpan = $0 })) {
                    ForEach(PictureSeek.spanChoices, id: \.self) { Text(L10n.text("%lld min", Int($0 / 60))).tag($0) }
                } label: {
                    FormLabel(symbol: "arrow.left.arrow.right", tint: .gray, title: L10n.text("Slide Seek Span"),
                              subtitle: L10n.text("How much time a slow swipe across the width of the video moves. Faster swipes still move farther."))
                }
                .accessibilityIdentifier("settings.slideSeekSpan")
                .settingsAnchor(.playbackRow("slideSeekSpan"))
                // What two taps do (#3360): Full Screen only on iPhone, whose video page has a player to enlarge.
                Picker(selection: $doubleTap) {
                    Text(L10n.text("Play/Pause")).tag(PictureDoubleTap.playPause)
                    Text(L10n.text("Seek")).tag(PictureDoubleTap.seek)
                    if UIDevice.current.userInterfaceIdiom == .phone || doubleTap == .fullScreen {
                        Text(L10n.text("Full Screen")).tag(PictureDoubleTap.fullScreen)
                    }
                    Text(L10n.text("Off")).tag(PictureDoubleTap.off)
                } label: {
                    FormLabel(symbol: "hand.tap.fill", tint: .green, title: L10n.text("Double-Tap"))
                }
                .accessibilityIdentifier("settings.doubleTap")
                .settingsAnchor(.playbackRow("doubleTap"))
                Picker(selection: Binding(get: { PictureSlide(levels: slidesLevels, episodes: slidesEpisodes, rightEpisodes: slidesRightEpisodes) },
                                          set: { slidesLevels = $0.setsLevels; slidesEpisodes = $0.switchesEpisodes; slidesRightEpisodes = $0.switchesRightEpisodes })) {
                    Text(L10n.text("Brightness and Volume")).tag(PictureSlide.levels)
                    Text(L10n.text("Switch Episodes")).tag(PictureSlide.episodes)
                    Text(L10n.text("Brightness Left, Episodes Right")).tag(PictureSlide.rightEpisodes)
                    Text(L10n.text("Off")).tag(PictureSlide.off)
                } label: {
                    FormLabel(symbol: "arrow.up.and.down", tint: .orange, title: L10n.text("Slide Up or Down"))
                }
                .accessibilityIdentifier("settings.slide")
                .settingsAnchor(.playbackRow("brightness"))
                // Off, sliding across the video or dragging the seek bar shows only the bar and the time (#4280).
                Toggle(isOn: $scrubThumbnails) {
                    FormLabel(symbol: "photo.on.rectangle", tint: .indigo, title: L10n.text("Scrub Preview Thumbnails"),
                              subtitle: L10n.text("Show a frame above the progress bar while you slide across the video or drag the bar."))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.scrubThumbnails")
                .settingsAnchor(.playbackRow("scrubThumbnails"))
            }
            // The speed every video starts at, chosen here so it sticks across relaunches.
            SettingsGroup(title: L10n.text("Playback Speed"), footer: L10n.text("Each new title starts at this speed. A speed you pick in the player is remembered for that title and its episodes.")) {
                // Optional 0.1× steps for people who find the standard speeds too far apart (#4032).
                Toggle(isOn: $fineSpeedControl) {
                    FormLabel(symbol: "slider.horizontal.3", tint: .orange, title: L10n.text("Fine Playback Speed"),
                              subtitle: L10n.text("Offer 0.1× steps from 0.5× to 2× in the player and here."))
                }
                .settingsSwitch()
                // Turning fine steps off can leave the picker below showing a speed its menu no longer offers.
                .onChange(of: fineSpeedControl) { _, _ in playbackSpeed = PlaybackSpeed.load() }
                Picker(selection: Binding(get: { playbackSpeed }, set: { playbackSpeed = $0; PlaybackSpeed.save($0) })) {
                    ForEach(PlaybackSpeed.menuSpeeds(), id: \.self) { Text(PlaybackSpeed.speedLabel($0)).tag($0) }
                } label: {
                    FormLabel(symbol: "speedometer", tint: .orange, title: L10n.text("Start Speed"))
                }
                .accessibilityIdentifier("settings.playbackSpeed")
                .onAppear { playbackSpeed = PlaybackSpeed.load() }
                .settingsAnchor(.playbackRow("startSpeed"))
            }
            // What plays when a source offers several qualities, instead of asking on every new source (#2609, #1708).
            SettingsGroup(title: L10n.text("Quality"), footer: QualityDefault.note) {
                Picker(selection: Binding(get: { QualityDefault(rawValue: qualityDefault) ?? .standard }, set: { qualityDefault = $0.rawValue })) {
                    ForEach(QualityDefault.allCases, id: \.self) { Text($0.title).tag($0) }
                } label: {
                    FormLabel(symbol: "sparkles.tv", tint: .purple, title: L10n.text("Default Quality"))
                }
                .accessibilityIdentifier("settings.qualityDefault")
                .settingsAnchor(.playbackRow("videoQuality"))
            }
            // Minutes of the playing video read ahead to storage, never memory (#7218, #6700, #1522, #6231).
            SettingsGroup(footer: BufferAhead.note(cap: BufferAhead.diskCap(for: bufferCap))) {
                Picker(selection: $bufferAhead) {
                    ForEach(BufferAhead.choices, id: \.self) { Text(BufferAhead.label($0)).tag($0) }
                } label: {
                    FormLabel(symbol: "internaldrive.fill", tint: .indigo, title: L10n.text("Buffer Ahead"))
                }
                .accessibilityIdentifier("settings.bufferAhead")
                .settingsAnchor(.playbackRow("bufferAhead"))
                // The most storage those minutes may take (#11014).
                Picker(selection: $bufferCap) {
                    ForEach(BufferAhead.capChoices, id: \.self) { Text(BufferAhead.capLabel($0)).tag($0) }
                } label: {
                    FormLabel(symbol: "internaldrive.fill", tint: .indigo, title: L10n.text("Buffer Storage Limit"))
                }
                .disabled(bufferAhead == 0)
                .accessibilityIdentifier("settings.bufferCap")
                .settingsAnchor(.playbackRow("bufferCap"))
            }
            // The last episode or a film ended: back to the video's page, as Apple TV does (#1827, #8293).
            SettingsGroup(footer: PlaybackEndReturn.note) {
                Toggle(isOn: $returnsToPageAtEnd) {
                    FormLabel(symbol: "arrow.uturn.backward", tint: .teal, title: L10n.text("Return to Video Page at End"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.returnsToPageAtEnd")
                .settingsAnchor(.playbackRow("returnsAtEnd"))
            }
            // The iPhone's and iPad's video page, with the player on it (#885, #1065, #1168).
            if UIDevice.current.userInterfaceIdiom == .phone || WatchPage.playsOnPad {
                SettingsGroup(title: L10n.text("Video Page"), footer: L10n.text("With Play Automatically on, a video of one episode starts as soon as its page opens. With Start in Full Screen on, a video fills the screen as soon as it starts on its page.") + " " + L10n.text("With Play Series Automatically on, a series also starts as soon as its page opens, at the episode you stopped at or its first episode.")) {
                    Toggle(isOn: $autoPlays) {
                        FormLabel(symbol: "play.fill", tint: .pink, title: L10n.text("Play Automatically"))
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.watchAutoPlay")
                    .settingsAnchor(.playbackRow("autoPlay"))
                    // Needs Play Automatically: reads off while that is off, and keeps the choice for when it is on again (#9601).
                    Toggle(isOn: Binding(get: { autoPlays && autoPlaysSeries }, set: { autoPlaysSeries = $0 })) {
                        FormLabel(symbol: "play.rectangle.on.rectangle.fill", tint: .pink, title: L10n.text("Play Series Automatically"))
                    }
                    .settingsSwitch()
                    .disabled(!autoPlays)
                    .accessibilityIdentifier("settings.watchAutoPlaySeries")
                    .settingsAnchor(.playbackRow("autoPlaySeries"))
                    Toggle(isOn: $startsFullScreen) {
                        FormLabel(symbol: "arrow.up.left.and.arrow.down.right", tint: .indigo, title: L10n.text("Start in Full Screen"))
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.watchFullScreen")
                    .settingsAnchor(.playbackRow("fullScreen"))
                }
            }
            // Live TV opens on the channel watched last, skipping the playlist and the channel list (#3985).
            SettingsGroup(title: L10n.text("Live TV"), footer: L10n.text("With Play Last Channel on, opening Live TV plays the channel you watched last, from the same playlist.") + " " + L10n.text("With On-Air Badges on, favorited live rooms show whether they are broadcasting.")
                          + " " + L10n.text("With Sort Lines by Response Time on, a channel's lines are listed quickest first. Lines not measured in the last five minutes are measured when the channel opens.")
                          + " " + L10n.text("With Merge Channels Across Playlists on, a channel also gets the lines of channels with the same name in your other playlists, and the player moves to the next line when one fails.")) {
                Toggle(isOn: $playsLastChannel) {
                    FormLabel(symbol: "dot.radiowaves.left.and.right", tint: .red, title: L10n.text("Play Last Channel"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.liveLastChannel")
                .settingsAnchor(.playbackRow("liveLastChannel"))
                if playsLastChannel {
                    Toggle(isOn: $startsWithoutWaiting) {
                        FormLabel(symbol: "bolt.fill", tint: .orange, title: L10n.text("Start Without Waiting"), subtitle: L10n.text("With Start Without Waiting on, the channel starts after four seconds even if its playlist is still loading. The other channels appear once it has."))
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.liveLastChannelQuick")
                }
                // Whether favorited live rooms are on the air, on the Favorites page.
                Toggle(isOn: $showsOnAirBadges) {
                    FormLabel(symbol: "checkmark.seal.fill", tint: .green, title: L10n.text("On-Air Badges"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.liveOnAirBadges")
                .settingsAnchor(.playbackRow("liveOnAirBadges"))
                // A channel's lines quickest first, in the player's list (#5516).
                Toggle(isOn: $sortsLines) {
                    FormLabel(symbol: "speedometer", tint: .blue, title: L10n.text("Sort Lines by Response Time"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.liveSortLines")
                .settingsAnchor(.playbackRow("liveSortLines"))
                // Same-named channels of different playlists as one channel with all their lines (#5947, #5516).
                Toggle(isOn: $mergesPlaylists) {
                    FormLabel(symbol: "arrow.triangle.merge", tint: .indigo, title: L10n.text("Merge Channels Across Playlists"))
                }
                .settingsSwitch()
                .onChange(of: mergesPlaylists) { _, _ in store.refreshLiveLineIndex() }
                .accessibilityIdentifier("settings.liveMergePlaylists")
                .settingsAnchor(.playbackRow("liveMergePlaylists"))
                ChannelLogoAddressRow().settingsAnchor(.playbackRow("liveLogoAddress"))
            }
            // The full-screen controls: which edge the lock is on (#1922), and Picture in Picture for those who
            // never want it (#1731).
            SettingsGroup(title: L10n.text("Controls"), footer: L10n.text("With Picture in Picture on, a video carries on in a small window when you leave the app.")
                          + " " + L10n.text("With Play Sound in Background on, only its sound carries on instead, and the picture is back when you return.")) {
                Picker(selection: Binding(get: { LockButtonSide.side(lockSide) }, set: { lockSide = $0.rawValue })) {
                    Text(L10n.text("Left")).tag(LockButtonSide.left)
                    Text(L10n.text("Right")).tag(LockButtonSide.right)
                } label: {
                    FormLabel(symbol: "lock.fill", tint: .blue, title: L10n.text("Lock Button"))
                }
                .accessibilityIdentifier("settings.lockSide")
                .settingsAnchor(.playbackRow("lockSide"))
                Toggle(isOn: $allowsPictureInPicture) {
                    FormLabel(symbol: "pip.fill", tint: .purple, title: L10n.text("Picture in Picture"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.pictureInPicture")
                .settingsAnchor(.playbackRow("pip"))
                #if os(iOS)
                if allowsPictureInPicture {
                    Toggle(isOn: $returnsFullScreen) {
                        FormLabel(symbol: "pip.exit", tint: .purple, title: L10n.text("Return to Full Screen"), subtitle: L10n.text("A full-screen video you put in Picture in Picture opens full screen again when you return to it."))
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.pipReturnsFullScreen")
                    .settingsAnchor(.playbackRow("pipReturnsFullScreen"))
                }
                #endif
                // The sound alone when leaving the app (#2968), as a podcast or a concert is listened to.
                Toggle(isOn: $playsSoundInBackground) {
                    FormLabel(symbol: "speaker.wave.2.fill", tint: .pink, title: L10n.text("Play Sound in Background"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.backgroundSound")
                .settingsAnchor(.playbackRow("backgroundSound"))
                #if os(iOS)
                // Locking pauses even when the sound or the window would carry on (#8520). Off unless turned on.
                Toggle(isOn: $pausesOnLock) {
                    FormLabel(symbol: "lock.iphone", tint: .orange, title: L10n.text("Pause When Locked"),
                              subtitle: LockPause.note)
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.pauseOnLock")
                .settingsAnchor(.playbackRow("pauseOnLock"))
                Toggle(isOn: $pausesOnSettings) {
                    FormLabel(symbol: "pause.circle", tint: .orange, title: L10n.text("Pause While Settings Open"),
                              subtitle: L10n.text("Pauses the video when you open the player's settings panel, and resumes when you close it."))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.pauseOnSettings")
                .settingsAnchor(.playbackRow("pauseOnSettings"))
                // The Ring/Silent switch silences video and music (#7707). Off unless turned on: the
                // ambient categories that obey it don't play in the background, as the note says.
                Toggle(isOn: $respectsSilentSwitch) {
                    FormLabel(symbol: "bell.slash.fill", tint: .red, title: L10n.text("Respect Silent Switch"),
                              subtitle: SilentSwitch.note)
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.silentSwitch")
                .settingsAnchor(.playbackRow("silentSwitch"))
                #endif
                Toggle(isOn: $keepsControlsVisible) {
                    FormLabel(symbol: "eye.fill", tint: .blue, title: L10n.text("Keep Controls Visible"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.keepControlsVisible")
                .settingsAnchor(.playbackRow("keepControls"))
                #if !os(tvOS)
                // How long the controls stay up after the last interaction (#3108). 0 is each place's own delay.
                // Not on Apple TV: AVKit's own transport bar decides when it hides there. A 3.5 s value saved
                // before that choice was removed reads as 3 s (#6873).
                Picker(selection: Binding(get: { PlayerControlsHideDelay.normalized(controlsHideDelay) }, set: { controlsHideDelay = $0 })) {
                    Text(L10n.text("Default")).tag(0.0)
                    ForEach(PlayerControlsHideDelay.choices, id: \.self) { Text(L10n.text("%g s", $0)).tag($0) }
                } label: {
                    FormLabel(symbol: "timer", tint: .blue, title: L10n.text("Controls Hide After"))
                }
                .accessibilityIdentifier("settings.controlsHideDelay")
                .settingsAnchor(.playbackRow("controlsHideDelay"))
                .onAppear { PlayerControlsHideDelay.migrate() }
                #endif
                #if os(iOS)
                Toggle(isOn: $showsMiniProgress) {
                    FormLabel(symbol: "rectangle.bottomthird.inset.filled", tint: .teal, title: L10n.text("Mini Progress Bar"),
                              subtitle: L10n.text("A thin line along the bottom shows how far the video is while the controls are hidden."))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.miniProgress")
                .settingsAnchor(.playbackRow("miniProgress"))
                Toggle(isOn: $timeBesideBar) {
                    FormLabel(symbol: "timer", tint: .teal, title: L10n.text("Time Beside the Progress Bar"),
                              subtitle: L10n.text("In full screen, the time played and the time left stand at the two ends of the progress bar. Needs New Player Controls."))
                }
                .settingsSwitch()
                .disabled(!newPlayerControls)
                .accessibilityIdentifier("settings.timeBesideBar")
                .settingsAnchor(.playbackRow("timeBesideBar"))
                Toggle(isOn: $showsFinishTime) {
                    FormLabel(symbol: "clock.fill", tint: .gray, title: L10n.text("Show Finish Time"),
                              subtitle: L10n.text("The seek bar's time also says when the video ends at the current speed, like \u{2192} 21:45. Needs New Player Controls."))
                }
                .settingsSwitch()
                .disabled(!newPlayerControls)
                .accessibilityIdentifier("settings.finishTime")
                .settingsAnchor(.playbackRow("finishTime"))
                #endif
                // Hides recognized fast lines when another line remains (#4447).
                Toggle(isOn: $hideFastLines) {
                    FormLabel(symbol: "speedometer", tint: .orange, title: L10n.text("Hide Fast Lines"),
                              subtitle: L10n.text("Hides lines labeled as fast, such as 极速 or 流畅, when another line remains. Unrecognized labels stay visible."))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.hideFastLines")
                .settingsAnchor(.playbackRow("hideFastLines"))
                PreferredCloudLineRow()
                    .accessibilityIdentifier("settings.preferredCloudLine")
                    .settingsAnchor(.playbackRow("preferredCloudLine"))
            }
            // Which buttons the player shows (#3358), and one more to save the frame across from the lock (#2182).
            // Picture in Picture's button goes with its switch above.
            // The note under the group: as a subtitle, it pushed the picker's value onto a line of its own.
            SettingsGroup(footer: L10n.text("Classic draws the player's buttons without Liquid Glass.")) {
                // The player's buttons on Liquid Glass, or Classic with none (#3453). Liquid Glass unless chosen.
                Picker(selection: $controlsStyle) {
                    ForEach(PlayerControlsStyle.allCases) { Text($0.title).tag($0.rawValue) }
                } label: {
                    FormLabel(symbol: "circle.circle", tint: .indigo, title: L10n.text("Controls Style"))
                }
                .accessibilityIdentifier("settings.controlsStyle")
                .settingsAnchor(.playbackRow("controlsStyle"))
                FormLink(symbol: "circle.dotted", tint: .indigo, title: L10n.text("Loading Animation")) { LoadingAnimationSettingsView() }
                    .accessibilityIdentifier("settings.loadingAnimation")
                    .settingsAnchor(.playbackRow("loadingAnimation"))
            }
            #if os(iOS)
            // The player's controls drawn in UIKit, on unless turned off: the previous ones stay for anyone they fail.
            SettingsGroup(footer: L10n.text("If the app closes while playing, turn this off to go back to the previous controls, and send feedback.")) {
                Toggle(isOn: $newPlayerControls) {
                    FormLabel(symbol: "play.rectangle.fill", tint: .indigo, title: L10n.text("New Player Controls (Beta)"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.newPlayerControls")
                .settingsAnchor(.playbackRow("newPlayerControls"))
            }
            #endif
            SettingsGroup(title: L10n.text("Player Buttons"), footer: L10n.text("Picture Size and Save Frame are in the player's Settings menu too.")) {
                Toggle(isOn: $showsAirPlayButton) {
                    FormLabel(symbol: "airplayvideo", tint: .blue, title: L10n.text("AirPlay"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.button.airPlay")
                .settingsAnchor(.playbackRow("buttonAirPlay"))
                Toggle(isOn: $showsPictureSizeButton) {
                    FormLabel(symbol: "aspectratio.fill", tint: .indigo, title: L10n.text("Picture Size"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.button.pictureSize")
                .settingsAnchor(.playbackRow("buttonPictureSize"))
                Toggle(isOn: $showsPictureAspectButton) {
                    FormLabel(symbol: "aspectratio", tint: .indigo, title: L10n.text("Picture Aspect Ratio"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.button.pictureAspect")
                .settingsAnchor(.playbackRow("buttonPictureAspect"))
                // A ratio for landscape videos and another for portrait ones (#10776).
                Toggle(isOn: $aspectByOrientation) {
                    FormLabel(symbol: "rectangle.landscape.rotate", tint: .indigo, title: L10n.text("Aspect Ratio by Orientation"),
                              subtitle: L10n.text("Remember a picture aspect ratio for landscape videos and another for portrait videos."))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.aspectByOrientation")
                .settingsAnchor(.playbackRow("aspectByOrientation"))
                if store.extrasUnlocked {
                    Toggle(isOn: $showsDanmakuButton) {
                        FormLabel(symbol: "text.bubble.fill", tint: .teal, title: L10n.text("Danmaku"))
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.button.danmaku")
                    .settingsAnchor(.playbackRow("buttonDanmaku"))
                }
                // The Subtitles button by the seek bar (#3650); the player panel has them either way.
                Toggle(isOn: $showsSubtitlesButton) {
                    FormLabel(symbol: "captions.bubble.fill", tint: .orange, title: L10n.text("Subtitles"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.button.subtitles")
                .settingsAnchor(.playbackRow("buttonSubtitles"))
                // Speed and Episodes by the seek bar, for whoever never uses them there (#5025).
                Toggle(isOn: $showsSpeedButton) {
                    FormLabel(symbol: "gauge.with.dots.needle.67percent", tint: .blue, title: L10n.text("Speed"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.button.speed")
                .settingsAnchor(.playbackRow("buttonSpeed"))
                Toggle(isOn: $showsEpisodesButton) {
                    FormLabel(symbol: "list.bullet", tint: .indigo, title: L10n.text("Episodes"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.button.episodes")
                .settingsAnchor(.playbackRow("buttonEpisodes"))
                if UIDevice.current.userInterfaceIdiom == .phone {
                    Toggle(isOn: $showsRotateButton) {
                        FormLabel(symbol: "rectangle.landscape.rotate", tint: .orange, title: L10n.text("Rotate"))
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.button.rotate")
                    .settingsAnchor(.playbackRow("buttonRotate"))
                }
                Toggle(isOn: $showsSaveFrameButton) {
                    FormLabel(symbol: "camera.fill", tint: .green, title: L10n.text("Save Frame"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.button.saveFrame")
                .settingsAnchor(.playbackRow("buttonSaveFrame"))
                #if os(iOS)
                Toggle(isOn: $showsSourceButton) {
                    FormLabel(symbol: "arrow.left.arrow.right", tint: .blue, title: L10n.text("Change Source"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.button.source")
                .settingsAnchor(.playbackRow("buttonSource"))
                #endif
                Toggle(isOn: $showsSkipButton) {
                    FormLabel(symbol: "arrow.right.to.line", tint: .mint, title: L10n.text("Skip intro / outro"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.button.skip")
                .settingsAnchor(.playbackRow("buttonSkip"))
                // Shows only while a video has several audio tracks (#8974).
                Toggle(isOn: $showsAudioButton) {
                    FormLabel(symbol: "speaker.wave.2", tint: .pink, title: L10n.text("Audio"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.button.audio")
                .settingsAnchor(.playbackRow("buttonAudio"))
                // The heart on a live channel's picture (#6587); off unless turned on since the player panel has it (12-18).
                Toggle(isOn: $showsFavoriteButton) {
                    FormLabel(symbol: "heart.fill", tint: .pink, title: L10n.text("Favorite"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.button.favorite")
                .settingsAnchor(.playbackRow("buttonFavorite"))
            }
            SettingsGroup(footer: SettingsNote.playbackInfo + " " + L10n.text("Shows the download speed and the video's bitrate on one small line in a corner of the player.") + " " + L10n.text("Video Tags are the short labels above the progress bar in full screen, such as 4K and H265.")) {
                FormLink(symbol: "captions.bubble.fill", tint: .orange, title: L10n.text("Subtitle Style")) { SubtitleStyleView() }
                    .settingsAnchor(.playbackRow("subtitleStyle"))
                FormLink(symbol: "text.magnifyingglass", tint: .orange, title: L10n.text("Subtitle Sources")) { SubtitleSourcesView() }
                    .settingsAnchor(.playbackRow("subtitleSources"))
                FormLink(symbol: "character.bubble", tint: .orange, title: L10n.text("Subtitle Languages")) { SubtitleLanguagesView() }
                    .settingsAnchor(.playbackRow("subtitleLanguages"))
                FormLink(symbol: "list.bullet", tint: .orange, title: L10n.text("Subtitle Priority")) { SubtitlePriorityView() }
                    .settingsAnchor(.playbackRow("subtitlePriority"))
                Toggle(isOn: $showsPlaybackInfo) {
                    FormLabel(symbol: "info.circle.fill", tint: .blue, title: L10n.text("Show Video Info"))
                }
                .settingsSwitch()
                .settingsAnchor(.playbackRow("videoInfo"))
                // Each time it shows, it goes again after this long (#3035).
                if showsPlaybackInfo {
                    Picker(selection: $infoHideAfter) {
                        Text(L10n.text("Never")).tag(0.0)
                        ForEach(PlaybackInfoHide.choices, id: \.self) { Text(L10n.text("%g s", $0)).tag($0) }
                    } label: {
                        FormLabel(symbol: "timer", tint: .blue, title: L10n.text("Hide Video Info After"))
                    }
                    .accessibilityIdentifier("settings.infoHideAfter")
                    .settingsAnchor(.playbackRow("infoHideAfter"))
                }
                // Just the speed, apart from the full info (#2261, #6831).
                Toggle(isOn: $showsNetworkSpeed) {
                    FormLabel(symbol: "speedometer", tint: .orange, title: L10n.text("Show Network Speed"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.networkSpeed")
                .settingsAnchor(.playbackRow("networkSpeed"))
                // Off, the line comes and goes with the controls (#7642).
                if showsNetworkSpeed {
                    Toggle(isOn: $alwaysShowsNetworkSpeed) {
                        FormLabel(symbol: "pin.fill", tint: .orange, title: L10n.text("Always Show"))
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.networkSpeedAlways")
                    .settingsAnchor(.playbackRow("networkSpeedAlways"))
                }
                // Smaller artwork on cellular data (#5855); Wi-Fi keeps the full size.
                Toggle(isOn: $dataSaver) {
                    FormLabel(symbol: "antenna.radiowaves.left.and.right", tint: .green, title: L10n.text("Data Saver"),
                              subtitle: L10n.text("On cellular or other expensive networks, TMDB pictures load at a lower size. Wi-Fi keeps full quality."))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.dataSaver")
                .settingsAnchor(.playbackRow("dataSaver"))
                // On unless turned off (#1534): the tags were always there, and some find them clutter.
                Toggle(isOn: $showsTags) {
                    FormLabel(symbol: "tag.fill", tint: .blue, title: L10n.text("Show Video Tags"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.videoTags")
                .settingsAnchor(.playbackRow("videoTags"))
                if showsTags {
                    FormLink(symbol: "paintpalette.fill", tint: .blue, title: L10n.text("Video Tag Style")) { PlaybackTagStyleView() }
                        .accessibilityIdentifier("settings.tagStyle")
                        .settingsAnchor(.playbackRow("tagStyle"))
                }
                Toggle(isOn: $skipsAds) {
                    FormLabel(symbol: "forward.end.fill", tint: .red, title: L10n.text("Skip Ad Segments"))
                }
                .settingsSwitch()
                .settingsAnchor(.playbackRow("skipAds"))
            }
            // Its own group, so the note sits under it as a footer.
            SettingsGroup(footer: SettingsNote.cloudflareChecks) {
                Toggle(isOn: $showsCloudflareChecks) {
                    FormLabel(symbol: "person.crop.circle.badge.checkmark", tint: .green, title: L10n.text("Show Cloudflare Checks"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.cloudflareChecks")
                .settingsAnchor(.playbackRow("cloudflareChecks"))
            }
            // Its own group, so the long note sits under it as a footer rather than pushing the choice onto a line of its own.
            if SubtitleTranslationEngine.onDeviceAvailable {
                SubtitleTranslationEngineGroup {
                    SubtitleTranslationEnginePicker(showsNote: false)
                        .settingsAnchor(.playbackRow("translationEngine"))
                }
            }
            // Start Muted (#6137): a video that begins with its sound off, for an office or a clip left playing.
            SettingsGroup(title: L10n.text("Sound")) {
                // Through @StoredSetting: a Binding over UserDefaults alone isn't observed, so the switch did not move.
                Toggle(isOn: $startsMuted) {
                    FormLabel(symbol: "speaker.slash.fill", tint: .orange, title: L10n.text("Start Muted"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.startMuted")
                .settingsAnchor(.playbackRow("startMuted"))
            }
            if store.extrasUnlocked {
                SettingsGroup(title: L10n.text("Danmaku"), footer: SettingsNote.danmaku) {
                    Toggle(isOn: $showsDanmaku) {
                        FormLabel(symbol: "text.bubble.fill", tint: .teal, title: L10n.text("Show Danmaku"))
                    }
                    .settingsSwitch()
                    .settingsAnchor(.playbackRow("showDanmaku"))
                    // Area, size, speed, the kinds shown, blocked words and matching: one page, like Subtitle Style (#768).
                    FormLink(symbol: "slider.horizontal.3", tint: .teal, title: L10n.text("Danmaku Settings")) { DanmakuSettingsView() }
                        .accessibilityIdentifier("settings.danmakuSettings")
                        .settingsAnchor(.playbackRow("danmakuSettings"))
                }
            }
            // Where #2746 looked for it: a phone or a cellular iPad off Wi-Fi spends no mobile data on downloads.
            SettingsGroup(title: L10n.text("Offline Cache"),
                          footer: L10n.text("With Cache on Wi-Fi Only on, downloads wait for Wi-Fi instead of using mobile data.")
                            + " " + L10n.text("With Cache the Next Episode Automatically on, the next episode is cached halfway through a cached one.")
                            + " " + L10n.text("Cached items older than the chosen age are deleted when the app opens; downloads still in the queue are kept.")) {
                Toggle(isOn: Binding(get: { DownloadLibrary.shared.wifiOnly }, set: { DownloadLibrary.shared.wifiOnly = $0 })) {
                    FormLabel(symbol: "wifi", tint: .blue, title: L10n.text("Cache on Wi-Fi Only"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.downloadsWifiOnly")
                .settingsAnchor(.playbackRow("wifiOnly"))
                Toggle(isOn: $cachesNext) {
                    FormLabel(symbol: "arrow.down.circle.fill", tint: .blue, title: L10n.text("Cache the Next Episode Automatically"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.cachesNext")
                .settingsAnchor(.playbackRow("cachesNext"))
                // #5875: a season of cached episodes filled a phone, and taking them off was one row at a time.
                Picker(selection: Binding(get: { DownloadLibrary.shared.autoDeleteDays },
                                          set: { DownloadLibrary.shared.autoDeleteDays = $0 })) {
                    Text(L10n.text("Never")).tag(0)
                    ForEach(DownloadLibrary.autoDeleteAges, id: \.self) { Text(L10n.text("%lld days", $0)).tag($0) }
                } label: {
                    FormLabel(symbol: "clock.arrow.circlepath", tint: .orange, title: L10n.text("Delete Cached Items After"))
                }
                .accessibilityIdentifier("settings.downloadsAutoDelete")
                .settingsAnchor(.playbackRow("autoDelete"))
            }
            if VideoEnhancement.offered {
                SettingsGroup(title: L10n.text("Picture"), footer: VideoEnhancement.note) {
                    if VideoEnhancement.canUpscale {
                        Toggle(isOn: $upscalesVideo) {
                            FormLabel(symbol: "wand.and.sparkles", tint: .purple, title: L10n.text("Sharper Picture"))
                        }
                        .settingsSwitch()
                        .settingsAnchor(.playbackRow("sharper"))
                        if upscalesVideo { VideoUpscalerPicker() }
                    }
                    if VideoEnhancement.canSmooth {
                        Toggle(isOn: $smoothsVideo) {
                            FormLabel(symbol: "film.stack", tint: .indigo, title: L10n.text("Smooth Motion (60 fps)"))
                        }
                        .settingsSwitch()
                        .settingsAnchor(.playbackRow("smooth"))
                    }
                    if VideoEnhancement.canConvertHDR {
                        Toggle(isOn: $convertsToHDR) {
                            FormLabel(symbol: "sun.max", tint: .orange, title: L10n.text("SDR to HDR"))
                        }
                        .settingsSwitch()
                        .settingsAnchor(.playbackRow("hdr"))
                        if convertsToHDR { HDRStrengthPicker().settingsAnchor(.playbackRow("hdrStrength")) }
                    }
                    EnhancementPausedNote().font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// Settings › Appearance & Tab Bar: the app's look and its tabs, on one page — the icon, the colour
// theme, light and dark, the launch page, and the tab bar's order and labels. The rows are the main
// form's own, moved here so it stays a short list of places; a search result opens this page and
// scrolls to its row, as it does on the Playback page (#3098).
#if os(iOS)
struct AppearanceSettingsView: View {
    @Environment(Store.self) private var store
    @StoredSetting(StoreEntry.key) private var hidesStore = false
    @StoredSetting("app.appearance") private var appearance = "system"
    @AppStorage(PhoneTabs.labelsKey) private var showsTabLabels = true
    @AppStorage(IPadSidebarPlacement.key) private var ipadSidebarPlacement = IPadSidebarPlacement.standard.rawValue
    @AppStorage(PhoneTabs.collapsesKey) private var collapsesTabBar = true
    @AppStorage(MediaBadgeSetting.key) private var showsMediaBadges = true
    @AppStorage(CategoryFilterRows.key) private var expandsCategoryFilters = false
    @StoredSetting(ContentText.key) private var showsContentInAppScript = false
    @StoredSetting(DetailScript.key) private var detailDescriptionScript = false
    /// The language picked here, "" for the system's (#3617); choosing one shows at once (#9171).
    @State private var language = AppLanguage.chosen
    var body: some View {
        SettingsPage(title: L10n.text("Appearance & Tab Bar"), symbol: "paintpalette.fill", glassCards: true) {
            SettingsGroup {
                if AppIcons.isAvailable {
                    FormLink(symbol: "paintpalette.fill", tint: .pink, title: L10n.text("App Icon"), value: AppIcons.shared.title) { AppIconSettingsView() }
                        .accessibilityIdentifier("settings.appIcon")
                        .settingsAnchor(.appIcon)
                }
                FormLink(symbol: "swatchpalette.fill", tint: .purple, title: L10n.text("Color Theme"), value: ColorThemes.shared.current.title) {
                    ColorThemeSettingsView()
                }
                .accessibilityIdentifier("settings.colorTheme")
                .settingsAnchor(.colorTheme)
                Picker(selection: $appearance) {
                    Text(L10n.text("System")).tag("system")
                    Text(L10n.text("Light")).tag("light")
                    Text(L10n.text("Dark")).tag("dark")
                } label: {
                    FormLabel(symbol: "circle.lefthalf.filled", tint: .cyan, title: L10n.text("Appearance"))
                }
                .accessibilityIdentifier("settings.appearance")
                .settingsAnchor(.appearance)
                HeroTintSettingRow()
                HomeHeroPosterSettingRow()
                IconStylePicker()
                // Which sites' scores a title shows (#5393): all of them until some are turned off.
                FormLink(symbol: "star.circle.fill", tint: .yellow, title: L10n.text("Rating Sources")) { RatingSitesView() }
                    .accessibilityIdentifier("settings.ratingSources")
                    .settingsAnchor(.ratingSources)
                Toggle(isOn: $hidesStore) {
                    FormLabel(symbol: "bag.fill", tint: .orange, title: L10n.text("Hide Store"),
                              subtitle: L10n.text("Takes the store entry out of Settings."))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.hideStore")
                .settingsAnchor(.hideStore)
            }
            // Choosing a language shows at once (#9171): the page is rebuilt in it, as the rest of the app is.
            SettingsGroup(footer: L10n.resolvedLanguage() == L10n.launchedLanguage ? nil : L10n.text("Some system buttons change the next time Yingxia opens.")) {
                Picker(selection: $language) {
                    Text(L10n.text("System Language")).tag("")
                    ForEach(AppLanguage.choices, id: \.code) { Text($0.name).tag($0.code) }
                } label: {
                    FormLabel(symbol: "globe", tint: .blue, title: L10n.text("Language"))
                }
                .onChange(of: language) { _, code in AppLanguage.choose(code) }
                .accessibilityIdentifier("settings.language")
                .settingsAnchor(.language)
                if ContentText.offered {
                    Toggle(isOn: $showsContentInAppScript) {
                        FormLabel(symbol: "character.textbox", tint: .blue, title: L10n.text("Show Source Text in the App's Script"),
                                  subtitle: L10n.text("Titles, synopses and other text from sources are converted between Simplified and Traditional Chinese to match the app's language."))
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.contentScript")
                    .settingsAnchor(.contentScript)
                }
                if DetailScript.offered() {
                    Toggle(isOn: Binding(get: { showsContentInAppScript || detailDescriptionScript }, set: { detailDescriptionScript = $0 })) {
                        FormLabel(symbol: "text.alignleft", tint: .blue, title: L10n.text("Detail Description Follows the App's Language"),
                                  subtitle: L10n.text(showsContentInAppScript
                                                      ? "Already included while Show Source Text in the App's Script is on."
                                                      : "A film's description on its detail page is converted between Simplified and Traditional Chinese to match the app's language."))
                    }
                    .settingsSwitch()
                    .disabled(showsContentInAppScript)
                    .accessibilityIdentifier("settings.detailScript")
                    .settingsAnchor(.detailScript)
                }
            }
            SettingsGroup(footer: MediaBadgeSetting.note) {
                FormLink(symbol: "4k.tv.fill", tint: .orange, title: L10n.text("Media Badges"),
                         value: L10n.text(showsMediaBadges ? "On" : "Off")) { MediaBadgesView() }
                    .accessibilityIdentifier("settings.mediaBadges")
                    .settingsAnchor(.mediaBadges)
            }
            // A source category's filter groups as rows of choices instead of one menu chip each (#2113); wide covers
            // for every source's lists (#4948).
            SettingsGroup {
                CoverShapePicker()
                FullPosterTitlesToggle()
                WatchNowHeroTitlePicker()
                Toggle(isOn: $expandsCategoryFilters) {
                    FormLabel(symbol: "line.3.horizontal.decrease", tint: .teal, title: L10n.text("Expand Category Filters"),
                              subtitle: L10n.text("Show each filter group as its own row of choices on a source's category page, instead of one menu chip per group."))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.categoryFilterRows")
                .settingsAnchor(.categoryFilterRows)
            }
            SettingsGroup {
                Picker(selection: Binding<AppSection?>(get: { store.launchesOnLastPage ? nil : store.launchSection ?? .home },
                                                   set: { if let section = $0 { store.launchSection = section } else { store.launchOnLastPage() } })) {
                    ForEach(AppSection.launchChoices.filter { !store.hiddenSections.contains($0) }) { Text($0.title).tag(Optional($0)) }
                    Text(L10n.text("Last Opened Page")).tag(AppSection?.none)
                } label: {
                    FormLabel(symbol: "house.fill", tint: .green, title: L10n.text("Launch Page"))
                }
                .accessibilityIdentifier("settings.launchPage")
                .settingsAnchor(.launchPage)
                LaunchRecommendationSetting()
            }
            SettingsGroup {
                EditTabBarRow().settingsAnchor(.editTabBar)
                if #available(iOS 18, *), UIDevice.current.userInterfaceIdiom == .pad {
                    Picker(selection: Binding(get: { IPadSidebarPlacement(rawValue: ipadSidebarPlacement) ?? .standard },
                                              set: { ipadSidebarPlacement = $0.rawValue })) {
                        ForEach(IPadSidebarPlacement.allCases, id: \.self) { Text($0.title).tag($0) }
                    } label: {
                        FormLabel(symbol: "sidebar.left", tint: .indigo, title: L10n.text("iPad Navigation Style"))
                    }
                    .accessibilityIdentifier("settings.ipadSidebarPlacement")
                }
                SettingsLinkRow(symbol: "eye.slash.fill", tint: .indigo, title: L10n.text("Hide or Show Sections"),
                                subtitle: L10n.text("Switch sections off to keep them out of the tab bar and More.")) { SectionVisibilitySettingsView() }
                    .accessibilityIdentifier("settings.hiddenSections")
                    .settingsAnchor(.hiddenSections)
                Toggle(isOn: $showsTabLabels) {
                    FormLabel(symbol: "dock.rectangle", tint: .mint, title: L10n.text("Tab Bar Labels"))
                }
                .settingsSwitch()
                .settingsAnchor(.tabBarLabels)
                if #available(iOS 26, *) {
                    Toggle(isOn: $collapsesTabBar) {
                        FormLabel(symbol: "arrow.down.right.and.arrow.up.left", tint: .yellow, title: L10n.text("Collapse Tab Bar When Scrolling"))
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.collapseTabBar")
                    .settingsAnchor(.collapseTabBar)
                }
            }
        }
    }
}
#endif


#if os(iOS)
/// Settings › Appearance & Tab Bar › Hide or Show Sections (#8740): each section with a switch, in the tab bar's
/// order, as Apple TV's Settings › Sidebar has them. One switched off leaves the tab bar and More at once; the tab
/// order keeps its place, so switching it back on returns it where it was. Sections the app itself hides (Manga with
/// no comic sources, say) aren't listed: a switch here couldn't show them. Settings has no switch — without it this
/// page is unreachable. Incognito can go: while it is on, its toolbar indicator still turns it off.
struct SectionVisibilitySettingsView: View {
    @Environment(Store.self) private var store
    @AppStorage(PhoneTabs.storageKey) private var storedTabs = ""
    @AppStorage(MoreFeedbackPlacement.hiddenKey) private var feedbackHidden = false
    var body: some View {
        let tabs = PhoneTabs(stored: storedTabs)
        let listed = (tabs.bar + tabs.more).filter { $0 != .settings && !store.automaticHiddenSections.contains($0) }
        SettingsPage(title: L10n.text("Hide or Show Sections"), symbol: "eye.slash.fill", glassCards: true) {
            SettingsGroup(footer: L10n.text("Choose the sections the tab bar and More show. Settings always stays.")) {
                ForEach(listed) { section in
                    Toggle(isOn: section == .festival ? holidays(in: tabs) : Binding(
                        get: { !store.userHiddenSections.contains(section) },
                        set: { on in
                            if on { store.userHiddenSections.remove(section) } else { store.userHiddenSections.insert(section) }
                        })) {
                        FormLabel(symbol: section.icon, tint: section.glyphTint, title: section.title)
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.sections." + section.rawValue)
                }
                // Send Feedback is only in More, but hides and returns with the sections (#10735).
                Toggle(isOn: Binding(get: { !feedbackHidden }, set: { feedbackHidden = !$0 })) {
                    FormLabel(symbol: "bubble.left.and.text.bubble.right.fill", tint: Brand.indigo, title: L10n.text("Send Feedback"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.sections.feedback")
                // The website's tabs on now: hiding one is remembered for that tab, not for the next one.
                ForEach(Array(zip(AppSection.activities, Festivals.shared.activities)), id: \.1.id) { section, activity in
                    Toggle(isOn: Binding(get: { Festivals.shared.isShown(activity) }, set: { Festivals.shared.show(activity, $0) })) {
                        FormLabel(symbol: section.icon, tint: section.glyphTint, title: section.title)
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.sections." + section.rawValue)
                }
            }
        }
    }
    /// The Holidays switch is Holiday Page (Settings › Color Theme), which places its tab: off, or back where it was in
    /// the tab order (#9490).
    private func holidays(in tabs: PhoneTabs) -> Binding<Bool> {
        Binding(get: { Festivals.shared.placement.tab != nil }, set: { on in
            let place = tabs.bar.firstIndex(of: .festival)
            Festivals.shared.placement = !on ? .off : place.map { $0 == 0 ? .first : .last } ?? .more
        })
    }
}
#endif


/// The two switches that send something off the device, each with what it sends.
struct PrivacySettingsView: View {
    @AppStorage(ErrorReports.key) private var sendsErrorReports = true
    @AppStorage(TMDBMatch.key) private var looksUpTMDB = true
    @AppStorage(TMDBMatch.introKey) private var keepsSourceIntro = false
    @AppStorage(MetadataProxy.key) private var proxiesMetadata = true
    var body: some View {
        SettingsPage(title: L10n.text("Privacy"), symbol: "hand.raised.fill", glassCards: true) {
            AppLockSettingsSection()
            SettingsGroup(footer: SettingsNote.errorReports) {
                Toggle(isOn: $sendsErrorReports) {
                    FormLabel(symbol: "ladybug.fill", tint: .red, title: L10n.text("Send Error Reports"))
                }
                .settingsSwitch()
                .onChange(of: sendsErrorReports) { _, on in if !on { ErrorReports.shared.discard() } }
            }
            SettingsGroup(footer: SettingsNote.tmdb) {
                Toggle(isOn: $looksUpTMDB) {
                    FormLabel(symbol: "film.stack.fill", tint: .teal, title: L10n.text("Look Up Titles on TMDB"))
                }
                .settingsSwitch()
                Toggle(isOn: $keepsSourceIntro) {
                    FormLabel(symbol: "text.alignleft", tint: .teal, title: L10n.text("Keep the Source's Own Intro"))
                }
                .settingsSwitch()
            }
            SettingsGroup(footer: SettingsNote.metadataProxy) {
                Toggle(isOn: $proxiesMetadata) {
                    FormLabel(symbol: "network", tint: .indigo, title: L10n.text("Load Pictures and Info Through Yingxia"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.metadataProxy")
                .settingsAnchor(.metadataProxy)
            }
        }
    }
}

/// Adding a subscription: the address, a shortcut to the default one, and Add in the toolbar.
/// Closes itself once the import succeeds; a failure stays here under the field.
struct AddSubscriptionSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var choosesFile = false
    @State private var adding: Task<Void, Never>?
    /// A user agent for a live playlist that answers only one (#10729), written after the address as the
    /// `url|User-Agent=…` suffix the import already reads (`Subscription.headerSuffix`).
    @State private var userAgent = ""
    /// The page this is to `ImportConflictDialog`: a question about a picked file's name shows here only (#1682).
    @State private var conflictPresenter = UUID()
    /// Check Before Importing (#3216), shared with Add a Source: off unless the viewer turns it on.
    @AppStorage(SubscriptionImportCheck.key) private var checksBeforeImport = false
    /// This page, for the subscriptions its check holds back (#3216): only it shows their review, and closing it drops them.
    @State private var presenter = UUID()
    private var canAdd: Bool { !store.importing && !store.subscriptionAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Form { Group {
                Section {
                    TextField(L10n.text("Subscription URL (TVBox JSON, M3U or TXT)"), text: $store.subscriptionAddress, prompt: Text(L10n.text("Subscription URL (TVBox JSON, M3U or TXT)")))
                        .labelsHidden()
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never).keyboardType(.URL)
                        .submitLabel(.done)
                        .focused($focused)
                        .onSubmit(add)
                    TextField(L10n.text("Name (optional)"), text: $store.subscriptionName, prompt: Text(L10n.text("Name (optional)")))
                        .labelsHidden()
                        .submitLabel(.done)
                        .onSubmit(add)
                    TextField(L10n.text("User-Agent (optional)"), text: $userAgent, prompt: Text(L10n.text("User-Agent (optional)")))
                        .labelsHidden()
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.done)
                        .onSubmit(add)
                        .accessibilityIdentifier("subscription.userAgent")
                } footer: {
                    if let error = store.importError { Text(error).foregroundStyle(Brand.amber) }
                    else { Text(L10n.text("Paste the address of a TVBox JSON subscription, an M3U or TXT live playlist, or an AList server.")) }
                }
                Section {
                    Toggle(isOn: $checksBeforeImport) {
                        FormLabel(symbol: SubscriptionImportCheck.symbol, tint: .green, title: L10n.text("Check Before Importing"))
                    }
                    .settingsSwitch()
                    .disabled(store.importing)
                } footer: { Text(L10n.text("Asks each source and live playlist first; when any don't respond or can't be checked, you choose what to import. Files and links from other devices import as they are.")) }
                Section {
                    Button { choosesFile = true } label: {
                        FormLabel(symbol: "doc.badge.plus", tint: .orange, title: L10n.text("Add from File…"))
                            .foregroundStyle(.primary)
                    }
                    .disabled(store.importing)
                } footer: { Text(L10n.text("A TVBox JSON subscription, an M3U or TXT live playlist, Python (.py) and JavaScript (.js) spiders, or a local novel (TXT, EPUB or PDF), several at once.")) }
                // A phone on the same network pastes the address into a page this device serves (#3719).
                Section {
                    NavigationLink { LANAddView() } label: {
                        FormLabel(symbol: "qrcode", tint: .blue, title: L10n.text("Add from Another Device")).foregroundStyle(.primary)
                    }
                    .disabled(store.importing)
                }
            }.settingsRows() }
            .settingsForm(L10n.text("Add Subscription"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("Cancel")) { adding?.cancel(); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if store.importing { ProgressView() }
                    else { Button(L10n.text("Add"), action: add).fontWeight(.semibold).disabled(!canAdd) }
                }
            }
        }
        // Full height only (#2146): with [.medium, .large] the sheet opened half-screen, then the
        // keyboard (raised at once by the autofocus below) forced it up to .large, so it visibly
        // jumped. Autofocus stays: it is what makes the paste-address flow work.
        .presentationDetents([.large])
        .onAppear { store.importError = nil; focused = true }
        // The check the viewer asked for found failed or unchecked items (#3216): they pick what to import.
        .heldImportReview(store, presenter: presenter)
        // Closing the page stops its check, and what it held is not imported (#3216). The review on top of it doesn't
        // count: the one on screen is dropped by the review itself if the page goes while it shows.
        .onDisappear {
            adding?.cancel()
            store.reviews.dropHeldImports(for: presenter)
        }
        .copyingFileImporter(isPresented: $choosesFile, allowedContentTypes: SubscriptionFile.types, allowsMultipleSelection: true) { result in
            // A failed pick says why instead of vanishing (#3683), through the same path as the Sources page's picker, so
            // it is also in the error report; a cancelled picker is not an error.
            store.importConflicts.start(conflictPresenter) {
                // Cancelling the picker or the question about a clashing name keeps the sheet open (#1682).
                if await store.importSubscriptionFiles(result, presenter: conflictPresenter) == .imported { dismiss() }
            }
        }
        // A picked file named like one already added asks Replace or Keep Both (#1682).
        .importConflictDialog(presenter: conflictPresenter)
    }

    private func add() {
        guard canAdd else { return }
        // The user agent rides after the address (`url|User-Agent=…`, #10729): the import sends it, a bare
        // playlist's channels keep it, and a refresh sends it again, as a suffix typed by hand already does.
        // Encoded, so spaces and separators in it survive the address; an address that already names its
        // headers is left as typed, and a second tap after a failure doesn't append it twice.
        let agent = userAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = store.subscriptionAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if !agent.isEmpty, !address.lowercased().contains("|user-agent="), !address.lowercased().contains("%7cuser-agent="),
           let encoded = agent.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) {
            store.subscriptionAddress = address + "|User-Agent=" + encoded
        }
        // The profile open at the tap (#3216): the import is for it, or nothing is added.
        let askingPage = presenter, startedIn = store.importOrigin
        adding = Task {
            await store.importSubscription(checkFor: checksBeforeImport ? askingPage : nil, origin: startedIn)
            guard !Task.isCancelled, store.importOrigin == startedIn, store.importError == nil else { return }
            dismiss()
        }
    }
}
#endif

#if !os(tvOS)
/// Settings › Appearance › Rating Sources (#5393): the sites a title's page and the posters behind it take scores
/// from. Every site the app knows is on until the viewer turns it off, so a new one arrives on.
struct RatingSitesView: View {
    @State private var hidden = RatingSites.hidden()
    @StoredSetting(RatingBackground.key) private var ratingBackground = true
    var body: some View {
        SettingsPage(title: L10n.text("Rating Sources"), symbol: "star.circle.fill") {
            SettingsGroup(footer: L10n.text("Scores from the sites left on, in this order. Turning one off leaves the others as they are.")) {
                ForEach(RatingSites.Kind.allCases) { kind in
                    Toggle(isOn: Binding(get: { !hidden.contains(kind.rawValue) },
                                         set: { on in
                                             if on { hidden.remove(kind.rawValue) } else { hidden.insert(kind.rawValue) }
                                             RatingSites.save(hidden)
                                         })) {
                        FormLabel(symbol: "star.fill", tint: kind.tint, title: kind.title)
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.ratingSite.\(kind.rawValue)")
                }
            }
            SettingsGroup(footer: L10n.text("The dark capsule behind scores on a picture. Off, the scores sit on the picture itself.")) {
                Toggle(isOn: $ratingBackground) {
                    FormLabel(symbol: "star.circle.fill", tint: .yellow, title: L10n.text("Rating Background"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.ratingBackground")
            }
        }
    }
}
#endif

/// What Add from File offers: a subscription, an M3U / TXT live playlist, one spider script, or a local
/// novel (TXT / EPUB / PDF, routed to the Novels shelf by `Store.importSubscriptionFiles`). A private script
/// (.yxjs / .yxpy) is named by extension as well: its type is declared in project.yml (#6840), and naming it here
/// keeps a downloaded one selectable instead of greyed out as unknown data.
enum SubscriptionFile {
    static let types: [UTType] = [.json, .pythonScript, .javaScript, .m3uPlaylist, .plainText, .pdf, .data]
        + ["yxjs", "yxpy"].compactMap { UTType(filenameExtension: $0) }
        + ["epub"].compactMap { UTType(filenameExtension: $0) }
    /// The extensions a dropped file is taken by (#10691): the picker's `.data` would claim every file dragged
    /// over the Sources page, so a drop is read by name instead. A folder, or a link dragged from a browser,
    /// is not a file to import.
    static let extensions: Set<String> = ["json", "py", "js", "m3u", "m3u8", "txt", "pdf", "epub", "yxjs", "yxpy"]
    static func handles(_ url: URL) -> Bool {
        url.isFileURL && extensions.contains(url.pathExtension.lowercased())
    }
}

#if !os(tvOS)
extension View {
    /// `fileImporter`, except that on iPhone and iPad the picker hands over copies of the files rather than the files
    /// in place. A sideloaded app run inside another one (LiveContainer) can't open files in place: the picker greyed
    /// the files out, or Open did nothing (#3608, #3683). LiveContainer's own Fix File Picker switch forces copies for
    /// that reason. Every import reads the file at once, so a copy is all it needs.
    func copyingFileImporter(isPresented: Binding<Bool>, allowedContentTypes: [UTType], allowsMultipleSelection: Bool = false,
                             onCompletion: @escaping (Result<[URL], Error>) -> Void) -> some View {
        #if os(iOS)
        modifier(CopyingPickerSheet(isPresented: isPresented, types: allowedContentTypes,
                                    multiple: allowsMultipleSelection, completion: onCompletion))
        #else
        fileImporter(isPresented: isPresented, allowedContentTypes: allowedContentTypes,
                     allowsMultipleSelection: allowsMultipleSelection, onCompletion: onCompletion)
        #endif
    }
}
#endif

#if os(iOS)
/// Present any follow-up question only after the picker has left the screen.
private struct CopyingPickerSheet: ViewModifier {
    @Binding var isPresented: Bool
    let types: [UTType]
    let multiple: Bool
    let completion: (Result<[URL], Error>) -> Void
    @State private var handoff = PickerHandoff<Result<[URL], Error>>()

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented, onDismiss: {
            if let result = handoff.closed() { completion(result) }
        }) {
            CopyingDocumentPicker(types: types, multiple: multiple, isPresented: $isPresented) { picked in
                if let result = handoff.picked(picked) { completion(result) }
            }
            .ignoresSafeArea()
        }
        .onChange(of: isPresented) { _, shown in if shown { handoff.opened() } }
    }
}

/// The system file picker, handing over copies (`asCopy`). A cancel reports nothing, as `fileImporter` does.
private struct CopyingDocumentPicker: UIViewControllerRepresentable {
    let types: [UTType]
    let multiple: Bool
    let isPresented: Binding<Bool>
    let picked: (Result<[URL], Error>) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = multiple
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: CopyingDocumentPicker
        init(_ parent: CopyingDocumentPicker) { self.parent = parent }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            parent.isPresented.wrappedValue = false
            parent.picked(.success(urls))
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { parent.isPresented.wrappedValue = false }
    }
}
#endif

/// One subscription: switch it on or off, move it (earlier subscriptions win duplicate sources), or remove it.
struct SubscriptionDetailView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let entry: SubscriptionEntry
    @State private var confirmsRemoval = false
    /// The address this page shows: it follows a change made here (#982).
    @State private var address: String
    @State private var draft: String
    @State private var changing = false
    @State private var changeError: String?
    /// Whether the address field holds focus, and the last successful change (#2309).
    @FocusState private var addressFocused: Bool
    @State private var changeNotice: String?
    init(entry: SubscriptionEntry) {
        self.entry = entry
        _address = State(initialValue: entry.address)
        _draft = State(initialValue: entry.address)
    }
    var body: some View {
        let current = store.subscriptions.first { $0.address == address } ?? entry
        let failure = store.subscriptionErrors[address]
        let copy = store.documents[address]
        let edited = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        Form { Group {
            Section {
                Toggle(isOn: Binding(get: { current.enabled }, set: { on in Task { await store.setSubscription(current, enabled: on) } })) {
                    FormLabel(symbol: "list.bullet.rectangle.fill", tint: current.enabled ? .blue : .gray, title: L10n.text("Use This Subscription"))
                }
                .settingsSwitch()
                .disabled(store.importing)
                if let copy, !copy.sites.isEmpty {
                    Toggle(isOn: Binding(get: { current.sitesEnabled },
                                         set: { store.setSubscriptionPart(current, sites: $0) })) {
                        FormLabel(symbol: "play.rectangle.fill", tint: .blue, title: L10n.text("Sources"))
                    }
                    .settingsSwitch()
                    .disabled(store.importing || !current.enabled)
                    .accessibilityIdentifier("settings.subscription.sites")
                }
                if let copy, !copy.lives.isEmpty {
                    Toggle(isOn: Binding(get: { current.liveEnabled },
                                         set: { store.setSubscriptionPart(current, live: $0) })) {
                        FormLabel(symbol: "dot.radiowaves.left.and.right", tint: .red, title: L10n.text("Live Playlists"))
                    }
                    .settingsSwitch()
                    .disabled(store.importing || !current.enabled)
                    .accessibilityIdentifier("settings.subscription.live")
                }
                LabeledContent {
                    // Empty shows the name it would otherwise have.
                    TextField(L10n.text("Name"), text: Binding(get: { current.name }, set: { store.renameSubscription(current, to: $0) }),
                              prompt: Text(SubscriptionEntry(address: current.address).title))
                        .labelsHidden().multilineTextAlignment(.trailing)
                        // As wide as the row leaves it, whatever it holds: a long name put the row on two lines (#10467).
                        .frame(minWidth: 0, idealWidth: 120, maxWidth: .infinity)
                } label: {
                    FormLabel(symbol: "character.cursor.ibeam", tint: .gray, title: L10n.text("Name"))
                }
                LabeledContent {
                    TextField(L10n.text("Note"), text: Binding(
                        get: { current.note },
                        set: { store.noteSubscription(current, to: $0) }),
                        prompt: Text(L10n.text("Main, backup, shared by a friend")))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                } label: {
                    FormLabel(symbol: "note.text", tint: .gray, title: L10n.text("Note"))
                }
                if let copy, let authMode = SubscriptionAuthMode.mode(for: copy.sites) {
                    LabeledContent {
                        Text(authMode.label).foregroundStyle(.secondary)
                    } label: {
                        FormLabel(symbol: "key.fill", tint: authMode == .configCenter ? .indigo : .orange, title: L10n.text("Drive Authorization"))
                    }
                    .accessibilityIdentifier("settings.subscription.authMode")
                }
                if ImportedFiles.isImported(current.address) {
                    LabeledContent {
                        Text(current.address).lineLimit(2).truncationMode(.middle).textSelection(.enabled).foregroundStyle(.secondary)
                    } label: {
                        FormLabel(symbol: "link", tint: .blue, title: L10n.text("Subscription URL"))
                    }
                } else {
                    // A mirror, or where the subscription moved (#982): typed here, used once confirmed.
                    LabeledContent {
                        TextField(L10n.text("Subscription URL"), text: Binding(get: { draft }, set: {
                            draft = $0
                            // A fresh edit replaces the last success message.
                            if $0.trimmingCharacters(in: .whitespacesAndNewlines) != current.address { changeNotice = nil }
                        }))
                            .labelsHidden().multilineTextAlignment(.trailing).foregroundStyle(.secondary)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never).keyboardType(.URL)
                            #endif
                            .focused($addressFocused)
                            .onSubmit { changeAddress(current) }
                            .onChange(of: addressFocused) { _, isFocused in
                                // Leaving the field saves the edit (#2309): without this, an edit was
                                // lost unless Return was pressed, with no sign anything happened.
                                if !isFocused { commitAddressOnFocusLoss() }
                            }
                            .disabled(changing)
                    } label: {
                        FormLabel(symbol: "link", tint: .blue, title: L10n.text("Subscription URL"))
                    }
                    // Always visible (#2309): the confirm button used to appear only once the draft
                    // differed, so there was no visible way to save the edit. It stays disabled
                    // until there is a new address to use.
                    HStack {
                        Button(L10n.text("Use New Address")) { changeAddress(current) }
                            .disabled(changing || store.importing || edited.isEmpty || edited == current.address)
                        Spacer()
                        if changing { ProgressView() }
                        else {
                            Button(L10n.text("Cancel")) { draft = current.address; changeError = nil; changeNotice = nil }
                                .disabled(edited == current.address)
                        }
                    }
                    // Two buttons in one row: on iOS a row's plain buttons all take its tap, so Use New Address
                    // also ran Cancel, which put the old address back before the change read it (#2075).
                    #if os(iOS)
                    .buttonStyle(.borderless)
                    #endif
                }
            } footer: {
                if let changeError { Text(changeError).foregroundStyle(.red) }
                else if let changeNotice { Text(changeNotice).foregroundStyle(.green) }
                else if let failure { Text(L10n.text("Couldn't refresh: %@", failure)) }
                else if let copy { Text(L10n.text("Sources: %lld · Live playlists: %lld", copy.sites.count, copy.lives.count)) }
                else { Text(L10n.text("Not loaded yet")) }
            }
            #if !os(tvOS)
            // The cached copy contains the subscription's own sources, even if this subscription is off or a source
            // is hidden. The merged subscription (and its source count) deliberately omits some of those sources.
            if let copy, !copy.sites.isEmpty {
                let sources = SubscriptionSourceVisibility.sources(in: copy)
                let origin = store.importOrigin
                Section {
                    FormLink(symbol: "eye", tint: .blue, title: L10n.text("Source Visibility"), value: L10n.text("%lld sources", sources.count)) {
                        SubscriptionSourceVisibilityView(address: current.address, owner: origin)
                    }
                    .accessibilityIdentifier("subscription.sourceVisibility")
                    FormLink(symbol: "line.3.horizontal.decrease", tint: .purple, title: L10n.text("Source Type"), value: L10n.text("%lld sources", sources.count)) {
                        SubscriptionSourceKindView(address: current.address, owner: origin)
                    }
                    .accessibilityIdentifier("subscription.sourceKind")
                }
            }
            #endif
            // A live subscription's playlists open their channels from here (#6580): after subscribing, watching meant
            // a trip to the Live tab, which is not even on the tab bar when the viewer hid it.
            if let lives = copy?.lives, !lives.isEmpty {
                Section {
                    ForEach(lives) { source in
                        SettingsLinkRow(symbol: "dot.radiowaves.left.and.right", tint: .red, title: source.name) {
                            ChannelListView(source: source)
                        }
                    }
                } header: {
                    Text(L10n.text("Live Playlists"))
                }
            }
            Section {
                // Reload this list alone, keeping the others' copies (#2198).
                SettingsActionRow(symbol: "arrow.clockwise", title: L10n.text("Refresh")) {
                    Task { await store.refreshSubscription(current) }
                }
                .disabled(store.importing || !current.enabled)
                SettingsActionRow(symbol: "trash", title: L10n.text("Remove"), destructive: true) { confirmsRemoval = true }
            }
        }.settingsRows() }
        .settingsForm(current.title)
        .onDisappear {
            // Leaving the page saves a pending edit too (#2309); skipped once the entry is gone
            // (e.g. it was just removed), so a removal never triggers a stray address fetch.
            guard store.subscriptions.contains(where: { $0.address == address }) else { return }
            commitDraftIfChanged()
        }
        // An alert rather than a dialog: a dialog attached to the page root lands as a floating bubble far from
        // the Remove button on iOS 26 (#2753), as the subscriptions list already found for its own removals.
        .alert(L10n.text("Remove “%@”", current.title), isPresented: $confirmsRemoval) {
            Button(L10n.text("Remove"), role: .destructive) { store.removeSubscription(current); dismiss() }
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
        #if DEBUG
        // `-qaPage subscription:<n> -qaAddressDraft <address> [-qaAddressCommit 1]`: an address typed, and used, without a keyboard.
        .task {
            guard let typed = UserDefaults.standard.string(forKey: "qaAddressDraft") else { return }
            draft = typed
            if UserDefaults.standard.bool(forKey: "qaAddressCommit") { changeAddress(current) }
        }
        #endif
    }
    /// Saves the draft if it is a new address, else puts the old address back. Nothing happens for
    /// an empty or unchanged draft, so a stray commit can never clear the address.
    private func commitDraftIfChanged() {
        let current = store.subscriptions.first { $0.address == address } ?? entry
        let edited = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !edited.isEmpty, edited != current.address else {
            if draft != current.address { draft = current.address }
            return
        }
        changeAddress(current)
    }
    /// Focus left the address field (#2309). Delayed so a tap on Cancel — which resigns focus
    /// before its action runs — still wins: Cancel puts the old address back first, and this
    /// then sees no change and does nothing. Same for the confirm button, which commits at once.
    private func commitAddressOnFocusLoss() {
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            commitDraftIfChanged()
        }
    }
    private func changeAddress(_ current: SubscriptionEntry) {
        guard !changing else { return }
        let edited = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !edited.isEmpty, edited != current.address else { draft = current.address; return }
        changing = true; changeError = nil; changeNotice = nil
        // The entry keeps its place, so its new address is found there.
        let index = store.subscriptions.firstIndex { $0.address == address }, typed = draft
        Task {
            if let error = await store.changeSubscriptionAddress(current, to: typed) { changeError = error }
            else if let index, store.subscriptions.indices.contains(index) {
                address = store.subscriptions[index].address; draft = address
                changeNotice = L10n.text("Subscription address updated.")
            }
            changing = false
        }
    }
}

#if !os(tvOS)
/// Settings › a subscription › Source Type (#9092): file each source under the type the viewer counts it as,
/// for the recommendation source picker's type filter. Automatic is the detected kind, from the declared
/// runtime; choosing another type changes only that filter, never how the source runs.
private struct SubscriptionSourceKindView: View {
    @Environment(Store.self) private var store
    let address: String
    let owner: SubscriptionImportCheck.Origin
    @State private var filter = ""
    @State private var page = 0

    var body: some View {
        Form { Group {
            if store.importOrigin == owner, let copy = store.documents[address] {
                let sources = SubscriptionSourceVisibility.sources(in: copy).map { site in
                    store.sourceAliases.alias(for: site, origin: copy.origin).map { site.aliased($0) } ?? site
                }
                let matches = sources.filter {
                    filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter)
                        || $0.subscriptionName.localizedCaseInsensitiveContains(filter)
                        || $0.sourceKey.localizedCaseInsensitiveContains(filter)
                }
                let slice = SubscriptionSourceVisibility.page(of: matches, index: page)
                Section {
                    if matches.isEmpty { Text(L10n.text("No Results")).foregroundStyle(.secondary) }
                    if slice.count > 1 {
                        HStack {
                            Button(L10n.text("Previous")) { page = slice.index - 1 }.disabled(slice.index == 0)
                            Spacer()
                            Text(L10n.text("%lld of %lld pages", slice.index + 1, slice.count)).foregroundStyle(.secondary)
                            Spacer()
                            Button(L10n.text("Next")) { page = slice.index + 1 }.disabled(slice.index + 1 == slice.count)
                        }
                        .buttonStyle(.borderless)
                    }
                    ForEach(slice.sites, id: \.sourceKey) { site in
                        Picker(selection: Binding(
                            get: { store.sourceKindOverrides.override(for: site, origin: copy.origin) },
                            set: { store.sourceKindOverrides.set($0, for: site, origin: copy.origin) })) {
                            Text(L10n.text("Automatic") + " · " + RecommendationSourceKind.kind(of: site).title)
                                .tag(RecommendationSourceKind?.none)
                            ForEach(RecommendationSourceKind.allCases, id: \.self) { kind in
                                Text(kind.title).tag(Optional(kind))
                            }
                        } label: {
                            Text(site.name)
                        }
                        .disabled(store.importing)
                        .accessibilityIdentifier("subscription.sourceKind." + SourceLists.accessibilityID(SourceFolders.key(site, origin: copy.origin)))
                    }
                } header: {
                    Text(L10n.text("%lld of %lld", matches.count, sources.count))
                } footer: {
                    Text(L10n.text("Automatic follows each source's declared runtime. A type you choose here only changes the recommendation source picker's type filter; how the source runs is unchanged."))
                }
            } else {
                Text(L10n.text("Not loaded yet")).foregroundStyle(.secondary)
            }
        }.settingsRows() }
        .settingsForm(L10n.text("Source Type"))
        .pageSearchable(text: $filter, prompt: L10n.text("Filter Sources"))
        .onChange(of: filter) { _, _ in page = 0 }
    }
}

/// Edit the existing hide choices for one cached subscription. This does not change its on/off switch, its
/// priority over duplicates, or the document it fetched. Filters and pages are local to the open view.
private struct SubscriptionSourceVisibilityView: View {
    @Environment(Store.self) private var store
    let address: String
    let owner: SubscriptionImportCheck.Origin
    @State private var filter = ""
    @State private var page = 0

    var body: some View {
        Form { Group {
            if store.importOrigin == owner, let entry = store.subscriptions.first(where: { $0.address == address }),
               let copy = store.documents[address] {
                let sources = SubscriptionSourceVisibility.sources(in: copy).map { site in
                    store.sourceAliases.alias(for: site, origin: copy.origin).map { site.aliased($0) } ?? site
                }
                let matches = sources.filter {
                    filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter)
                        || $0.subscriptionName.localizedCaseInsensitiveContains(filter)
                        || $0.sourceKey.localizedCaseInsensitiveContains(filter)
                }
                let slice = SubscriptionSourceVisibility.page(of: matches, index: page)
                Section {
                    if !entry.enabled { Text(L10n.text("Off")).foregroundStyle(.secondary) }
                    if matches.isEmpty { Text(L10n.text("No Results")).foregroundStyle(.secondary) }
                    if slice.count > 1 {
                        HStack {
                            Button(L10n.text("Previous")) { page = slice.index - 1 }.disabled(slice.index == 0)
                            Spacer()
                            Text(L10n.text("%lld of %lld pages", slice.index + 1, slice.count)).foregroundStyle(.secondary)
                            Spacer()
                            Button(L10n.text("Next")) { page = slice.index + 1 }.disabled(slice.index + 1 == slice.count)
                        }
                        .buttonStyle(.borderless)
                    }
                    ForEach(slice.sites, id: \.sourceKey) { site in
                        Toggle(isOn: Binding(get: {
                            !store.hiddenSources.contains(site, origin: copy.origin)
                        }, set: { shown in
                            setShown(shown, site: site, copy: copy)
                        })) {
                            Text(site.name)
                        }
                        .settingsSwitch()
                        .disabled(store.importing)
                        .accessibilityIdentifier("subscription.sourceVisibility." + SourceLists.accessibilityID(SourceFolders.key(site, origin: copy.origin)))
                    }
                } header: {
                    Text(L10n.text("%lld of %lld", matches.count, sources.count))
                } footer: {
                    Text(L10n.text("Only browsable sources from the saved subscription are listed. Visibility choices apply when this subscription is on. Hidden sources stay out of Watch Now and search but remain in Hidden Sources."))
                }
            } else {
                Text(L10n.text("Not loaded yet")).foregroundStyle(.secondary)
            }
        }.settingsRows() }
        .settingsForm(L10n.text("Source Visibility"))
        .pageSearchable(text: $filter, prompt: L10n.text("Filter Sources"))
        .onChange(of: filter) { _, _ in page = 0 }
    }

    private func setShown(_ shown: Bool, site: Site, copy: Subscription) {
        // A tap delivered just after switching profiles, removing the subscription, or refreshing to a new
        // document must not hide an identically-named source belonging to another opening or origin.
        guard store.importOrigin == owner, !store.importing,
              store.subscriptions.contains(where: { $0.address == address }),
              let current = store.documents[address], current.origin == copy.origin, current.importedAt == copy.importedAt,
              let fresh = current.sites.first(where: {
                  $0.sourceKey == site.sourceKey && $0.origin(or: current.origin) == current.origin
              }), !fresh.hidden, fresh.canBrowse(jarURL: current.spiderURL) else { return }
        store.hiddenSources.setHidden([fresh], origin: current.origin, hidden: !shown)
    }
}
#endif

/// Removing many subscriptions at once: tick them, or take all or the switched-off ones, then remove.
/// The subscriptions in their order, to drag into another (#1184). When two have the same source, the higher one's is used.
struct ArrangeSubscriptionsView: View {
    @Environment(Store.self) private var store
    var body: some View {
        List {
            Section {
                ForEach(store.subscriptions) { entry in
                    HStack(spacing: 10) {
                        FormLabel(symbol: "list.bullet.rectangle.fill", tint: entry.enabled ? .blue : .gray, title: entry.title).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(store.subscriptionValue(entry)).lineLimit(1).foregroundStyle(.secondary)
                    }
                    #if os(iOS)
                    .listRowBackground(Surface.color)
                    #endif
                }
                .onMove { store.moveSubscriptions(fromOffsets: $0, toOffset: $1) }
            } footer: {
                Text(L10n.text("Drag subscriptions to reorder them. When two subscriptions have the same source, the one higher up is used."))
            }
        }
        #if os(iOS)
        .environment(\.editMode, .constant(.active))
        .scrollContentBackground(.hidden)
        .background { Backdrop() }
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationTitle(L10n.text("Arrange Subscriptions"))
        .accessibilityIdentifier("settings.arrangeSubscriptions")
    }
}

#if !os(tvOS)
/// Turning several subscriptions off or on at once (#2645), selected as they are removed.
struct TurnSubscriptionsView: View {
    @Environment(Store.self) private var store
    @State private var selection: Set<String> = []

    var body: some View {
        let entries = store.subscriptions
        let keys = entries.map(\.address)
        let count = keys.filter(selection.contains).count
        let all = !keys.isEmpty && count == keys.count
        let on = entries.filter(\.enabled).map(\.address)
        let off = entries.filter { !$0.enabled }.map(\.address)
        Form { Group {
            Section {
                SettingsActionRow(symbol: all ? "circle" : "checkmark.circle", title: L10n.text(all ? "Deselect All" : "Select All")) {
                    selection = all ? [] : Set(keys)
                }
                if !off.isEmpty {
                    SettingsActionRow(symbol: "pause.circle", tint: .gray, title: L10n.text("Select Turned-Off Subscriptions")) { selection = Set(off) }
                }
                if !on.isEmpty {
                    SettingsActionRow(symbol: "play.circle", tint: .green, title: L10n.text("Select Turned-On Subscriptions")) { selection = Set(on) }
                }
            }
            Section {
                ForEach(entries) { entry in row(entry) }
            }
            Section {
                SettingsActionRow(symbol: "pause.circle", title: L10n.text("Turn Off %lld Subscriptions", count)) { turn(false) }
                    .disabled(count == 0 || store.importing)
                SettingsActionRow(symbol: "play.circle", title: L10n.text("Turn On %lld Subscriptions", count)) { turn(true) }
                    .disabled(count == 0 || store.importing)
            }
        }.settingsRows() }
        .settingsForm(L10n.text("Turn Subscriptions On or Off"))
    }

    private func row(_ entry: SubscriptionEntry) -> some View {
        let selected = selection.contains(entry.address)
        return Button {
            if selected { selection.remove(entry.address) } else { selection.insert(entry.address) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? AnyShapeStyle(.blue) : AnyShapeStyle(.secondary))
                Text(entry.title).lineLimit(1).foregroundStyle(.primary)
                Spacer(minLength: 6)
                Text(L10n.text(entry.enabled ? "On" : "Off")).lineLimit(1).foregroundStyle(.secondary)
            }
        }
        .formRowButton()
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("settings.subscription." + SourceLists.accessibilityID(entry.address))
    }

    /// The switch each row shows, done one after another: turning many on asks each to load when it had to wait.
    private func turn(_ enabled: Bool) {
        let chosen = selection
        Task {
            for address in chosen {
                if let entry = store.subscriptions.first(where: { $0.address == address }) {
                    await store.setSubscription(entry, enabled: enabled)
                }
            }
        }
    }
}
#endif

struct RemoveSubscriptionsView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<String> = []
    @State private var confirmsRemoval = false
    var body: some View {
        let extras = SubscriptionExtra.all(store)
        let keys = store.subscriptions.map(\.address) + extras.map(\.id)
        let count = keys.filter(selection.contains).count
        let all = !keys.isEmpty && count == keys.count
        let off = store.subscriptions.filter { !$0.enabled }.map(\.address) + extras.filter(\.isOff).map(\.id)
        Form { Group {
            Section {
                SettingsActionRow(symbol: all ? "circle" : "checkmark.circle", title: L10n.text(all ? "Deselect All" : "Select All")) {
                    selection = all ? [] : Set(keys)
                }
                if !off.isEmpty {
                    SettingsActionRow(symbol: "pause.circle", tint: .gray, title: L10n.text("Select Turned-Off Subscriptions")) { selection = Set(off) }
                }
            }
            Section {
                ForEach(store.subscriptions) { entry in row(entry.address, title: entry.title, value: store.subscriptionValue(entry)) }
                // Source lists, LX Music sources and live plugins go with the subscriptions.
                ForEach(extras) { extra in row(extra.id, title: extra.title, value: extra.value) }
            }
            Section {
                SettingsActionRow(symbol: "trash", title: L10n.text("Remove %lld Subscriptions", count), destructive: true) { confirmsRemoval = true }
                    .disabled(count == 0 || store.importing)
            }
        }.settingsRows() }
        .settingsForm(L10n.text("Remove Subscriptions"))
        // An alert rather than a dialog (#2954): on iOS 26 a dialog on the page pointed at the top of the page, far
        // from the Remove button at the bottom, as the subscription page found (#2753).
        .alert(L10n.text("Remove %lld Subscriptions", count), isPresented: $confirmsRemoval) {
            Button(L10n.text("Remove"), role: .destructive) { SubscriptionExtra.remove(selection, from: store); dismiss() }
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
    }

    private func row(_ key: String, title: String, value: String) -> some View {
        let selected = selection.contains(key)
        return Button {
            if selected { selection.remove(key) } else { selection.insert(key) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                Text(title).lineLimit(1).foregroundStyle(.primary)
                Spacer(minLength: 6)
                Text(value).lineLimit(1).foregroundStyle(.secondary)
            }
        }
        .formRowButton()
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// Playing a media address directly.
private struct PlayURLView: View {
    @Environment(Store.self) private var store
    @State private var address = ""
    private var empty: Bool { address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var body: some View {
        Form { Group {
            Section {
                TextField(L10n.text("HTTP / HTTPS media URL"), text: $address, prompt: Text(L10n.text("HTTP / HTTPS media URL")))
                    .labelsHidden()
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never).keyboardType(.URL)
                    #endif
                    .onSubmit(open)
                #if os(macOS)
                HStack { Spacer(); Button(L10n.text("Open Player"), action: open).prominentButton().disabled(empty) }
                #else
                SettingsActionRow(symbol: "play.fill", tint: Brand.indigo, title: L10n.text("Open Player"), action: open).disabled(empty)
                #endif
            }
        }.settingsRows() }
        .settingsForm(L10n.text("Play a URL"))
    }
    private func open() {
        guard !empty else { return }
        do { store.playing = Channel(name: L10n.text("URL Playback"), url: try WebAddress.resolve(address)) }
        catch { store.error = error.localizedDescription }
    }
}
#endif

struct LicensesView: View {
    private var notices: String {
        (Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) }) ?? "DexLoom · MIT License"
    }
    var body: some View {
        #if os(tvOS)
        // Each paragraph is a row the remote can land on, which is how the page scrolls.
        SettingsPage(title: L10n.text("Open Source Licenses"), symbol: "doc.plaintext", subtitle: "Yingxia \(Brand.copyright)") {
            SettingsGroup {
                ForEach(Array(notices.components(separatedBy: "\n\n").enumerated()), id: \.offset) { _, paragraph in
                    Button {} label: {
                        // The file is wrapped for a terminal; proportional text reads better reflowed.
                        Text(paragraph.replacingOccurrences(of: "\n", with: " ")).font(.system(size: 24)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(TVReadingRowStyle())
                }
            }
        }
        #else
        SettingsPage(title: L10n.text("Open Source Licenses"), glassCards: true) {
            SettingsGroup {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Yingxia \(Brand.copyright)").font(.headline)
                    Link("www.getmegaportal.com", destination: Brand.website).font(.subheadline)
                }
            }
            SettingsGroup {
                Text(notices)
                    .font(.system(.footnote, design: .monospaced)).foregroundStyle(.secondary).selectable()
            }
        }
        #endif
    }
}

struct DiagnosticsView: View {
    @State private var entries: [LogEntry] = []
    @State private var level = "all"
    @State private var search = ""
    @State private var live = true
    @State private var dropped = 0
    @State private var error: String?
    @State private var exportURL: URL?
    @State private var exporting = false
    @State private var confirmsClear = false
    @State private var selected: LogEntry?
    private var filtered: [LogEntry] {
        entries.reversed().filter {
            (level == "all" || $0.level.rawValue == level) &&
            (search.isEmpty || "\($0.category) \($0.message)".localizedCaseInsensitiveContains(search))
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // One ViewThatFits, never one inside another: the nested pair made iOS 27 lay the page out
            // forever, so opening it froze the app (#1370, #1378).
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top) { heading; Spacer(minLength: 24); actionRow }
                VStack(alignment: .leading, spacing: 16) { heading; actionRow }
                VStack(alignment: .leading, spacing: 16) { heading; VStack(alignment: .leading, spacing: 8) { actionButtons }.appControlSize(.regular) }
            }
            VStack(spacing: 0) {
                filters.padding(16)
                Divider()
                logList
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: live ? "circle.fill" : "pause.circle.fill").font(.system(size: live ? 6 : 11)).foregroundStyle(live ? Brand.accent : .secondary)
                    Text(L10n.text(live ? "Newest first · Updates every 2 seconds" : "Updates paused"))
                    Spacer()
                    Text("\(filtered.count) / \(entries.count)").monospacedDigit()
                }
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, DiagnosticGrid.inset).padding(.vertical, 12)
            }
            #if os(iOS)
            .settingsCard(radius: SettingsStyle.radius)
            #else
            .background(SettingsStyle.groupFill, in: RoundedRectangle(cornerRadius: SettingsStyle.radius, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: SettingsStyle.radius, style: .continuous).strokeBorder(Color.primary.opacity(0.06)) }
            .clipShape(RoundedRectangle(cornerRadius: SettingsStyle.radius, style: .continuous))
            #endif
            Text(L10n.text("Shows the latest 1,000 events from this run. Export includes retained log files."))
                .font(.caption).foregroundStyle(.secondary)
            if dropped > 0 {
                Label(L10n.text("Log overload: %lld events dropped", dropped), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(Brand.amber)
            }
            if let error { Text(error).font(.caption).foregroundStyle(Brand.rose).selectable() }
        }
        .padding(Layout.gutter)
        .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .screenBackdrop()
        .screenTitle(L10n.text("Diagnostic Logs"))
        .sheet(item: $selected) { entry in DiagnosticDetail(entry: entry) }
        .confirmationDialog(L10n.text("Clear Logs"), isPresented: $confirmsClear, titleVisibility: .visible) {
            Button(L10n.text("Clear Logs"), role: .destructive) { clear() }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("All diagnostic logs on this device are deleted. This cannot be undone."))
        }
        .task {
            await refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { break }
                if live { await refresh() }
            }
        }
    }
    private var heading: some View {
        VStack(alignment: .leading, spacing: 6) {
            #if !os(tvOS)
            Text(L10n.text("Runtime Activity")).font(.title2.weight(.bold))
            #endif
            Text(L10n.text("Inspect plugin requests and errors.")).font(.subheadline).foregroundStyle(.secondary)
        }
    }
    private var actionRow: some View {
        HStack(spacing: 8) { actionButtons }.appControlSize(.regular)
    }
    @ViewBuilder private var actionButtons: some View {
            Button { live.toggle() } label: {
                Label(L10n.text(live ? "Pause Logs" : "Resume Logs"), systemImage: live ? "pause.fill" : "play.fill")
            }.controlButton()
            Button { Task { await refresh() } } label: {
                Image(systemName: "arrow.clockwise").frame(width: 16, height: 16)
            }.controlButton().accessibilityLabel(L10n.text("Refresh Logs")).help(L10n.text("Refresh Logs"))
            Menu {
                Button { export() } label: { Label(L10n.text("Export Logs"), menuIcon: "square.and.arrow.up") }.disabled(exporting)
                #if os(macOS)
                Button { NSWorkspace.shared.open(Diagnostics.shared.directory) } label: {
                    Label(L10n.text("Open Log Folder"), menuIcon: "folder")
                }
                #endif
                #if !os(tvOS)
                if let exportURL { ShareLink(item: exportURL) { Label(L10n.text("Share Logs"), menuIcon: "square.and.arrow.up") } }
                #endif
                Button(role: .destructive) { confirmsClear = true } label: {
                    Label(L10n.text("Clear Logs"), menuIcon: "trash")
                }
            } label: {
                Label(L10n.text(exporting ? "Exporting Logs…" : "Log Files"), systemImage: "doc.text")
            }.controlButton()
    }
    private var filters: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(L10n.text("Search Logs"), text: $search).textFieldStyle(.plain).autocorrectionDisabled()
                if !search.isEmpty {
                    let clear = Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .accessibilityLabel(L10n.text("Clear Search"))
                    #if os(tvOS)
                    clear.glassPill()
                    #else
                    clear.buttonStyle(.plain)
                    #endif
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
            ChipRow {
                HStack(spacing: 6) {
                    levelButton("all", title: L10n.text("All Logs"), count: entries.count, color: Brand.accent)
                    ForEach(LogLevel.allCases, id: \.rawValue) { item in
                        levelButton(item.rawValue, title: item.title, count: entries.filter { $0.level == item }.count, color: item.tint)
                    }
                }
            }
        }
    }
    @ViewBuilder private func levelButton(_ value: String, title: String, count: Int, color: Color) -> some View {
        #if os(tvOS)
        // The glass chips of every other filter on the TV, with the level's dot and its count.
        Chip(title: "\(title) \(count)", selected: level == value, dot: value == "all" ? nil : color) { level = value }
        #else
        Button { level = value } label: {
            HStack(spacing: 7) {
                if value != "all" { Circle().fill(color).frame(width: 5, height: 5) }
                Text(title).fontWeight(.semibold)
                Text("\(count)").monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 26, alignment: .trailing)
            }
            .font(.caption).padding(.horizontal, 12).padding(.vertical, 8)
            .background(level == value ? color.opacity(0.14) : .clear, in: Capsule())
            .overlay { Capsule().strokeBorder(level == value ? color.opacity(0.35) : .clear, lineWidth: 1) }
            .contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(level == value ? .isSelected : [])
        #endif
    }
    private var logList: some View {
        let visible = filtered
        return GeometryReader { geometry in
            #if os(tvOS)
            let compact = true
            #else
            let compact = geometry.size.width < DiagnosticGrid.compactWidth
            #endif
            VStack(spacing: 0) {
                if !compact {
                    HStack(alignment: .firstTextBaseline, spacing: DiagnosticGrid.gap) {
                        Text(L10n.text("Log Time")).frame(width: DiagnosticGrid.time, alignment: .leading)
                        Text(L10n.text("Log Level")).frame(width: DiagnosticGrid.level, alignment: .leading)
                        Text(L10n.text("Log Module")).frame(width: DiagnosticGrid.module, alignment: .leading)
                        Text(L10n.text("Log Message")).frame(maxWidth: .infinity, alignment: .leading)
                        Color.clear.frame(width: DiagnosticGrid.accessory, height: 1)
                    }
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, DiagnosticGrid.inset).frame(height: 36)
                    .background(Color.primary.opacity(0.025))
                    Divider()
                }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visible) { entry in
                            Button { selected = entry } label: { DiagnosticRow(entry: entry, compact: compact).foregroundStyle(.primary) }
                                .glassRow()
                            Divider().padding(.horizontal, DiagnosticGrid.inset)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .overlay {
                    if visible.isEmpty {
                        EmptyResults(symbol: "waveform.path", title: L10n.text("No Logs"),
                                     message: L10n.text(search.isEmpty && level == "all" ? "Plugin activity will appear here." : "Try another level or search term."))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func export() {
        exporting = true
        Task {
            defer { exporting = false }
            do {
                exportURL = try await Diagnostics.shared.export()
                #if os(macOS)
                if let exportURL { NSWorkspace.shared.activateFileViewerSelecting([exportURL]) }
                #endif
            } catch { self.error = error.localizedDescription }
        }
    }
    private func clear() {
        Task {
            do {
                try await Diagnostics.shared.clear()
                exportURL = nil; entries = []; dropped = 0; error = nil; selected = nil
            } catch { self.error = error.localizedDescription }
        }
    }
    private func refresh() async {
        let snapshot = await Diagnostics.shared.snapshot()
        if entries.last?.id != snapshot.entries.last?.id { entries = snapshot.entries }
        dropped = snapshot.dropped
        error = snapshot.fileError
    }
}

private extension LogLevel {
    var tint: Color {
        switch self {
        case .debug: .secondary
        case .info: Brand.accent
        case .warning: Brand.amber
        case .error: Brand.rose
        }
    }
    var title: String {
        switch self {
        case .debug: L10n.text("Debug Logs")
        case .info: L10n.text("Info Logs")
        case .warning: L10n.text("Warning Logs")
        case .error: L10n.text("Error Logs")
        }
    }
}

// One grid for the header and every row. Content never selects its own layout.
private enum DiagnosticGrid {
    static let inset: CGFloat = 16
    static let gap: CGFloat = 12
    static let time: CGFloat = 76
    static let level: CGFloat = 76
    static let module: CGFloat = 112
    static let accessory: CGFloat = 12
    static let compactWidth: CGFloat = 620
}

private struct DiagnosticRow: View {
    let entry: LogEntry
    let compact: Bool
    @State private var hovering = false
    var body: some View {
        Group {
            #if os(tvOS)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 20) {
                    Text(entry.date, format: .dateTime.hour().minute().second()).monospacedDigit()
                    Text(entry.level.rawValue.uppercased()).foregroundStyle(entry.level.tint)
                    Text(entry.category)
                }.font(.caption).foregroundStyle(.secondary)
                Text(entry.message).font(.body).lineLimit(2).multilineTextAlignment(.leading)
            }.padding(.vertical, 18)
            #else
            if compact {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: DiagnosticGrid.gap) {
                        timestamp.frame(width: DiagnosticGrid.time, alignment: .leading)
                        badge.frame(width: DiagnosticGrid.level, alignment: .leading)
                        module
                        Spacer(minLength: 0)
                    }
                    message.lineLimit(2, reservesSpace: true)
                }
                .padding(.vertical, 12)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: DiagnosticGrid.gap) {
                    timestamp.frame(width: DiagnosticGrid.time, alignment: .leading)
                    badge.frame(width: DiagnosticGrid.level, alignment: .leading)
                    module.frame(width: DiagnosticGrid.module, alignment: .leading)
                    message.lineLimit(1)
                    Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(.tertiary)
                        .frame(width: DiagnosticGrid.accessory)
                }
                .frame(height: 44)
            }
            #endif
        }
        .padding(.horizontal, DiagnosticGrid.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hovering ? Color.primary.opacity(0.04) : .clear)
        .contentShape(Rectangle())
        #if !os(tvOS)
        .onHover { hovering = $0 }
        #endif
    }
    private var timestamp: some View {
        Text(entry.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
            .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            .lineLimit(1)
    }
    private var badge: some View {
        Text(entry.level.rawValue.uppercased()).font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(entry.level.tint).frame(width: 60, height: 20)
            .background(entry.level.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
    }
    private var module: some View {
        Text(entry.category).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
    }
    private var message: some View {
        let preview = entry.message.split(whereSeparator: \.isWhitespace).filter {
            !$0.hasPrefix("session=") && !$0.hasPrefix("request=") && !$0.hasPrefix("command=")
        }.joined(separator: " ")
        return Text(preview).font(.system(size: 12, design: .monospaced)).foregroundStyle(.primary.opacity(0.88))
            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DiagnosticDetail: View {
    let entry: LogEntry
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Pill(text: entry.level.title, tint: entry.level.tint)
                Text(entry.category).font(.headline)
                Spacer()
                Button(L10n.text("OK")) { dismiss() }.controlButton()
            }
            Text(entry.date.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: L10n.locale))).font(.caption).foregroundStyle(.secondary)
            ScrollView {
                Text(entry.message).font(.system(.body, design: .monospaced)).selectable()
                    .frame(maxWidth: .infinity, alignment: .leading).padding(18)
            }.contentPanel(cornerRadius: 14)
        }
        .padding(24)
        #if os(macOS)
        .frame(minWidth: 580, idealWidth: 720, minHeight: 360, idealHeight: 480)
        #elseif os(tvOS)
        .frame(width: 1100, height: 700)
        #endif
        .screenBackdrop()
    }
}

#if os(tvOS)
// MARK: Settings on Apple TV
// Laid out like the system's own Settings: the app on the left, a list on the right. Every row is
// one press of the remote: its current value sits at the trailing edge, a switch flips in place,
// and anything that needs typing or choosing opens a page of its own.

struct TVSettingsView: View {
    @StoredSetting(TopShelfPublisher.carouselKey) private var carousel = false
    @Environment(Store.self) private var store
    @Environment(Updates.self) private var updates
    private var openSection = SectionOpener()
    @AppStorage(DanmakuPreference.key) private var showsDanmaku = true
    @AppStorage(VideoEnhancement.upscaleKey) private var upscalesVideo = false
    @AppStorage(VideoEnhancement.smoothKey) private var smoothsVideo = false
    @AppStorage(VideoEnhancement.hdrKey) private var convertsToHDR = false
    @AppStorage(BilibiliCastController.key) private var receivesCasts = true
    @AppStorage(PlayOnController.key) private var receivesPlayOn = true
    @AppStorage(PlaybackInfo.key) private var showsPlaybackInfo = false
    @StoredSetting(PlaybackInfoHide.key) private var infoHideAfter = 0.0
    @StoredSetting(NetworkSpeedReadout.key) private var showsNetworkSpeed = false
    @StoredSetting(NetworkSpeedReadout.alwaysKey) private var alwaysShowsNetworkSpeed = NetworkSpeedReadout.alwaysStandard
    @StoredSetting(TVPlayerClock.alwaysKey) private var alwaysShowsClock = false
    @StoredSetting(TVPlayerClock.Mode.key) private var clockMode = ""
    @StoredSetting(TVPlayerClock.Corner.key) private var clockCorner = TVPlayerClock.Corner.topRight.rawValue
    @StoredSetting(PlayerHourlyClock.key) private var hourlyShowsClock = false
    @StoredSetting(BufferAhead.key) private var bufferAhead = 0
    @StoredSetting(BufferAhead.capKey) private var bufferCap = 0
    @StoredSetting(LastLiveChannel.resumeKey) private var playsLastChannel = false
    @StoredSetting(LastLiveChannel.quickKey) private var startsWithoutWaiting = false
    @StoredSetting(LiveChannelZap.selectKey) private var selectOpensChannels = true
    @StoredSetting(LiveStatusProbe.enabledKey) private var showsOnAirBadges = true
    @StoredSetting(LiveLineIndex.enabledKey) private var mergesPlaylists = false
    @StoredSetting(LiveLineRanking.sortsKey) private var sortsLines = false
    @StoredSetting(PageAutoPlay.key) private var autoPlays = PageAutoPlay.standard
    @StoredSetting(PageAutoPlay.seriesKey) private var autoPlaysSeries = PageAutoPlay.seriesStandard
    @AppStorage(DisplayModeRule.hdrOnlyKey) private var matchesHDROnly = false
    @AppStorage(ErrorReports.key) private var sendsErrorReports = true
    @AppStorage(TMDBMatch.key) private var looksUpTMDB = true
    @AppStorage(TMDBMatch.introKey) private var keepsSourceIntro = false
    @AppStorage(MetadataProxy.key) private var proxiesMetadata = true
    @StoredSetting(CloudSync.enabledKey) private var syncsWithICloud = true
    @State private var skipsIntros = false
    @StoredSetting(PlaybackSkipLookup.enabledKey) private var looksUpSkipTimes = false
    @StoredSetting(FingerprintSkip.enabledKey) private var detectsSkipTimes = false
    @StoredSetting(DolbyVisionFEL.key) private var composesDolbyVisionFEL = true
    @StoredSetting(ObjectAudio.key) private var rendersObjectAudio = false
    @StoredSetting(HeadphoneSurround.key) private var surroundsHeadphones = false
    @StoredSetting(AgentSettings.enabledKey) private var assistantOn = false
    @StoredSetting(TVBack.staysInAppKey) private var backStaysInApp = false
    @StoredSetting(TVBack.twiceToStopKey) private var backTwiceToStop = false
    @StoredSetting(RemoteEpisodeStep.key) private var remoteStepsEpisodes = false
    @AppStorage(MediaBadgeSetting.key) private var showsMediaBadges = true
    @StoredSetting(StoreEntry.key) private var hidesStore = false
    @StoredSetting(ContentText.key) private var showsContentInAppScript = false
    @StoredSetting(DetailScript.key) private var detailDescriptionScript = false
    @StoredSetting(QualityDefault.key) private var qualityDefault = QualityDefault.standard.rawValue
    // Both already steer playback here (ad segments are cut, the controls can stay up) but had no row.
    @StoredSetting(AdSkip.key) private var skipsAds = true
    @StoredSetting(PlayerControlsVisibility.key) private var keepsControlsVisible = false
    // The player's video tags are their own switch, apart from Media Badges (#6483).
    @StoredSetting(PlaybackTags.key) private var showsTags = true
    // Leaves the fast lines out of the line picker (#4447).
    @StoredSetting(PlaybackLineFilter.hideFastKey) private var hideFastLines = false
    @StoredSetting(PreferredCloudLine.key) private var preferredCloudLine = PreferredCloudLine.standard.rawValue
    @StoredSetting(PreferredCloudLine.orderKey) private var preferredCloudOrder = ""
    @StoredSetting(PictureAspect.byOrientationKey) private var aspectByOrientation = false

    @StoredSetting(DownloadLibrary.cachesNextKey) private var cachesNext = false
    // The remote's skip buttons step by this much (#10694), as on iPhone, iPad and Mac; the player
    // already reads it, this page just never showed it.
    @StoredSetting(SkipInterval.key) private var skipInterval = SkipInterval.standard
    var body: some View {
        TVSettingsLayout {
            TVSettingsHero()
        } list: {
            if !updates.available.isEmpty { updateSection }
            TVSettingsSection {
                AccountSettingsRow()
                TVSettingsLink(title: L10n.text("Watch Together"), value: L10n.text("Room Code")) { TVJoinRoom() }
                // Shown where Supporters is (#6855): not in App Store builds, and with extras unlocked.
                if store.extrasUnlocked, AccountStore.shared.proAvailable { PointsLeaderboardRow() }
                if !hidesStore {
                    TVSettingsLink(title: L10n.text("Store"), value: L10n.text("T-shirts and Pro")) { StoreView() }
                }
            }
            // First in the list, beside the app: a problem or an idea is one press away.
            TVSettingsSection {
                TVSettingsLink(title: L10n.text("Send Feedback")) { FeedbackView() }
                TVSettingsLink(title: L10n.text("Telegram Group")) { TelegramGroupView() }
            }
            // Subscriptions, live plugins, cloud drives and platform sign-ins live on the Sources tab now.
            TVSettingsSection(footer: L10n.text("Subscriptions, cloud drives, platform sign-ins and live plugins are added and managed on the Sources tab.")) {
                Button { openSection(.sites) } label: {
                    TVSettingsRowLabel(title: L10n.text("Sources & Accounts"), value: sourcesSummary, chevron: true)
                }
                .glassRow()
                .accessibilityIdentifier("settings.sources")
            }
            TVSettingsSection {
                TVSettingsLink(title: L10n.text("Profiles"), value: store.profile.title) { ProfilesView() }
                // By WebDAV: Apple TV has no Files app (#3049, #3057).
                TVSettingsLink(title: L10n.text("Backup & Restore"), value: BackupCenter.shared.lastSuccess.map(BackupNote.when)) {
                    BackupSettingsView()
                }
            }
            AppLockSettingsSection()
            // Only the main profile's library syncs (#1456).
            if store.profile.isMain {
                ICloudSyncSection()
                // What's watched, checked in on Trakt (#2957). Only in builds with a Trakt app ID.
                if Trakt.isAvailable {
                    TVSettingsSection { TVSettingsLink(title: L10n.text("Trakt")) { TraktAccountView() } }
                }
                TVSettingsSection { TVSettingsLink(title: L10n.text("Bangumi")) { BangumiAccountView() } }
            }
            TVSettingsSection {
                TVSettingsLink(title: L10n.text("Launch Page"), value: store.launchesOnLastPage ? L10n.text("Last Opened Page") : store.openingSection.title) { LaunchPageSettingsView() }
                    .accessibilityIdentifier("settings.launchPage")
                TVSettingsLink(title: L10n.text("Sidebar")) { TVSidebarSettingsView() }
                    .accessibilityIdentifier("settings.sidebar")
                TVSettingsLink(title: L10n.text("Watch Now")) { WatchNowSettingsView() }
                HomeHeroPosterSettingRow()
                TVSettingsToggle(title: L10n.text("Discover Carousel on Apple TV Home Screen"), isOn: $carousel)
                    .accessibilityIdentifier("settings.topShelfCarousel")
                TVSettingsLink(title: L10n.text("Assistant"), value: L10n.text(assistantOn ? "On" : "Off")) { AssistantSettingsView() }
                TVSettingsLink(title: L10n.text("App Icon"), value: AppIcons.shared.title) { AppIconSettingsView() }
                TVSettingsLink(title: L10n.text("Color Theme"), value: ColorThemes.shared.current.title) { ColorThemeSettingsView() }
                TVSettingsToggle(title: L10n.text("Hide Store"), isOn: $hidesStore)
                    .accessibilityIdentifier("settings.hideStore")
            }
            // Back on the remote (#1907, #2456): staying in the app, and not stopping a video by accident.
            TVSettingsSection(footer: L10n.text("Back on the sidebar goes to the launch page instead of leaving. Press the TV button to leave.") + " " + L10n.text("While a video plays, the first Back says a second one stops it.")) {
                TVSettingsToggle(title: L10n.text("Back Stays in the App"), isOn: $backStaysInApp)
                    .accessibilityIdentifier("settings.backStaysInApp")
                TVSettingsToggle(title: L10n.text("Press Back Twice to Stop"), isOn: $backTwiceToStop)
                    .accessibilityIdentifier("settings.backTwiceToStop")
            }
            TVSettingsSection(footer: MediaBadgeSetting.note) {
                TVSettingsLink(title: L10n.text("Media Badges"), value: L10n.text(showsMediaBadges ? "On" : "Off")) { MediaBadgesView() }
                    .accessibilityIdentifier("settings.mediaBadges")
            }
            if ContentText.offered {
                TVSettingsSection(footer: L10n.text("Titles, synopses and other text from sources are converted between Simplified and Traditional Chinese to match the app's language.")) {
                    TVSettingsToggle(title: L10n.text("Show Source Text in the App's Script"), isOn: $showsContentInAppScript)
                        .accessibilityIdentifier("settings.contentScript")
                }
            }
            if DetailScript.offered() {
                TVSettingsSection(footer: L10n.text(showsContentInAppScript
                                                    ? "Already included while Show Source Text in the App's Script is on."
                                                    : "A film's description on its detail page is converted between Simplified and Traditional Chinese to match the app's language.")) {
                    TVSettingsToggle(title: L10n.text("Detail Description Follows the App's Language"),
                                     isOn: Binding(get: { showsContentInAppScript || detailDescriptionScript }, set: { detailDescriptionScript = $0 }))
                        .disabled(showsContentInAppScript)
                        .accessibilityIdentifier("settings.detailScript")
                }
            }
            TVSettingsSection(title: L10n.text("Playback"), footer: playbackFooter) {
                if store.extrasUnlocked {
                    TVSettingsToggle(title: L10n.text("Show Danmaku"), isOn: $showsDanmaku)
                    TVSettingsLink(title: L10n.text("Danmaku Settings")) { DanmakuSettingsView() }
                    TVSettingsToggle(title: L10n.text("Cast from the Bilibili App"), isOn: $receivesCasts)
                        .onChange(of: receivesCasts) { _, on in
                            if on { BilibiliCastController.shared.start(store) } else { BilibiliCastController.shared.stop() }
                        }
                }
                TVSettingsToggle(title: L10n.text("Play from Other Devices"), isOn: $receivesPlayOn)
                    .onChange(of: receivesPlayOn) { _, on in
                        if on { PlayOnController.shared.start(store) } else { PlayOnController.shared.stop() }
                    }
                TVSettingsToggle(title: L10n.text("Skip Ad Segments"), isOn: $skipsAds)
                    .accessibilityIdentifier("settings.skipAds")
                // Selecting the row moves to the next choice, as the other choice rows here do (#10694).
                TVSettingsAction(title: L10n.text("Skip Interval"),
                                 value: L10n.text("%lld s", Int(SkipInterval.seconds(skipInterval)))) {
                    let all = SkipInterval.choices
                    let current = SkipInterval.seconds(skipInterval)
                    skipInterval = all[((all.firstIndex(of: current) ?? 0) + 1) % all.count]
                }
                .accessibilityIdentifier("settings.skipInterval")
                TVSettingsToggle(title: L10n.text("Keep Controls Visible"), isOn: $keepsControlsVisible)
                    .accessibilityIdentifier("settings.keepControlsVisible")
                TVSettingsToggle(title: L10n.text("Hide Fast Lines"), isOn: $hideFastLines)
                    .accessibilityIdentifier("settings.hideFastLines")
                // The player's menu switch on iPhone, iPad and Mac; Apple TV's player has no such menu, so it
                // lives here (#6967). Off at first, as there: it searches every source.
                TVSettingsToggle(title: L10n.text("Switch source automatically when playback fails"),
                                 isOn: Binding(get: { store.autoSwitchSource }, set: { store.autoSwitchSource = $0 }))
                    .accessibilityIdentifier("settings.autoSwitchSource")
                // A ratio for landscape videos and another for portrait ones (#10776).
                TVSettingsToggle(title: L10n.text("Aspect Ratio by Orientation"), isOn: $aspectByOrientation)
                    .accessibilityIdentifier("settings.aspectByOrientation")
                TVSettingsLink(title: L10n.text("Loading Animation")) { LoadingAnimationSettingsView() }
                TVSettingsLink(title: L10n.text("Play a URL")) { TVPlayURLPage() }
            }
            TVSettingsSection(footer: PreferredCloudLine.note) {
                // The same drive order the phone arranges (#11039), not only a single first choice (#11335).
                let order = PreferredCloudLine.effectiveOrder(primary: PreferredCloudLine(rawValue: preferredCloudLine) ?? .standard,
                                                              rawOrder: preferredCloudOrder)
                TVSettingsLink(title: L10n.text("Preferred Cloud Line"), value: PreferredCloudLine.summary(for: order)) {
                    TVPreferredCloudLinePage()
                }
                .accessibilityIdentifier("settings.preferredCloudLine")
            }
            // A video's page plays by itself (#6671), as on iPhone and iPad; off unless turned on here. The series switch
            // shows only with Play Automatically on: a switch that can't be changed can't take focus either.
            TVSettingsSection(footer: L10n.text("With Play Automatically on, a video of one episode starts as soon as its page opens.")
                              + " " + L10n.text("With Play Series Automatically on, a series also starts as soon as its page opens, at the episode you stopped at or its first episode.")) {
                TVSettingsToggle(title: L10n.text("Play Automatically"), isOn: $autoPlays)
                    .accessibilityIdentifier("settings.watchAutoPlay")
                if autoPlays {
                    TVSettingsToggle(title: L10n.text("Play Series Automatically"), isOn: $autoPlaysSeries)
                        .accessibilityIdentifier("settings.watchAutoPlaySeries")
                }
            }
            // Live TV opens on the channel watched last (#3985).
            TVSettingsSection(footer: L10n.text("With Select Opens the Channel List on, clicking Select while a live channel plays shows its channels at the left of the picture. Touch the remote to see the playback controls.")
                              + " " + L10n.text("With Play Last Channel on, opening Live TV plays the channel you watched last, from the same playlist.") + (playsLastChannel ? " " + L10n.text("With Start Without Waiting on, the channel starts after four seconds even if its playlist is still loading. The other channels appear once it has.") : "") + " " + L10n.text("With On-Air Badges on, favorited live rooms show whether they are broadcasting.")
                              + " " + L10n.text("With Sort Lines by Response Time on, a channel's lines are listed quickest first. Lines not measured in the last five minutes are measured when the channel opens.")
                              + " " + L10n.text("With Merge Channels Across Playlists on, a channel also gets the lines of channels with the same name in your other playlists, and the player moves to the next line when one fails.")) {
                TVSettingsToggle(title: L10n.text("Select Opens the Channel List"), isOn: $selectOpensChannels)
                    .accessibilityIdentifier("settings.live.selectOpensChannels")
                TVSettingsToggle(title: L10n.text("Play Last Channel"), isOn: $playsLastChannel)
                if playsLastChannel { TVSettingsToggle(title: L10n.text("Start Without Waiting"), isOn: $startsWithoutWaiting) }
                TVSettingsToggle(title: L10n.text("On-Air Badges"), isOn: $showsOnAirBadges)
                TVSettingsToggle(title: L10n.text("Sort Lines by Response Time"), isOn: $sortsLines)
                TVSettingsToggle(title: L10n.text("Merge Channels Across Playlists"), isOn: $mergesPlaylists)
                    .onChange(of: mergesPlaylists) { _, _ in store.refreshLiveLineIndex() }
            }
            // What plays when a source offers several qualities (#2609, #1708). Selecting the row moves to the next choice.
            TVSettingsSection(footer: QualityDefault.note) {
                let mode = QualityDefault(rawValue: qualityDefault) ?? .standard
                TVSettingsAction(title: L10n.text("Default Quality"), value: mode.title) {
                    let all = QualityDefault.allCases
                    qualityDefault = all[((all.firstIndex(of: mode) ?? 0) + 1) % all.count].rawValue
                }
                .accessibilityIdentifier("settings.qualityDefault")
            }
            // Cached episodes keep one ahead (#2492).
            TVSettingsSection(footer: L10n.text("Halfway through a cached episode, the next one is cached too.")) {
                TVSettingsToggle(title: L10n.text("Cache the Next Episode Automatically"), isOn: $cachesNext)
                    .accessibilityIdentifier("settings.cachesNext")
            }
            // Minutes of the playing video read ahead to storage, never memory (#7218, #6700, #1522, #6231).
            TVSettingsSection(footer: BufferAhead.note(cap: BufferAhead.diskCap(for: bufferCap))) {
                TVSettingsAction(title: L10n.text("Buffer Ahead"), value: BufferAhead.label(bufferAhead)) {
                    let all = BufferAhead.choices
                    bufferAhead = all[((all.firstIndex(of: bufferAhead) ?? 0) + 1) % all.count]
                }
                .accessibilityIdentifier("settings.bufferAhead")
                // The most storage those minutes may take (#11014).
                if bufferAhead > 0 {
                    TVSettingsAction(title: L10n.text("Buffer Storage Limit"), value: BufferAhead.capLabel(bufferCap)) {
                        let all = BufferAhead.capChoices
                        bufferCap = all[((all.firstIndex(of: bufferCap) ?? 0) + 1) % all.count]
                    }
                    .accessibilityIdentifier("settings.bufferCap")
                }
            }
            // The remote's up and down clicks on an episode (#10846).
            TVSettingsSection(footer: L10n.text("While a video plays with the controls hidden, press up on the remote for the previous episode and down for the next.")) {
                TVSettingsToggle(title: L10n.text("Up and Down Switch Episodes"), isOn: $remoteStepsEpisodes)
                    .accessibilityIdentifier("settings.remoteStepsEpisodes")
            }
            // Where people look for it first (#1284): the switch, and where each title's times are set.
            TVSettingsSection(footer: L10n.text("Each series and audiobook keeps its own times. While one plays, open the menu in the playback controls, choose Skip intro / outro, and pick Intro Ends Here when the intro ends.")) {
                TVSettingsToggle(title: L10n.text("Automatically skip intro and outro"), isOn: $skipsIntros)
                    .onAppear { skipsIntros = EpisodeSkipSettings.isAutomatic(defaults: store.playbackDefaults) }
                    .onChange(of: skipsIntros) { _, on in EpisodeSkipSettings.setAutomatic(on, defaults: store.playbackDefaults) }
            }
            // Off unless chosen: each lookup tells three outside services what plays (#2653).
            TVSettingsSection(footer: L10n.text("Looks up a TV episode's or movie's intro and outro times in TheIntroDB, IntroDB and TheOtherDB, which then learn what you play. Their times show a Skip button; they don't skip by themselves.")) {
                TVSettingsToggle(title: L10n.text("Look Up Intro and Outro Times Online"), isOn: $looksUpSkipTimes)
            }
            // Off unless chosen: recognising reads each episode's opening and ending sound again.
            TVSettingsSection(footer: L10n.text("Compares the sound of each episode's opening and ending on this device to find the part that repeats, from the second episode on, then skips it or shows a Skip button. Nothing is uploaded. Each episode's ends are read from the source once more, which uses extra data, so it doesn't run on cellular.")) {
                TVSettingsToggle(title: L10n.text("Detect Repeated Intros and Outros"), isOn: $detectsSkipTimes)
            }
            TVSettingsSection(footer: L10n.text("Shows the video's format, resolution, frame rate and bitrate in a corner of the player.") + " " + L10n.text("Shows the download speed and the video's bitrate on one small line in a corner of the player.") + " " + L10n.text("Video Tags are the short labels above the progress bar in full screen, such as 4K and H265.")) {
                TVSettingsLink(title: L10n.text("Subtitle Style")) { SubtitleStyleView() }
                TVSettingsLink(title: L10n.text("Subtitle Sources")) { SubtitleSourcesView() }
                TVSettingsLink(title: L10n.text("Subtitle Priority")) { SubtitlePriorityView() }
                    .accessibilityIdentifier("settings.subtitlePriority")
                TVSettingsToggle(title: L10n.text("Show Video Info"), isOn: $showsPlaybackInfo)
                // Each time it shows, it goes again after this long (#3035).
                if showsPlaybackInfo {
                    TVSettingsAction(title: L10n.text("Hide Video Info After"),
                                     value: infoHideAfter > 0 ? L10n.text("%g s", infoHideAfter) : L10n.text("Never")) {
                        let all = [0.0] + PlaybackInfoHide.choices
                        infoHideAfter = all[((all.firstIndex(of: infoHideAfter) ?? 0) + 1) % all.count]
                    }
                    .accessibilityIdentifier("settings.infoHideAfter")
                }
                // Just the speed, apart from the full info (#2261, #6831).
                TVSettingsToggle(title: L10n.text("Show Network Speed"), isOn: $showsNetworkSpeed)
                    .accessibilityIdentifier("settings.networkSpeed")
                // Off, the line comes and goes with the transport bar (#7642).
                if showsNetworkSpeed {
                    TVSettingsToggle(title: L10n.text("Always Show"), isOn: $alwaysShowsNetworkSpeed)
                        .accessibilityIdentifier("settings.networkSpeedAlways")
                }
                // Off, with the controls, or always (#10915). Selecting the row moves to the next choice;
                // Always Show Clock is kept in step for a build from before the choice existed.
                TVSettingsAction(title: L10n.text("Player Clock"),
                                 value: TVPlayerClock.Mode(stored: clockMode, always: alwaysShowsClock).title()) {
                    let mode = TVPlayerClock.Mode(stored: clockMode, always: alwaysShowsClock).next
                    clockMode = mode.rawValue
                    alwaysShowsClock = mode == .always
                }
                .accessibilityIdentifier("settings.tvClockMode")
                if TVPlayerClock.Mode(stored: clockMode, always: alwaysShowsClock) != .off {
                    // Which top corner it sits in (#7942). Selecting the row moves to the other one.
                    TVSettingsAction(title: L10n.text("Clock Position"),
                                     value: TVPlayerClock.Corner(stored: clockCorner).title()) {
                        clockCorner = TVPlayerClock.Corner(stored: clockCorner).next.rawValue
                    }
                    .accessibilityIdentifier("settings.tvClockCorner")
                    TVSettingsToggle(title: L10n.text("Show Time on the Hour"), isOn: $hourlyShowsClock)
                        .accessibilityIdentifier("settings.timeOnHour")
                }
                TVSettingsToggle(title: L10n.text("Show Video Tags"), isOn: $showsTags)
                    .accessibilityIdentifier("settings.videoTags")
                if showsTags {
                    TVSettingsLink(title: L10n.text("Video Tag Style")) { PlaybackTagStyleView() }
                }
            }
            // Off unless chosen (#3835): it ends the black screens of a TV kept in HDR, but drops SDR's frame-rate matching.
            TVSettingsSection(footer: L10n.text("With Match Dynamic Range on in the Apple TV's settings: when this is on, SDR videos leave the TV's mode alone, so there is no black screen switching from HDR and back. SDR videos are then not matched for frame rate either.")) {
                TVSettingsToggle(title: L10n.text("Match Dynamic Range for HDR Only"), isOn: $matchesHDROnly)
            }
            // Dolby Vision 7 with a full enhancement layer: both layers composed in AetherEngine (Docs/dolby-vision-fel.md).
            if DolbyVisionFEL.offered(aetherRuns: AetherEngineLoader.isAvailable) {
                TVSettingsSection(footer: DolbyVisionFEL.note) {
                    TVSettingsToggle(title: L10n.text("Full Dolby Vision (FEL)"), isOn: $composesDolbyVisionFEL)
                        .accessibilityIdentifier("settings.dolbyVisionFEL")
                }
            }
            // TrueHD Atmos and DTS:X with their heights, in AetherEngine (Docs/object-audio.md).
            if ObjectAudio.offered(aetherRuns: AetherEngineLoader.isAvailable) {
                TVSettingsSection(footer: ObjectAudio.note) {
                    TVSettingsToggle(title: L10n.text("Lossless Atmos & DTS:X"), isOn: $rendersObjectAudio)
                        .accessibilityIdentifier("settings.objectAudio")
                }
            }
            // Surround as binaural stereo on headphones, in AetherEngine (Docs/object-audio.md).
            if AetherEngineLoader.isAvailable {
                TVSettingsSection(footer: HeadphoneSurround.note) {
                    TVSettingsToggle(title: L10n.text("Surround on Headphones"), isOn: $surroundsHeadphones)
                        .accessibilityIdentifier("settings.headphoneSurround")
                }
            }
            if VideoEnhancement.offered {
                TVSettingsSection(title: L10n.text("Picture"), footer: VideoEnhancement.note) {
                    if VideoEnhancement.canUpscale { TVSettingsToggle(title: L10n.text("Sharper Picture"), isOn: $upscalesVideo) }
                    if upscalesVideo && VideoEnhancement.canUpscale { TVUpscalerRows() }
                    if VideoEnhancement.canSmooth { TVSettingsToggle(title: L10n.text("Smooth Motion (60 fps)"), isOn: $smoothsVideo) }
                    if VideoEnhancement.canConvertHDR { TVSettingsToggle(title: L10n.text("SDR to HDR"), isOn: $convertsToHDR) }
                    if VideoEnhancement.canConvertHDR && convertsToHDR { TVHDRStrengthRow() }
                }
            }
            TVSettingsSection(title: L10n.text("Advanced"),
                              footer: L10n.text("Sends errors to the developer a few times a day so they can be fixed: the error text with web addresses cut to the server name, the app and system versions, and a random ID. Never your accounts, passwords or viewing history.")) {
                TVSettingsLink(title: L10n.text("Downloaded Models")) { AIModelsView() }
                    .accessibilityIdentifier("settings.aiModels")
                TVSettingsLink(title: L10n.text("Local Cache")) { CacheSettingsView() }
                if store.extrasUnlocked { TVSettingsLink(title: L10n.text("JAR Runtime and Compatibility")) { RuntimeView() } }
                TVSettingsLink(title: L10n.text("Diagnostic Logs")) { DiagnosticsView() }
                TVSettingsToggle(title: L10n.text("Send Error Reports"), isOn: $sendsErrorReports)
                    .onChange(of: sendsErrorReports) { _, on in if !on { ErrorReports.shared.discard() } }
                TVSettingsToggle(title: L10n.text("Look Up Titles on TMDB"), isOn: $looksUpTMDB)
                TVSettingsToggle(title: L10n.text("Keep the Source's Own Intro"), isOn: $keepsSourceIntro)
                TVSettingsToggle(title: L10n.text("Load Pictures and Info Through Yingxia"), isOn: $proxiesMetadata)
            }
            if updates.available.isEmpty, Updates.channel != .none { updateSection }
            if store.extrasUnlocked { ContributorsSection() }
            if store.extrasUnlocked, AccountStore.shared.proAvailable { SupportersSection() }
            TVSettingsSection(title: L10n.text("About"),
                              footer: store.extrasUnlocked ? L10n.text("Supports TVBox JSON subscriptions, M3U / TXT live playlists, and standard type 1 / type 4 JSON APIs. Media formats depend on the device. Local JavaScript and Python plugins are experimental on Mac, and JAR plugins are experimental on every platform; compatibility varies by source.") : nil) {
                TVSettingsLink(title: L10n.text("Open Source Licenses")) { LicensesView() }
            }
        }
        .tabTitle(L10n.text("Settings"))
        .task(id: store.extrasUnlocked) {
            guard store.extrasUnlocked else { return }
            await ContributorList.shared.check()
            if AccountStore.shared.proAvailable { await SupporterList.shared.check() }
        }
    }

    private var playbackFooter: String {
        let phones = L10n.text("With Yingxia open here, your other devices on the same network can send it what they play: tap Play On in their player.")
        guard store.extrasUnlocked else { return phones }
        return L10n.text("With your phone on the same network, tap the TV button in a Bilibili video and choose %@.", L10n.text("Yingxia")) + "\n" + phones
    }

    private var sourcesSummary: String {
        let count = store.subscriptions.count
        return count == 1 ? L10n.text("1 subscription") : L10n.text("%lld subscriptions", count)
    }

    private var updateSection: some View {
        TVSettingsSection(title: L10n.text("Software Update")) {
            if let title = updates.availableTitle {
                Button(action: updates.show) {
                    TVSettingsRowLabel(title: title, chevron: true) { NewBadge() }
                }.glassRow()
            } else {
                TVSettingsAction(title: L10n.text("Check Now"),
                                 value: updates.checking ? L10n.text("Checking…") : updates.lastChecked.map { L10n.text("Last checked %@", $0.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: L10n.locale))) },
                                 busy: updates.checking) { Task { await updates.check(manual: true) } }
                    .disabled(updates.checking)
            }
            if !updates.currentNotes.isEmpty {
                Button(action: updates.showCurrentNotes) {
                    TVSettingsRowLabel(title: L10n.text("What's New in Version %@", updates.displayVersion), chevron: true)
                }.glassRow()
            }
            if !updates.history.isEmpty {
                TVSettingsLink(title: L10n.text("What's New in Earlier Versions")) { ReleaseHistoryView(releases: updates.history) }
            }
        }
    }
}

/// The page frame: a hero column on the left, vertically centred, and the scrolling list on the right.
struct TVSettingsLayout<Hero: View, List: View>: View {
    @ViewBuilder var hero: Hero
    @ViewBuilder var list: List
    var body: some View {
        HStack(alignment: .center, spacing: 72) {
            hero.frame(width: 560).frame(maxHeight: .infinity)
            ScrollView {
                VStack(alignment: .leading, spacing: 48) { list }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassRowInsets()
                    .padding(.vertical, 40)
            }
            .scrollClipDisabled()
            .tvFocusSection()
        }
        .padding(.horizontal, Layout.gutter)
        .screenBackdrop()
    }
}

/// The app as the left column of Settings: its icon, name, version and credit.
private struct TVSettingsHero: View {
    private var version: String? {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap { $0.isEmpty ? nil : L10n.text("Version %@", $0) }
    }
    var body: some View {
        VStack(spacing: 34) {
            AppMark(size: 300)
            VStack(spacing: 10) {
                Text(L10n.text("Yingxia")).font(.system(size: 48, weight: .bold))
                if let version { Text(version).font(.system(size: 26)).foregroundStyle(.secondary) }
                Text(Brand.copyright).font(.system(size: 22)).foregroundStyle(.tertiary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A titled run of rows with an optional note under it.
struct TVSettingsSection<Content: View>: View {
    var title: String? = nil
    var footer: String? = nil
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title {
                Text(title).font(.system(size: 25, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.leading, 28).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
            }
            content
            if let footer, !footer.isEmpty {
                // Secondary, not tertiary: the faint grey was hard to read across a room.
                Text(footer).font(.system(size: 23)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 28).padding(.top, 8)
            }
        }
    }
}

/// The title on the leading edge; the current value, an accessory and a chevron on the trailing one.
struct TVSettingsRowLabel<Accessory: View>: View {
    let title: String
    /// A line under the title, saying what the row is about.
    var detail: String? = nil
    var value: String? = nil
    var warning = false
    var busy = false
    var chevron = false
    @ViewBuilder var accessory: Accessory
    var body: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 29, weight: .medium)).lineLimit(1)
                if let detail { Text(detail).font(.system(size: 22)).foregroundStyle(.secondary).lineLimit(1) }
            }
            .layoutPriority(1)
            Spacer(minLength: 32)
            if busy { ProgressView() }
            if let value, !value.isEmpty {
                // Ahead of the detail line for room: a long note squeezed Installed to "I…ed" (QA, 12-22).
                Text(value).font(.system(size: 27)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(warning ? AnyShapeStyle(Brand.amber) : AnyShapeStyle(.secondary))
                    .layoutPriority(2)
            }
            accessory
            if chevron {
                Image(systemName: "chevron.right").font(.system(size: 22, weight: .semibold)).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .contentShape(Rectangle())
    }
}

extension TVSettingsRowLabel where Accessory == EmptyView {
    init(title: String, detail: String? = nil, value: String? = nil, warning: Bool = false, busy: Bool = false, chevron: Bool = false) {
        self.init(title: title, detail: detail, value: value, warning: warning, busy: busy, chevron: chevron) { EmptyView() }
    }
}

/// A row that opens a page.
struct TVSettingsLink<Destination: View>: View {
    let title: String
    var value: String? = nil
    var warning = false
    @ViewBuilder var destination: () -> Destination
    var body: some View {
        RouteLink(destination: destination) { TVSettingsRowLabel(title: title, value: value, warning: warning, chevron: true) }
            .glassRow()
    }
}

/// A switch as a row: selecting it flips the value shown at the trailing edge.
struct TVSettingsToggle: View {
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool
    var body: some View {
        Button { isOn.toggle() } label: { TVSettingsRowLabel(title: title, detail: detail, value: L10n.text(isOn ? "On" : "Off")) }
            .glassRow()
            .accessibilityValue(L10n.text(isOn ? "On" : "Off"))
    }
}

/// A row that does something in place.
struct TVSettingsAction: View {
    let title: String
    var value: String? = nil
    var busy = false
    var destructive = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            TVSettingsRowLabel(title: title, value: value, busy: busy).foregroundStyle(destructive ? Brand.rose : Color.primary)
        }
        .glassRow()
    }
}

private struct TVJoinRoom: View {
    @Environment(Store.self) private var store
    @State private var typed = ""

    var body: some View {
        let code = WatchRoom.code(in: typed)
        TVSettingsListPage(symbol: watchTogetherSymbol, title: L10n.text("Watch Together"),
                           subtitle: L10n.text("The eight letters and numbers from the invitation.")) {
            TVSettingsSection {
                TVSettingsField(title: L10n.text("Room Code"), text: $typed)
                TVSettingsAction(title: L10n.text(WatchTogether.shared.inRoom ? "Join Another Room" : "Join")) {
                    guard let code else { return }
                    typed = ""
                    WatchTogether.shared.join(code, store: store)
                }
                .disabled(code == nil)
                .accessibilityIdentifier("watch.join")
            }
        }
    }
}

/// TV launch page choices (#5157): a checked list, as other TV settings pages.
struct LaunchPageSettingsView: View {
    @Environment(Store.self) private var store
    var body: some View {
        TVSettingsLayout { TVSettingsHero() } list: {
            TVSettingsSection {
                // Holidays is in the sidebar, so a choice here, only while one lasts (#9639).
                let shown = Festivals.shared.placing(store.sidebarLayout.shown(hiding: store.hiddenSections))
                let choices = AppSection.launchChoices.filter(shown.contains)
                ForEach(choices.isEmpty ? [store.openingSection] : choices) { section in
                    let chosen = !store.launchesOnLastPage && store.openingSection == section
                    TVSettingsAction(title: section.title, value: chosen ? "✓" : nil) { store.launchSection = section }
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                }
                TVSettingsAction(title: L10n.text("Last Opened Page"), value: store.launchesOnLastPage ? "✓" : nil) { store.launchOnLastPage() }
                    .accessibilityAddTraits(store.launchesOnLastPage ? .isSelected : [])
                LaunchRecommendationSetting()
            }
        }
    }
}

/// Apple TV's sidebar as the viewer arranged it in Settings › Sidebar (#5975, #5359, #1633): every section in their
/// order, and the ones switched off. Stored as "order|hidden", each half a comma-separated list of `AppSection` raw
/// values, as the phone's tab bar is stored as "bar|more". Settings is never switched off, so this page stays reachable.
/// Sections the app hides by itself (Manga with no comic sources, say) stay hidden whatever is set here.
struct TVSidebarLayout: Equatable {
    static let storageKey = "tvSidebarSections"
    static let standard: [AppSection] = [.home, .discover, .live, .music, .manga, .novels, .search, .sites, .files, .history, .favorites, .downloads, .incognito, .settings]
    var order: [AppSection]
    var hidden: Set<AppSection>

    init(order: [AppSection] = standard, hidden: Set<AppSection> = []) {
        self.order = order
        self.hidden = hidden.subtracting([.settings])
    }

    init(stored: String) {
        let halves = stored.split(separator: "|", omittingEmptySubsequences: false).map { $0.split(separator: ",").map(String.init) }
        // A section a newer version adds goes after the one before it in the standard order, as Watch Now's rows do.
        let order = RowOrder.arrange(halves.first ?? [], defaults: Self.standard.map(\.rawValue)).compactMap(AppSection.init(rawValue:))
        let hidden = (halves.count > 1 ? halves[1] : []).compactMap(AppSection.init(rawValue:)).filter(Self.standard.contains)
        self.init(order: order, hidden: Set(hidden))
    }

    var stored: String {
        order.map(\.rawValue).joined(separator: ",") + "|" + order.filter(hidden.contains).map(\.rawValue).joined(separator: ",")
    }

    /// The sidebar's sections, without those switched off here and those the app hides (`automatic`).
    func shown(hiding automatic: [AppSection]) -> [AppSection] {
        order.filter { !hidden.contains($0) && !automatic.contains($0) }
    }

    /// `section` one place up (-1) or down (1) among `listed`, the sections the editor shows.
    func moving(_ section: AppSection, by step: Int, among listed: [AppSection]) -> TVSidebarLayout {
        let moved = RowOrder.step(listed.map(\.rawValue), section.rawValue, by: step)
        // The sections the editor doesn't list keep their places next to the ones they follow.
        let order = RowOrder.arrange(moved, defaults: self.order.map(\.rawValue)).compactMap(AppSection.init(rawValue:))
        return TVSidebarLayout(order: order, hidden: hidden)
    }

    func showing(_ section: AppSection, _ shown: Bool) -> TVSidebarLayout {
        var hidden = hidden
        if shown { hidden.remove(section) } else { hidden.insert(section) }
        return TVSidebarLayout(order: order, hidden: hidden)
    }
}

/// Settings › Sidebar on Apple TV (#5975, #5359, #1633): each section with On / Off, in the sidebar's order. Press and
/// hold a section to move it, as Discover's Edit Layout does on Apple TV; no dialog, which hangs on pushed tvOS pages.
struct TVSidebarSettingsView: View {
    @Environment(Store.self) private var store
    var body: some View {
        let layout = store.sidebarLayout
        let listed = layout.order.filter { !store.hiddenSections.contains($0) }
        TVSettingsSubpage(symbol: "sidebar.left", title: L10n.text("Sidebar")) {
            TVSettingsSection(footer: L10n.text("Choose the sections the sidebar shows. Press and hold a section to move it. Settings always stays.")) {
                ForEach(listed) { section in
                    row(section, layout: layout, listed: listed)
                }
                // The website's tabs on now (a yearly review, an activity): the same switch Hide or Show
                // Sections gives them on iPhone and iPad, which Apple TV had no way to reach (#10394).
                // Hiding one is remembered for that tab, not for the next one.
                ForEach(Array(zip(AppSection.activities, Festivals.shared.activities)), id: \.1.id) { section, activity in
                    TVSettingsToggle(title: section.title, isOn: Binding(get: { Festivals.shared.isShown(activity) },
                                                                         set: { Festivals.shared.show(activity, $0) }))
                        .accessibilityIdentifier("settings.sidebar." + section.rawValue)
                }
            }
            TVSettingsSection {
                TVSettingsAction(title: L10n.text("Reset")) { store.sidebarLayout = TVSidebarLayout() }
                    .disabled(layout == TVSidebarLayout())
                    .accessibilityIdentifier("settings.sidebar.reset")
            }
        }
    }

    @ViewBuilder private func row(_ section: AppSection, layout: TVSidebarLayout, listed: [AppSection]) -> some View {
        let index = listed.firstIndex(of: section) ?? 0
        Group {
            if section == .settings {
                // Always on: a row all the same, so it can be moved.
                TVSettingsAction(title: section.title, value: L10n.text("On")) {}
            } else {
                TVSettingsToggle(title: section.title, isOn: Binding(get: { !layout.hidden.contains(section) },
                                                                     set: { store.sidebarLayout = store.sidebarLayout.showing(section, $0) }))
            }
        }
        .contextMenu {
            Button { store.sidebarLayout = layout.moving(section, by: -1, among: listed) } label: { Label(L10n.text("Move Up"), menuIcon: "arrow.up") }
                .disabled(index == 0)
            Button { store.sidebarLayout = layout.moving(section, by: 1, among: listed) } label: { Label(L10n.text("Move Down"), menuIcon: "arrow.down") }
                .disabled(index == listed.count - 1)
        }
        .accessibilityIdentifier("settings.sidebar." + section.rawValue)
    }
}

/// Text entry as a row: the title and the current text, like any other row. A focused tvOS text
/// field always draws the system's white platter, which sat inside the glass row as a box in a box,
/// so selecting the row opens the system's text entry instead, as Wi-Fi passwords do.
struct TVSettingsField: View {
    let title: String
    @Binding var text: String
    /// Words rather than an address: the usual keyboard, with capitals and corrections.
    var prose = false
    /// A key or password: dots in the row, a secure field to type it.
    var secret = false
    /// What the row shows while there is no text.
    var emptyValue: String? = nil
    /// An example in the empty text field while typing; the title when nil.
    var placeholder: String? = nil
    @State private var editing = false
    @State private var draft = ""
    @State private var cancelled = false
    var body: some View {
        Button { draft = text; cancelled = false; editing = true } label: {
            TVSettingsRowLabel(title: title, value: text.isEmpty ? (emptyValue ?? L10n.text("Not set")) : secret ? String(repeating: "•", count: 8) : text)
        }
        .glassRow()
        .alert(title, isPresented: $editing) {
            if secret {
                SecureField(title, text: $draft)
            } else {
                TextField(placeholder ?? title, text: $draft)
                    .autocorrectionDisabled(!prose)
                    .textInputAutocapitalization(prose ? .sentences : .never).keyboardType(prose ? .default : .URL)
            }
            Button(L10n.text("Done")) {}
            Button(L10n.text("Cancel"), role: .cancel) { cancelled = true }
        }
        // Closing the alert any way but Cancel keeps the text. tvOS 18 also shows the text field as a second
        // button under it, which closes the alert without running any action, so a typed address was lost (#291).
        .onChange(of: editing) { _, open in
            if !open, !cancelled { text = draft.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
    }
}

/// A page under Settings: a large symbol (or another `hero`, such as App Icon's preview) and title on the left, its
/// rows on the right.
struct TVSettingsSubpage<Hero: View, Content: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var hero: Hero
    @ViewBuilder var content: Content
    var body: some View {
        TVSettingsLayout {
            VStack(spacing: 30) {
                hero
                VStack(spacing: 10) {
                    Text(title).font(.system(size: 44, weight: .bold)).multilineTextAlignment(.center).lineLimit(2)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(.system(size: 24)).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(3)
                    }
                }
            }
            .accessibilityElement(children: .combine)
        } list: { content }
        .screenTitle("")
    }
}

extension TVSettingsSubpage where Hero == TVSettingsSymbol {
    init(symbol: String, title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, subtitle: subtitle, hero: { TVSettingsSymbol(name: symbol) }, content: content)
    }
}

/// A long list on Apple TV: the page's symbol, name and note in a header across the top, and its rows in the full width
/// of the screen below, scrolling with it. The two-column page left a third of the screen to one symbol and squeezed a
/// list of sources into the rest (owner, 12-22). Sections of short rows go into two columns (`TVSettingsColumns`).
struct TVSettingsListPage<Content: View>: View {
    let symbol: String
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 48) {
                HStack(alignment: .center, spacing: 28) {
                    Image(systemName: symbol).font(.system(size: 46, weight: .medium)).foregroundStyle(.secondary)
                        .frame(width: 104, height: 104)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title).font(.system(size: 48, weight: .bold)).lineLimit(1)
                        if let subtitle, !subtitle.isEmpty {
                            Text(subtitle).font(.system(size: 25)).foregroundStyle(.secondary).lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: 1300, alignment: .leading)
                }
                .padding(.horizontal, 28)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassRowInsets()
            .padding(.top, 20).padding(.bottom, 60)
        }
        .scrollClipDisabled()
        .tvFocusSection()
        .padding(.horizontal, Layout.gutter)
        .screenBackdrop()
        .screenTitle("")
    }
}

/// Rows two to a line on a `TVSettingsListPage`: a list of sources fills the screen's width rather than one long column.
struct TVSettingsColumns<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 40, alignment: .top), GridItem(.flexible(), spacing: 40, alignment: .top)],
                  alignment: .leading, spacing: 4) { content }
    }
}

/// The symbol that leads most pages under Settings.
struct TVSettingsSymbol: View {
    let name: String
    var body: some View {
        Image(systemName: name).font(.system(size: 120, weight: .regular)).foregroundStyle(.secondary)
            .frame(height: 180)
    }
}

/// One subscription: switch it on or off, move it (earlier subscriptions win duplicate sources), or remove it.
struct TVSubscriptionPage: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let entry: SubscriptionEntry
    @State private var confirmsRemoval = false
    /// The address this page shows: it follows a change made here (#982).
    @State private var address: String
    @State private var changeError: String?
    init(entry: SubscriptionEntry) {
        self.entry = entry
        _address = State(initialValue: entry.address)
    }
    var body: some View {
        let current = store.subscriptions.first { $0.address == address } ?? entry
        let index = store.subscriptions.firstIndex { $0.address == address } ?? 0
        let failure = store.subscriptionErrors[address]
        let copy = store.documents[address]
        TVSettingsSubpage(symbol: "list.bullet.rectangle", title: current.title, subtitle: current.address) {
            TVSettingsSection(title: L10n.text("Subscription"),
                              footer: changeError ?? failure.map { L10n.text("Couldn't refresh: %@", $0) }
                                ?? copy.map { L10n.text("Sources: %lld · Live playlists: %lld", $0.sites.count, $0.lives.count) }) {
                TVSettingsToggle(title: L10n.text("Use This Subscription"),
                                 isOn: Binding(get: { current.enabled }, set: { on in Task { await store.setSubscription(current, enabled: on) } }))
                    .disabled(store.importing)
                if let copy, !copy.sites.isEmpty {
                    TVSettingsToggle(title: L10n.text("Sources"),
                                     isOn: Binding(get: { current.sitesEnabled }, set: { store.setSubscriptionPart(current, sites: $0) }))
                        .disabled(store.importing || !current.enabled)
                }
                if let copy, !copy.lives.isEmpty {
                    TVSettingsToggle(title: L10n.text("Live Playlists"),
                                     isOn: Binding(get: { current.liveEnabled }, set: { store.setSubscriptionPart(current, live: $0) }))
                        .disabled(store.importing || !current.enabled)
                }
                TVSettingsField(title: L10n.text("Name"), text: Binding(get: { current.name }, set: { store.renameSubscription(current, to: $0) }))
                TVSettingsField(title: L10n.text("Note"), text: Binding(get: { current.note }, set: { store.noteSubscription(current, to: $0) }), prose: true)
                if let copy, let authMode = SubscriptionAuthMode.mode(for: copy.sites) {
                    TVSettingsRowLabel(title: L10n.text("Drive Authorization"), value: authMode.label)
                }
                if !ImportedFiles.isImported(current.address) {
                    // A mirror, or where the subscription moved (#982). The field hands over the text once, when its alert closes.
                    TVSettingsField(title: L10n.text("Subscription URL"), text: Binding(get: { current.address }, set: { typed in
                        changeError = nil
                        Task {
                            if let error = await store.changeSubscriptionAddress(current, to: typed) { changeError = error }
                            else if store.subscriptions.indices.contains(index) { address = store.subscriptions[index].address }
                        }
                    }))
                    .disabled(store.importing)
                }
                // Reload this list alone, keeping the others' copies (#2198).
                TVSettingsAction(title: L10n.text("Refresh"), busy: store.importing) { Task { await store.refreshSubscription(current) } }
                    .disabled(store.importing || !current.enabled)
            }
            // A live subscription's playlists open their channels from here too (#6580).
            if let lives = copy?.lives, !lives.isEmpty {
                TVSettingsSection(title: L10n.text("Live Playlists")) {
                    ForEach(lives) { source in
                        TVSettingsLink(title: source.name) { ChannelListView(source: source) }
                    }
                }
            }
            // Apple TV has no Arrange Subscriptions (drag) and no source chips, so the order is set here (#1184).
            if store.subscriptions.count > 1 {
                TVSettingsSection(title: L10n.text("Order")) {
                    if index > 1 { TVSettingsAction(title: L10n.text("Move to Top")) { store.moveSubscription(current, toTop: true) } }
                    if index > 0 { TVSettingsAction(title: L10n.text("Move Up")) { store.moveSubscription(current, by: -1) } }
                    if index < store.subscriptions.count - 1 { TVSettingsAction(title: L10n.text("Move Down")) { store.moveSubscription(current, by: 1) } }
                    if index < store.subscriptions.count - 2 { TVSettingsAction(title: L10n.text("Move to Bottom")) { store.moveSubscription(current, toTop: false) } }
                }
            }
            TVSettingsSection(title: L10n.text("Remove")) {
                TVSettingsAction(title: L10n.text("Remove"), destructive: true) { confirmsRemoval = true }
            }
        }
        .confirmationDialog(L10n.text("Remove"), isPresented: $confirmsRemoval) {
            Button(L10n.text("Remove"), role: .destructive) { store.removeSubscription(current); dismiss() }
        }
    }
}

/// Removing many subscriptions at once: tick them, or take all or the switched-off ones, then remove.
struct TVRemoveSubscriptionsPage: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<String> = []
    @State private var confirmsRemoval = false
    var body: some View {
        let extras = SubscriptionExtra.all(store)
        let keys = store.subscriptions.map(\.address) + extras.map(\.id)
        let count = keys.filter(selection.contains).count
        let all = !keys.isEmpty && count == keys.count
        let off = store.subscriptions.filter { !$0.enabled }.map(\.address) + extras.filter(\.isOff).map(\.id)
        TVSettingsSubpage(symbol: "trash", title: L10n.text("Remove Subscriptions")) {
            TVSettingsSection {
                TVSettingsAction(title: L10n.text(all ? "Deselect All" : "Select All")) { selection = all ? [] : Set(keys) }
                if !off.isEmpty { TVSettingsAction(title: L10n.text("Select Turned-Off Subscriptions")) { selection = Set(off) } }
            }
            TVSettingsSection(title: L10n.text("Subscriptions")) {
                ForEach(store.subscriptions) { entry in row(entry.address, title: entry.title, value: store.subscriptionValue(entry)) }
                // Source lists, LX Music sources and live plugins go with the subscriptions.
                ForEach(extras) { extra in row(extra.id, title: extra.title, value: extra.value) }
            }
            TVSettingsSection {
                TVSettingsAction(title: L10n.text("Remove %lld Subscriptions", count), destructive: true) { confirmsRemoval = true }
                    .disabled(count == 0 || store.importing)
            }
        }
        .confirmationDialog(L10n.text("Remove %lld Subscriptions", count), isPresented: $confirmsRemoval) {
            Button(L10n.text("Remove"), role: .destructive) { SubscriptionExtra.remove(selection, from: store); dismiss() }
        }
    }

    private func row(_ key: String, title: String, value: String) -> some View {
        let selected = selection.contains(key)
        return Button {
            if selected { selection.remove(key) } else { selection.insert(key) }
        } label: {
            TVSettingsRowLabel(title: title, value: value) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.system(size: 30))
            }
        }
        .glassRow()
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// Adding a subscription: the address, then add it or fill in the default one.
struct TVAddSubscriptionPage: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        @Bindable var store = store
        let empty = store.subscriptionAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        TVSettingsSubpage(symbol: "plus.rectangle.on.rectangle", title: L10n.text("Add Subscription")) {
            TVSettingsSection(title: L10n.text("Subscription"), footer: store.importError ?? store.notice) {
                TVSettingsField(title: L10n.text("Subscription URL (TVBox JSON, M3U or TXT)"), text: $store.subscriptionAddress)
                TVSettingsField(title: L10n.text("Name (optional)"), text: $store.subscriptionName)
                TVSettingsAction(title: store.importing ? L10n.text("Importing…") : L10n.text("Add Subscription"), busy: store.importing) {
                    Task {
                        let before = store.subscriptions.count
                        await store.importSubscription()
                        if store.importError == nil, store.subscriptions.count > before { dismiss() }
                    }
                }
                .disabled(store.importing || empty)
            }
            // Paste the address on a phone instead of typing it with the remote (#3719).
            TVSettingsSection(footer: L10n.text("Scan the code with your phone's camera, or open the address in a browser on a device on the same network.")) {
                TVSettingsLink(title: L10n.text("Add from Another Device")) { LANAddView() }
            }
        }
    }
}

/// Playing a media address directly.
private struct TVPlayURLPage: View {
    @Environment(Store.self) private var store
    @State private var address = ""
    var body: some View {
        TVSettingsSubpage(symbol: "play.rectangle", title: L10n.text("Play a URL")) {
            TVSettingsSection(title: L10n.text("Playback")) {
                TVSettingsField(title: L10n.text("HTTP / HTTPS media URL"), text: $address)
                TVSettingsAction(title: L10n.text("Open Player")) {
                    do { store.playing = Channel(name: L10n.text("URL Playback"), url: try WebAddress.resolve(address)) }
                    catch { store.error = error.localizedDescription }
                }
                .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}
#endif

// MARK: Contributors

/// The last 30 days' contributors that Settings lists, kept between launches and asked for at most every six hours.
@MainActor @Observable final class ContributorList {
    static let shared = ContributorList()
    /// At most this many rows; the list is ranked, so the rest have the fewest commits.
    static let shown = 20
    /// Rows shown on Apple TV before the reader asks for the rest.
    static let collapsed = 3
    private(set) var people: [Contributor]
    private var checking = false
    private let defaults: UserDefaults
    private static let interval: TimeInterval = 6 * 60 * 60
    private enum Keys { static let people = "contributors.people", checked = "contributors.checked" }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        people = defaults.data(forKey: Keys.people).flatMap { try? JSONDecoder().decode([Contributor].self, from: $0) } ?? []
    }

    /// A failed check keeps the last list and tries again the next time Settings opens.
    func check() async {
        guard !checking else { return }
        if let checked = defaults.object(forKey: Keys.checked) as? Date, Date().timeIntervalSince(checked) < Self.interval { return }
        checking = true
        defer { checking = false }
        // Its own task: Settings restarts its task when it unlocks, and that mustn't cancel the request halfway.
        let fetch = Task { try await Contributors.fetch() }
        do {
            people = try await fetch.value.contributors
            defaults.set(try? JSONEncoder().encode(people), forKey: Keys.people)
            defaults.set(Date(), forKey: Keys.checked)
        } catch {
            Diagnostics.shared.record(.warning, "contributors", "Contributor list check failed: \(error.localizedDescription)")
        }
    }

    static func commits(_ count: Int) -> String { count == 1 ? L10n.text("1 commit") : L10n.text("%lld commits", count) }
}

/// A contributor's GitHub picture in a circle, or their initial while it loads or when it can't.
private struct ContributorAvatar: View {
    let person: Contributor
    let size: CGFloat
    var body: some View {
        AsyncImage(url: person.avatar(points: Int(size.rounded(.up)))) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Text(person.login.prefix(1).uppercased()).font(.system(size: size * 0.45, weight: .semibold)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary)
        }
        .frame(width: size, height: size).clipShape(Circle())
        .accessibilityHidden(true)
    }
}

#if !os(tvOS)
/// The Contributors and Supporters grids (#5371): cards at least 96 pt wide, 12 pt apart, as many across as fit.
/// Collapsed, they show two full rows of however many fit, so no window width leaves one card alone on a row
/// (a Mac window fits five or six; a phone three).
enum AckGrid {
    static let minimum: CGFloat = 96, spacing: CGFloat = 12
    static let columns = [GridItem(.adaptive(minimum: minimum), spacing: spacing)]
    /// The columns an adaptive grid of this width lays out.
    static func across(_ width: CGFloat) -> Int { max(1, Int((width + spacing) / (minimum + spacing))) }
    static func preview(_ across: Int) -> Int { across * 2 }
}
#endif

#if os(tvOS)
/// Everyone with commits in the last 30 days, most first. Apple TV can't open their GitHub pages, so the rows only show them.
struct ContributorsSection: View {
    @State private var expanded = false
    private var list: ContributorList { .shared }
    var body: some View {
        if !list.people.isEmpty {
            TVSettingsSection(title: L10n.text("Contributors"), footer: L10n.text("Ranked by commits in the last 30 days.")) {
                ForEach(list.people.prefix(expanded ? ContributorList.shown : ContributorList.collapsed)) { person in
                    HStack(spacing: 18) {
                        ContributorAvatar(person: person, size: 52)
                        Text(person.login).font(.system(size: 29, weight: .medium)).lineLimit(1)
                        Spacer(minLength: 32)
                        Text(ContributorList.commits(person.commits)).font(.system(size: 27)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    // The insets of a `glassRow()`, so these line up with the rows that can be selected.
                    .padding(.horizontal, 28).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
                if list.people.count > ContributorList.collapsed {
                    TVSettingsAction(title: L10n.text(expanded ? "Show Less" : "Show All")) { withAnimation { expanded.toggle() } }
                }
            }
        }
    }
}
#else
/// Everyone with commits in the last 30 days, most first; a row opens the person's GitHub page.
struct ContributorsSection: View {
    @State private var expanded = false
    /// Cards across the grid at its current width (#5371).
    @State private var across = 3
    private var list: ContributorList { .shared }

    var body: some View {
        if !list.people.isEmpty {
            Section {
                SettingsCardContainer {
                    let visible = Array(
                        list.people.prefix(expanded ? ContributorList.shown : AckGrid.preview(across))
                    )
                    VStack(spacing: 0) {
                        LazyVGrid(
                            columns: AckGrid.columns,
                            spacing: 16
                        ) {
                            ForEach(visible) { person in
                                if let profile = person.profile {
                                    Link(destination: profile) {
                                        contributorCell(person)
                                    }
                                    .tint(.primary)
                                    .buttonStyle(.plain)
                                } else {
                                    contributorCell(person)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: Int.self) { AckGrid.across($0.size.width) } action: { across = $0 }
                        .padding(8)

                        if list.people.count > AckGrid.preview(across) {
                            Divider().padding(.horizontal, 16)
                            Button { expanded.toggle() } label: {
                                HStack {
                                    Text(L10n.text(expanded ? "Show Less" : "Show All")).foregroundStyle(.primary)
                                    Spacer(minLength: 8)
                                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                        .font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 13)
                                .contentShape(Rectangle())
                            }
                            .tint(.primary)
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } header: {
                Text(L10n.text("Contributors"))
            } footer: {
                Text(L10n.text("Ranked by commits in the last 30 days."))
            }
        }
    }

    private func contributorCell(_ person: Contributor) -> some View {
        VStack(spacing: 6) {
            ContributorAvatar(person: person, size: 48)
            Text(person.login).font(.caption).lineLimit(1)
            Text(ContributorList.commits(person.commits))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
#endif

// MARK: Supporters

/// The last people to buy Pro, newest first (the accounts server's /v1/supporters), kept between launches and asked
/// for at most once an hour.
@MainActor @Observable final class SupporterList {
    static let shared = SupporterList()
    /// At most this many rows; like Contributors, the rest fold behind a Show All row (#3241).
    static let shown = 20
    /// Rows shown on Apple TV before the reader asks for the rest.
    static let collapsed = 3
    private(set) var people: [Supporter]
    private var checking = false
    private let defaults: UserDefaults
    private static let interval: TimeInterval = 60 * 60
    private enum Keys { static let people = "supporters.people", checked = "supporters.checked" }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        people = defaults.data(forKey: Keys.people).flatMap { try? JSONDecoder().decode([Supporter].self, from: $0) } ?? []
    }

    /// A failed check keeps the last list and tries again the next time Settings opens.
    func check() async {
        guard !checking else { return }
        if let checked = defaults.object(forKey: Keys.checked) as? Date, Date().timeIntervalSince(checked) < Self.interval { return }
        checking = true
        defer { checking = false }
        // Its own task, as the contributors' check: Settings restarting its task mustn't cancel the request halfway.
        let fetch = Task { try await Supporters.fetch() }
        do {
            people = try await fetch.value.supporters
            defaults.set(try? JSONEncoder().encode(people), forKey: Keys.people)
            defaults.set(Date(), forKey: Keys.checked)
        } catch {
            Diagnostics.shared.record(.warning, "supporters", "Supporter list check failed: \(error.localizedDescription)")
        }
    }

    /// The viewer joined or left the list (Settings › Account): ask again next time.
    func forget() { defaults.removeObject(forKey: Keys.checked) }
}

/// A supporter's Telegram picture in a circle, or their initial without one.
private struct SupporterAvatar: View {
    let person: Supporter
    let size: CGFloat
    var body: some View {
        AsyncImage(url: person.avatar) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Text(person.name.prefix(1).uppercased()).font(.system(size: size * 0.45, weight: .semibold)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary)
        }
        .frame(width: size, height: size).clipShape(Circle())
        .accessibilityHidden(true)
    }
}

#if os(tvOS)
/// The last people to buy Pro, newest first; rows only show them, as Contributors' do.
struct SupportersSection: View {
    @State private var expanded = false
    private var list: SupporterList { .shared }
    var body: some View {
        if !list.people.isEmpty {
            TVSettingsSection(title: L10n.text("Supporters"), footer: L10n.text("The latest people to buy Yingxia Pro. Thank you for keeping it going.")) {
                ForEach(list.people.prefix(expanded ? SupporterList.shown : SupporterList.collapsed)) { person in
                    HStack(spacing: 18) {
                        SupporterAvatar(person: person, size: 52)
                        Text(person.name).font(.system(size: 29, weight: .medium)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    // The insets of a `glassRow()`, so these line up with the rows that can be selected.
                    .padding(.horizontal, 28).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
                if list.people.count > SupporterList.collapsed {
                    TVSettingsAction(title: L10n.text(expanded ? "Show Less" : "Show All")) { withAnimation { expanded.toggle() } }
                }
            }
        }
    }
}
#else
/// The last people to buy Pro, newest first. Names only: the user asked for no dates.
struct SupportersSection: View {
    @State private var expanded = false
    /// Cards across the grid at its current width (#5371).
    @State private var across = 3
    private var list: SupporterList { .shared }

    var body: some View {
        if !list.people.isEmpty {
            Section {
                SettingsCardContainer {
                    let visible = Array(
                        list.people.prefix(expanded ? SupporterList.shown : AckGrid.preview(across))
                    )
                    VStack(spacing: 0) {
                        LazyVGrid(
                            columns: AckGrid.columns,
                            spacing: 16
                        ) {
                            ForEach(visible) { person in
                                supporterCell(person)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: Int.self) { AckGrid.across($0.size.width) } action: { across = $0 }
                        .padding(8)

                        if list.people.count > AckGrid.preview(across) {
                            Divider().padding(.horizontal, 16)
                            Button { expanded.toggle() } label: {
                                HStack {
                                    Text(L10n.text(expanded ? "Show Less" : "Show All")).foregroundStyle(.primary)
                                    Spacer(minLength: 8)
                                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                        .font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 13)
                                .contentShape(Rectangle())
                            }
                            .tint(.primary)
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } header: {
                Text(L10n.text("Supporters"))
            } footer: {
                Text(L10n.text("The latest people to buy Yingxia Pro. Thank you for keeping it going."))
            }
        }
    }

    private func supporterCell(_ person: Supporter) -> some View {
        VStack(spacing: 6) {
            SupporterAvatar(person: person, size: 48)
            Text(person.name).font(.caption).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
#endif

#if os(macOS) || os(iOS)
/// The app's own language. macOS keeps it under System Settings › General › Language & Region › Applications, where
/// few look, and iOS shows it under Settings › Yingxia only once the device has a second preferred language (#3617);
/// Settings writes the same setting (AppleLanguages in the app's own defaults), so they agree.
///
/// Text is read in the language wanted at each lookup (`L10n.languagePreferences`), which the bundle's own preference
/// — fixed when the process started — could not do (#9171). `LanguageWatch` (App/LanguageWatch.swift) says when that
/// language changed, and the app's pages are built again in the new one, so no restart is needed.
enum AppLanguage {
    static let key = L10n.AppleLanguagesKey

    /// The languages the app is translated into (L10n.supportedLanguages), each named in itself.
    static let choices: [(code: String, name: String)] = [("en", "English"), ("zh-Hans", "简体中文"), ("zh-Hant", "繁體中文"), ("ja", "日本語"), ("ko", "한국어")]

    /// The language chosen for the app, or "" while it follows the system's. Read from the app's own saved values, not
    /// from the merged ones `UserDefaults.standard` answers with: those hold the system's languages too, and the row
    /// would then name one of them instead of System Language.
    static var chosen: String {
        guard let domain = Bundle.main.bundleIdentifier,
              let languages = UserDefaults.standard.persistentDomain(forName: domain)?[key] as? [String],
              let first = languages.first else { return "" }
        return L10n.resolvedLanguage(first)
    }

    /// Saves `code` ("" follows the system) and shows it at once, with no restart (#9171).
    @MainActor static func choose(_ code: String) {
        if code.isEmpty { UserDefaults.standard.removeObject(forKey: key) } else { UserDefaults.standard.set([code], forKey: key) }
        LanguageWatch.shared.read()
    }

    #if os(macOS)
    /// Quits, and opens the app again once this copy has gone, so the two never run at once.
    @MainActor static func relaunch() {
        let reopen = Process()
        reopen.executableURL = URL(fileURLWithPath: "/bin/sh")
        reopen.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$0\"",
                            Bundle.main.bundlePath, String(ProcessInfo.processInfo.processIdentifier)]
        try? reopen.run()
        NSApp.terminate(nil)
    }
    #endif
}
#endif

// MARK: Profiles (#1456)

/// Settings › Profiles: one library per person on a shared device. Choosing a profile opens it at once, on Watch Now;
/// its menu (a long press, or a right click on the Mac) renames or deletes it.
struct ProfilesView: View {
    @Environment(Store.self) private var store
    @State private var profiles = Profiles.shared
    /// Profile Lock (#3000): a locked profile asks for the app passcode, Face ID or Touch ID before it opens.
    @State private var lock = AppLock.shared
    @State private var adding = false
    @State private var renaming: Profile?
    @State private var removing: Profile?
    @State private var name = ""
    @State private var copiedHidden: Int?

    var body: some View {
        SettingsPage(title: L10n.text("Profiles"), symbol: "person.2", glassCards: true) {
            SettingsGroup(footer: L10n.text("Each profile has its own subscriptions, favorites, Continue Watching, followed shows and search history. Only the main profile syncs with iCloud; downloads, accounts and settings are shared.") + "\n\n" + lockNote) {
                // Switching waits for the subscriptions to finish loading or refreshing; without a word
                // here the rows just look enabled and do nothing (#5288).
                if store.importing {
                    HStack(spacing: 12) {
                        ProgressView().appControlSize(.small)
                        Text(L10n.text("Subscriptions are refreshing — profile switching will be available when it finishes."))
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                ForEach(profiles.all) { profile in
                    row(profile)
                        .contextMenu {
                            Button { name = profile.name; renaming = profile } label: { Label(L10n.text("Rename Profile"), menuIcon: "pencil") }
                            Button { Task { await duplicate(profile) } } label: { Label(L10n.text("Duplicate Profile"), menuIcon: "doc.on.doc") }
                                .disabled(!store.switchesProfiles)
                            if lock.settings.isLocked(profile) {
                                Button { Task { await setLocked(false, profile) } } label: { Label(L10n.text("Remove Profile Lock"), systemImage: "lock.open") }
                            } else {
                                Button { Task { await setLocked(true, profile) } } label: { Label(L10n.text("Lock This Profile"), systemImage: "lock") }
                            }
                            if !profile.isMain {
                                Button(role: .destructive) { Task { await askToRemove(profile) } } label: { Label(L10n.text("Delete Profile"), menuIcon: "trash") }
                                    .disabled(profile.id == store.profile.id)
                            }
                        }
                }
            }
            SettingsGroup {
                SettingsActionRow(symbol: "person.crop.circle.badge.plus", tint: .teal, title: L10n.text("Add Profile")) { name = ""; adding = true }
            }
            // The main profile's hidden sources, copied to the others so they need not re-check
            // every source (#5614). A merge: what another profile hid itself stays hidden.
            if store.profile.isMain, profiles.all.count > 1, !store.hiddenSources.isEmpty {
                SettingsGroup(footer: copiedHidden.map { L10n.text("Copied %lld hidden sources to the other profiles.", $0) }) {
                    SettingsActionRow(symbol: "eye.slash", tint: .indigo,
                                      title: L10n.text("Copy Hidden Sources to Other Profiles")) {
                        let keys = store.hiddenSources.savedKeys
                        for profile in profiles.all where !profile.isMain {
                            HiddenSources.mergeSavedKeys(keys, into: profiles.defaults(for: profile))
                        }
                        copiedHidden = keys.count
                    }
                    .accessibilityIdentifier("profiles.copyHiddenSources")
                }
            }
        }
        .alert(L10n.text("Add Profile"), isPresented: $adding) {
            TextField(L10n.text("Name"), text: $name)
                .onChange(of: name) { _, newValue in
                    if newValue.count > Profiles.maxNameLength { name = String(newValue.prefix(Profiles.maxNameLength)) }
                }
            Button(L10n.text("Cancel"), role: .cancel) {}
            Button(L10n.text("Add")) { profiles.add(named: name) }
        }
        .alert(L10n.text("Rename Profile"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(L10n.text("Name"), text: $name)
                .onChange(of: name) { _, newValue in
                    if newValue.count > Profiles.maxNameLength { name = String(newValue.prefix(Profiles.maxNameLength)) }
                }
            Button(L10n.text("Cancel"), role: .cancel) {}
            Button(L10n.text("Save")) { if let renaming { profiles.rename(renaming, to: name); store.profileRenamed() } }
        }
        .alert(L10n.text("Delete “%@”?", removing?.title ?? ""), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button(L10n.text("Cancel"), role: .cancel) {}
            Button(L10n.text("Delete Profile"), role: .destructive) {
                if let removing { profiles.remove(removing); lock.settings.setLocked(false, profile: removing); store.profileRemoved() }
            }
        } message: {
            Text(L10n.text("Its subscriptions, favorites, Continue Watching and search history are deleted from this device."))
        }
    }

    /// How to lock a profile: from its menu, as for renaming.
    private var lockNote: String {
        #if os(tvOS)
        L10n.text("To lock a profile with the app passcode, press and hold it and choose Lock This Profile.")
        #elseif os(macOS)
        L10n.text("To lock a profile with the app passcode, Control-click it and choose Lock This Profile.")
        #else
        L10n.text("To lock a profile with the app passcode, touch and hold it and choose Lock This Profile.")
        #endif
    }

    /// Locking needs a passcode (set here the first time); unlocking needs the passcode, Face ID or Touch ID.
    private func setLocked(_ locked: Bool, _ profile: Profile) async {
        if locked, !lock.settings.hasPasscode {
            guard await lock.createPasscode() else { return }
        }
        if !locked {
            guard await lock.confirmOwner(L10n.text("Remove Profile Lock")) else { return }
        }
        lock.settings.setLocked(locked, profile: profile)
    }

    /// A locked profile is only copied by its owner, and its copy is locked too: it holds the same library.
    private func duplicate(_ profile: Profile) async {
        let locked = lock.settings.isLocked(profile)
        if locked {
            guard await lock.confirmOwner(L10n.text("Duplicate Profile")) else { return }
        }
        guard let copy = await store.duplicateProfile(profile) else { return }
        if locked { lock.settings.setLocked(true, profile: copy) }
    }

    /// A locked profile is only deleted by its owner.
    private func askToRemove(_ profile: Profile) async {
        if lock.settings.isLocked(profile) {
            guard await lock.confirmOwner(L10n.text("Delete Profile")) else { return }
        }
        removing = profile
    }

    /// Selecting a row opens that profile (a locked one asks first); the open one has the checkmark.
    private func row(_ profile: Profile) -> some View {
        let open = profile.id == store.profile.id
        let locked = lock.settings.isLocked(profile)
        return Button { Task { await lock.open(profile, in: store) } } label: {
            #if os(tvOS)
            TVSettingsRowLabel(title: profile.title) {
                if locked { Image(systemName: "lock.fill").font(.system(size: 24)).foregroundStyle(.secondary) }
                Image(systemName: "checkmark").font(.system(size: 26, weight: .semibold)).opacity(open ? 1 : 0)
            }
            #else
            LabeledContent {
                if locked { Image(systemName: "lock.fill").imageScale(.small).foregroundStyle(.secondary).accessibilityLabel(L10n.text("Locked")) }
                if open { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(systemAccent) }
            } label: {
                FormLabel(symbol: profile.isMain ? "person.crop.circle.fill" : "person.crop.circle", tint: profile.isMain ? .blue : .teal, title: profile.title)
            }
            #endif
        }
        #if os(tvOS)
        .glassRow()
        #else
        .formRowButton()
        #endif
        .disabled(!open && !store.switchesProfiles)
        .accessibilityAddTraits(open ? .isSelected : [])
    }
}

#if !os(tvOS)
/// Settings › Watch Now: New Episode Alerts (#3875), the switch also in the Following Calendar's menu. What's New
/// sent people to Settings for it, and it wasn't there.
struct FollowAlertsSettingsGroup: View {
    @AppStorage(FollowNotifications.alertsEnabledKey) private var alerts = true
    @AppStorage(ShelfNotifications.alertsEnabledKey) private var chapterAlerts = false
    var body: some View {
        SettingsGroup(title: L10n.text("Following"),
                      footer: L10n.text("Get a notification when a series you follow airs new episodes, or a film you favorited before it opened comes to theaters. The Following Calendar's menu has the same switch.")) {
            Toggle(isOn: $alerts) {
                FormLabel(symbol: "bell.badge.fill", tint: .red, title: L10n.text("New Episode Alerts"))
            }
            .settingsSwitch()
            .onChange(of: alerts) { _, on in if on { FollowNotifications.requestAuthorizationIfNeeded() } }
            .accessibilityIdentifier("settings.followAlerts")
            .settingsAnchor(.followAlerts)
            Toggle(isOn: $chapterAlerts) {
                FormLabel(symbol: "book.fill", tint: .orange, title: L10n.text("New Chapter Alerts"),
                          subtitle: L10n.text("When a book on your Bookshelf or a favorite comic gets new chapters."))
            }
            .settingsSwitch()
            .onChange(of: chapterAlerts) { _, on in ShelfNotifications.changed(on) }
            .accessibilityIdentifier("settings.chapterAlerts")
        }
    }
}
#endif

// MARK: iCloud Sync section

/// The iCloud switch with Sync Now under it, alike on every platform: when this device last synced, a spinner while
/// Sync Now runs, how much of iCloud's 1 MB the app uses, iCloud refusing, and imported files that don't go.
struct ICloudSyncSection: View {
    @Environment(Store.self) private var store
    @StoredSetting(CloudSync.enabledKey) private var syncsWithICloud = true
    /// Whether the switch is Settings search's iCloud target here (not on iPhone, where the dashboard tile is).
    var anchored = false
    @State private var used: Int?
    @State private var unsynced: [String] = []

    var body: some View {
        SettingsGroup(footer: footer) {
            #if os(tvOS)
            switchRow
            #else
            if anchored { switchRow.settingsAnchor(.iCloudSync) } else { switchRow }
            #endif
            if syncsWithICloud, let sync = store.cloudSync {
                syncNowRow(sync.status)
            }
        }
        // Measured when shown, after each Sync Now and when the list changes, never on every redraw.
        .task(id: "\(syncsWithICloud) \(store.cloudSync?.status.syncing == true) \(store.subscriptions.count)") { measure() }
    }

    @ViewBuilder private var switchRow: some View {
        #if os(tvOS)
        TVSettingsToggle(title: L10n.text("iCloud Sync"), isOn: $syncsWithICloud)
            .onChange(of: syncsWithICloud) { _, on in store.cloudSync?.setEnabled(on) }
        #else
        Toggle(isOn: $syncsWithICloud) {
            FormLabel(symbol: "icloud.fill", tint: .blue, title: L10n.text("iCloud Sync"))
        }
        .settingsSwitch()
        .onChange(of: syncsWithICloud) { _, on in store.cloudSync?.setEnabled(on) }
        .accessibilityIdentifier("settings.iCloudSwitch")
        #endif
    }

    @ViewBuilder private func syncNowRow(_ status: CloudSyncStatus) -> some View {
        #if os(tvOS)
        TVSettingsAction(title: L10n.text("Sync Now"), value: value(status), busy: status.syncing) { syncNow() }
            .disabled(status.syncing)
            .accessibilityIdentifier("settings.iCloudSyncNow")
        #else
        Button { syncNow() } label: {
            BackupActionLabel(symbol: "arrow.triangle.2.circlepath", tint: .blue, title: L10n.text("Sync Now"),
                              value: value(status), busy: status.syncing)
        }
        .formRowButton().tint(.primary).disabled(status.syncing)
        .accessibilityIdentifier("settings.iCloudSyncNow")
        #endif
    }

    private func value(_ status: CloudSyncStatus) -> String? {
        status.syncing ? L10n.text("Syncing…") : status.lastSync.map(BackupNote.when)
    }

    private func syncNow() {
        Task { await store.cloudSync?.syncNow() }
    }

    private func measure() {
        guard syncsWithICloud, let sync = store.cloudSync else { used = nil; unsynced = []; return }
        used = sync.usedBytes
        unsynced = ImportedFiles.unsyncedNames(for: store.subscriptions.map(\.address), budget: store.importedFilesSyncBudget)
    }

    private var footer: String {
        #if os(tvOS)
        var lines = [L10n.text("Keeps favorites, Continue Watching, subscriptions, the sources you pinned, hid or ordered, your music, comic, book and live sources, bookshelf and reading places, and your sign-ins the same on devices signed in to the same iCloud account. Sign-ins go through iCloud Keychain, end-to-end encrypted. Downloads stay on each device.")]
        #else
        var lines = [SettingsNote.iCloud]
        #endif
        // What this device has, to compare with the same page on another device (#11530): the same
        // account showed 278 sources on a phone and 283 on a Mac, with nothing saying why. The source
        // count is the library's own (browsable, hidden left out), so the two pages count alike.
        let on = store.subscriptions.filter(\.enabled)
        let sources = store.subscription.map { store.orderedSites($0).count } ?? 0
        lines.append(L10n.text("This device: %lld subscriptions (%lld on) · %lld sources · %lld live playlists. If another device shows different numbers, a subscription there is off, hasn't loaded, or hasn't synced yet.",
                               store.subscriptions.count, on.count, sources, store.allLiveSources.count))
        let notLoaded = on.filter { store.documents[$0.address] == nil }
        if !notLoaded.isEmpty {
            lines.append(L10n.text("Subscriptions that haven't loaded on this device, so their sources are missing here: %@.",
                                   notLoaded.map(\.title).joined(separator: ", ")))
        }
        if syncsWithICloud, let status = store.cloudSync?.status {
            if status.unavailable {
                lines.append(L10n.text("iCloud isn't available on this device. Sign in to iCloud in the system settings, then try Sync Now again."))
            } else if status.full {
                lines.append(L10n.text("The app's room in iCloud is full, so some changes can't sync. Imported files now take less of it."))
            }
            if let used {
                let formatter = ByteCountFormatter()
                formatter.countStyle = .memory
                formatter.allowsNonnumericFormatting = false  // "0 KB", not "Zero KB"
                let size = { (bytes: Int) in formatter.string(fromByteCount: Int64(bytes)) }
                lines.append(L10n.text("Using %@ of %@ in iCloud.", size(used), size(CloudSync.storeLimit)))
            }
            if !unsynced.isEmpty {
                lines.append(L10n.text("Not synced through iCloud (too large for the room left, or not a text file): %@. On your other devices, add these by web address instead.",
                                       unsynced.joined(separator: ", ")))
            }
        }
        return lines.joined(separator: "\n\n")
    }
}

// Outside the file's iOS and Mac sections: Apple TV's settings open it too.
/// Settings › Appearance & Tab Bar › Media Badges: the master switch, and which kinds of badge show under it.
/// Every kind is on until the viewer turns it off, so a kind added later arrives on, as with Rating Sources.
struct MediaBadgesView: View {
    @AppStorage(MediaBadgeSetting.key) private var showsMediaBadges = true
    @StoredSetting(MediaBadgeSetting.hiddenKey) private var hiddenKinds = ""

    private func shows(_ kind: MediaBadge.Kind) -> Binding<Bool> {
        Binding(get: { !MediaBadgeSetting.hidden(hiddenKinds).contains(kind) }, set: { on in
            var hidden = MediaBadgeSetting.hidden(hiddenKinds)
            if on { hidden.remove(kind) } else { hidden.insert(kind) }
            hiddenKinds = MediaBadgeSetting.text(hidden)
        })
    }

    private static func symbol(_ kind: MediaBadge.Kind) -> String {
        switch kind {
        case .resolution: "4k.tv.fill"
        case .dynamicRange: "sun.max.fill"
        case .audio: "speaker.wave.2.fill"
        case .frameRate: "gauge.with.dots.needle.67percent"
        case .source: "film.stack"
        case .codec: "film.fill"
        }
    }

    private static func tint(_ kind: MediaBadge.Kind) -> Color {
        switch kind {
        case .resolution: .orange
        case .dynamicRange: .yellow
        case .audio: .purple
        case .frameRate: .teal
        case .source: .indigo
        case .codec: .blue
        }
    }

    var body: some View {
        #if os(tvOS)
        TVSettingsSubpage(symbol: "4k.tv.fill", title: L10n.text("Media Badges")) {
            TVSettingsSection(footer: MediaBadgeSetting.note) {
                TVSettingsToggle(title: L10n.text("Media Badges"), isOn: $showsMediaBadges)
                    .accessibilityIdentifier("settings.mediaBadges.master")
            }
            TVSettingsSection(title: L10n.text("Badge Kinds"),
                              footer: L10n.text("Turn off a kind to hide those badges everywhere; the rest stay as they are.")) {
                ForEach(MediaBadge.Kind.allCases) { kind in
                    TVSettingsToggle(title: kind.title, detail: kind.sample, isOn: shows(kind))
                        .disabled(!showsMediaBadges)
                        .accessibilityIdentifier("settings.mediaBadges." + kind.rawValue)
                }
            }
        }
        #else
        SettingsPage(title: L10n.text("Media Badges"), symbol: "4k.tv.fill", glassCards: true) {
            SettingsGroup(footer: MediaBadgeSetting.note) {
                Toggle(isOn: $showsMediaBadges) {
                    FormLabel(symbol: "4k.tv.fill", tint: .orange, title: L10n.text("Media Badges"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("settings.mediaBadges.master")
            }
            SettingsGroup(title: L10n.text("Badge Kinds"),
                          footer: L10n.text("Turn off a kind to hide those badges everywhere; the rest stay as they are.")) {
                ForEach(MediaBadge.Kind.allCases) { kind in
                    Toggle(isOn: shows(kind)) {
                        FormLabel(symbol: Self.symbol(kind), tint: Self.tint(kind), title: kind.title, subtitle: kind.sample)
                    }
                    .settingsSwitch()
                    .disabled(!showsMediaBadges)
                    .accessibilityIdentifier("settings.mediaBadges." + kind.rawValue)
                }
            }
        }
        #endif
    }
}

/// The second launch-page choice applies only to Watch Now's recommendations, not the section or its navigation.
private struct LaunchRecommendationSetting: View {
    @Environment(Store.self) private var store
    var body: some View {
        if store.openingSection == .home, store.subscription != nil || store.launchRecommendationSourceID != nil {
            let value = store.launchRecommendationSite?.name ?? L10n.text(store.launchRecommendationSourceID == nil ? "Default" : "Unavailable")
            let owner = store.importOrigin
            #if os(tvOS)
            TVSettingsLink(title: L10n.text("Recommendation Source"), value: value) { LaunchRecommendationSettingsView(owner: owner) }
                .accessibilityIdentifier("settings.launchRecommendation")
            #else
            FormLink(symbol: "square.grid.2x2.fill", tint: .indigo, title: L10n.text("Recommendation Source"), value: value) {
                LaunchRecommendationSettingsView(owner: owner)
            }
            .accessibilityIdentifier("settings.launchRecommendation")
            #endif
        }
    }
}

private struct LaunchRecommendationSettingsView: View {
    @Environment(Store.self) private var store
    let owner: SubscriptionImportCheck.Origin
    var body: some View {
        SettingsPage(title: L10n.text("Recommendation Source"), symbol: "square.grid.2x2.fill", glassCards: true) {
            if owner == store.importOrigin {
                SettingsGroup {
                    #if os(tvOS)
                    TVSettingsAction(title: L10n.text("Default"), value: store.launchRecommendationSourceID == nil ? "✓" : nil) {
                        if owner == store.importOrigin { store.launchRecommendationSourceID = nil }
                    }
                    .accessibilityIdentifier("settings.launchRecommendation.default")
                    .accessibilityAddTraits(store.launchRecommendationSourceID == nil ? .isSelected : [])
                    #else
                    Button { if owner == store.importOrigin { store.launchRecommendationSourceID = nil } } label: {
                        HStack {
                            FormLabel(symbol: "house.fill", tint: .gray, title: L10n.text("Default"))
                            Spacer()
                            if store.launchRecommendationSourceID == nil { Image(systemName: "checkmark").foregroundStyle(Brand.accent) }
                        }
                    }
                    .formRowButton()
                    .accessibilityIdentifier("settings.launchRecommendation.default")
                    .accessibilityAddTraits(store.launchRecommendationSourceID == nil ? .isSelected : [])
                    #endif
                    let choices = store.launchRecommendationChoices
                    if let config = store.subscription, !choices.isEmpty {
                        let value = store.launchRecommendationSite?.name ?? L10n.text(store.launchRecommendationSourceID == nil ? "Default" : "Unavailable")
                        SettingsLinkRow(symbol: "square.grid.2x2.fill", tint: .indigo, title: L10n.text("Change Source"), subtitle: value) {
                            // Use the grouped, searchable recommendation picker rather than a huge flat menu. The
                            // callback validates the chosen source again in the same profile opening.
                            SitesView(pick: { store.chooseLaunchRecommendation($0, origin: config.origin, owner: owner) },
                                      pickable: choices, picked: store.launchRecommendationSite?.key)
                        }
                        .accessibilityIdentifier("settings.launchRecommendation.choose")
                    }
                }
            }
        }
    }
}

extension SubscriptionAuthMode {
    var label: String {
        switch self {
        case .unified: L10n.text("Unified Cloud Drive Auth")
        case .configCenter: L10n.text("Source Config Center")
        case .mixed: L10n.text("Unified Auth & Config Center")
        }
    }
}

#if !os(tvOS)
/// Settings › Playback › Preferred Cloud Line (#11039): lets the viewer arrange cloud drives in priority order.
private struct PreferredCloudLineRow: View {
    @StoredSetting(PreferredCloudLine.key) private var preferredCloudLine = PreferredCloudLine.standard.rawValue
    @StoredSetting(PreferredCloudLine.orderKey) private var preferredCloudOrder = ""
    @State private var open = false

    private var order: [PreferredCloudLine] {
        PreferredCloudLine.effectiveOrder(primary: PreferredCloudLine(rawValue: preferredCloudLine) ?? .standard,
                                          rawOrder: preferredCloudOrder)
    }

    var body: some View {
        Button { open = true } label: {
            HStack {
                FormLabel(symbol: "cloud.fill", tint: .blue, title: L10n.text("Preferred Cloud Line"), subtitle: PreferredCloudLine.note)
                Spacer(minLength: 12)
                Text(PreferredCloudLine.summary(for: order))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $open) { PreferredCloudLineSheet() }
    }
}

private struct PreferredCloudLineSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StoredSetting(PreferredCloudLine.key) private var preferredCloudLine = PreferredCloudLine.standard.rawValue
    @StoredSetting(PreferredCloudLine.orderKey) private var preferredCloudOrder = ""

    private var order: [PreferredCloudLine] {
        PreferredCloudLine.effectiveOrder(primary: PreferredCloudLine(rawValue: preferredCloudLine) ?? .standard,
                                          rawOrder: preferredCloudOrder)
    }

    private func save(_ drives: [PreferredCloudLine]) {
        preferredCloudOrder = PreferredCloudLine.encodeOrder(drives)
        preferredCloudLine = (drives.first ?? .automatic).rawValue
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle(L10n.text("Automatic"), isOn: Binding(
                        get: { order.isEmpty },
                        set: { if $0 { save([]) } else if let first = PreferredCloudLine.drives.first { save([first]) } }
                    ))
                } footer: {
                    Text(L10n.text("Choose drives in priority order. Lines from earlier drives appear first and are preferred on new videos."))
                }
                CloudLineOrderSections(order: order, save: save)
            }
            .navigationTitle(L10n.text("Preferred Cloud Line"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done")) { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }
}
#else
/// Apple TV's Preferred Cloud Line (#11335): the phone's drive order (#11039), arranged as a source's own
/// Cloud Drive Lines are here — select a drive to put it first, Automatic clears the order.
private struct TVPreferredCloudLinePage: View {
    @StoredSetting(PreferredCloudLine.key) private var preferredCloudLine = PreferredCloudLine.standard.rawValue
    @StoredSetting(PreferredCloudLine.orderKey) private var preferredCloudOrder = ""

    private var order: [PreferredCloudLine] {
        PreferredCloudLine.effectiveOrder(primary: PreferredCloudLine(rawValue: preferredCloudLine) ?? .standard,
                                          rawOrder: preferredCloudOrder)
    }

    private func save(_ drives: [PreferredCloudLine]) {
        preferredCloudOrder = PreferredCloudLine.encodeOrder(drives)
        preferredCloudLine = (drives.first ?? .automatic).rawValue
    }

    var body: some View {
        TVSettingsListPage(symbol: "cloud", title: L10n.text("Preferred Cloud Line"), subtitle: PreferredCloudLine.note) {
            TVSettingsSection(footer: L10n.text("Choose drives in priority order. Lines from earlier drives appear first and are preferred on new videos.")) {
                TVSettingsAction(title: L10n.text("Automatic"), value: order.isEmpty ? L10n.text("On") : nil) { save([]) }
                    .accessibilityIdentifier("settings.preferredCloudLine.automatic")
            }
            TVSettingsSection(title: L10n.text("Priority Order"), footer: L10n.text("Select a drive to put it first.")) {
                ForEach(order + PreferredCloudLine.drives.filter { !order.contains($0) }, id: \.self) { drive in
                    let place = order.firstIndex(of: drive)
                    TVSettingsAction(title: drive.title, value: place.map { String($0 + 1) }) {
                        save([drive] + order.filter { $0 != drive })
                    }
                    .accessibilityIdentifier("settings.preferredCloudLine." + drive.rawValue)
                }
            }
        }
        .screenBackdrop()
    }
}
#endif
