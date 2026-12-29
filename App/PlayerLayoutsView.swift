import SwiftUI
import TVCore

#if os(iOS)
/// Sources › Player Layouts: how the video player's controls are arranged on iPhone and iPad. The app's own layout, and
/// scripts added by address (Docs/player-layouts.md), one in use at a time.
struct PlayerLayoutsView: View {
    @State private var address = ""
    @State private var adding = false
    @State private var updating: String?
    @State private var failure: String?
    @State private var copied = false
    @StoredSetting(NewPlayerControls.key) private var newControls = NewPlayerControls.standard

    private var library: PlayerLayoutLibrary { .shared }

    var body: some View {
        Form {
            Section {
                row(nil, name: L10n.text("Standard"), detail: nil)
                ForEach(library.items) { item in
                    row(item.id, name: item.name, detail: item.author.isEmpty ? item.address.host() : item.author)
                        .swipeActions {
                            Button(L10n.text("Remove"), role: .destructive) { library.remove(item.id) }
                            Button(L10n.text("Update")) { update(item) }.tint(.blue)
                        }
                        .contextMenu {
                            Button { update(item) } label: { Label(L10n.text("Update"), menuIcon: "arrow.clockwise") }
                            Button { UIPasteboard.general.string = item.address.absoluteString } label: { Label(L10n.text("Copy Address"), menuIcon: "doc.on.doc") }
                            Button(role: .destructive) { library.remove(item.id) } label: { Label(L10n.text("Remove"), menuIcon: "trash") }
                        }
                }
            } footer: {
                if let failed = library.failure {
                    Text(L10n.text("The player shows the standard layout. %@", failed)).foregroundStyle(Brand.rose)
                } else if !newControls {
                    Text(L10n.text("Layouts need New Player Controls, in Settings › Playback.")).foregroundStyle(Brand.amber)
                } else {
                    Text(L10n.text("The controls of the video player on iPhone and iPad."))
                }
            }
            Section {
                TextField(L10n.text("Layout Address"), text: $address, prompt: Text("https://…"))
                    .keyboardType(.URL).textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(add)
                    .accessibilityIdentifier("playerLayouts.address")
                SettingsActionRow(symbol: "plus", tint: .green, title: L10n.text("Add"), busy: adding) { add() }
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || adding)
                    .accessibilityIdentifier("playerLayouts.add")
            } header: {
                Text(L10n.text("Add a Layout"))
            } footer: {
                if let failure { Text(failure).foregroundStyle(Brand.rose) } else {
                    Text(L10n.text("A layout only arranges the player. It can't use the network, your files or your accounts, and doesn't know what you watch."))
                }
            }
            Section {
                SettingsActionRow(symbol: copied ? "checkmark" : "doc.on.doc", tint: .blue, title: L10n.text(copied ? "Copied" : "Copy Template")) {
                    UIPasteboard.general.string = PlayerLayoutLibrary.template
                    copied = true
                }
                .accessibilityIdentifier("playerLayouts.template")
            } header: {
                Text(L10n.text("Make Your Own"))
            } footer: {
                Text(L10n.text("The template is the standard layout as a script. Change it, put the file on a web address and add that address here."))
            }
        }
        .formStyle(.grouped)
        .navigationTitle(L10n.text("Player Layouts"))
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }

    private func row(_ id: String?, name: String, detail: String?) -> some View {
        Button { library.choose(id) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).foregroundStyle(.primary)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
                if let id, updating == id { ProgressView() }
                else if library.chosen == id { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(library.chosen == id ? .isSelected : [])
    }

    private func add() {
        guard !adding, !address.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        adding = true; failure = nil
        Task {
            do { try await library.add(address); address = "" }
            catch { failure = L10n.text("The layout wasn't added. %@", error.localizedDescription) }
            adding = false
        }
    }

    private func update(_ item: PlayerLayoutLibrary.Item) {
        guard updating == nil else { return }
        updating = item.id; failure = nil
        Task {
            do { try await library.update(item.id) }
            catch { failure = L10n.text("%@ could not be refreshed; its last copy stays in use.", item.name) + " " + error.localizedDescription }
            updating = nil
        }
    }
}

#if DEBUG
/// `-qaCompareLayouts 1 -qaPlayerLayout template`: lays the controls out twice in many states and sizes, by their own
/// arrangement and by the template's script, and writes every part that isn't in the same place to Documents/layouts.txt.
@MainActor enum PlayerLayoutComparison {
    static var wanted: Bool { UserDefaults.standard.bool(forKey: "qaCompareLayouts") }

