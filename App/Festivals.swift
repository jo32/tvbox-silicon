import SwiftUI
import TVCore

/// The holidays the website publishes (`website/public/festivals.json`). While one lasts the app wears its colour theme
/// and decorations (unless Holiday Themes is off), snow or confetti falls over Watch Now once a launch, and the Holidays
/// tab, in More unless Holiday Page puts it elsewhere, has its live channels, films, songs and subscriptions. More
/// has a present on it until that page is opened. Holidays switched off leaves all of it out.
@MainActor @Observable final class Festivals {
    static let shared = Festivals()

    /// The holiday on now for this build; nil with Holidays switched off.
    private(set) var current: FestivalFeed.Festival?
    /// Settings › Color Theme › Holidays: off, there is no holiday anywhere in the app.
    var enabled: Bool {
        didSet { defaults.set(enabled, forKey: Keys.enabled); refresh() }
    }
    /// The last holiday whose page was opened.
    private var opened: String?
    /// Settings › Color Theme › Holiday Themes: whether the app wears a holiday's look while it lasts. The viewer's own
    /// choice once they make one; until then the holiday's `appTheme.platforms`, or on everywhere but the Mac.
    var dressesUp: Bool {
        get { savedDressesUp ?? wornByDefault }
        set {
            savedDressesUp = newValue
            defaults.set(newValue, forKey: Keys.dressesUp)
            // Switched back on, it means this holiday too, even after a theme was picked over it.
            if newValue { ColorThemes.shared.allowHoliday() }
            apply()
        }
    }
    private var savedDressesUp: Bool?
    private var wornByDefault: Bool {
        if let worn = current?.appTheme?.worn(on: build.platform) { return worn }
        #if os(macOS)
        // The Mac keeps its window theme unless the feed or the viewer asks for the holiday's.
        return false
        #else
        return true
        #endif
    }
    /// Settings › Color Theme › Holiday Page: where the holiday's page goes while it lasts.
    var placement: FestivalPlacement {
        get { chosenPlacement ?? .usual }
        set {
            chosenPlacement = newValue
            defaults.set(newValue.rawValue, forKey: Keys.placement)
        }
    }
    /// The viewer's own Holiday Page, once they make one.
    private var chosenPlacement: FestivalPlacement?
    /// The holiday's live channels found in the viewer's playlists, in the feed's order; nil until looked for.
    private(set) var liveChannels: [Channel]?
    /// The holiday and the playlists `liveChannels` were found for.
    private var liveKey: String?
    /// The holiday's songs found in the catalogs so far, and those that weren't, by `Song.id`.
    private(set) var songs: [String: MusicTrack] = [:]
    private(set) var missingSongs: Set<String> = []
    /// The song being looked for.
    private(set) var findingSong: String?
    private var playing: Task<Void, Never>?
    private let matcher = MusicPlaylistMatcher()
    /// The holidays whose row the viewer hid from Watch Now.
    private var hiddenShelves: [String]
    /// The holidays that have already celebrated on Watch Now since launch.
    private var celebrated: Set<String> = []
    /// The website's own tabs on now (a yearly review, an activity), each in an `AppSection.activities` slot. They have
    /// nothing to do with the Holidays switch.
    private(set) var activities: [FestivalFeed.WebTab] = []
    /// Where the viewer moved each tab, by its id; `off` is hidden.
    private var activityPlaces: [String: String]
    /// The tabs whose page was opened, for More's New badge.
    private var openedActivities: [String]
    /// A debug build reading a test feed also opens pages from a server on this machine.
    private(set) var testsLocally = false
    private var feed: FestivalFeed
    private let cache: FeedCache<FestivalFeed>
    private let build: MessageFeed.Build
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        self.defaults = defaults
        var address = FestivalFeed.address
        #if DEBUG
        // QA: `-qaFestivalFeed <url>` reads another feed (a file:// path works on simulators).
        if let value = defaults.string(forKey: "qaFestivalFeed"), let url = URL(string: value) { address = url; testsLocally = true }
        #endif
        build = .app(defaults: defaults, bundle: bundle)
        cache = FeedCache(name: "festivals", address: address, empty: FestivalFeed(festivals: []), defaults: defaults)
        feed = cache.feed
        activityPlaces = defaults.dictionary(forKey: Keys.activityPlaces) as? [String: String] ?? [:]
        openedActivities = defaults.stringArray(forKey: Keys.openedActivities) ?? []
        savedDressesUp = defaults.object(forKey: Keys.dressesUp) as? Bool
        hiddenShelves = defaults.stringArray(forKey: Keys.hiddenShelves) ?? []
        chosenPlacement = defaults.string(forKey: Keys.placement).flatMap(FestivalPlacement.init(rawValue:))
        enabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
        #if os(iOS)
        // Hide or Show Sections once kept its Holidays switch with the other sections', where nothing read it (#9490):
        // switched off there, the page is off.
        var hidden = (defaults.string(forKey: Store.userHiddenSectionsKey) ?? "").split(separator: ",").map(String.init)
        if let index = hidden.firstIndex(of: AppSection.festival.rawValue) {
            hidden.remove(at: index)
            defaults.set(hidden.joined(separator: ","), forKey: Store.userHiddenSectionsKey)
            if (chosenPlacement ?? .usual).tab != nil {
                chosenPlacement = .off
                defaults.set(FestivalPlacement.off.rawValue, forKey: Keys.placement)
            }
        }
        #endif
        opened = defaults.string(forKey: Keys.opened)
        refresh()
    }

    /// The holiday whose look the app wears now.
    var dressedStyle: FestivalFeed.Style? { dressesUp ? current?.style : nil }
    /// Whether `theme`'s ornaments go over page backgrounds: always for a holiday theme the viewer picked, as the feed
    /// says while the app wears the holiday's.
    func drawsOrnaments(_ theme: ColorTheme) -> Bool {
        guard ColorThemes.shared.holiday == theme, let current else { return true }
        return current.appTheme?.ornaments != false
    }
    /// Watch Now's holiday row, when Holiday Page puts it there, until the viewer hides it.
    var shelf: FestivalFeed.Festival? {
        guard placement == .watchNow else { return nil }
        return current.flatMap { hiddenShelves.contains($0.id) ? nil : $0 }
    }
    /// Where the Holidays tab is now: nowhere outside a holiday, or when Holiday Page puts the holiday elsewhere.
    var tab: HolidayTab.Place? {
        current == nil ? nil : placement.tab
    }
    /// Whether the holiday's page hasn't been opened yet, for the badge on More.
    var isNew: Bool { current != nil && current?.id != opened }
    func markOpened(_ festival: FestivalFeed.Festival) {
        guard opened != festival.id else { return }
        opened = festival.id
        defaults.set(festival.id, forKey: Keys.opened)
    }

    /// A sidebar's or tab bar's sections with the Holidays tab put where it goes. Dragging it in Edit Tab Bar saves its
    /// place in the order and sets Holiday Page to match (`HolidayTab`).
    func placing(_ sections: [AppSection]) -> [AppSection] {
        let placed = placedActivities.reduce(HolidayTab.order(.festival, at: tab, in: sections)) { HolidayTab.order($1.section, at: $1.place, in: $0) }
        #if os(iOS)
        return movedActivities.reduce(placed) { HolidayTab.insert($1.section, at: $1.spot, in: $0) }
        #else
        return placed
        #endif
    }

    #if os(iOS)
    /// The phone's tab bar and More with the Holidays tab put where it goes.
    func placing(_ tabs: PhoneTabs, slots: Int) -> PhoneTabs {
        let placed = HolidayTab.arrange(.festival, at: tab, bar: tabs.bar, more: tabs.more, slots: slots)
        // One visiting tab at a time in the bar, the holiday's first: another would push that one out. The rest are in More.
        var all = placedActivities.reduce(placed) { tabs, activity in
            let taken = tabs.bar.contains { $0 == .festival || AppSection.activities.contains($0) }
            return HolidayTab.arrange(activity.section, at: taken ? .more : activity.place, bar: tabs.bar, more: tabs.more, slots: slots)
        }
        all = movedActivities.reduce(all) { tabs, activity in
            let taken = tabs.bar.contains { $0 == .festival || AppSection.activities.contains($0) }
            var spot = activity.spot
            if taken, case .bar(let index) = spot, index < slots { spot = .more(0) }
            return HolidayTab.insert(activity.section, at: spot, bar: tabs.bar, more: tabs.more, slots: slots)
        }
        return PhoneTabs(bar: all.bar, more: all.more, trimmed: tabs.trimmed)
    }
    #endif

    /// The website's tab in `section`; nil when that slot is empty.
    func activity(in section: AppSection) -> FestivalFeed.WebTab? {
        AppSection.activities.firstIndex(of: section).flatMap { activities.indices.contains($0) ? activities[$0] : nil }
    }
    func isShown(_ activity: FestivalFeed.WebTab) -> Bool { activityPlaces[activity.id] != "off" }
    func show(_ activity: FestivalFeed.WebTab, _ shown: Bool) { move(activity, to: shown ? nil : "off") }
    /// The slots of the tabs that aren't hidden and where each goes, in the order to put them in.
    private var placedActivities: [(section: AppSection, place: HolidayTab.Place)] {
        let shown = zip(AppSection.activities, activities).filter { isShown($0.1) && spot(of: $0.1) == nil }.map { section, activity in
            let place: HolidayTab.Place = switch activityPlaces[activity.id] ?? activity.place {
            case "first": .first
            case "last": .last
            default: .more
            }
            return (section: section, place: place)
        }
        // Each one put first, or on top of More, goes above the one before it.
        #if os(iOS)
        return shown.filter { $0.place == .last } + shown.filter { $0.place != .last }.reversed()
        #else
        return shown.filter { $0.place != .first } + shown.filter { $0.place == .first }.reversed()
        #endif
    }
    #if os(iOS)
    /// The tabs the viewer dragged to a place of their own in Edit Tab Bar, in the order to put them in.
    private var movedActivities: [(section: AppSection, spot: HolidayTab.Spot)] {
        func order(_ spot: HolidayTab.Spot) -> Int { switch spot { case .bar(let index), .more(let index): index } }
        return zip(AppSection.activities, activities).compactMap { section, activity in spot(of: activity).map { (section, $0) } }
            .sorted { order($0.spot) < order($1.spot) }
    }
    /// Edit Tab Bar was used: a website tab dragged somewhere else stays there, at that very place (#11614). Its slot is never
    /// in the saved order. A sidebar is one list, with no More.
    func keepActivityPlaces(from before: PhoneTabs, to after: PhoneTabs) {
        for (section, activity) in zip(AppSection.activities, activities) where isShown(activity) {
            guard let spot = HolidayTab.Spot(of: section, bar: after.bar, more: after.more),
                  spot != HolidayTab.Spot(of: section, bar: before.bar, more: before.more) else { continue }
            move(activity, to: spot.saved)
        }
    }
    #endif
    /// Only the phone's and iPad's editor saves one; anywhere else a tab goes where its feed puts it.
    private func spot(of activity: FestivalFeed.WebTab) -> HolidayTab.Spot? {
        #if os(iOS)
        activityPlaces[activity.id].flatMap { HolidayTab.Spot($0) }
        #else
        nil
        #endif
    }
    private func move(_ activity: FestivalFeed.WebTab, to place: String?) {
        activityPlaces[activity.id] = place
        defaults.set(activityPlaces, forKey: Keys.activityPlaces)
    }
    func isNew(_ section: AppSection) -> Bool { activity(in: section).map { !openedActivities.contains($0.id) } ?? false }
    func markOpened(_ activity: FestivalFeed.WebTab) {
        guard !openedActivities.contains(activity.id) else { return }
        openedActivities = Array((openedActivities + [activity.id]).suffix(50))
        defaults.set(openedActivities, forKey: Keys.openedActivities)
    }

    /// Finds the holiday's live channels in `sources`' playlists, once for the holiday and those playlists. A channel
    /// none of them has plays from the feed's own address, when it gives one.
    func findLive(in sources: [LiveSource]) async {
        guard let festival = current, let wanted = festival.live, !wanted.isEmpty else { liveChannels = []; return }
        let playlists = sources.filter { !$0.isBuiltIn }
        let key = festival.id + "|" + playlists.map(\.id).joined(separator: ",")
        guard key != liveKey else { return }
        liveKey = key
        // Six playlists at a time, and only the channels that match are kept from each as it arrives: a
        // viewer can have dozens of playlists of thousands of channels, and fetching them all at once
        // held every list whole in memory to find a handful.
        var lists: [String: [Channel]] = [:]
        await withTaskGroup(of: (String, [Channel]).self) { group in
            var pending = playlists.makeIterator()
            func next() {
                guard !Task.isCancelled, let source = pending.next() else { return }
                group.addTask { (source.id, (try? await HTTPClient().channels(source)) ?? []) }
            }
            for _ in 0..<6 { next() }
            for await (id, list) in group {
                lists[id] = list.filter { found in wanted.contains { $0.matches(found.name) } }
                next()
            }
        }
        // The page went away before the playlists came: look again next time rather than keep an empty answer.
        guard !Task.isCancelled else { if liveKey == key { liveKey = nil }; return }
        // Only the channels found are kept: a playlist can list thousands.
        let all = playlists.lazy.flatMap { lists[$0.id] ?? [] }
        liveChannels = wanted.compactMap { channel in
            if let found = all.first(where: { channel.matches($0.name) }) { return found }
            return channel.url.map { Channel(name: channel.name, group: festival.title.text(), url: $0, logo: channel.logo) }
        }
    }

    /// Plays the holiday's songs from `start` on: the first as soon as it is found, the rest after it as they are, while
    /// the queue is still the one this started.
    func playSongs(_ list: [FestivalFeed.Song], from start: Int, on music: MusicPlaybackSession) {
        playing?.cancel()
        playing = Task {
            var first: MusicTrack?
            for song in list[start...] {
                let found = await track(for: song)
                if Task.isCancelled { return }
                guard let track = found else { continue }
                if let first {
                    guard music.queue?.tracks.contains(first) == true else { return }
                    music.addToUpNext([track])
                } else {
                    music.play(MusicQueue(tracks: [track]))
                    first = track
                }
            }
        }
    }

    private func track(for song: FestivalFeed.Song) async -> MusicTrack? {
        if let track = songs[song.id] { return track }
        guard !missingSongs.contains(song.id) else { return nil }
        findingSong = song.id
        let match = await matcher.match(song.importSong)
        if findingSong == song.id { findingSong = nil }
        guard let track = match.track, match.state == .matched || match.state == .unsure else {
            missingSongs.insert(song.id)
            return nil
        }
        songs[song.id] = track
        return track
    }
    /// The subscriptions the holiday offers this build.
    func offers(_ festival: FestivalFeed.Festival) -> [FestivalFeed.Offer] {
        festival.subscriptions?.filter { $0.offered(to: build) } ?? []
    }

    /// Asks whether the feed changed at most every quarter hour (`force` asks anyway). Between checks the saved copy
    /// decides, so a holiday starts and ends on time without the network.
    func check(force: Bool = false) async {
        await cache.check(force: force)
        if feed != cache.feed { feed = cache.feed }
        refresh()
    }

    func hideShelf() {
        guard let id = current?.id, !hiddenShelves.contains(id) else { return }
        hiddenShelves = Array((hiddenShelves + [id]).suffix(50))
        defaults.set(hiddenShelves, forKey: Keys.hiddenShelves)
    }

    /// Whether Watch Now should celebrate the holiday now: once a launch.
    func celebrates(_ festival: FestivalFeed.Festival) -> Bool {
        guard dressesUp, festival.appTheme?.snowfall != false, !celebrated.contains(festival.id) else { return false }
        celebrated.insert(festival.id)
        return true
    }

    private func refresh() {
        #if os(tvOS)
        // Apple TV can't show a web page: only the tab the app draws itself.
        let tabs = Array(feed.tabs(for: build, limit: .max, local: testsLocally).filter(\.isYearInReview).prefix(1))
        #else
        let tabs = feed.tabs(for: build, limit: AppSection.activities.count, local: testsLocally)
        #endif
        if tabs != activities {
            AppSection.shownActivities.withLock { $0 = tabs }
            activities = tabs
        }
        let next = enabled ? feed.current(for: build) : nil
        if next != current {
            current = next
            liveChannels = nil; liveKey = nil
        }
        apply()
    }

    private func apply() {
        ColorThemes.shared.wear(dressedStyle.map(ColorTheme.init), festival: current?.id)
    }

    private enum Keys {
        static let dressesUp = "festivals.dressUp"
        static let hiddenShelves = "festivals.hiddenShelves"
        static let placement = "festivals.placement"
        static let enabled = "festivals.enabled"
        static let opened = "festivals.opened"
        static let activityPlaces = "festivals.activityPlaces"
        static let openedActivities = "festivals.openedActivities"
    }
}

