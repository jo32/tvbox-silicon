import SwiftUI
import TVCore
import UniformTypeIdentifiers

#if os(iOS)
/// Sources › Layouts: how the player and the app's pages look on iPhone and iPad. The app's own, player layouts of one script
/// (ScriptAssets/player/guide.md) and projects of many (ScriptAssets/layouts/guide.md), one in use at a time.
struct PlayerLayoutsView: View {
    @State private var address = ""
    @State private var adding = false
    @State private var choosing = false
    @State private var editing: PlayerLayoutDraft?
    @State private var project: LayoutProjectDraft?
    @State private var updating: String?
    @State private var noting: PlayerLayoutLibrary.Item?
    @State private var noteDraft = ""
    @State private var failure: String?
    @State private var copied: String?
    @StoredSetting(NewPlayerControls.key) private var newControls = NewPlayerControls.standard

    private var library: PlayerLayoutLibrary { .shared }

    var body: some View {
        Form {
            Section {
                row(nil, name: L10n.text("Standard"), detail: nil)
                    .contextMenu {
                        Button { edit(nil) } label: { Label(L10n.text("Edit a Copy"), menuIcon: "square.and.pencil") }
                    }
                ForEach(library.items) { item in
                    row(item.id, name: item.displayName, detail: Self.detail(item))
                        .swipeActions {
                            // Red without the role: on iOS 17 the role takes the row out itself, and taking it out again quit the app (#11377).
                            Button(L10n.text("Remove")) { library.remove(item.id) }.tint(.red)
                            if item.address != nil { Button(L10n.text("Update")) { update(item) }.tint(.blue) }
                            else { Button(L10n.text("Edit")) { edit(item) }.tint(.blue) }
                        }
                        .contextMenu {
                            Button { noteDraft = item.note ?? ""; noting = item } label: { Label(L10n.text("Rename"), menuIcon: "pencil") }
                            Button { edit(item) } label: { Label(L10n.text(item.address == nil ? "Edit" : "Edit a Copy"), menuIcon: "square.and.pencil") }
                            if let address = item.address {
                                Button { update(item) } label: { Label(L10n.text("Update"), menuIcon: "arrow.clockwise") }
                                Button { UIPasteboard.general.string = address.absoluteString } label: { Label(L10n.text("Copy Address"), menuIcon: "doc.on.doc") }
                            }
                            Button(role: .destructive) { library.remove(item.id) } label: { Label(L10n.text("Remove"), menuIcon: "trash") }
                        }
                }
            } footer: {
                if let failed = library.failure {
                    Text(L10n.text("The player shows the standard layout. %@", failed)).foregroundStyle(Brand.rose)
                } else if let failed = library.pageFailures.min(by: { $0.key.rawValue < $1.key.rawValue }) {
                    Text(L10n.text("The page “%@” shows the standard layout. %@", Self.name(failed.key), failed.value)).foregroundStyle(Brand.rose)
                } else if !newControls, library.project?.pages[.player] != nil {
                    Text(L10n.text("Layouts need New Player Controls, in Settings › Playback.")).foregroundStyle(Brand.amber)
                } else {
                    Text(L10n.text("The player and the app's pages on iPhone and iPad. A layout changes only the pages it has files for."))
                }
            }
            Section {
                SettingsActionRow(symbol: "pencil", tint: .gray, title: L10n.text("Paste or Write")) { editing = PlayerLayoutDraft(id: nil, text: "") }
                    .accessibilityIdentifier("playerLayouts.write")
                SettingsActionRow(symbol: "rectangle.stack.fill", tint: .indigo, title: L10n.text("New Project")) { project = LayoutProject.example.map { LayoutProjectDraft(id: nil, project: $0) } }
                    .accessibilityIdentifier("playerLayouts.project")
                SettingsActionRow(symbol: "folder", tint: .blue, title: L10n.text("Choose File…")) { choosing = true }
                    .accessibilityIdentifier("playerLayouts.file")
                TextField(L10n.text("Layout Address"), text: $address, prompt: Text("https://…"), axis: .vertical)
                    .lineLimit(1...4)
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
                    Text(L10n.text("A layout can't use the network, your files or your accounts. A player layout doesn't know what you watch; a page's layout sees what that page shows."))
                }
            }
            Section {
                copyRow("Copy Template") { PlayerLayoutLibrary.template }.accessibilityIdentifier("playerLayouts.template")
                copyRow("Copy Guide") { PlayerLayoutLibrary.guide }.accessibilityIdentifier("playerLayouts.guide")
                copyRow("Copy Project Guide") { LayoutProject.guide }.accessibilityIdentifier("playerLayouts.projectGuide")
            } header: {
                Text(L10n.text("Make Your Own"))
            } footer: {
                Text(L10n.text("The template is the standard player as a script. New Project starts from an example with Watch Now and Discover in 3D. The guides explain both; or tell the assistant what you want and it writes the layout."))
            }
        }
        .formStyle(.grouped)
        .alert(L10n.text("Rename"), isPresented: Binding(get: { noting != nil }, set: { if !$0 { noting = nil } })) {
            TextField(L10n.text("Name"), text: $noteDraft, prompt: Text(noting?.name ?? ""))
            Button(L10n.text("Cancel"), role: .cancel) {}
            Button(L10n.text("Save")) { if let noting { library.note(noting.id, noteDraft) } }
        }
        .navigationTitle(L10n.text("Layouts"))
        .copyingFileImporter(isPresented: $choosing, allowedContentTypes: [.zip] + PlayerLayoutDraft.types, allowsMultipleSelection: true) { result in
            failure = nil
            Task {
                do {
                    let urls = try result.get()
                    guard !urls.isEmpty else { return }
                    var lastAdded: PlayerLayoutLibrary.Item?
                    var firstError: Error?
                    for url in urls {
                        do {
                            lastAdded = try await library.keep(PlayerLayoutLibrary.project(fileAt: url), named: url.deletingPathExtension().lastPathComponent)
                        } catch {
                            if firstError == nil { firstError = error }
                        }
                    }
                    if let lastAdded { library.choose(lastAdded.id) }
                    if let firstError { failure = L10n.text("The layout wasn't added. %@", firstError.localizedDescription) }
                } catch { failure = L10n.text("The layout wasn't added. %@", error.localizedDescription) }
            }
        }
        .sheet(item: $editing) { PlayerLayoutEditor(draft: $0) }
        .sheet(item: $project) { LayoutProjectEditor(draft: $0) }
        .task(id: copied) {
            guard copied != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = nil
        }
    }

    private func copyRow(_ title: String, _ text: @escaping () -> String) -> some View {
        SettingsActionRow(symbol: copied == title ? "checkmark" : "doc.on.doc", tint: .blue, title: L10n.text(copied == title ? "Copied" : title)) {
            UIPasteboard.general.string = text()
            copied = title
        }
    }

    /// The viewer's own layout, or a copy of one that isn't.
    private func edit(_ item: PlayerLayoutLibrary.Item?) {
        failure = nil
        // A layout whose file can't be read says so, instead of opening an empty editor whose Save would
        // write over what is still there (or doing nothing at all, for a project).
        if let item, item.pages != nil {
            guard let existing = library.project(of: item.id) else { failure = PlayerLayoutError.unreadable.errorDescription; return }
            project = LayoutProjectDraft(id: item.address == nil ? item.id : nil, project: existing)
            return
        }
        if let item {
            guard let text = library.text(of: item.id) else { failure = PlayerLayoutError.unreadable.errorDescription; return }
            editing = PlayerLayoutDraft(id: item.address == nil ? item.id : nil, text: text)
            return
        }
        editing = PlayerLayoutDraft(id: nil, text: PlayerLayoutLibrary.template)
    }

    static func name(_ page: LayoutProject.Page) -> String {
        switch page {
        case .player: L10n.text("Player")
        case .watchNow: L10n.text("Watch Now")
        case .explore: L10n.text("Discover")
        case .detail: L10n.text("Title Page")
        case .watch: L10n.text("Video Page")
        case .album: L10n.text("Album Page")
        case .artist: L10n.text("Artist Page")
        case .book: L10n.text("Book Page")
        case .comic: L10n.text("Comic Page")
        case .musicPlayer: L10n.text("Music Player")
        }
    }
    /// Who made it, and what a project draws.
    private static func detail(_ item: PlayerLayoutLibrary.Item) -> String? {
        // Under the viewer's own name, the script's name stays to be seen (#11145).
        let words = [item.displayName == item.name ? nil : item.name,
                     item.author.isEmpty ? item.address?.host() : item.author, item.pages.map { $0.compactMap(LayoutProject.Page.init(rawValue:)).map(name).joined(separator: ", ") }].compactMap { $0 }
        return words.isEmpty ? nil : words.joined(separator: " · ")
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
        let entries = address.components(separatedBy: .whitespacesAndNewlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !adding, !entries.isEmpty else { return }
        adding = true; failure = nil
        Task {
            var remaining: [String] = []
            var firstError: Error?
            for entry in entries {
                do { try await library.add(entry) }
                catch {
                    remaining.append(entry)
                    if firstError == nil { firstError = error }
                }
            }
            address = remaining.joined(separator: "\n")
            if let firstError { failure = L10n.text("The layout wasn't added. %@", firstError.localizedDescription) }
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

/// A script on its way into the library: `id` is the layout it changes, nil a new one.
struct PlayerLayoutDraft: Identifiable {
    let id: String?
    let text: String
    static let types: [UTType] = [.javaScript, .plainText, .text, .data]
    static func text(of url: URL) throws -> String {
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > PlayerLayoutScript.largest { throw PlayerLayoutError.large }
        let data = try Data(contentsOf: url)
        guard data.count <= PlayerLayoutScript.largest else { throw PlayerLayoutError.large }
        guard let text = String(data: data, encoding: .utf8) else { throw PlayerLayoutError.unreadable }
        return text
    }
}

/// Where a layout is written, pasted or replaced from a file. Save tries it first; one that doesn't work stays here with
/// what is wrong with it, and the player keeps the layout it has.
private struct PlayerLayoutEditor: View {
    let draft: PlayerLayoutDraft
    @State private var text: String
    @State private var failure: String?
    @State private var saving = false
    @State private var choosing = false
    @Environment(\.dismiss) private var dismiss
    init(draft: PlayerLayoutDraft) { self.draft = draft; _text = State(initialValue: draft.text) }

    private var isEmpty: Bool { text.allSatisfy(\.isWhitespace) }
    var body: some View {
        NavigationStack {
            CodeField(text: $text)
                .ignoresSafeArea(.container, edges: .bottom)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if let failure {
                        Text(failure).font(.footnote).foregroundStyle(Brand.rose).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(12).background(.bar)
                            .accessibilityIdentifier("playerLayouts.failure")
                    }
                }
                .navigationTitle(L10n.text(draft.id == nil ? "New Layout" : "Edit Layout")).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.text("Save"), action: save).disabled(saving || isEmpty).accessibilityIdentifier("playerLayouts.save")
                    }
                    ToolbarItemGroup(placement: .primaryAction) {
                        Menu {
                            // Both take the place of all there is.
                            Button { if let pasted = UIPasteboard.general.string { text = pasted; failure = nil } } label: { Label(L10n.text("Paste"), menuIcon: "doc.text") }
                            Button { choosing = true } label: { Label(L10n.text("Choose File…"), menuIcon: "folder") }
                            Button { UIPasteboard.general.string = text } label: { Label(L10n.text("Copy"), menuIcon: "doc.on.doc") }.disabled(isEmpty)
                        } label: { Label(L10n.text("More"), systemImage: "ellipsis") }
                        .accessibilityIdentifier("playerLayouts.more")
                    }
                }
        }
        .interactiveDismissDisabled(text != draft.text)
        .copyingFileImporter(isPresented: $choosing, allowedContentTypes: PlayerLayoutDraft.types) { result in
            do { if let url = try result.get().first { text = try PlayerLayoutDraft.text(of: url); failure = nil } }
            catch { failure = error.localizedDescription }
        }
    }

    private func save() {
        saving = true; failure = nil
        Task {
            do {
                let item = try await PlayerLayoutLibrary.shared.keep(text, as: draft.id)
                PlayerLayoutLibrary.shared.choose(item.id)
                dismiss()
            } catch { failure = error.localizedDescription }
            saving = false
        }
    }
}

