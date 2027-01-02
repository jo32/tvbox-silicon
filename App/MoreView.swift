#if os(iOS)
import SwiftUI
import TVCore
import UIKit

/// The phone's tab bar: up to four sections in the user's order, then More with the rest.
/// Stored as "bar|more", each half a comma-separated list of `AppSection` raw values.
struct PhoneTabs: Equatable {
    static let storageKey = "phoneTabOrder"
    /// Off: the bar along the bottom shows only the icons.
    static let labelsKey = "phoneTabLabels"
    /// Whether the tab bar shrinks to the current tab while scrolling down (iOS 26). On unless switched off (#1098).
    static let collapsesKey = "phoneTabBarCollapses"
    /// iPad (iOS 18+): whether the viewer last left the adaptable tab view as the top bar rather than the sidebar, so the
    /// next launch opens the same way (#4117). Recorded by RootView whenever the app leaves the foreground.
    static let ipadTopBarKey = "ipadStartsInTopBar"
    static let barSlots = 4
    /// iPhone Duo's inner display (regular both ways): its side tab bar has room for seven before More.
    static let wideBarSlots = 7
    /// Whether this screen uses the phone's tab bar (and so More and the tab bar editor). Every iPhone screen
    /// does, not only compact ones: iPhone Duo's inner display is regular both ways, and there the full set of
    /// sections overflowed the side tab bar into the system's own More list, without the editor. iPads on iOS 17
    /// use it too. Their classic tab bar shows seven tabs and moves the rest into UIKit's More list, which wraps
    /// each tab's NavigationStack in its own navigation controller: opening a section there and then another tab
    /// crashed with "Layout requested for visible navigation bar ... nest wrapped navigation controllers" (#301).
    /// Seven sections and the app's own More fit that bar without the system list.
    @MainActor static func inUse(horizontal: UserInterfaceSizeClass?) -> Bool {
        if #unavailable(iOS 18) { return true }
        return horizontal == .compact || UIDevice.current.userInterfaceIdiom == .phone
    }
    /// The bar's places on a screen with these size classes.
    static func slots(horizontal: UserInterfaceSizeClass?, vertical: UserInterfaceSizeClass?) -> Int {
        horizontal == .regular && vertical == .regular ? wideBarSlots : barSlots
    }
    static let standard = PhoneTabs(bar: [.home, .discover, .live, .search], more: [.music, .manga, .novels, .rss, .sites, .files, .history, .favorites, .downloads, .incognito, .messages, .settings, .podcasts, .audiobooks, .radio])
    /// The iPad sidebar's order until the viewer arranges it, without the sections only the phone lists (`phoneOnly`).
    static let sidebarStandard: [AppSection] = [.home, .discover, .live, .music, .manga, .novels, .search, .sites, .files, .history, .favorites, .downloads, .incognito, .settings]
    /// Pages the phone lists in More, or its tab bar, that the iPad's sidebar leaves out: Podcasts, Audiobooks and Radio are
    /// in Music's library there, as on the Mac and Apple TV, and RSS is on the Sources page there (#11196).
    static let phoneOnly: Set<AppSection> = [.messages, .podcasts, .audiobooks, .radio, .rss]
    var bar: [AppSection]
    var more: [AppSection]
    /// The editor saved a bar with fewer sections than its screen had places for, so it keeps that many (#3488):
    /// on an iPad on iOS 17 (seven places) a bar cut to four, five or six was filled back up to seven on Done.
    /// Stored as a closing "More" in the bar's half, which `init(stored:)` of earlier versions skips.
    var trimmed = false

    init(bar: [AppSection], more: [AppSection], trimmed: Bool = false) { self.bar = bar; self.more = more; self.trimmed = trimmed }

    /// One list, as the iPad's sidebar has it: the bar takes as many as it can hold and More the rest, so a narrow
    /// Split View window's tab bar keeps the same order.
    init(order: [AppSection]) { self.init(bar: Array(order.prefix(Self.wideBarSlots)), more: Array(order.dropFirst(Self.wideBarSlots))) }

    /// The sections of the iPad's sidebar (iOS 18 and later, full width), in the tab bar editor's order (#427).
    static func sidebar(stored: String, hiding hidden: [AppSection] = []) -> [AppSection] {
        let order = stored.isEmpty ? sidebarStandard : { let tabs = PhoneTabs(stored: stored); return tabs.bar + tabs.more }()
        return order.filter { !phoneOnly.contains($0) && !hidden.contains($0) }
    }

    init(stored: String) {
        let halves = stored.split(separator: "|", omittingEmptySubsequences: false).map {
            $0.split(separator: ",").compactMap { AppSection(rawValue: String($0)) }.filter { $0 != .more && !AppSection.activities.contains($0) }
        }
        guard halves.count == 2, !halves[0].isEmpty else { self = .standard; return }
        let trimmed = stored.split(separator: "|").first?.split(separator: ",").last.map(String.init) == AppSection.more.rawValue
        var bar: [AppSection] = [], more: [AppSection] = []
        for section in halves[0] where !bar.contains(section) && bar.count < Self.wideBarSlots { bar.append(section) }
        // Add Discover once to an existing installation's visible tabs. Preserve their relative
        // order; arranged(slots:) carries the last tab into More when the bar is full. Not in a trimmed bar: the
        // editor that saves one knows Discover, and leaves it out only when it is hidden. Added back, it gave the
        // bar a place more than the viewer left it, which More's first section then took (#11910).
        if !trimmed, !(halves[0] + halves[1]).contains(.discover) { bar.insert(.discover, at: min(1, bar.count)) }
        // Overflow, then sections a newer version added, land in More.
        for section in halves[0] + halves[1] + Self.standard.more + Self.standard.bar where !bar.contains(section) && !more.contains(section) {
            more.append(section)
        }
        self.init(bar: bar, more: more, trimmed: trimmed)
    }

    var stored: String {
        // The website's tabs come and go: `Festivals` keeps where they were dragged.
        let lists = [bar + (trimmed ? [.more] : []), more].map { $0.filter { !AppSection.activities.contains($0) } }
        return lists.map { $0.map(\.rawValue).joined(separator: ",") }.joined(separator: "|")
    }

    /// For a bar with `slots` places and without the sections `hidden`: the sections keep their order, the bar
    /// takes the first and More the rest. A bar the viewer trimmed below four in the editor keeps that many
    /// places (#449; a hidden one is still refilled from More), and so does one trimmed on a wider bar (#3488).
    /// A full bar fills every place: opening iPhone Duo moves the top of More into its wider side bar, and closing
    /// it moves them back.
    func arranged(slots: Int, hiding hidden: [AppSection] = []) -> PhoneTabs {
        let all = (bar + more).filter { !hidden.contains($0) }
        let places = bar.count < Self.barSlots || trimmed ? min(bar.count, slots) : slots
        return PhoneTabs(bar: Array(all.prefix(places)), more: Array(all.dropFirst(places)))
    }
}

extension AppSection {
    /// Decoration only: the colour of the section's icon tile.
    var glyphTint: Color {
        switch self {
        case .home: Brand.cyan
        case .discover: Color(red: 0.43, green: 0.48, blue: 1.0)
        case .live: Color(red: 1.0, green: 0.45, blue: 0.32)
        case .music, .nowPlaying: Color(red: 1.0, green: 0.34, blue: 0.56)
        case .manga: Color(red: 1.0, green: 0.58, blue: 0.0)
        case .novels: Color(red: 0.20, green: 0.70, blue: 0.48)
        case .rss: Color(red: 0.95, green: 0.45, blue: 0.10)
        case .search: Color(red: 0.36, green: 0.60, blue: 1.0)
        case .sites: Color(red: 0.60, green: 0.46, blue: 1.0)
        case .history: Brand.amber
        case .favorites: Brand.rose
        case .downloads: Brand.teal
        case .messages: Color(red: 1.0, green: 0.60, blue: 0.20)
        case .podcasts: .red
        case .audiobooks: .purple
        case .radio: .orange
        case .files: Color(red: 0.25, green: 0.62, blue: 0.98)
        case .settings, .more: Color(white: 0.56)
        case .incognito: Color(red: 0.42, green: 0.40, blue: 0.62)
        case .festival: Color(red: 0.90, green: 0.22, blue: 0.27)
        case .activity1, .activity2, .activity3: activityLook.tint
        }
    }
}