    private static func states() -> [(String, PlayerControlsState)] {
        var film = PlayerControlsState()
        film.shown = true; film.transport = true; film.bottom = .timeline; film.skipStep = 10; film.showsTags = true
        film.title = PlayerTitleText(name: "A Film With a Fairly Long Name")
        film.seek = .init(visible: true); film.speed = .init(chosen: 1, playing: 1, boosted: false, limit: nil)
        film.danmaku = true; film.subtitles = true; film.rotated = false; film.pip = .init(active: false, canStart: true)
        var out: [(String, PlayerControlsState)] = [("film", film)]
        func add(_ name: String, from base: PlayerControlsState? = nil, _ change: (inout PlayerControlsState) -> Void) { var next = base ?? film; change(&next); out.append((name, next)) }
        add("series") { $0.next = .init(title: "Next", busy: false); $0.episodes = true; $0.fullScreen = false }
        add("short title") { $0.title = PlayerTitleText(name: "Up") }
        add("status") { $0.showsStatus = true }
        add("every button") {
            $0.next = .init(title: "Next", busy: false); $0.episodes = true; $0.fullScreen = true; $0.muted = true; $0.showsStatus = true
            $0.fill = VideoFill.allCases.first; $0.aspect = PictureAspect.allCases.first; $0.source = true; $0.skipSettings = true; $0.audio = true
            $0.favorite = .init(on: true, channel: "One"); $0.saveFrame = .init(enabled: true, dodges: false)
        }
        add("devices") { $0.devices = true }
        add("bare") { $0.airPlay = false; $0.pip = nil; $0.danmaku = nil; $0.subtitles = nil; $0.speed = nil; $0.rotated = nil; $0.skipStep = nil; $0.showsTags = false }
        add("loading") { $0.transport = false; $0.bottom = .none }
        add("connecting") { $0.transport = false; $0.bottom = .connecting; $0.next = .init(title: "Next", busy: true) }
        add("time beside") { $0.timeBeside = true; $0.seek.timeBeside = true }
        add("lock on the right") { $0.lockOnRight = true; $0.saveFrame = .init(enabled: true, dodges: false) }
        add("locked") { $0.locked = true; $0.lockFlash = true }
        add("paused") { $0.paused = true }
        add("live") {
            $0.live = true; $0.bottom = .live; $0.channelSteps = true; $0.channels = true; $0.guide = true; $0.speed = nil; $0.skipStep = nil
            $0.favorite = .init(on: false, channel: "One")
        }
        add("live, loading") { $0.live = true; $0.bottom = .live; $0.channelSteps = true; $0.transport = false; $0.speed = nil; $0.skipStep = nil }
        add("replay") { $0.live = true; $0.bottom = .replay(3600); $0.channels = true; $0.guide = true; $0.backToLive = true; $0.speed = nil; $0.skipStep = nil }
        return out
    }

    static func run(in window: UIWindow) async {
        let sizes: [(String, CGSize, Bool, Bool)] = [
            ("phone upright", CGSize(width: 402, height: 778), true, false), ("small phone upright", CGSize(width: 320, height: 548), true, false),
            ("phone sideways", CGSize(width: 750, height: 381), false, false), ("small phone sideways", CGSize(width: 568, height: 320), false, false),
            ("pad", CGSize(width: 1180, height: 780), false, false), ("pad split", CGSize(width: 507, height: 780), true, false),
            ("in a page", CGSize(width: 402, height: 226), true, true)]
        let leaves = PlayerControlsController.Leaves(
            status: AnyView(Text("12:34").padding(.horizontal, 10).frame(height: 44)), titleStatus: AnyView(Text("12:34").padding(6)),
            playOn: AnyView(Color.clear.frame(width: 44, height: 44)), logo: AnyView(Text("Logo").font(.title)), tags: AnyView(Text("4K HDR")),
            replay: AnyView(Color.clear.frame(height: 50)))
        var lines: [String] = [], compared = 0, off = 0
        for classic in [false, true] {
            for (place, size, upright, inline) in sizes {
                for (name, base) in states() {
                    var state = base
                    // What the player never offers in a page (`MobilePlayerView.controlsState`).
                    if inline {
                        state.fill = nil; state.aspect = nil; state.source = false; state.skipSettings = false; state.audio = false; state.showsStatus = false
                        state.danmaku = nil; state.subtitles = nil; state.saveFrame = nil; state.timeBeside = false; state.seek.timeBeside = false
                        if !state.live { state.next = nil; state.episodes = false }
                    }
                    state.upright = upright; state.inline = inline; state.classic = classic; state.landscapePhone = !upright
                    var found: [[String: CGRect]] = []
                    for scripted in [false, true] {
                        let controller = PlayerControlsController(clock: PlayerClock())
                        controller.usesLayouts = scripted
                        controller.view.frame = CGRect(origin: .zero, size: size)
                        window.addSubview(controller.view)
                        controller.apply(state, leaves: leaves)
                        var waited = 0
                        while scripted, !controller.layoutReady, waited < 200 { try? await Task.sleep(for: .milliseconds(10)); waited += 1 }
                        // The hosted views measure themselves on a later turn.
                        try? await Task.sleep(for: .milliseconds(20))
                        controller.view.setNeedsLayout()
                        if scripted, !controller.layoutReady { lines.append("NOT READY \(place), \(name)"); off += 1 }
                        found.append(controller.places)
                        controller.stop()
                        controller.view.removeFromSuperview()
                    }
                    for part in Set(found[0].keys).union(found[1].keys).sorted() {
                        compared += 1
                        let a = found[0][part], b = found[1][part]
                        if let a, let b, abs(a.minX - b.minX) < 0.51, abs(a.minY - b.minY) < 0.51, abs(a.width - b.width) < 0.51, abs(a.height - b.height) < 0.51 { continue }
                        off += 1
                        lines.append("\(place), \(name)\(classic ? ", classic" : ""): \(part) standard \(a.map { "\($0)" } ?? "none") script \(b.map { "\($0)" } ?? "none")")
                    }
                }
            }
        }
        lines.insert("compared \(compared) places, \(off) differ", at: 0)
        try? lines.joined(separator: "\n").write(to: URL.documentsDirectory.appending(path: "layouts.txt"), atomically: true, encoding: .utf8)
    }
}
#endif
#endif