/// A project on its way into the library, as `PlayerLayoutDraft`.
private struct LayoutProjectDraft: Identifiable {
    let id: String?
    let project: LayoutProject
}

/// A project's files. Save tries all of them together.
private struct LayoutProjectEditor: View {
    let draft: LayoutProjectDraft
    @State private var files: [String: String]
    @State private var failure: String?
    @State private var saving = false
    @State private var naming = false
    @State private var fresh = ""
    @Environment(\.dismiss) private var dismiss
    init(draft: LayoutProjectDraft) { self.draft = draft; _files = State(initialValue: draft.project.files) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(files.keys.sorted(), id: \.self) { file in
                        NavigationLink {
                            CodeField(text: Binding(get: { files[file] ?? "" }, set: { if files[file] != nil { files[file] = $0 } }))
                                .ignoresSafeArea(.container, edges: .bottom)
                                .navigationTitle(file).navigationBarTitleDisplayMode(.inline)
                        } label: { Text(file).font(.callout.monospaced()) }
                        .swipeActions { if file != LayoutProject.manifest { Button(L10n.text("Remove")) { files[file] = nil }.tint(.red) } }
                    }
                    ForEach(draft.project.assets.keys.sorted(), id: \.self) { Text($0).font(.callout.monospaced()).foregroundStyle(.secondary) }
                } footer: {
                    if let failure { Text(failure).foregroundStyle(Brand.rose).textSelection(.enabled).accessibilityIdentifier("playerLayouts.failure") }
                }
                Section { SettingsActionRow(symbol: "plus", tint: .green, title: L10n.text("Add File")) { fresh = ""; naming = true } }
            }
            .navigationTitle(L10n.text(draft.id == nil ? "New Project" : "Edit Layout")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Save"), action: save).disabled(saving).accessibilityIdentifier("playerLayouts.save") }
            }
            .alert(L10n.text("Add File"), isPresented: $naming) {
                TextField("pages/player.js", text: $fresh).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(L10n.text("Add")) { let name = fresh.trimmingCharacters(in: .whitespaces); if !name.isEmpty, files[name] == nil { files[name] = "" } }
                Button(L10n.text("Cancel"), role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(files != draft.project.files)
    }

    private func save() {
        saving = true; failure = nil
        Task {
            do {
                let item = try await PlayerLayoutLibrary.shared.keep(PlayerLayoutLibrary.project(files, assets: draft.project.assets), as: draft.id)
                PlayerLayoutLibrary.shared.choose(item.id)
                dismiss()
            } catch { failure = error.localizedDescription }
            saving = false
        }
    }
}