extension AppSection {
    /// The section's Kubai artwork on its More tile (Assets.xcassets/Kubai), in its `glyphTint`.
    var kubai: String {
        switch self {
        case .home: "k-play-cyan"
        case .discover: "k-compass-violet"
        case .live: "k-radio-tower-coral"
        case .music, .nowPlaying: "k-music-pink"
        case .manga: "k-book-open-orange"
        case .novels: "k-book-green"
        case .rss: "k-rss-orange"
        case .search: "k-search-blue"
        case .sites: "k-grid-violet"
        case .history: "k-history-amber"
        case .favorites: "k-heart-rose"
        case .downloads: "k-download-teal"
        case .messages: "k-megaphone-orange"
        case .podcasts: "k-radio-tower-red"
        case .audiobooks: "k-headphones-purple"
        case .radio: "k-radio-tower-pink"
        case .files: "k-folder-blue"
        case .settings, .more: "k-settings-gray"
        case .incognito: "k-eye-off-violet"
        case .festival: "k-gift-red"
        case .activity1, .activity2, .activity3: activityLook.kubai
        }
    }

    /// Sections a long-press tab shortcut can open (#9361): places one browses from, plus Search, History and Settings.
    /// Switches and system tabs (More, Incognito, Now Playing, website tabs) are not destinations.
    static let longPressTargets: [AppSection] = [
        .home, .discover, .live, .search, .music, .manga, .novels, .rss, .sites,
        .files, .history, .favorites, .downloads, .messages, .settings, .podcasts, .audiobooks, .radio,
    ]

    /// The SF Symbol the tab bar, the sidebar and the System Symbols tiles draw: the one picked in Edit Tab Bar › Icons
    /// (#5525), the symbol a picked Kubai artwork stands for, or the section's own. A name this system doesn't have
    /// (a pick saved on a newer one) falls back to the section's own.
    func symbol(in icons: TabIconChoices) -> String {
        switch icons.glyph(for: rawValue) {
        case .system(let name)?: TabIconPalette.hasSymbol(name) ? name : icon
        case .kubai(let name)?: IconStyle.symbol(for: name).flatMap { TabIconPalette.hasSymbol($0) ? $0 : nil } ?? icon
        // Incognito's own symbol says whether it is on (#10112): a crossed-out eye while it is off read as
        // already on. A picked icon stays the viewer's pick, on or off.
        case nil: self == .incognito && !Incognito.shared.isOn ? "eye.fill" : icon
        }
    }

    /// What More's Kubai tiles and rows hand `GlyphTile`: the picked artwork, the picked symbol (drawn in the section's
    /// colour), or the section's own artwork. An artwork missing from this build falls back to the section's own.
    func tileGlyph(in icons: TabIconChoices) -> String {
        switch icons.glyph(for: rawValue) {
        case .kubai(let name)?: TabIconPalette.hasArtwork(name) ? name : kubai
        case .system(let name)?: TabIconPalette.hasSymbol(name) ? name : kubai
        case nil: self == .incognito && !Incognito.shared.isOn ? "k-eye-blue" : kubai
        }
    }
}

/// The icons Edit Tab Bar › Icons offers each section (#5525). Kubai artworks are stills in Assets.xcassets/Kubai that
/// `IconStyle` maps to a symbol (`TabIconChoicesTests` checks both), so a Kubai pick still has a symbol for the tab bar
/// and for Icon Style › System Symbols. Every section's own artwork is among them.
enum TabIconPalette {
    static let kubai: [String] = [
        "k-play-cyan", "k-play-red", "k-play-green", "k-tv-cyan", "k-tv-pink", "k-film-blue", "k-film-teal",
        "k-clapperboard-indigo", "k-compass-violet", "k-compass-blue", "k-star-amber", "k-sparkles-purple",
        "k-radio-tower-coral", "k-radio-tower-red", "k-globe-mint", "k-music-pink", "k-music-slate", "k-playlist-indigo",
        "k-audio-lines-pink", "k-headphones-purple", "k-book-open-orange", "k-book-green", "k-library-orange", "k-scroll-blue",
        "k-rss-orange", "k-search-blue", "k-grid-violet", "k-grid-indigo", "k-layers-indigo", "k-folder-blue", "k-cloud-blue",
        "k-hard-drive-indigo", "k-image-blue", "k-history-amber", "k-heart-rose", "k-heart-pink", "k-pin-amber",
        "k-download-teal", "k-inbox-blue", "k-home-green", "k-user-round-blue", "k-megaphone-orange", "k-eye-off-violet",
        "k-gift-red", "k-zap-yellow", "k-sliders-indigo", "k-settings-gray",
    ]
    static let symbols: [String] = [
        "play.rectangle.fill", "play.circle.fill", "tv.fill", "film.fill", "film.stack.fill", "popcorn.fill",
        "safari.fill", "star.fill", "sparkles", "flame.fill", "dot.radiowaves.left.and.right",
        "antenna.radiowaves.left.and.right", "globe", "music.note", "music.note.list", "headphones", "waveform",
        "book.fill", "books.vertical.fill", "text.book.closed.fill", "magazine.fill", "list.bullet.rectangle",
        "magnifyingglass", "square.grid.2x2.fill", "square.stack.fill", "folder.fill", "icloud.fill",
        "externaldrive.fill", "photo.fill", "clock.arrow.circlepath", "heart.fill", "bookmark.fill",
        "arrow.down.circle.fill", "tray.full.fill", "house.fill", "person.fill", "megaphone.fill", "eye.slash.fill",
        "gift.fill", "bolt.fill", "slider.horizontal.3", "gearshape.fill",
    ]
    static func hasSymbol(_ name: String) -> Bool { UIImage(systemName: name) != nil }
    static func hasArtwork(_ name: String) -> Bool { UIImage(named: name) != nil }
}