/// A website feed kept in defaults with the validator it came with, asked again at most every quarter hour; unchanged,
/// the answer is a 304 without a body. Messages and holidays both read theirs this way.
@MainActor final class FeedCache<Feed: Codable & Sendable & Equatable> {
    private(set) var feed: Feed
    private let name: String
    private let address: URL
    private let defaults: UserDefaults
    private var checking = false
    private var lastChecked: Date?
    private static var interval: TimeInterval { 15 * 60 }

    /// `name` prefixes the defaults keys ("messages" keeps the keys messages always had).
    init(name: String, address: URL, empty: Feed, defaults: UserDefaults) {
        self.name = name; self.address = address; self.defaults = defaults
        feed = Self.saved(name, defaults).flatMap { try? JSONDecoder().decode(Feed.self, from: $0) } ?? empty
        #if os(tvOS)
        if defaults.object(forKey: "\(name).feed") != nil { defaults.removeObject(forKey: "\(name).feed") }
        #endif
        // A new build asks right away.
        if defaults.string(forKey: "\(name).build") == Self.build { lastChecked = defaults.object(forKey: "\(name).lastChecked") as? Date }
    }
    /// The saved feed: in the settings, or a file on Apple TV, which ends an app whose settings come to about 1 MB (`PackedLists`).
    private static func saved(_ name: String, _ defaults: UserDefaults) -> Data? {
        #if os(tvOS)
        try? Data(contentsOf: .keptFiles.appending(path: "\(name).feed.json"))
        #else
        defaults.data(forKey: "\(name).feed")
        #endif
    }
    private func save(_ data: Data?) {
        #if os(tvOS)
        try? data?.write(to: .keptFiles.appending(path: "\(name).feed.json"), options: .atomic)
        #else
        defaults.set(data, forKey: "\(name).feed")
        #endif
    }
    private static var build: String {
        ["CFBundleShortVersionString", "CFBundleVersion"].map { Bundle.main.infoDictionary?[$0] as? String ?? "" }.joined(separator: "-")
    }

