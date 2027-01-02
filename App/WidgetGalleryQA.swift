#if DEBUG && (os(iOS) || os(macOS))
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import WidgetData
import WidgetKit

/// `-qaWidgetGallery <folder>`: draws every widget in every size, light and dark, plus its empty, locked and
/// not-set-up states, into one PNG per widget, then writes done.txt. The views are the extension's own
/// (Widgets/Shared); the app draws them, since a simulator can't screenshot a widget on its own.
/// `-qaWidgetGallerySource snapshot` draws the App Group's real snapshot (what the app wrote) instead of samples, and
/// `-qaWidgetGalleryLanguage zh-Hans` (or any of the five) picks the widgets' language.
@MainActor enum WidgetGalleryQA {
    static func runIfAsked() async -> Bool {
        guard let folder = UserDefaults.standard.string(forKey: "qaWidgetGallery") else { return false }
        let output = URL(fileURLWithPath: folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        // Let the first frame settle, so the app's own startup doesn't race the renders.
        try? await Task.sleep(for: .seconds(1))
        var log = ["container: \(WidgetStorage.appGroup()?.root.path ?? "none")"]
        for spec in specs {
            let sheet = Sheet(spec: spec, states: states(for: spec))
            let renderer = ImageRenderer(content: sheet)
            renderer.scale = 2
            if let image = renderer.cgImage, write(image, to: output.appendingPathComponent(spec.name + ".png")) {
                log.append("\(spec.name): \(image.width)x\(image.height)")
            } else {
                log.append("\(spec.name): FAILED")
            }
        }
        if let storage = WidgetStorage.appGroup(), let shared = storage.readShared() {
            let library = WidgetLibrary.load(storage)
            log.append("snapshot: profile \(shared.currentProfile), \(library.items(.watching).count) watching, \(library.items(.favorites).count) favorites, "
                       + "\(library.items(.channels).count) channels, \(library.items(.comics).count) comics, \(library.items(.novels).count) novels, "
                       + "\(library.items(.upNext).count) up next, \(library.items(.airingToday).count) airing today, "
                       + "now playing: \(library.nowPlaying?.title ?? "-"), images: \(storage.referencedImages().count)")
        }
        try? (log.joined(separator: "\n") + "\n").write(to: output.appendingPathComponent("done.txt"), atomically: true, encoding: .utf8)
        return true
    }

    /// `-qaWidgetLink <yingxia://widget/...>`: follows a widget's link a few seconds after launch, as a tap on the widget
    /// would (`simctl openurl` asks "Open in Yingxia?" first).
    static func openLinkIfAsked(_ store: Store) async {
        guard let text = UserDefaults.standard.string(forKey: "qaWidgetLink"), let url = URL(string: text) else { return }
        try? await Task.sleep(for: .seconds(4))
        _ = WidgetBridge.handle(url, store: store)
    }

    struct Spec {
        let name: String
        let families: [WidgetFamily]
        let view: @MainActor (YingxiaEntry, WidgetFamily) -> AnyView
    }

    struct State: Identifiable {
        let id: String
        let entry: YingxiaEntry
        let scheme: ColorScheme
        /// Every family, or just the first (the empty and locked states).
        let allFamilies: Bool
    }

    #if os(iOS)
    private static let ring: [WidgetFamily] = [.accessoryCircular], card: [WidgetFamily] = [.accessoryRectangular], line: [WidgetFamily] = [.accessoryInline]
    #else
    private static let ring: [WidgetFamily] = [], card: [WidgetFamily] = [], line: [WidgetFamily] = []
    #endif

    static var specs: [Spec] {
        [
            Spec(name: "continue-watching", families: [.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge] + ring + card + line) {
                AnyView(WidgetListView(spec: .watching($0.strings), entry: $0, family: $1))
            },
            Spec(name: "comics", families: [.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge] + ring + card) {
                AnyView(WidgetListView(spec: .comics($0.strings), entry: $0, family: $1))
            },
            Spec(name: "novels", families: [.systemSmall, .systemMedium, .systemLarge] + card) {
                AnyView(WidgetListView(spec: .novels($0.strings), entry: $0, family: $1))
            },
            Spec(name: "up-next", families: [.systemSmall, .systemMedium, .systemLarge] + card + line) {
                AnyView(WidgetListView(spec: .upNext($0.strings, airing: false), entry: $0, family: $1))
            },
            Spec(name: "airing-today", families: [.systemSmall, .systemMedium, .systemLarge] + card + line) {
                AnyView(WidgetListView(spec: .upNext($0.strings, airing: true), entry: $0, family: $1))
            },
            Spec(name: "favorites", families: [.systemMedium, .systemLarge, .systemExtraLarge]) { AnyView(WidgetPosterWall(entry: $0, family: $1)) },
            Spec(name: "live-tv", families: [.systemSmall, .systemMedium, .systemLarge]) { AnyView(WidgetChannelGrid(entry: $0, family: $1)) },
            Spec(name: "now-playing", families: [.systemSmall, .systemMedium] + ring + card) { AnyView(WidgetNowPlayingView(entry: $0, family: $1)) },
            Spec(name: "liked-songs", families: [.systemSmall, .systemMedium, .systemLarge]) { AnyView(WidgetLikedSongsView(entry: $0, family: $1)) },
            Spec(name: "quick-actions", families: [.systemSmall, .systemMedium]) { AnyView(WidgetQuickActionsView(entry: $0, family: $1)) },
            Spec(name: "dashboard", families: [.systemMedium, .systemLarge, .systemExtraLarge]) {
                AnyView(WidgetDashboardView(entry: $0, family: $1))
            },
        ]
    }

    private static func states(for spec: Spec) -> [State] {
        let language = UserDefaults.standard.string(forKey: "qaWidgetGalleryLanguage")
        func entry(_ library: WidgetLibrary, _ images: WidgetImageSet = WidgetImageSet()) -> YingxiaEntry {
            var library = library
            if let language {
                var shared = library.shared ?? WidgetSharedSnapshot(currentProfile: "main", profiles: [])
                shared.language = language
                library.shared = shared
            }
            return YingxiaEntry(date: Date(), library: library, images: images)
        }
        if UserDefaults.standard.string(forKey: "qaWidgetGallerySource") == "snapshot" {
            let storage = WidgetStorage.appGroup()
            let library = WidgetLibrary.load(storage)
            var items: [WidgetItem] = []
            for list in WidgetList.allCases { items += library.items(list) }
            let real = entry(library, WidgetImageSet.load(items, extra: [library.nowPlaying?.image], from: storage))
            return [State(id: "Snapshot, light", entry: real, scheme: .light, allFamilies: true),
                    State(id: "Snapshot, dark", entry: real, scheme: .dark, allFamilies: true)]
        }
        let sample = entry(WidgetSamples.library(), WidgetSamples.images)
        let profile = WidgetProfile(id: "main", name: "Main")
        let emptyShared = WidgetSharedSnapshot(currentProfile: "main", profiles: [profile])
        let empty = entry(WidgetLibrary(shared: emptyShared, profile: WidgetProfileSnapshot(profile: profile)))
        var lockedShared = emptyShared
        lockedShared.appLocked = true
        let locked = entry(WidgetLibrary(shared: lockedShared, profile: WidgetProfileSnapshot(profile: profile, locked: true)))
        var paused = WidgetSamples.library(playing: false)
        paused.nowPlaying?.isPrivate = spec.name == "now-playing"
        var states = [State(id: "Light", entry: sample, scheme: .light, allFamilies: true),
                      State(id: "Dark", entry: sample, scheme: .dark, allFamilies: true)]
        if spec.name == "dashboard" {
            // What is missing leaves its room to the rest.
            func without(_ name: String, _ change: (inout WidgetLibrary) -> Void) {
                var library = WidgetSamples.library()
                change(&library)
                states.append(State(id: name, entry: entry(library, WidgetSamples.images), scheme: .dark, allFamilies: true))
            }
            without("Nothing being watched") { $0.profile?.watching = [] }
            without("No channels, no reading") { $0.profile?.channels = []; $0.shared?.comics = []; $0.shared?.novels = [] }
            without("Only watching and channels") { $0.profile?.upNext = []; $0.shared?.airingToday = []; $0.shared?.comics = []; $0.shared?.novels = [] }
            without("One of each") { $0.profile?.watching.removeLast(5); $0.profile?.upNext.removeLast(7); $0.profile?.channels.removeLast(11); $0.shared?.comics = []; $0.shared?.novels.removeLast(7) }
        }
        if spec.name == "now-playing" {
            states.append(State(id: "Incognito, paused", entry: entry(paused, WidgetSamples.images), scheme: .dark, allFamilies: false))
        }
        states += [State(id: "Empty", entry: empty, scheme: .dark, allFamilies: false),
                   State(id: "Empty, light", entry: empty, scheme: .light, allFamilies: false),
                   State(id: "Locked", entry: locked, scheme: .dark, allFamilies: false),
                   State(id: "Not set up", entry: entry(WidgetLibrary()), scheme: .light, allFamilies: false)]
        return states
    }

    /// One widget's sheet: a row per state, a column per size.
    struct Sheet: View {
        let spec: Spec
        let states: [State]

        var body: some View {
            VStack(alignment: .leading, spacing: 18) {
                Text(spec.name).font(.system(size: 20, weight: .bold)).foregroundStyle(.black)
                ForEach(states) { state in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(state.id).font(.system(size: 12, weight: .medium)).foregroundStyle(.black.opacity(0.6))
                        HStack(alignment: .top, spacing: 18) {
                            ForEach(Array((state.allFamilies ? spec.families : [spec.families.first { $0 == .systemMedium } ?? spec.families[0]]).enumerated()), id: \.offset) { _, family in
                                tile(state, family)
                            }
                        }
                    }
                }
            }
            .padding(24)
            .background(Color(white: 0.86))
        }

        private func tile(_ state: State, _ family: WidgetFamily) -> some View {
            let size = WidgetMetrics.gallerySize(family)
            let accessory = ![.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge].contains(family)
            return spec.view(state.entry, family)
                .widgetEnvironment(state.entry)
                .environment(\.widgetGallery, true)
                .environment(\.colorScheme, accessory ? .dark : state.scheme)
                .foregroundStyle(accessory ? Color.white : Color.primary)
                .frame(width: size.width, height: size.height)
                .background(accessory ? AnyShapeStyle(LinearGradient(colors: [Color(red: 0.12, green: 0.16, blue: 0.3), Color(red: 0.3, green: 0.18, blue: 0.35)], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(Color.clear))
                .clipShape(RoundedRectangle(cornerRadius: accessory ? 12 : 22, style: .continuous))
                .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
        }
    }

    private static func write(_ image: CGImage, to file: URL) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }
}
#endif