/// A section's symbol on a gradient squircle in its own colour.
struct SectionGlyph: View {
    let section: AppSection
    var size: CGFloat = 36
    /// The section's own symbol, not the one picked in Edit Tab Bar › Icons: the picker's Default.
    var own = false
    @AppStorage(TabIconChoices.key) private var storedIcons = ""
    var body: some View {
        let tint = section.glyphTint
        Image(systemName: own ? section.icon : section.symbol(in: TabIconChoices(stored: storedIcons)))
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(LinearGradient(colors: [tint.blend(with: .white, by: 0.12), tint.blend(with: .black, by: 0.2)], startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A section's icon in a list row, in the Icon Style chosen, as More's own rows draw it. Edit Tab Bar's rows kept the
/// system symbols with Kubai icons on (#9955).
private struct SectionRowGlyph: View {
    let section: AppSection
    @AppStorage(IconStyle.key) private var iconStyle = IconStyle.kubai
    @AppStorage(TabIconChoices.key) private var storedIcons = ""
    var body: some View {
        if iconStyle == .kubai {
            GlyphTile(symbol: section.tileGlyph(in: TabIconChoices(stored: storedIcons)), tint: section.glyphTint, size: 30)
        } else {
            SectionGlyph(section: section, size: 30)
        }
    }
}

/// A miniature of the tab bar, so the order being edited is visible at a glance.
struct TabBarPreview: View {
    let bar: [AppSection]
    @AppStorage(TabIconChoices.key) private var storedIcons = ""
    var body: some View {
        let icons = TabIconChoices(stored: storedIcons)
        HStack(spacing: 0) {
            ForEach(bar + [.more]) { item in
                VStack(spacing: 3) {
                    Image(systemName: item.symbol(in: icons)).font(.system(size: 17, weight: .medium)).frame(height: 22)
                    Text(item.title).font(.system(size: 10, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
                }
                .foregroundStyle(item == bar.first ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .frame(maxWidth: .infinity)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 8)
        .glassSurface(.regular, in: Capsule())
        .animation(.smooth(duration: 0.3), value: bar)
        .accessibilityElement(children: .combine)
    }
}

/// One entry of More: a section, or Send Feedback, which is not a section and never goes into the tab bar (#10735).
enum MoreItem: Hashable, Identifiable {
    case section(AppSection)
    case feedback

    var id: String {
        switch self {
        case .section(let section): "section." + section.rawValue
        case .feedback: "feedback"
        }
    }
    var section: AppSection? {
        if case .section(let value) = self { value } else { nil }
    }
}

/// Whether More shows Send Feedback, and where. Separate from the tab order, which the iPad's sidebar saves too.
enum MoreFeedbackPlacement {
    static let hiddenKey = "more.feedbackHidden"
    /// The sections that follow Send Feedback, comma-separated. Empty: at the end of More, as it starts.
    static let positionKey = "more.feedbackPosition"

    static func items(_ sections: [AppSection], position: String, hidden: Bool) -> [MoreItem] {
        var items = sections.map(MoreItem.section)
        guard !hidden else { return items }
        let following = Set(position.split(separator: ",").compactMap { AppSection(rawValue: String($0)) })
        // The first of them still in More: one that is hidden or in the tab bar leaves the entry before the next.
        let index = sections.firstIndex { following.contains($0) } ?? sections.count
        items.insert(.feedback, at: index)
        return items
    }

    static func position(in items: [MoreItem]) -> String {
        guard let index = items.firstIndex(of: .feedback) else { return "" }
        return items[(index + 1)...].compactMap(\.section).map(\.rawValue).joined(separator: ",")
    }
}

/// The phone's More tab: the sections that are not in the tab bar, as tiles. The tab bar editor is in Settings
/// (`EditTabBarRow`): a miniature tab bar here sat right above the real one and was easy to tap by mistake (#326).
/// Tiles in three sizes, or one list of rows (#2849, #11350). `tiles` is the large one, as saved before there were others.
enum MoreLayout: String, CaseIterable, Identifiable {
    case tiles, medium, small, list
    var id: String { rawValue }
    var title: String {
        switch self {
        case .tiles: L10n.text("Large Tiles")
        case .medium: L10n.text("Medium Tiles")
        case .small: L10n.text("Small Tiles")
        case .list: L10n.text("List")
        }
    }
    var symbol: String {
        switch self {
        case .tiles: "square.grid.2x2"
        case .medium: "rectangle.grid.1x2"
        case .small: "square.grid.3x3"
        case .list: "list.bullet"
        }
    }
    static let mediumColumns = [GridItem(.adaptive(minimum: 150), spacing: 10)]
    static let smallColumns = [GridItem(.adaptive(minimum: 76), spacing: 12, alignment: .top)]
}

struct MoreView: View {
    @Environment(Store.self) private var store
    @Environment(Updates.self) private var updates
    @Environment(Announcements.self) private var announcements
    @AppStorage(PhoneTabs.storageKey) private var storedTabs = ""
    /// Tiles or one list of rows (#2849); remembered.
    @AppStorage(Self.layoutKey) private var layout = MoreLayout.tiles
    @AppStorage(MoreFeedbackPlacement.hiddenKey) private var feedbackHidden = false
    @AppStorage(MoreFeedbackPlacement.positionKey) private var feedbackPosition = ""
    // These two libraries notify about changes but are not Observable. Keep only their counts, not copies of the entries.
    @State private var musicExtensionCount = 0
    @State private var musicServerCount = 0
    /// Whether the Favorites page shows titles starred on Discover, and so counts them (#6854).
    @StoredSetting("favorites.discoverMovies") private var showsDiscoverMovies = false
    static let layoutKey = "more.layout"
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.openRoute) private var openRoute
    private var slots: Int { PhoneTabs.slots(horizontal: horizontalSizeClass, vertical: verticalSizeClass) }

    var body: some View {
        let tabs = Festivals.shared.placing(PhoneTabs(stored: storedTabs).arranged(slots: slots, hiding: store.hiddenSections), slots: slots)
        let items = MoreFeedbackPlacement.items(tabs.more, position: feedbackPosition, hidden: feedbackHidden)
        ScrollView {
            // One size gives way to another as a whole: nothing slides across the page.
            VStack(spacing: 0) {
                entries(items).id(layout).transition(ContinuousMotion.panelTransition)
            }
            .pageContainer()
        }
        .scrollIndicators(.hidden)
        .screenBackdrop()
        // The floating music mini player pill overlapped the bottom wide tile (#3375): music pages
        // clear the strip with this inset, MoreView did not. Note: on iOS 26.1+ the system
        // tabViewBottomAccessory path makes the inset empty (the strip is drawn by the system,
        // not the modifier), so this may not help a reporter on 26.1+.
        .musicPlayerInset()
        .screenTitle(L10n.text("More"))
        .onAppear {
            musicExtensionCount = MusicExtensionLibrary.shared.extensions.count
            musicServerCount = MusicServerLibrary.shared.servers.count
        }
        .onReceive(NotificationCenter.default.publisher(for: MusicExtensionLibrary.changed)) { _ in
            musicExtensionCount = MusicExtensionLibrary.shared.extensions.count
        }
        .onReceive(NotificationCenter.default.publisher(for: MusicServerLibrary.changed)) { _ in
            musicServerCount = MusicServerLibrary.shared.servers.count
        }
        #if !os(macOS)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker(L10n.text("Layout"), selection: $layout.animation(ContinuousMotion.settle)) {
                        ForEach(MoreLayout.allCases) { Label($0.title, menuIcon: $0.symbol).tag($0) }
                    }
                    .pickerStyle(.inline)
                    // The tab bar editor, also in Settings: looked for here, where the sections it orders are (#7877).
                    // A menu item, not the miniature bar that sat over the real one (#326).
                    Section {
                        Button { openRoute?(Route { AnyView(TabBarEditorPage()) }) } label: {
                            Label(L10n.text("Edit Tab Bar"), menuIcon: "arrow.up.arrow.down")
                        }
                        .accessibilityIdentifier("more.editTabBar")
                        #if os(iOS)
                        Button { openRoute?(Route { AnyView(SectionVisibilitySettingsView()) }) } label: {
                            Label(L10n.text("Hide or Show Sections"), menuIcon: "eye.slash")
                        }
                        .accessibilityIdentifier("more.hiddenSections")
                        #endif
                    }
                } label: {
                    Label(L10n.text("Layout"), systemImage: layout.symbol)
                }
                .accessibilityIdentifier("more.layout")
            }
        }
        #endif
    }

    @ViewBuilder private func entries(_ items: [MoreItem]) -> some View {
        switch layout {
        case .tiles:
            VStack(spacing: 12) {
                // Pairs; an odd last tile spans the row instead of leaving a hole. Send Feedback is one of them (#10735).
                ForEach(Array(stride(from: 0, to: items.count, by: 2)), id: \.self) { start in
                    let row = items[start..<min(start + 2, items.count)]
                    HStack(spacing: 12) { ForEach(row) { entry($0, wide: row.count == 1) } }
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .medium: LazyVGrid(columns: MoreLayout.mediumColumns, spacing: 10) { ForEach(items) { entry($0) } }
        case .small: LazyVGrid(columns: MoreLayout.smallColumns, spacing: 18) { ForEach(items) { entry($0) } }.padding(.top, 4)
        // One list of rows: name, state, chevron — for those who find the tiles' two columns hard to scan (#2849).
        case .list: LazyVStack(spacing: 12) { ForEach(items) { entry($0) } }.padding(.horizontal, 2)
        }
    }
    @ViewBuilder private func entry(_ item: MoreItem, wide: Bool = false) -> some View {
        switch item {
        case .section(let section):
            if layout == .list { MoreRow(section: section, count: count(section), badge: badge(section)) }
            else { MoreTile(section: section, count: count(section), badge: badge(section), wide: wide, size: layout) }
        case .feedback: MoreFeedbackEntry(size: layout)
        }
    }

    /// The same section as a row: icon, name, state, chevron (#2849).
    private struct MoreRow: View {
        let section: AppSection
        let count: Int?
        let badge: Bool
        var body: some View {
            if section == .incognito {
                // A switch, not a page (#3021): a tap anywhere on the row turns incognito on or off.
                let on = Incognito.shared.isOn
                Button { withAnimation(.smooth) { Incognito.shared.toggle() } } label: { row(on: on) }
                    .buttonStyle(LiftButtonStyle())
                    .accessibilityAddTraits(.isToggle)
                    .accessibilityValue(L10n.text(on ? "On" : "Off"))
                    .accessibilityIdentifier("more.incognito")
                    #if os(iOS)
                    .contextMenu { MoreSectionContextMenu(section: section) }
                    #else
                    .contextMenu { IncognitoScopeToggles() }
                    #endif
            } else {
                NavigationLink(value: section) { row(on: nil) }
                    .buttonStyle(LiftButtonStyle())
                    #if os(iOS)
                    .contextMenu { MoreSectionContextMenu(section: section) }
                    #endif
            }
        }

        private func row(on: Bool?) -> some View {
            HStack(spacing: 12) {
                if iconStyle == .kubai {
                    GlyphTile(symbol: section.tileGlyph(in: TabIconChoices(stored: storedIcons)), tint: section.glyphTint, size: 30)
                } else {
                    SectionGlyph(section: section, size: 26).frame(width: 30, height: 30)
                }
                Text(section.title).font(.body.weight(.medium)).lineLimit(1)
                Spacer(minLength: 8)
                if let on {
                    Toggle("", isOn: .constant(on)).labelsHidden().settingsSwitch()
                        .allowsHitTesting(false).accessibilityHidden(true)
                } else if badge {
                    NewBadge(symbol: section == .festival ? "gift.fill" : nil)
                } else if let count {
                    Text(count, format: .number).font(.subheadline).monospacedDigit()
                        .foregroundStyle(.secondary).lineLimit(1)
                }
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14).frame(height: 52)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.primary.opacity(0.06)) }
            .contentShape(.rect(cornerRadius: 14))
        }

        @AppStorage(IconStyle.key) private var iconStyle = IconStyle.kubai
        @AppStorage(TabIconChoices.key) private var storedIcons = ""
    }

    /// The audiobooks on the bookshelf, as Music's Audiobooks tile counts them (#8044).
    private var audiobookCount: Int {
        NovelLibrary.shown(NovelStore.shared.shelf).filter(\.book.isAudio).count
    }

    private func badge(_ section: AppSection) -> Bool {
        switch section {
        case .settings: !updates.available.isEmpty
        case .messages: !announcements.unread.isEmpty
        case .festival: Festivals.shared.isNew
        case .activity1, .activity2, .activity3: Festivals.shared.isNew(section)
        default: false
        }
    }

    private func count(_ section: AppSection) -> Int? {
        switch section {
        case .messages: announcements.all.count
        case .sites: store.subscription.map { store.orderedSites($0).count }
        case .music: musicSourceCount
        case .podcasts: store.podcasts.shows.count
        case .audiobooks: audiobookCount
        case .radio: RadioStations.shared.all.count
        // Count actual installed comic sources and loaded, deduplicated book sources, not the lists advertising them.
        case .manga: MangaStore.shared.sources.count
        case .novels: NovelStore.shared.sources.count
        case .rss: FeedStore.shared.feeds.count
        case .history: store.visibleHistory.count
        case .favorites: store.visibleFavorites.count + (showsDiscoverMovies ? store.followedTitles.count : 0)
        case .downloads:
            // The Offline Cache page counts videos, songs and comic chapters together. The More tile used to
            // show only videos, so a cache holding just one downloaded song read as 0 (#6195).
            DownloadLibrary.shared.items.count + MusicDownloadLibrary.shared.items.count + Self.cachedComics
        default: nil
        }
    }

    /// Same kinds as the Music section of Sources: configured providers, including those switched off,
    /// not suggestions, local songs or folders. The active subscription supplies channels and marked spiders;
    /// the other music libraries stay device-wide, as on their own pages.
    private var musicSourceCount: Int {
        // CloudMusic and MusicSpiders hold snapshots set by Store when the subscription or source marks change.
        let _ = store.subscriptionRevision
        let _ = store.sourceKindsRevision
        return (CloudMusic.current?.channels.count ?? 0) + store.lxSources.count + musicExtensionCount
            + MusicSpiders.shared.all.count + musicServerCount
    }

    private static var cachedComics: Int {
        #if os(tvOS)
        0
        #else
        ComicDownloadLibrary.shared.items.count
        #endif
    }
}

#if os(iOS)
/// Long-press menu on More tiles and rows: open the tab bar editor or hide the section directly (#4707, #4884).
private struct MoreSectionContextMenu: View {
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    let section: AppSection

    private var canHide: Bool {
        section != .settings && section != .festival && !AppSection.activities.contains(section)
    }

    var body: some View {
        if section == .incognito {
            IncognitoScopeToggles()
            Divider()
        }
        Button { openRoute?(Route { AnyView(TabBarEditorPage()) }) } label: {
            Label(L10n.text("Edit Tab Bar"), menuIcon: "arrow.up.arrow.down")
        }
        if canHide {
            Button {
                withAnimation(ContinuousMotion.rows) { _ = store.userHiddenSections.insert(section) }
            } label: {
                Label(L10n.text("Hide"), menuIcon: "eye.slash")
            }
        }
    }
}
#endif

/// A More entry smaller than the large tile. Medium: the icon, with the name and what there is to say about it beside it.
/// Small: the icon on its plate over the name, as a Home Screen has it; the number is left to VoiceOver.
private struct MoreSmallerTile<Glyph: View>: View {
    let size: MoreLayout
    let title: String
    let tint: Color
    var detail: String?
    var badge = false
    /// A switch that is on.
    var lit = false
    @ViewBuilder let glyph: (CGFloat) -> Glyph

    var body: some View {
        if size == .small {
            VStack(spacing: 7) {
                glyph(34)
                    .frame(width: 62, height: 62)
                    .background { wash(18) }
                    .contentPanel(cornerRadius: 18)
                    .overlay(alignment: .topTrailing) { corner.offset(x: 3, y: -3) }
                Text(title).font(.caption.weight(.medium)).foregroundStyle(.primary)
                    .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity, alignment: .top)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(badge ? L10n.text("New") : detail ?? "")
        } else {
            HStack(spacing: 9) {
                glyph(30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        .lineLimit(detail == nil ? 2 : 1).minimumScaleFactor(0.85)
                    if let detail {
                        Text(detail).font(.caption.weight(.medium)).monospacedDigit().lineLimit(1)
                            .foregroundStyle(lit ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                            .contentTransition(.numericText())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                corner
            }
            .padding(.horizontal, 11)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .background { wash(18) }
            .contentPanel(cornerRadius: 18)
            .contentShape(.rect(cornerRadius: 18))
        }
    }

    @ViewBuilder private var corner: some View {
        if badge {
            Circle().fill(.red).frame(width: 11, height: 11).accessibilityLabel(L10n.text("New"))
        } else if lit {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 19)).symbolRenderingMode(.palette)
                .foregroundStyle(.white, .green).accessibilityHidden(true)
                .transition(.scale(scale: 0.5).combined(with: .opacity))
        }
    }

    private func wash(_ radius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(LinearGradient(colors: [tint.opacity(0.24), tint.opacity(0.03)], startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}

/// Reminders-style tile: icon and count on top, name below, washed in the section's colour.
private struct MoreTile: View {
    let section: AppSection
    let count: Int?
    let badge: Bool
    /// Alone on its row; only then is there room for Settings' version.
    let wide: Bool
    var size = MoreLayout.tiles
    @AppStorage(IconStyle.key) private var iconStyle = IconStyle.kubai
    @AppStorage(TabIconChoices.key) private var storedIcons = ""
    private var version: String? {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).map { L10n.text("Version %@", $0) }
    }
    var body: some View {
        if section == .incognito {
            // A switch, not a page (#3021): a tap anywhere on the tile turns incognito on or off.
            let on = Incognito.shared.isOn
            Button { withAnimation(.smooth) { Incognito.shared.toggle() } } label: { tile(switchedOn: on) }
                .buttonStyle(LiftButtonStyle())
                .accessibilityAddTraits(.isToggle)
                .accessibilityValue(L10n.text(on ? "On" : "Off"))
                .accessibilityIdentifier("more.incognito")
                #if os(iOS)
                .contextMenu { MoreSectionContextMenu(section: section) }
                #else
                .contextMenu { IncognitoScopeToggles() }
                #endif
        } else {
            NavigationLink(value: section) { tile(switchedOn: nil) }
                .buttonStyle(LiftButtonStyle())
                #if os(iOS)
                .contextMenu { MoreSectionContextMenu(section: section) }
                #endif
        }
    }

    /// Kubai artwork, which moves while the tile is pressed (`GlyphTile`); with Icon Style › System Symbols the section's
    /// symbol on its colour, as before the artwork (#3698).
    @ViewBuilder private func glyph(_ size: CGFloat, alignment: Alignment = .center) -> some View {
        if iconStyle == .kubai {
            GlyphTile(symbol: section.tileGlyph(in: TabIconChoices(stored: storedIcons)), tint: section.glyphTint, size: size)
        } else {
            SectionGlyph(section: section, size: size - 4).frame(width: size, height: size, alignment: alignment)
        }
    }

    @ViewBuilder private func tile(switchedOn: Bool?) -> some View {
        if size == .tiles {
            large(switchedOn: switchedOn)
        } else {
            MoreSmallerTile(size: size, title: section.title, tint: section.glyphTint,
                            detail: switchedOn.map { L10n.text($0 ? "On" : "Off") } ?? count.flatMap { $0 > 0 ? $0.formatted() : nil } ?? (section == .settings ? version : nil),
                            badge: badge, lit: switchedOn == true) { glyph($0) }
        }
    }

    private func large(switchedOn: Bool?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 8) {
                glyph(42, alignment: .topLeading)
                Spacer(minLength: 0)
                if let switchedOn {
                    // Shows the state; the tile is the button. The system's green, as every other switch on
                    // iPhone and iPad: the neutral accent is near-white in Dark Mode, so this one read the same
                    // on and off (#4109).
                    Toggle("", isOn: .constant(switchedOn)).labelsHidden().settingsSwitch()
                        .allowsHitTesting(false).accessibilityHidden(true)
                } else if badge {
                    NewBadge(symbol: section == .festival ? "gift.fill" : nil)
                } else if section == .settings, wide, let version {
                    Text(version).font(.subheadline.weight(.medium)).monospacedDigit()
                        .foregroundStyle(.secondary).lineLimit(1)
                } else if let count {
                    // Five figures don't fit beside the icon, and RSS unread counts reach them: "10K", not "10,0…".
                    Text(count, format: count < 10_000 ? .number : .number.notation(.compactName))
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .monospacedDigit().lineLimit(1)
                        .foregroundStyle(.primary)
                        .contentTransition(.numericText())
                }
            }
            Spacer(minLength: 0)
            Text(section.title)
                .font(.body.weight(.semibold)).foregroundStyle(.primary)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 104, maxHeight: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(LinearGradient(colors: [section.glyphTint.opacity(0.24), section.glyphTint.opacity(0.03)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .contentPanel(cornerRadius: 22)
        .contentShape(.rect(cornerRadius: 22))
    }
}

/// Settings' row for the tab bar editor. On an iPad's sidebar, which has no More, the editor is one list.
struct EditTabBarRow: View {
    #if DEBUG
    @Environment(\.openRoute) private var openRoute
    @State private var qaOpened = false
    #endif

    var body: some View {
        // Pushed onto Settings' path like the rows around it, so it comes in from the side as they do (#355). Not
        // `navigationDestination(isPresented:)`: on a row of Settings' lazy Form that modifier isn't reliably seen,
        // and its page isn't on the path, so picking another sidebar section left it on top (see `Route`).
        SettingsLinkRow(symbol: "arrow.up.arrow.down", tint: .teal, title: L10n.text("Edit Tab Bar"),
                        subtitle: L10n.text("Choose your tabs and their order.")) { TabBarEditorPage() }
            #if DEBUG
            // `-qaEditTabs 1` opens the editor for screenshots once Settings is shown; once, since coming back to
            // Settings shows the row again.
            .onAppear {
                guard UserDefaults.standard.bool(forKey: "qaEditTabs"), !qaOpened else { return }
                qaOpened = true
                openRoute?(Route { AnyView(TabBarEditorPage()) })
            }
            #endif
    }
}

/// The tab bar editor as a page: from Settings' Edit Tab Bar, and from More's menu (#7877).
struct TabBarEditorPage: View {
    @Environment(Store.self) private var store
    @AppStorage(PhoneTabs.storageKey) private var storedTabs = ""
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private var slots: Int { PhoneTabs.slots(horizontal: horizontalSizeClass, vertical: verticalSizeClass) }

    /// The Holidays tab is in the editor like any other while a holiday lasts, wherever Holiday Page puts it
    /// (in More when it is on Watch Now, so it can be dragged into the bar); where it is dropped sets
    /// Holiday Page. Left where it was in More, a Watch Now row stays as it was. Off, it is not in the editor
    /// at all (#11431): Holiday Page, or its switch in Hide or Show Sections, brings it back.
    private func phoneArrangement(from stored: String) -> PhoneTabs {
        var initial = Festivals.shared.placing(
            PhoneTabs(stored: stored).arranged(slots: slots, hiding: store.hiddenSections), slots: slots)
        if Festivals.shared.current != nil, Festivals.shared.placement != .off,
           !store.hiddenSections.contains(.festival),
           !initial.bar.contains(.festival), !initial.more.contains(.festival) {
            initial.more.append(.festival)
        }
        return initial
    }
    private var phoneArrangement: PhoneTabs { phoneArrangement(from: storedTabs) }
    private var sidebarArrangement: [AppSection] {
        Festivals.shared.placing(PhoneTabs.sidebar(stored: storedTabs, hiding: store.hiddenSections))
    }
    /// Reset's target through the editor's own pipeline, from the standard order: a bare standard never
    /// round-tripped past hidden sections and the holiday/activity tabs, so Reset looked unsaved.
    private var phoneStandard: PhoneTabs { phoneArrangement(from: PhoneTabs.standard.stored) }
    private var sidebarStandard: [AppSection] {
        Festivals.shared.placing(PhoneTabs.sidebar(stored: PhoneTabs(order: PhoneTabs.sidebarStandard).stored, hiding: store.hiddenSections))
    }

    var body: some View {
        if PhoneTabs.inUse(horizontal: horizontalSizeClass) {
            var initial = phoneArrangement
            let place = initial.bar.firstIndex(of: .festival)
            return AnyView(TabBarEditor(tabs: initial, slots: slots, standard: phoneStandard) { tabs in
                // Only a tab that was moved: other drags leave a new holiday's tab to go to More by itself.
                let index = tabs.bar.firstIndex(of: .festival)
                if index != place {
                    if let index { Festivals.shared.placement = index == 0 ? .first : .last }
                    else if tabs.more.contains(.festival) { Festivals.shared.placement = .more }
                }
                Festivals.shared.keepActivityPlaces(from: initial, to: tabs)
                // A bar left shorter than this screen's places stays that short (#3488).
                var tabs = tabs
                tabs.trimmed = tabs.bar.count < slots
                storedTabs = tabs.stored
            })
        } else {
            let sidebar = sidebarArrangement
            return AnyView(TabBarEditor(
                sidebar: sidebar, standard: sidebarStandard
            ) { tabs in
                if let index = (tabs.bar + tabs.more).firstIndex(of: .festival), index != sidebar.firstIndex(of: .festival) {
                    Festivals.shared.placement = index == 0 ? .first : .last
                }
                Festivals.shared.keepActivityPlaces(from: PhoneTabs(bar: sidebar, more: []), to: PhoneTabs(bar: tabs.bar + tabs.more, more: []))
                storedTabs = tabs.stored
            })
        }
    }
}

/// Two draggable sections (Tab Bar and In More) on phone / compact screens, backed by a real two-section
/// `UICollectionView` list so sections can be dragged across the boundary into any position—including the
/// bar's last slot and More's first slot—without SwiftUI's `.moveDisabled` divider rejecting adjacent drops
/// (#2208). Dragging a section into a full bar pushes the bar's previous last section down into More; dragging
/// one into More leaves the bar shorter, down to one section besides More.
/// For the iPad's sidebar there is no More section: every section is listed in one SwiftUI list.
private struct TabBarEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var tabs: PhoneTabs
    @State private var done = false
    /// Send Feedback's place among More's entries, saved with Done and dropped with Cancel like the tabs (#10735).
    @State private var feedbackPosition = UserDefaults.standard.string(forKey: MoreFeedbackPlacement.positionKey) ?? ""
    @State private var feedbackChanged = false
    @AppStorage(MoreFeedbackPlacement.hiddenKey) private var feedbackHidden = false
    /// This editor hid the music strip, so leaving it brings the strip back exactly once.
    @State private var hidStrip = false
    /// Edit Tab Bar › Icons (#5525), over the editor so leaving it doesn't end the editor's own Done or Cancel.
    @State private var showsIcons = false
    /// Edit Tab Bar › Long Press (#9361), over the editor for the same reason.
    @State private var showsLongPress = false
    private let slots: Int
    private let sidebar: Bool
    private let standard: PhoneTabs
    private let save: (PhoneTabs) -> Void

    init(tabs: PhoneTabs, slots: Int, standard: PhoneTabs, save: @escaping (PhoneTabs) -> Void) {
        _tabs = State(initialValue: tabs)
        self.slots = slots
        sidebar = false
        self.standard = standard
        self.save = save
    }

    /// The iPad sidebar's sections in their order.
    init(sidebar order: [AppSection], standard: [AppSection], save: @escaping (PhoneTabs) -> Void) {
        _tabs = State(initialValue: PhoneTabs(order: order))
        slots = PhoneTabs.wideBarSlots
        sidebar = true
        self.standard = PhoneTabs(order: standard)
        self.save = save
    }

    private var footerText: String {
        L10n.text(sidebar ? "Drag to reorder. The sidebar lists every section in this order, and the top bar the first ones that fit."
                  : slots > PhoneTabs.barSlots
                  ? "Drag to reorder. Up to seven sections fit in the tab bar here, and four when the phone is closed; the rest stay in More."
                  : "Drag to reorder. Up to four sections fit in the tab bar; the rest stay in More.")
    }

    var body: some View {
        Group {
            if sidebar {
                List {
                    Section {
                        ForEach(tabs.bar + tabs.more) { section in
                            HStack(spacing: 12) {
                                SectionRowGlyph(section: section)
                                Text(section.title).font(.body.weight(.medium)).lineLimit(1)
                            }
                            .padding(.vertical, 3)
                            .listRowBackground(Surface().clipShape(.rect(cornerRadius: 16, style: .continuous)))
                        }
                        .onMove(perform: moveSidebar)
                    } header: {
                        heading(L10n.text("Tab Bar"), symbol: "dock.rectangle")
                    } footer: {
                        Text(footerText)
                    }
                }
                .listRowSpacing(8)
                .environment(\.editMode, .constant(.active))
                .scrollContentBackground(.hidden)
            } else {
                TabBarCollectionView(tabs: $tabs, slots: slots, footerText: footerText,
                                     feedbackPosition: Binding(get: { feedbackPosition }, set: { value in
                                         if value != feedbackPosition { feedbackPosition = value; feedbackChanged = true }
                                     }),
                                     showsFeedback: !feedbackHidden)
                    .ignoresSafeArea()
            }
        }
        .background { Backdrop() }
        .navigationTitle(L10n.text("Edit Tab Bar"))
        .navigationBarTitleDisplayMode(.inline)
        // A push would otherwise offer Back, which would drop the drags made here as silently as Done keeps
        // them: Cancel names that, as it did in the sheet this page replaces (#355).
        .navigationBarBackButtonHidden(true)
        // Done saves once the page is gone: on iOS 17 a new tab set rebuilds the tab view (`RootView`), and doing
        // that while this page was still on More's path brought it back, or crashed when it was mid-pop (#1231).
        .onDisappear {
            if done {
                save(tabs)
                if !sidebar, feedbackChanged {
                    UserDefaults.standard.set(feedbackPosition, forKey: MoreFeedbackPlacement.positionKey)
                }
            }
            if hidStrip { hidStrip = false; store.music.showStrip() }
        }
        .onAppear {
            if !sidebar, !hidStrip { hidStrip = true; store.music.hideStrip() }
        }
        // The real tab bar covered Reset in the bottom toolbar, and a tap on it left the page mid-edit. The preview
        // above stands in for it; the iPad's sidebar has no tab bar to hide (#355).
        .toolbar(sidebar ? .automatic : .hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(L10n.text("Cancel")) { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(L10n.text("Done")) { done = true; dismiss() }.fontWeight(.semibold)
            }
            ToolbarItem(placement: .bottomBar) {
                Button(L10n.text("Icons")) { showsIcons = true }
                    .accessibilityIdentifier("editTabBar.icons")
            }
            // Only the iPhone's tab bar takes the long press.
            if !sidebar, UIDevice.current.userInterfaceIdiom == .phone {
                ToolbarItem(placement: .bottomBar) {
                    Button(L10n.text("Long Press")) { showsLongPress = true }
                        .accessibilityIdentifier("editTabBar.longPress")
                }
            }
            ToolbarItem(placement: .bottomBar) {
                Button(L10n.text("Reset")) {
                    withAnimation(.smooth) {
                        tabs = standard
                        if !sidebar, !feedbackPosition.isEmpty { feedbackPosition = ""; feedbackChanged = true }
                    }
                }
                    .disabled(tabs == standard && (sidebar || feedbackHidden || feedbackPosition.isEmpty))
            }
        }
        // More itself too (#9955): its tab draws the picked symbol as any other tab does. The iPad sidebar
        // has no More tab, so there the list is the sections alone.
        .sheet(isPresented: $showsIcons) { TabIconsSheet(sections: tabs.bar + tabs.more + (sidebar ? [] : [.more])) }
        .sheet(isPresented: $showsLongPress) { TabLongPressSheet(sections: tabs.bar + tabs.more) }
    }

    private func heading(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            .textCase(nil)
    }

    private func moveSidebar(from source: IndexSet, to destination: Int) {
        var order = tabs.bar + tabs.more
        order.move(fromOffsets: source, toOffset: destination)
        withAnimation(.smooth) { tabs = PhoneTabs(order: order) }
    }
}

/// Edit Tab Bar › Icons (#5525): every section the editor lists, each opening its own icon picker. A pick is saved as
/// it is made, like a setting, and applies to the tab bar, the sidebar and More at once; Done only closes the sheet.
private struct TabIconsSheet: View {
    let sections: [AppSection]
    @Environment(\.dismiss) private var dismiss
    @AppStorage(TabIconChoices.key) private var storedIcons = ""
    @AppStorage(IconStyle.key) private var iconStyle = IconStyle.kubai

    var body: some View {
        let icons = TabIconChoices(stored: storedIcons)
        NavigationStack {
            List {
                Section {
                    ForEach(sections) { section in
                        NavigationLink { TabIconPicker(section: section) } label: {
                            HStack(spacing: 12) {
                                if iconStyle == .kubai {
                                    GlyphTile(symbol: section.tileGlyph(in: icons), tint: section.glyphTint, size: 30)
                                } else {
                                    SectionGlyph(section: section, size: 26).frame(width: 30, height: 30)
                                }
                                Text(section.title).font(.body.weight(.medium)).lineLimit(1)
                                Spacer(minLength: 8)
                                if icons.glyph(for: section.rawValue) != nil {
                                    Text(L10n.text("Custom")).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 3)
                        }
                        .listRowBackground(Surface().clipShape(.rect(cornerRadius: 16, style: .continuous)))
                    }
                } footer: {
                    Text(L10n.text("Pick an icon for each section. The tab bar draws symbols, so a Kubai icon shows there as the symbol it stands for."))
                }
                Section {
                    Button(L10n.text("Reset All Icons"), role: .destructive) { storedIcons = "" }
                        .disabled(icons.isEmpty)
                }
            }
            .listRowSpacing(8)
            .scrollContentBackground(.hidden)
            .background { Backdrop() }
            .navigationTitle(L10n.text("Tab Icons"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done")) { dismiss() }.fontWeight(.semibold)
                }
            }
        }
    }
}

/// One section's icons: its own (Default), the Kubai artworks and the system symbols of `TabIconPalette`. The Kubai ones
/// are drawn as More draws them, so with Icon Style › System Symbols they show the symbol they stand for.
private struct TabIconPicker: View {
    let section: AppSection
    @AppStorage(TabIconChoices.key) private var storedIcons = ""
    private let columns = [GridItem(.adaptive(minimum: 56, maximum: 72), spacing: 10)]

    var body: some View {
        let picked = TabIconChoices(stored: storedIcons).glyph(for: section.rawValue)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                group(L10n.text("Default")) {
                    cell(nil, picked: picked, label: L10n.text("Default")) { SectionGlyph(section: section, size: 40, own: true) }
                }
                group(IconStyle.kubai.title) {
                    ForEach(Array(TabIconPalette.kubai.enumerated()), id: \.element) { index, name in
                        cell(.kubai(name), picked: picked, label: L10n.text("Icon %@", "\(index + 1)")) {
                            GlyphTile(symbol: name, tint: section.glyphTint, size: 40)
                        }
                    }
                }
                group(IconStyle.symbols.title) {
                    let symbols = TabIconPalette.symbols.filter(TabIconPalette.hasSymbol)
                    ForEach(Array(symbols.enumerated()), id: \.element) { index, name in
                        cell(.system(name), picked: picked, label: L10n.text("Icon %@", "\(TabIconPalette.kubai.count + index + 1)")) {
                            Image(systemName: name).font(.system(size: 21, weight: .semibold))
                                .foregroundStyle(section.glyphTint).frame(width: 40, height: 40)
                        }
                    }
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 16)
        }
        .background { Backdrop() }
        .navigationTitle(section.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 10) { content() }
        }
    }

    private func cell<Content: View>(_ glyph: TabGlyph?, picked: TabGlyph?, label: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        let selected = glyph == picked
        return Button { pick(glyph) } label: {
            content()
                .frame(width: 56, height: 56)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.primary.opacity(selected ? 0.12 : 0.05)))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(selected ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(Color.clear), lineWidth: 2)
                }
                .contentShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func pick(_ glyph: TabGlyph?) {
        var icons = TabIconChoices(stored: storedIcons)
        icons.set(glyph, for: section.rawValue)
        storedIcons = icons.stored
    }
}

/// Edit Tab Bar › Long Press (#9361): pick what a long press on each tab opens. Saved as it is made, like Tab Icons;
/// Done only closes the sheet. More keeps its own menu of sections in More.
private struct TabLongPressSheet: View {
    let sections: [AppSection]
    @Environment(\.dismiss) private var dismiss
    @AppStorage(TabLongPressActions.key) private var storedActions = ""

    var body: some View {
        let actions = TabLongPressActions(stored: storedActions)
        NavigationStack {
            List {
                Section {
                    ForEach(sections) { section in
                        if section != .more {
                            NavigationLink { TabLongPressPicker(section: section) } label: {
                                HStack(spacing: 12) {
                                    SectionGlyph(section: section, size: 26).frame(width: 30, height: 30)
                                    Text(section.title).font(.body.weight(.medium)).lineLimit(1)
                                    Spacer(minLength: 8)
                                    let destinations = actions.actions(for: section.rawValue)
                                        .compactMap { AppSection(rawValue: $0)?.title }
                                    if !destinations.isEmpty {
                                        Text(destinations.joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                    } else {
                                        Text(L10n.text("None")).font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 3)
                            }
                            .listRowBackground(Surface().clipShape(.rect(cornerRadius: 16, style: .continuous)))
                        }
                    }
                } footer: {
                    Text(L10n.text("Choose what a long press on each tab opens. More keeps its own menu."))
                }
                Section {
                    Button(L10n.text("Reset Long Press Actions"), role: .destructive) { storedActions = "" }
                        .disabled(actions == .builtIn)
                }
            }
            .listRowSpacing(8)
            .scrollContentBackground(.hidden)
            .background { Backdrop() }
            .navigationTitle(L10n.text("Long Press Actions"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done")) { dismiss() }.fontWeight(.semibold)
                }
            }
        }
    }
}

/// One tab's long-press destinations: None, or any browsable sections other than the tab itself, picked several
/// at once (#10381), including one switched off in Hide or Show Sections, which the shortcut still opens
/// (#10363). One the app itself keeps out (automaticHiddenSections) is not offered.
private struct TabLongPressPicker: View {
    let section: AppSection
    @Environment(Store.self) private var store
    @AppStorage(TabLongPressActions.key) private var storedActions = ""

    var body: some View {
        let picked = TabLongPressActions(stored: storedActions).actions(for: section.rawValue)
        List {
            Section {
                option(nil, title: L10n.text("None"), picked: picked) {
                    Image(systemName: "xmark.circle").font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(.secondary).frame(width: 30, height: 30)
                }
                ForEach(AppSection.longPressTargets.filter { $0 != section && !store.automaticHiddenSections.contains($0) }) { target in
                    option(target.rawValue, title: target.title, picked: picked) {
                        SectionGlyph(section: target, size: 26).frame(width: 30, height: 30)
                    }
                }
            }
        }
        .listRowSpacing(8)
        .scrollContentBackground(.hidden)
        .background { Backdrop() }
        .navigationTitle(section.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func option(_ target: String?, title: String, picked: [String],
                        @ViewBuilder icon: () -> some View) -> some View {
        let selected = target.map { picked.contains($0) } ?? picked.isEmpty
        return Button { pick(target) } label: {
            HStack(spacing: 12) {
                icon()
                Text(title).font(.body.weight(.medium)).lineLimit(1)
                Spacer(minLength: 8)
                if selected { Image(systemName: "checkmark").foregroundStyle(Brand.accent) }
            }
            .padding(.vertical, 3)
            // The whole row, not just the icon and the words (#10553).
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .listRowBackground(Surface().clipShape(.rect(cornerRadius: 16, style: .continuous)))
    }

    private func pick(_ target: String?) {
        var actions = TabLongPressActions(stored: storedActions)
        if let target { actions.toggle(target, for: section.rawValue) } else { actions.set(nil, for: section.rawValue) }
        storedActions = actions.stored
    }
}

@MainActor @Observable private final class TabBarPreviewModel {
    var bar: [AppSection]
    init(bar: [AppSection]) { self.bar = bar }
}

private struct LiveTabBarPreview: View {
    let model: TabBarPreviewModel
    let slots: Int
    /// The editor lists the Holidays tab while one is on, so its bar is the real one (#8957, #8816).
    var body: some View { TabBarPreview(bar: model.bar) }
}

/// Real two-section `UICollectionView` list for editing the phone's tab bar and More sections.
private struct TabBarCollectionView: UIViewControllerRepresentable {
    @Binding var tabs: PhoneTabs
    let slots: Int
    let footerText: String
    @Binding var feedbackPosition: String
    let showsFeedback: Bool

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> ContainerController {
        let collectionView = UICollectionView(frame: .zero, collectionViewLayout: Self.makeLayout())
        collectionView.backgroundColor = .clear
        collectionView.allowsSelection = false
        collectionView.delegate = context.coordinator
        context.coordinator.configure(collectionView)
        context.coordinator.apply(tabs, animated: false)
        return ContainerController(collectionView: collectionView)
    }

    func updateUIViewController(_ controller: ContainerController, context: Context) {
        context.coordinator.parent = self
        context.coordinator.previewModel.bar = tabs.bar
        context.coordinator.apply(tabs, animated: true)
    }

    private static func makeLayout() -> UICollectionViewCompositionalLayout {
        UICollectionViewCompositionalLayout { sectionIndex, environment in
            var config = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
            config.backgroundColor = .clear
            config.showsSeparators = false
            switch Section(rawValue: sectionIndex) {
            case .preview:
                config.headerMode = .none
                config.footerMode = .none
            case .bar:
                config.headerMode = .supplementary
                config.footerMode = .none
            case .more:
                config.headerMode = .supplementary
                config.footerMode = .supplementary
            case nil:
                break
            }
            let section = NSCollectionLayoutSection.list(using: config, layoutEnvironment: environment)
            if sectionIndex != Section.preview.rawValue {
                section.interGroupSpacing = 8
            }
            return section
        }
    }

    enum Section: Int, Hashable, Sendable {
        case preview = 0, bar = 1, more = 2
    }

    enum Item: Hashable, Sendable {
        case preview
        case section(AppSection)
        case feedback

        init(_ item: MoreItem) {
            switch item {
            case .section(let section): self = .section(section)
            case .feedback: self = .feedback
            }
        }
        var section: AppSection? {
            if case .section(let value) = self { value } else { nil }
        }
        var moreItem: MoreItem? {
            switch self {
            case .preview: nil
            case .section(let section): .section(section)
            case .feedback: .feedback
            }
        }
    }

    final class ContainerController: UIViewController {
        let collectionView: UICollectionView
        init(collectionView: UICollectionView) {
            self.collectionView = collectionView
            super.init(nibName: nil, bundle: nil)
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
        override func loadView() {
            view = collectionView
            setContentScrollView(collectionView)
        }
    }

    @MainActor final class Coordinator: NSObject, UICollectionViewDelegate {
        var parent: TabBarCollectionView
        let previewModel: TabBarPreviewModel
        private var dataSource: UICollectionViewDiffableDataSource<Section, Item>?

        init(parent: TabBarCollectionView) {
            self.parent = parent
            previewModel = TabBarPreviewModel(bar: parent.tabs.bar)
        }

        func configure(_ collectionView: UICollectionView) {
            let previewReg = UICollectionView.CellRegistration<UICollectionViewListCell, Void> { [previewModel, slots = parent.slots] cell, _, _ in
                cell.contentConfiguration = UIHostingConfiguration {
                    LiveTabBarPreview(model: previewModel, slots: slots)
                }
                .margins(.horizontal, 0)
                .margins(.vertical, 4)
                cell.automaticallyUpdatesBackgroundConfiguration = false
                cell.backgroundConfiguration = .clear()
            }

            let sectionReg = UICollectionView.CellRegistration<UICollectionViewListCell, AppSection> { cell, _, section in
                cell.contentConfiguration = UIHostingConfiguration {
                    HStack(spacing: 12) {
                        SectionRowGlyph(section: section)
                        Text(section.title).font(.body.weight(.medium)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 3)
                }
                .margins(.horizontal, 16)
                .margins(.vertical, 8)
                cell.accessories = [.reorder(displayed: .always, options: .init(showsVerticalSeparator: false))]
                cell.automaticallyUpdatesBackgroundConfiguration = false
                var bg = UIBackgroundConfiguration.clear()
                bg.backgroundColor = UIColor { traits in
                    let palette = ColorThemes.shared.current.palette
                    return UIColor(traits.userInterfaceStyle == .dark ? palette.surfaceDark : palette.surfaceLight)
                }
                bg.cornerRadius = 16
                cell.backgroundConfiguration = bg
            }

            let feedbackReg = UICollectionView.CellRegistration<UICollectionViewListCell, Void> { cell, _, _ in
                cell.contentConfiguration = UIHostingConfiguration {
                    HStack(spacing: 12) {
                        MoreFeedbackRowGlyph()
                        Text(L10n.text("Send Feedback")).font(.body.weight(.medium)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 3)
                }
                .margins(.horizontal, 16)
                .margins(.vertical, 8)
                cell.accessories = [.reorder(displayed: .always, options: .init(showsVerticalSeparator: false))]
                cell.automaticallyUpdatesBackgroundConfiguration = false
                var bg = UIBackgroundConfiguration.clear()
                bg.backgroundColor = UIColor { traits in
                    let palette = ColorThemes.shared.current.palette
                    return UIColor(traits.userInterfaceStyle == .dark ? palette.surfaceDark : palette.surfaceLight)
                }
                bg.cornerRadius = 16
                cell.backgroundConfiguration = bg
            }

            let headerReg = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
                elementKind: UICollectionView.elementKindSectionHeader
            ) { cell, _, indexPath in
                let isMore = indexPath.section == Section.more.rawValue
                let title = L10n.text(isMore ? "In More" : "Tab Bar")
                let symbol = isMore ? AppSection.more.icon : "dock.rectangle"
                cell.contentConfiguration = UIHostingConfiguration {
                    Label(title, systemImage: symbol)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .margins(.horizontal, 16)
                .margins(.top, isMore ? 10 : 0)
                .margins(.bottom, 6)
                cell.automaticallyUpdatesBackgroundConfiguration = false
                cell.backgroundConfiguration = .clear()
            }

            let footerReg = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
                elementKind: UICollectionView.elementKindSectionFooter
            ) { [weak self] cell, _, _ in
                let text = self?.parent.footerText ?? ""
                cell.contentConfiguration = UIHostingConfiguration {
                    Text(text)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .margins(.horizontal, 16)
                .margins(.top, 8)
                cell.automaticallyUpdatesBackgroundConfiguration = false
                cell.backgroundConfiguration = .clear()
            }

            let dataSource = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) { collectionView, indexPath, item in
                switch item {
                case .preview:
                    collectionView.dequeueConfiguredReusableCell(using: previewReg, for: indexPath, item: ())
                case .section(let section):
                    collectionView.dequeueConfiguredReusableCell(using: sectionReg, for: indexPath, item: section)
                case .feedback:
                    collectionView.dequeueConfiguredReusableCell(using: feedbackReg, for: indexPath, item: ())
                }
            }
            dataSource.supplementaryViewProvider = { collectionView, kind, indexPath in
                if kind == UICollectionView.elementKindSectionHeader {
                    return collectionView.dequeueConfiguredReusableSupplementary(using: headerReg, for: indexPath)
                }
                return collectionView.dequeueConfiguredReusableSupplementary(using: footerReg, for: indexPath)
            }
            dataSource.reorderingHandlers.canReorderItem = { item in
                if case .preview = item { return false }
                return true
            }
            dataSource.reorderingHandlers.didReorder = { [weak self] transaction in
                self?.handleReorder(transaction)
            }
            self.dataSource = dataSource
        }

        func apply(_ tabs: PhoneTabs, animated: Bool) {
            guard let dataSource else { return }
            let current = dataSource.snapshot()
            let barItems = tabs.bar.map(Item.section)
            let moreItems = MoreFeedbackPlacement.items(tabs.more, position: parent.feedbackPosition,
                                                        hidden: !parent.showsFeedback).map(Item.init)
            if current.sectionIdentifiers == [.preview, .bar, .more],
               current.itemIdentifiers(inSection: .bar) == barItems,
               current.itemIdentifiers(inSection: .more) == moreItems {
                return
            }
            var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
            snapshot.appendSections([.preview, .bar, .more])
            snapshot.appendItems([.preview], toSection: .preview)
            snapshot.appendItems(barItems, toSection: .bar)
            snapshot.appendItems(moreItems, toSection: .more)
            dataSource.apply(snapshot, animatingDifferences: animated)
        }

        private func handleReorder(_ transaction: NSDiffableDataSourceTransaction<Section, Item>) {
            let final = transaction.finalSnapshot
            let proposedBar = final.itemIdentifiers(inSection: .bar).compactMap(\.section)
            let proposedMore = final.itemIdentifiers(inSection: .more).compactMap(\.section)
            let previous = parent.tabs
            let (bar, more) = TabBarReorder.reconcile(
                previousBar: previous.bar,
                previousMore: previous.more,
                proposedBar: proposedBar,
                proposedMore: proposedMore,
                slots: parent.slots
            )
            let next = PhoneTabs(bar: bar, more: more)
            previewModel.bar = next.bar
            parent.tabs = next
            let feedbackInBar = final.itemIdentifiers(inSection: .bar).contains(.feedback)
            if parent.showsFeedback, !proposedBar.isEmpty {
                let finalMore = final.itemIdentifiers(inSection: .more)
                if feedbackInBar {
                    // Send Feedback only lives in More: dropped on the tab bar, it goes to the top of More.
                    parent.feedbackPosition = MoreFeedbackPlacement.position(in: [.feedback] + more.map(MoreItem.section))
                } else if finalMore.contains(.feedback) {
                    // Keep Send Feedback where the editor now shows it.
                    let recorded = MoreFeedbackPlacement.position(in: finalMore.compactMap(\.moreItem))
                    let shown = MoreFeedbackPlacement.items(more, position: recorded, hidden: false)
                    parent.feedbackPosition = MoreFeedbackPlacement.position(in: shown)
                }
            }
            if proposedBar != next.bar || proposedMore != next.more || feedbackInBar {
                Task { @MainActor [weak self] in
                    self?.apply(next, animated: true)
                }
            }
        }

        func collectionView(
            _ collectionView: UICollectionView,
            targetIndexPathForMoveOfItemFromOriginalIndexPath originalIndexPath: IndexPath,
            atCurrentIndexPath currentIndexPath: IndexPath,
            toProposedIndexPath proposedIndexPath: IndexPath
        ) -> IndexPath {
            if dataSource?.itemIdentifier(for: originalIndexPath) == .feedback,
               proposedIndexPath.section != Section.more.rawValue {
                return IndexPath(item: 0, section: Section.more.rawValue)
            }
            if proposedIndexPath.section == Section.preview.rawValue {
                return IndexPath(item: 0, section: Section.bar.rawValue)
            }
            if originalIndexPath.section == Section.bar.rawValue,
               parent.tabs.bar.count <= 1,
               proposedIndexPath.section != Section.bar.rawValue {
                return IndexPath(item: 0, section: Section.bar.rawValue)
            }
            return proposedIndexPath
        }
    }
}

/// Send Feedback's icon in the tab bar editor, as its More row draws it.
private struct MoreFeedbackRowGlyph: View {
    @AppStorage(IconStyle.key) private var iconStyle = IconStyle.kubai
    var body: some View {
        if iconStyle == .kubai {
            GlyphTile(symbol: "k-messages-square-indigo", tint: Brand.indigo, size: 30)
        } else {
            Image(systemName: "bubble.left.and.text.bubble.right.fill")
                .font(.system(size: 18)).foregroundStyle(Brand.indigo)
                .frame(width: 30, height: 30)
        }
    }
}

/// Send Feedback among More's sections, so it is easy to find without going through Settings (#10044).
private struct MoreFeedbackEntry: View {
    let size: MoreLayout
    @Environment(\.openRoute) private var openRoute
    @AppStorage(MoreFeedbackPlacement.hiddenKey) private var feedbackHidden = false
    @AppStorage(IconStyle.key) private var iconStyle = IconStyle.kubai
    private let tint = Brand.indigo

    var body: some View {
        RouteLink { FeedbackView() } label: {
            if size == .medium || size == .small {
                MoreSmallerTile(size: size, title: L10n.text("Send Feedback"), tint: tint) { glyph($0) }
            } else if size == .list {
                HStack(spacing: 12) {
                    glyph(30)
                    Text(L10n.text("Send Feedback")).font(.body.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14).frame(height: 52)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background { RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.primary.opacity(0.06)) }
                .contentShape(.rect(cornerRadius: 14))
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    glyph(42)
                    Spacer(minLength: 0)
                    Text(L10n.text("Send Feedback")).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(14)
                .frame(maxWidth: .infinity, minHeight: 104, maxHeight: .infinity, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(LinearGradient(colors: [tint.opacity(0.24), tint.opacity(0.03)], startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                .contentPanel(cornerRadius: 22)
                .contentShape(.rect(cornerRadius: 22))
            }
        }
        .buttonStyle(LiftButtonStyle())
        .accessibilityIdentifier("more.feedback")
        .contextMenu {
            Button { openRoute?(Route { AnyView(TabBarEditorPage()) }) } label: {
                Label(L10n.text("Edit Tab Bar"), menuIcon: "arrow.up.arrow.down")
            }
            Button {
                withAnimation(ContinuousMotion.rows) { feedbackHidden = true }
            } label: {
                Label(L10n.text("Hide"), menuIcon: "eye.slash")
            }
        }
    }

    @ViewBuilder private func glyph(_ size: CGFloat) -> some View {
        if iconStyle == .kubai {
            GlyphTile(symbol: "k-messages-square-indigo", tint: tint, size: size)
        } else {
            Image(systemName: "bubble.left.and.text.bubble.right.fill")
                .font(.system(size: size * 0.6)).foregroundStyle(tint)
                .frame(width: size, height: size, alignment: .topLeading)
        }
    }
}
#endif
