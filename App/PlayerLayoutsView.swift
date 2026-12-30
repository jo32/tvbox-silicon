import SwiftUI
import TVCore
import UniformTypeIdentifiers

#if os(iOS)
/// Sources › Player Layouts: how the video player's controls are arranged on iPhone and iPad. The app's own layout, and
/// scripts written, pasted or opened here or added by address (ScriptAssets/player/guide.md), one in use at a time.
struct PlayerLayoutsView: View {
    @State private var address = ""
    @State private var adding = false
    @State private var choosing = false
    @State private var editing: PlayerLayoutDraft?
    @State private var updating: String?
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
                    row(item.id, name: item.name, detail: item.author.isEmpty ? item.address?.host() : item.author)
                        .swipeActions {
                            Button(L10n.text("Remove"), role: .destructive) { library.remove(item.id) }
                            if item.address != nil { Button(L10n.text("Update")) { update(item) }.tint(.blue) }
                            else { Button(L10n.text("Edit")) { edit(item) }.tint(.blue) }
                        }
                        .contextMenu {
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
                } else if !newControls {
                    Text(L10n.text("Layouts need New Player Controls, in Settings › Playback.")).foregroundStyle(Brand.amber)
                } else {
                    Text(L10n.text("The controls of the video player on iPhone and iPad."))
                }
            }
            Section {
                SettingsActionRow(symbol: "pencil", tint: .gray, title: L10n.text("Paste or Write")) { editing = PlayerLayoutDraft(id: nil, text: "") }
                    .accessibilityIdentifier("playerLayouts.write")
                SettingsActionRow(symbol: "folder", tint: .blue, title: L10n.text("Choose File…")) { choosing = true }
                    .accessibilityIdentifier("playerLayouts.file")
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
                copyRow("Copy Template") { PlayerLayoutLibrary.template }.accessibilityIdentifier("playerLayouts.template")
                copyRow("Copy Guide") { PlayerLayoutLibrary.guide }.accessibilityIdentifier("playerLayouts.guide")
            } header: {
                Text(L10n.text("Make Your Own"))
            } footer: {
                Text(L10n.text("The template is the standard layout as a script; the guide explains it. Change it here or anywhere else, or tell the assistant what you want and it writes the layout."))
            }
        }
        .formStyle(.grouped)
        .navigationTitle(L10n.text("Player Layouts"))
        .copyingFileImporter(isPresented: $choosing, allowedContentTypes: PlayerLayoutDraft.types) { result in
            failure = nil
            Task {
                do {
                    guard let url = try result.get().first else { return }
                    let item = try await library.keep(PlayerLayoutDraft.text(of: url), named: url.deletingPathExtension().lastPathComponent)
                    library.choose(item.id)
                } catch { failure = L10n.text("The layout wasn't added. %@", error.localizedDescription) }
            }
        }
        .sheet(item: $editing) { PlayerLayoutEditor(draft: $0) }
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
        editing = PlayerLayoutDraft(id: item?.address == nil ? item?.id : nil, text: item.map { library.text(of: $0.id) ?? "" } ?? PlayerLayoutLibrary.template)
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

/// A script on its way into the library: `id` is the layout it changes, nil a new one.
struct PlayerLayoutDraft: Identifiable {
    let id: String?
    let text: String
    static let types: [UTType] = [.javaScript, .plainText, .text, .data]
    static func text(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        guard data.count <= PlayerLayoutScript.largest else { throw PlayerLayoutError.large }
        guard let text = String(data: data, encoding: .utf8) else { throw PlayerLayoutError.unreadable }
        return text
    }
}

/// Where a layout is written, pasted or replaced from a file, with a preview of the draft beside the code:
/// the player's real controls laid out by the script as it stands, each part boxed and named, and a part
/// dragged to a new place, or stepped, scaled or hidden in its inspector, has the edit written back into
/// the script. Save tries it first; one that doesn't work stays here with what is wrong with it, and the
/// player keeps the layout it has.
private struct PlayerLayoutEditor: View {
    let draft: PlayerLayoutDraft
    @State private var text: String
    @State private var failure: String?
    @State private var saving = false
    @State private var choosing = false
    @State private var previewing: Bool
    @State private var scene = "sideways"
    @State private var previewSource: String
    @State private var previewFailure: String?
    @State private var places: [String: CGRect] = [:]
    @State private var dragging: (part: String, by: CGSize, guideX: Double?, guideY: Double?)?
    @State private var history = PlayerLayoutHistory()
    @State private var selected: String?
    @Environment(\.dismiss) private var dismiss
    init(draft: PlayerLayoutDraft) {
        self.draft = draft
        _text = State(initialValue: draft.text)
        _previewSource = State(initialValue: draft.text)
        _previewing = State(initialValue: !draft.text.allSatisfy(\.isWhitespace))
    }