    func check(force: Bool = false) async {
        guard !checking else { return }
        if !force, let lastChecked, Date().timeIntervalSince(lastChecked) < Self.interval { return }
        checking = true
        defer { checking = false }
        do {
            // The validator only counts with the saved copy it names, and only for the build that saved it: an older one
            // left out what it didn't know, and "unchanged" kept Year in Review away after an update (#10987).
            let known = Self.saved(name, defaults) == nil || defaults.string(forKey: "\(name).build") != Self.build ? nil
                : defaults.data(forKey: "\(name).validator").flatMap { try? JSONDecoder().decode(MessageFeed.Validator.self, from: $0) }
            if case .changed(let fetched, let validator) = try await FeedFile<Feed>.fetch(address, ifChangedFrom: known, session: .shared) {
                feed = fetched
                save(try? JSONEncoder().encode(fetched))
                defaults.set(try? JSONEncoder().encode(validator), forKey: "\(name).validator")
                defaults.set(Self.build, forKey: "\(name).build")
            }
            lastChecked = Date()
            defaults.set(lastChecked, forKey: "\(name).lastChecked")
        } catch {
            Diagnostics.shared.record(.warning, name, "\(name).json check failed: \(error.localizedDescription)")
        }
    }
}

extension MessageFeed.Build {
    /// This app, as a feed entry aims at it.
    @MainActor static func app(defaults: UserDefaults = .standard, bundle: Bundle = .main) -> Self {
        var version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        var number = Int(bundle.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
        #if DEBUG
        // QA: `-qaVersion 1.7.7` and `-qaBuild 27` pretend to be another build.
        if let value = defaults.string(forKey: "qaVersion") { version = value }
        if defaults.object(forKey: "qaBuild") != nil { number = defaults.integer(forKey: "qaBuild") }
        #endif
        return Self(appStore: Distribution.isAppStore, version: version, number: number)
    }
}

extension FestivalFeed.Style {
    /// The holiday's Kubai artwork, the first one moving (Assets.xcassets/Kubai).
    var icons: [String] {
        switch self {
        case .christmas: ["k-tree-pine-green", "k-gift-red", "k-snowman-blue", "k-snowflake-cyan"]
        case .newYear: ["k-party-popper-amber", "k-rocket-pink", "k-sparkles-indigo", "k-bell-ring-amber"]
        case .springFestival: ["k-flame-red", "k-gift-red", "k-bell-ring-amber", "k-rocket-pink"]
        }
    }
}

/// Settings › Color Theme › Holiday Page: a tab of its own, first or last; in More; a row on Watch Now; or nowhere.
/// Dragging the Holidays tab in Edit Tab Bar sets this too.
enum FestivalPlacement: String, CaseIterable, Identifiable {
    case first, last, more, watchNow, off
    var id: String { rawValue }
    /// Its page's place among the sections; nil when it isn't one of them.
    var tab: HolidayTab.Place? {
        switch self {
        case .first: .first
        case .last: .last
        case .more: .more
        case .watchNow, .off: nil
        }
    }
    /// Until the viewer picks one: More, or the end of the sidebar where there is no More.
    static var usual: FestivalPlacement { offered.contains(.more) ? .more : .last }
    var title: String {
        switch self {
        case .first: L10n.text("First Tab")
        case .last: L10n.text("Last Tab")
        case .more: L10n.text("In More")
        case .watchNow: L10n.text("On Watch Now")
        case .off: L10n.text("Off")
        }
    }
    /// The places this device has: only iPhone and iPad have More.
    static var offered: [FestivalPlacement] {
        #if os(iOS)
        allCases
        #else
        allCases.filter { $0 != .more }
        #endif
    }
    var next: FestivalPlacement { Self.offered[((Self.offered.firstIndex(of: self) ?? 0) + 1) % Self.offered.count] }
}