/// A field for code: `TextEditor` turns straight quotes into curly ones, which no script survives.
private struct CodeField: UIViewRepresentable {
    @Binding var text: String
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView.steady()
        view.delegate = context.coordinator
        view.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
        view.adjustsFontForContentSizeCategory = true
        view.smartQuotesType = .no; view.smartDashesType = .no; view.smartInsertDeleteType = .no
        view.autocorrectionType = .no; view.autocapitalizationType = .none; view.spellCheckingType = .no
        view.isFindInteractionEnabled = true
        view.alwaysBounceVertical = true; view.keyboardDismissMode = .interactive
        view.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        view.accessibilityIdentifier = "playerLayouts.script"
        view.text = text
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.field = self
        if view.text != text { view.text = text }
    }
    @MainActor final class Coordinator: NSObject, UITextViewDelegate {
        var field: CodeField
        init(_ field: CodeField) { self.field = field }
        func textViewDidChange(_ view: UITextView) { field.text = view.text }
    }
}

#if DEBUG
/// `-qaCompareLayouts 1 -qaPlayerLayout template`: lays the controls out twice in many states and sizes, by their own
/// arrangement and by the template's script, and writes every part that isn't in the same place to Documents/layouts.txt.
@MainActor enum PlayerLayoutComparison {
    static var wanted: Bool { UserDefaults.standard.bool(forKey: "qaCompareLayouts") }

    private static func states() -> [(String, PlayerControlsState)] {
        let film = PlayerLayoutTrial.film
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
        let leaves = PlayerLayoutTrial.leaves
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