    private var isEmpty: Bool { text.allSatisfy(\.isWhitespace) }
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $previewing) {
                    Text(L10n.text("Layout Preview")).tag(true); Text(L10n.text("Code")).tag(false)
                }.pickerStyle(.segmented).padding(.horizontal, 12).padding(.vertical, 8).accessibilityIdentifier("playerLayouts.mode")
                if previewing { preview } else { CodeField(text: $text) }
            }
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
                            Divider()
                            Button { apply(PlayerLayoutOffsetEdit.resettingPreviewEdits(in: text)) } label: {
                                Label(L10n.text("Reset Preview Changes"), menuIcon: "arrow.counterclockwise")
                            }.disabled(!PlayerLayoutOffsetEdit.hasPreviewEdits(in: text))
                            Button { text = PlayerLayoutLibrary.template; failure = nil } label: {
                                Label(L10n.text("Restore Standard Layout"), menuIcon: "arrow.uturn.backward")
                            }
                        } label: { Label(L10n.text("More"), systemImage: "ellipsis") }
                        .accessibilityIdentifier("playerLayouts.more")
                    }
                }
        }
        .interactiveDismissDisabled(text != draft.text)
        // The preview follows the draft, a beat behind the typing; a script that fails shows why, in place.
        .task(id: text) {
            guard text != previewSource else { return }
            places = [:]
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            previewFailure = nil; previewSource = text
        }
        .onChange(of: scene) { places = [:]; previewFailure = nil }
        .copyingFileImporter(isPresented: $choosing, allowedContentTypes: PlayerLayoutDraft.types) { result in
            do { if let url = try result.get().first { text = try PlayerLayoutDraft.text(of: url); failure = nil } }
            catch { failure = error.localizedDescription }
        }
    }

    private var preview: some View {
        VStack(spacing: 8) {
            Picker("", selection: $scene) {
                Text(L10n.text("Landscape")).tag("sideways"); Text(L10n.text("Portrait")).tag("upright"); Text(L10n.text("Live")).tag("live_sideways")
            }.pickerStyle(.segmented).padding(.horizontal, 12).accessibilityIdentifier("playerLayouts.scene")
            GeometryReader { geometry in canvas(geometry.size) }.padding(.horizontal, 12)
            partRow
            if let selected { inspector(selected) } else {
                Text(L10n.text("Tap a part to select it, drag to move it, or double-tap to reset it. Changes are written into the script."))
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.bottom, 8)
            }
        }
    }

    /// Every part by name, for picking one out where boxes overlap, beside undo and redo for the preview's edits.
    private var partRow: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(places.keys.sorted(), id: \.self) { part in
                        Button(part) { selected = part }
                            .font(.caption).padding(.horizontal, 8).padding(.vertical, 4)
                            .background(selected == part ? Color.yellow.opacity(0.85) : Color.white.opacity(0.14), in: Capsule())
                            .foregroundStyle(selected == part ? Color.black : Color.primary)
                    }
                }
            }
            Button { if let undone = history.undo(current: text) { text = undone; failure = nil } else { history = PlayerLayoutHistory() } } label: {
                Image(systemName: "arrow.uturn.backward")
            }.disabled(!history.canUndo).accessibilityLabel(L10n.text("Undo")).accessibilityIdentifier("playerLayouts.undo")
            Button { if let redone = history.redo(current: text) { text = redone; failure = nil } else { history = PlayerLayoutHistory() } } label: {
                Image(systemName: "arrow.uturn.forward")
            }.disabled(!history.canRedo).accessibilityLabel(L10n.text("Redo")).accessibilityIdentifier("playerLayouts.redo")
        }.padding(.horizontal, 12).accessibilityIdentifier("playerLayouts.parts")
    }

    /// The selected part's marked edits, stepped in place: offset by a point, scale by a tenth (held to
    /// 0.5–2.0 by the write-back), hidden or shown, or all reset. Lock and SaveFrame fade on their own,
    /// so hiding and scaling do nothing to them and are disabled there.
    private func inspector(_ part: String) -> some View {
        let marked = PlayerLayoutOffsetEdit.marked(part: part, in: text) ?? (x: 0, y: 0, scale: 1, hidden: false)
        let fades = ["Lock", "SaveFrame"].contains(part), tenths = Int((marked.scale * 10).rounded())
        return VStack(spacing: 4) {
            HStack(spacing: 10) {
                Text(part).fontWeight(.semibold).lineLimit(1)
                Spacer(minLength: 0)
                stepper("X", "\(marked.x)") { edit(PlayerLayoutOffsetEdit.applying(part: part, dx: $0, dy: 0, to: text), part) }
                stepper("Y", "\(marked.y)") { edit(PlayerLayoutOffsetEdit.applying(part: part, dx: 0, dy: $0, to: text), part) }
                Button(L10n.text("Reset")) { edit(PlayerLayoutOffsetEdit.resetting(part: part, in: text), part) }
            }
            HStack(spacing: 10) {
                Toggle(L10n.text("Hide"), isOn: Binding(get: { marked.hidden },
                    set: { edit(PlayerLayoutOffsetEdit.settingHidden(part: part, $0, to: text), part) })).fixedSize().disabled(fades)
                stepper("×", "\(tenths / 10).\(tenths % 10)") {
                    edit(PlayerLayoutOffsetEdit.settingScale(part: part, tenths: tenths + $0, to: text), part)
                }.disabled(fades)
                if fades {
                    Text(L10n.text("Lock and SaveFrame fade on their own, so Hide and scale do nothing to them.")).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }.font(.footnote).padding(.horizontal, 12).padding(.bottom, 8)
            .accessibilityIdentifier("playerLayouts.inspector")
    }

    private func stepper(_ label: String, _ value: String, _ change: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 2) {
            Button { change(-1) } label: { Image(systemName: "minus.circle") }
            Text("\(label) \(value)").monospacedDigit().frame(minWidth: 46)
            Button { change(1) } label: { Image(systemName: "plus.circle") }
        }.buttonStyle(.borderless)
    }

    /// A write-back that couldn't place the part changes nothing and says so.
    private func apply(_ written: String) {
        history.record(before: text, after: written); text = written; failure = nil
    }
    private func edit(_ written: String?, _ part: String) {
        if let written { apply(written) }
        else { failure = L10n.text("Couldn't find %@ in the script, so nothing was changed. Edit it by hand.", part) }
    }

    private func canvas(_ size: CGSize) -> some View {
        let found = PlayerLayoutTrial.scenes.first { $0.name == scene } ?? PlayerLayoutTrial.scenes[0]
        let scale = min(size.width / found.size.width, size.height / found.size.height)
        let origin = CGPoint(x: (size.width - found.size.width * scale) / 2, y: (size.height - found.size.height * scale) / 2)
        return ZStack {
            RoundedRectangle(cornerRadius: 12).fill(.black)
            if !previewSource.allSatisfy(\.isWhitespace) {
                PlayerLayoutPreview(source: previewSource, scene: found, canvas: size) { places = $0; previewFailure = $1 }
                    .id(previewSource + scene)
            }
            // The smallest parts on top, so a button inside a wide row can still be picked up.
            ForEach(places.sorted { $0.value.width * $0.value.height > $1.value.width * $1.value.height }, id: \.key) { box($0.key, $0.value, scale: scale, origin: origin, scene: found.size) }
            if let guideX = dragging?.guideX {
                Rectangle().fill(Color.yellow).frame(width: 1, height: found.size.height * scale)
                    .position(x: origin.x + CGFloat(guideX) * scale, y: origin.y + found.size.height * scale / 2)
            }
            if let guideY = dragging?.guideY {
                Rectangle().fill(Color.yellow).frame(width: found.size.width * scale, height: 1)
                    .position(x: origin.x + found.size.width * scale / 2, y: origin.y + CGFloat(guideY) * scale)
            }
            if let previewFailure {
                Text(previewFailure).font(.footnote).foregroundStyle(Brand.rose).textSelection(.enabled)
                    .padding(10).background(.bar, in: RoundedRectangle(cornerRadius: 10)).padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .accessibilityIdentifier("playerLayouts.previewFailure")
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12)).accessibilityIdentifier("playerLayouts.preview")
    }

    private func box(_ part: String, _ frame: CGRect, scale: CGFloat, origin: CGPoint, scene: CGSize) -> some View {
        let by = dragging?.part == part ? dragging!.by : .zero
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 4).strokeBorder(selected == part ? Color.yellow : Color.cyan, lineWidth: selected == part ? 2.5 : 1.5)
                .background(RoundedRectangle(cornerRadius: 4).fill((selected == part ? Color.yellow : .cyan).opacity(dragging?.part == part ? 0.25 : 0.08)))
            Text(part).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 3).padding(.vertical, 1).background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 3))
                .fixedSize().offset(x: 2, y: 2)
        }
        .frame(width: max(frame.width * scale, 30), height: max(frame.height * scale, 30)).contentShape(Rectangle())
        .position(x: origin.x + frame.midX * scale + by.width, y: origin.y + frame.midY * scale + by.height)
        .simultaneousGesture(TapGesture().onEnded { selected = part })
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            selected = part
            edit(PlayerLayoutOffsetEdit.resetting(part: part, in: text), part)
        })
        .gesture(DragGesture(minimumDistance: 2)
            .onChanged { drag in
                let snapped = snapped(part, frame, drag.translation, scale, scene)
                dragging = (part, CGSize(width: CGFloat(snapped.dx) * scale, height: CGFloat(snapped.dy) * scale), snapped.guideX, snapped.guideY)
                selected = part
            }
            .onEnded { drag in
                dragging = nil
                // A tap's small wobble is not a drag, however near a snap line it lands.
                guard abs(drag.translation.width) >= 6 || abs(drag.translation.height) >= 6 else { return }
                let snapped = snapped(part, frame, drag.translation, scale, scene)
                guard snapped.dx != 0 || snapped.dy != 0 else { return }
                edit(PlayerLayoutOffsetEdit.applying(part: part, dx: snapped.dx, dy: snapped.dy, to: text), part)
            })
        .accessibilityLabel(part)
    }

    /// A drag in canvas points, as the scene move it lands on after snapping to guides and the grid.
    private func snapped(_ part: String, _ frame: CGRect, _ translation: CGSize, _ scale: CGFloat, _ scene: CGSize)
        -> (dx: Int, dy: Int, guideX: Double?, guideY: Double?) {
        func snapFrame(_ rect: CGRect) -> PlayerLayoutSnap.Frame {
            PlayerLayoutSnap.Frame(x: Double(rect.minX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
        }
        return PlayerLayoutSnap.snapped(dx: Double(translation.width / scale), dy: Double(translation.height / scale), frame: snapFrame(frame),
            others: places.filter { $0.key != part }.values.map(snapFrame),
            canvasWidth: Double(scene.width), canvasHeight: Double(scene.height))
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

/// The draft laid out by the player's own controls, shrunk to the canvas: a fresh controller for each draft
/// and scene (`trying` is only read as a layout starts), reporting where every part went, or why it failed.
/// It never touches the chosen layout or what is playing.
private struct PlayerLayoutPreview: UIViewRepresentable {
    let source: String, scene: PlayerLayoutTrial.Scene, canvas: CGSize, report: ([String: CGRect], String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(report: report) }
    func makeUIView(context: Context) -> UIView {
        let view = UIView(); view.backgroundColor = .black; view.clipsToBounds = true
        let controller = PlayerControlsController(clock: PlayerClock())
        controller.usesLayouts = true; controller.trying = source
        controller.view.frame = CGRect(origin: .zero, size: scene.size)
        controller.view.isUserInteractionEnabled = false; controller.view.accessibilityElementsHidden = true
        view.addSubview(controller.view)
        context.coordinator.controller = controller
        controller.apply(scene.state, leaves: PlayerLayoutTrial.leaves)
        context.coordinator.watch(controller)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.report = report
        guard let controller = context.coordinator.controller, canvas.width > 0, canvas.height > 0 else { return }
        let scale = min(canvas.width / scene.size.width, canvas.height / scene.size.height)
        controller.view.center = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
        controller.view.transform = CGAffineTransform(scaleX: scale, y: scale)
    }
    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        coordinator.task?.cancel(); coordinator.controller?.stop()
        coordinator.controller?.view.removeFromSuperview(); coordinator.controller = nil
    }

    @MainActor final class Coordinator {
        var report: ([String: CGRect], String?) -> Void
        var controller: PlayerControlsController?, task: Task<Void, Never>?
        init(report: @escaping ([String: CGRect], String?) -> Void) { self.report = report }
        func watch(_ controller: PlayerControlsController) {
            task = Task { [weak self] in
                for _ in 0..<200 where !controller.layoutReady && controller.tryFailure == nil {
                    try? await Task.sleep(for: .milliseconds(10))
                    if Task.isCancelled { return }
                }
                if let failed = controller.tryFailure { self?.report([:], failed.localizedDescription); return }
                guard controller.layoutReady else { self?.report([:], PlayerLayoutError.slow.localizedDescription); return }
                // The hosted views measure themselves on a later turn.
                try? await Task.sleep(for: .milliseconds(20))
                guard !Task.isCancelled else { return }
                controller.view.setNeedsLayout()
                self?.report(controller.places.filter {
                    !["reported", "topShade", "bottomShade"].contains($0.key) && $0.value.width > 0 && $0.value.height > 0
                }, nil)
            }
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
