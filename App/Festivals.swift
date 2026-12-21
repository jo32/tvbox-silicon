import SwiftUI
import TVCore

/// The holidays the website publishes (`website/public/festivals.json`). While one lasts the app wears its colour theme
/// and decorations (unless Holiday Themes is off), snow or confetti falls over Watch Now once a launch, and Watch Now
/// opens with the holiday's greeting, its picks and the subscriptions it offers.
@MainActor @Observable final class Festivals {
    static let shared = Festivals()

    /// The holiday on now for this build.
    private(set) var current: FestivalFeed.Festival?
    /// Settings › Color Theme › Holiday Themes: whether the app wears a holiday's look while it lasts.
    var dressesUp: Bool {
        didSet {
            guard dressesUp != oldValue else { return }
            defaults.set(dressesUp, forKey: Keys.dressesUp)
            // Switched back on, it means this holiday too, even after a theme was picked over it.
            if dressesUp { ColorThemes.shared.allowHoliday() }
            apply()
        }
    }
    /// The holidays whose row the viewer hid from Watch Now.
    private var hiddenShelves: [String]
    /// The holidays that have already celebrated on Watch Now since launch.
    private var celebrated: Set<String> = []
    private var feed: FestivalFeed
    private let cache: FeedCache<FestivalFeed>
    private let build: MessageFeed.Build
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        self.defaults = defaults
        var address = FestivalFeed.address
        #if DEBUG
        // QA: `-qaFestivalFeed <url>` reads another feed (a file:// path works on simulators).
        if let value = defaults.string(forKey: "qaFestivalFeed"), let url = URL(string: value) { address = url }
        #endif
        build = .app(defaults: defaults, bundle: bundle)
        cache = FeedCache(name: "festivals", address: address, empty: FestivalFeed(festivals: []), defaults: defaults)
        feed = cache.feed
        dressesUp = defaults.object(forKey: Keys.dressesUp) as? Bool ?? true
        hiddenShelves = defaults.stringArray(forKey: Keys.hiddenShelves) ?? []
        refresh()
    }

    /// The holiday whose look the app wears now.
    var dressedStyle: FestivalFeed.Style? { dressesUp ? current?.style : nil }
    /// Watch Now's holiday row, until the viewer hides it.
    var shelf: FestivalFeed.Festival? { current.flatMap { hiddenShelves.contains($0.id) ? nil : $0 } }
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
        guard dressesUp, !celebrated.contains(festival.id) else { return false }
        celebrated.insert(festival.id)
        return true
    }

    private func refresh() {
        let next = feed.current(for: build)
        if next != current { current = next }
        apply()
    }

    private func apply() {
        ColorThemes.shared.wear(dressedStyle.map(ColorTheme.init), festival: current?.id)
    }

    private enum Keys {
        static let dressesUp = "festivals.dressUp"
        static let hiddenShelves = "festivals.hiddenShelves"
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
        feed = defaults.data(forKey: "\(name).feed").flatMap { try? JSONDecoder().decode(Feed.self, from: $0) } ?? empty
        lastChecked = defaults.object(forKey: "\(name).lastChecked") as? Date
    }

    func check(force: Bool = false) async {
        guard !checking else { return }
        if !force, let lastChecked, Date().timeIntervalSince(lastChecked) < Self.interval { return }
        checking = true
        defer { checking = false }
        do {
            // The validator only counts with the saved copy it names.
            let known = defaults.data(forKey: "\(name).feed") == nil ? nil
                : defaults.data(forKey: "\(name).validator").flatMap { try? JSONDecoder().decode(MessageFeed.Validator.self, from: $0) }
            if case .changed(let fetched, let validator) = try await FeedFile<Feed>.fetch(address, ifChangedFrom: known, session: .shared) {
                feed = fetched
                defaults.set(try? JSONEncoder().encode(fetched), forKey: "\(name).feed")
                defaults.set(try? JSONEncoder().encode(validator), forKey: "\(name).validator")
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
