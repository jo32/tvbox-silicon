import SwiftUI
import UniformTypeIdentifiers
import TVCore

// MARK: - Sources marked music or video

/// In a source's menu: whether its episodes are songs (the music player, and a music source: search, charts and a
/// fallback for songs) or videos, or left to its name. The name alone told the same spider apart by its file name.
struct SourceMediaKindMenu: View {
    @Environment(Store.self) private var store
    let site: Site
    let origin: URL

    private static func title(_ kind: SourceMediaKind) -> String {
        switch kind {
        case .automatic: L10n.text("Automatic")
        case .music: L10n.text("Music Source")
        case .video: L10n.text("Video Source")
        }
    }
    private static func symbol(_ kind: SourceMediaKind) -> String {
        switch kind {
        case .automatic: "wand.and.stars"
        case .music: "music.note"
        case .video: "film"
        }
    }

    var body: some View {
        let _ = store.sourceKindsRevision
        let current = SourceMediaKinds.kind(site, origin: origin)
        #if os(tvOS)
        // Apple TV's menus don't nest: the two choices it isn't, in place.
        ForEach(SourceMediaKind.allCases.filter { $0 != current }, id: \.self) { kind in
            Button { store.setMediaKind(kind, for: site, origin: origin) } label: {
                Label(L10n.text("Use As %@", Self.title(kind)), systemImage: Self.symbol(kind))
            }
        }
        #else
        Menu {
            ForEach(SourceMediaKind.allCases, id: \.self) { kind in
                Button { store.setMediaKind(kind, for: site, origin: origin) } label: {
                    Label(Self.title(kind), menuIcon: kind == current ? "checkmark" : Self.symbol(kind))
                }
                .accessibilityIdentifier("source.kind.\(kind.rawValue)." + site.key)
            }
        } label: {
            Label(L10n.text("Use As"), systemImage: Self.symbol(current))
        }
        .accessibilityIdentifier("source.kind." + site.key)
        #endif
    }
}

/// The sources marked music, and those whose names say music, for the Spider Sources page.
@MainActor struct MusicSpiderRows {
    struct Row: Identifiable {
        let site: Site
        let origin: URL
        var id: String { SourceMediaKinds.id(site, origin: origin) }
    }
    let marked: [Row]
    let suggested: [Row]

    init(_ subscription: Subscription?) {
        guard let subscription else { marked = []; suggested = []; return }
        let kinds = SourceMediaKinds.all()
        var marked: [Row] = [], suggested: [Row] = []
        for site in subscription.sites {
            let row = Row(site: site, origin: subscription.origin)
            switch kinds[row.id] {
            case .music: marked.append(row)
            case .video: break
            default: if AudioSources.looksLikeMusic(name: site.name) { suggested.append(row) }
            }
        }
        self.marked = SourceMediaKinds.ordered(marked, id: \.id); self.suggested = suggested
    }
}

/// Sources › Music › Spider Sources: the subscription's sources marked music, which add their search, their charts on
/// the Music page, and a fallback for songs the channels can't play. Sources named like music ones are suggested.
struct MusicSpiderSourcesSection: View {
    @Environment(Store.self) private var store

    static var note: String {
        L10n.text("A source marked as a music source plays in the music player, its songs show in Music search and its charts on the Music page, and it plays songs the channels and LX Music sources can't. Touch and hold any source on the Sources page and choose Use As.")
    }

    var body: some View {
        let _ = store.sourceKindsRevision
        let rows = MusicSpiderRows(store.subscription)
        if rows.marked.isEmpty {
            #if os(tvOS)
            TVSettingsSection(footer: Self.note) {
                TVSettingsAction(title: L10n.text("No Music Sources Yet"), value: nil) {}
            }
            #else
            SettingsGroup {
                MusicSourceEmptyState(icon: MusicSourceKind.spiders.icon, symbol: MusicSourceKind.spiders.symbol, tint: MusicSourceKind.spiders.tint,
                                      title: L10n.text("No Music Sources Yet"), message: Self.note)
            }
            #endif
        } else {
            SettingsGroup(title: L10n.text("Music Sources"), footer: rows.suggested.isEmpty ? Self.note : nil) {
                ForEach(Array(rows.marked.enumerated()), id: \.element.id) { index, row in
                    markedRow(row, index: index, of: rows.marked)
                }
            }
        }
        if !rows.suggested.isEmpty {
            SettingsGroup(title: L10n.text("Suggested"), footer: L10n.text("Named like music sources. Add one to use its search and charts in Music.")) {
                if rows.suggested.count > 1 {
                    SettingsActionRow(symbol: "arrow.down.circle", title: L10n.text("Install All (%lld)", rows.suggested.count)) {
                        withAnimation(.smooth) {
                            store.setMediaKind(.music, for: rows.suggested.map { (site: $0.site, origin: $0.origin) })
                        }
                    }
                    .accessibilityIdentifier("music.spiders.addAll")
                }
                ForEach(rows.suggested) { row in suggestedRow(row) }
            }
        }
    }

    /// Moves one marked source in the arranged order (#6891) and saves the whole order.
    private func move(_ row: MusicSpiderRows.Row, in rows: [MusicSpiderRows.Row], to offset: Int) {
        var ids = rows.map(\.id)
        guard let index = ids.firstIndex(of: row.id) else { return }
        ids.move(fromOffsets: IndexSet(integer: index), toOffset: offset)
        withAnimation(.smooth) { store.arrangeMusicSpiders(as: ids) }
    }

    @ViewBuilder private func markedRow(_ row: MusicSpiderRows.Row, index: Int, of rows: [MusicSpiderRows.Row]) -> some View {
        let name = SourceLabel(row.site.name).text
        #if os(tvOS)
        if index > 0 {
            TVSettingsAction(title: L10n.text("Move “%@” Up", name)) { move(row, in: rows, to: index - 1) }
        }
        TVSettingsAction(title: L10n.text("Stop Using “%@” for Music", name)) { store.setMediaKind(.automatic, for: row.site, origin: row.origin) }
        #else
        HStack(spacing: 12) {
            MonogramIcon(seed: row.site.name, label: SourceLabel(row.site.name), size: MusicSourceMetrics.tile)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(name).font(.body.weight(.semibold)).lineLimit(1)
                    if store.music.preferences.lossyFirst.contains(.spiderSource(row.id)) { MusicLossyFirst.Pin() }
                }
                MusicSourceTags(tags: [L10n.text("Search"), L10n.text("Charts"), L10n.text("Plays Songs")], tint: MusicSourceKind.spiders.tint)
            }
            Spacer(minLength: 8)
            Menu {
                if rows.count > 1 {
                    if index > 0 {
                        Button { move(row, in: rows, to: 0) } label: { Label(L10n.text("Move to Top"), menuIcon: "arrow.up.to.line") }
                        Button { move(row, in: rows, to: index - 1) } label: { Label(L10n.text("Move Up"), menuIcon: "arrow.up") }
                    }
                    if index < rows.count - 1 {
                        Button { move(row, in: rows, to: index + 2) } label: { Label(L10n.text("Move Down"), menuIcon: "arrow.down") }
                        Button { move(row, in: rows, to: rows.count) } label: { Label(L10n.text("Move to Bottom"), menuIcon: "arrow.down.to.line") }
                    }
                }
                MusicLossyFirst.MenuItem(source: .spiderSource(row.id), music: store.music)
                Button { store.setMediaKind(.video, for: row.site, origin: row.origin) } label: { Label(L10n.text("Use As Video Source"), menuIcon: "film") }
                Button(role: .destructive) { store.setMediaKind(.automatic, for: row.site, origin: row.origin) } label: {
                    Label(L10n.text("Remove from Music"), menuIcon: "minus.circle")
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3).foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(L10n.text("More"))
        }
        .padding(.vertical, 4)
        .swipeActions {
            Button(role: .destructive) { store.setMediaKind(.automatic, for: row.site, origin: row.origin) } label: { Label(L10n.text("Remove"), systemImage: "minus.circle") }
        }
        .accessibilityIdentifier("music.spiders." + row.site.key)
        #endif
    }

    @ViewBuilder private func suggestedRow(_ row: MusicSpiderRows.Row) -> some View {
        let name = SourceLabel(row.site.name).text
        #if os(tvOS)
        TVSettingsAction(title: L10n.text("Use “%@” for Music", name)) { store.setMediaKind(.music, for: row.site, origin: row.origin) }
        #else
        HStack(spacing: 12) {
            MonogramIcon(seed: row.site.name, label: SourceLabel(row.site.name), size: MusicSourceMetrics.tile)
            Text(name).lineLimit(1)
            Spacer(minLength: 8)
            Button { withAnimation(.smooth) { store.setMediaKind(.music, for: row.site, origin: row.origin) } } label: {
                Text(L10n.text("Add")).font(.subheadline.weight(.semibold))
            }
            .prominentButton().buttonBorderShape(.capsule).controlSize(.small)
            .accessibilityIdentifier("music.spiders.add." + row.site.key)
        }
        .padding(.vertical, 2)
        #endif
    }
}

// MARK: - Shared pieces

enum MusicSourceMetrics {
    #if os(macOS)
    static let tile: CGFloat = 36, hero: CGFloat = 56
    #else
    static let tile: CGFloat = 44, hero: CGFloat = 72
    #endif
}

/// A source's catalogs or abilities, as small tinted capsules on one line.
struct MusicSourceTags: View {
    let tags: [String]
    var tint: Color = .pink
    var body: some View {
        HStack(spacing: 4) {
            ForEach(tags.prefix(4), id: \.self) { tag in
                Text(tag).font(.caption2.weight(.semibold)).foregroundStyle(tint).lineLimit(1)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(tint.opacity(0.14), in: Capsule())
            }
            if tags.count > 4 { Text("+\(tags.count - 4)").font(.caption2.weight(.semibold)).foregroundStyle(.secondary) }
        }
    }
}

#if !os(tvOS)
/// A page with nothing on it yet: its artwork and what it is for.
struct MusicSourceEmptyState: View {
    let icon: String
    let symbol: String
    let tint: Color
    let title: String
    let message: String
    var body: some View {
        VStack(spacing: 10) {
            KubaiArt(artwork: icon, side: MusicSourceMetrics.hero) { IconTile(symbol: symbol, tint: tint, size: MusicSourceMetrics.hero) }
            Text(title).font(.headline)
            Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18).padding(.horizontal, 8)
    }
}

/// What the Add sheet needs from a page's model: LX Music sources and music extensions add the same two ways.
@MainActor protocol MusicSourceAdding: AnyObject, Observable {
    var busy: Bool { get }
    var message: String? { get }
    var failed: Bool { get }
    /// Bumps when one was added, so the sheet closes.
    var addedCount: Int { get }
    func add(address text: String)
    func add(files: [URL])
    /// The picker itself failed, or handed over nothing: shown on the sheet, not dropped (#8652's comic fix, for music).
    func reportImportFailure(_ message: String)
}

extension MusicLXSourcesModel: MusicSourceAdding {}
extension MusicExtensionsModel: MusicSourceAdding {}

/// Adds a source by address (pasted, as a share usually gives it) or from a file, then closes.
struct MusicSourceAddSheet<Model: MusicSourceAdding>: View {
    let title: String
    let placeholder: String
    let hint: String
    let tint: Color
    var fileTypes: [UTType] = [.javaScript, .plainText, .data]
    let model: Model
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var importing = false
    @State private var startCount = 0
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "link").foregroundStyle(.secondary)
                        TextField(placeholder, text: $address)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never).keyboardType(.URL)
                            #endif
                            .focused($focused)
                            .onSubmit(add)
                            .accessibilityIdentifier("music.sources.address")
                        #if os(iOS)
                        if address.isEmpty {
                            PasteButton(payloadType: String.self) { strings in
                                if let text = strings.first { address = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                            }
                            .labelStyle(.iconOnly).buttonBorderShape(.capsule).tint(tint)
                        }
                        #endif
                    }
                } footer: {
                    Text(hint)
                }
                Section {
                    Button(action: add) {
                        HStack {
                            Spacer()
                            if model.busy { ProgressView().appControlSize(.small) } else { Text(L10n.text("Add")).fontWeight(.semibold) }
                            Spacer()
                        }
                    }
                    .disabled(model.busy || address.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("music.sources.addAddress")
                }
                Section {
                    Button { importing = true } label: {
                        FormLabel(symbol: "doc.fill", tint: .orange, title: L10n.text("Choose File…")).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .formRowButton().tint(.primary).disabled(model.busy)
                    .accessibilityIdentifier("music.sources.addFile")
                }
                if let message = model.message, model.failed {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Brand.amber)
                    }
                }
            }
            .formStyle(.grouped)
            #if os(iOS)
            // The Sources page hides its Form's background to show the app's canvas (`settingsForm`), and a sheet opened
            // from it inherits that: on iOS 17 the white rows sat on a white sheet, with no cards to see (#6665).
            .scrollContentBackground(.visible)
            #endif
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 300)
        #endif
        .presentationDetents([.medium, .large])
        // The copying picker, as subscription imports use: in a sideloaded app run inside another one
        // (LiveContainer) the plain picker greys local files out, so an LX script can't be chosen (#7051).
        .copyingFileImporter(isPresented: $importing, allowedContentTypes: fileTypes, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let files) where !files.isEmpty: model.add(files: files)
            case .success: model.reportImportFailure(L10n.text("Import failed: %@", L10n.text("No file was handed over.")))
            case .failure(let error as CocoaError) where error.code == .userCancelled: break
            case .failure(let error): model.reportImportFailure(L10n.text("Import failed: %@", error.localizedDescription))
            }
        }
        .onAppear { startCount = model.addedCount; focused = true }
        .onChange(of: model.addedCount) { _, count in if count > startCount { dismiss() } }
    }

    private func add() {
        guard !model.busy else { return }
        model.add(address: address)
    }
}

/// A short note under a page's list: what was added or updated, or what went wrong.
private struct MusicSourceMessage: View {
    let text: String
    let failed: Bool
    var body: some View {
        Label(text, systemImage: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            .font(.callout).foregroundStyle(failed ? Brand.amber : Color.green)
    }
}

// MARK: - LX Music sources

/// Sources › Music › LX Music Sources on iPhone, iPad and Mac: each source a card (its tile, version, catalogs and
/// switch) that opens its page, asked from the top down; Add opens a sheet.
struct MusicLXSourcesPageContent: View {
    @State private var model = MusicLXSourcesModel()
    @State private var adding = false
    private let kind = MusicSourceKind.lx

    // The sheet hangs on the one control that opens it: on a Group in a Form it was copied onto every section, and
    // with two sheets bound to one switch none opened. That control is the same row before and after the first source:
    // on a button that left with the empty page, the sheet came up again, empty, once the first was added.
    var body: some View {
        let isEmpty = model.sources.isEmpty
        if isEmpty {
            SettingsGroup {
                MusicSourceEmptyState(icon: kind.icon, symbol: kind.symbol, tint: kind.tint, title: L10n.text("No LX Music Sources Yet"), message: MusicLXSourcesModel.note)
            }
        } else {
            MusicPlayOrderLink()
            SettingsGroup(title: L10n.text("Asked in This Order"), footer: orderNote) {
                ForEach(Array(model.sources.enumerated()), id: \.element.id) { index, source in
                    card(source, order: index + 1)
                }
            }
        }
        SettingsGroup(footer: isEmpty ? nil : MusicLXSourcesModel.note) {
            if model.updateCount > 0 {
                Button { model.updateAll() } label: {
                    FormLabel(symbol: "arrow.clockwise", tint: .blue, title: model.busy ? L10n.text("Updating…") : L10n.text("Update All (%lld)", model.updateCount))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .formRowButton().tint(.primary).disabled(model.busy)
            }
            if let message = model.message, !adding { MusicSourceMessage(text: message, failed: model.failed) }
            addSheet(Button { adding = true } label: {
                FormLabel(symbol: "plus", tint: kind.tint, title: L10n.text("Add Source…")).frame(maxWidth: .infinity, alignment: .leading)
            }
            .formRowButton().tint(.primary)
            .accessibilityIdentifier("music.lx.add"))
        }
    }

    private func addSheet(_ content: some View) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: LXSourceLibrary.changed)) { _ in model.reload() }
            #if DEBUG
            // `-qaMusicSourcesAdd 1`: the Add sheet, open.
            .task { if UserDefaults.standard.bool(forKey: "qaMusicSourcesAdd") { try? await Task.sleep(for: .seconds(1)); adding = true } }
            #endif
            .sheet(isPresented: $adding) {
                MusicSourceAddSheet(title: L10n.text("Add LX Music Source"), placeholder: L10n.text("Source address"),
                                    hint: L10n.text("The address of an LX Music custom source script (.js), or choose the file."), tint: kind.tint, model: model)
            }
    }

    private var orderNote: String? {
        guard model.sources.count > 1 else { return nil }
        #if os(macOS)
        return L10n.text("They are asked from the top down. Control-click one to move it to the top.")
        #else
        return L10n.text("They are asked from the top down. Touch and hold one to move it to the top.")
        #endif
    }

    private func card(_ source: LXSource, order: Int) -> some View {
        Toggle(isOn: model.enabled(source)) {
            RouteLink { MusicLXSourceDetail(model: model, id: source.id) } label: {
                HStack(spacing: 12) {
                    ZStack(alignment: .bottomTrailing) {
                        MonogramIcon(seed: source.info.name, label: SourceLabel(source.info.name), size: MusicSourceMetrics.tile)
                        Text("\(order)").font(.caption2.weight(.bold).monospacedDigit()).foregroundStyle(.white)
                            .frame(minWidth: 16, minHeight: 16).background(kind.tint, in: Circle())
                            .offset(x: 4, y: 4)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(source.info.name).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                        let line = MusicLXSourceDetail.byline(source)
                        if !line.isEmpty { Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        MusicSourceTags(tags: source.platforms.map(\.name), tint: kind.tint)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .settingsSwitch()
        .padding(.vertical, 4)
        .opacity(source.enabled ? 1 : 0.6)
        .contextMenu {
            if !model.isFirst(source) {
                Button { model.moveToTop(source) } label: { Label(L10n.text("Move to Top"), menuIcon: "arrow.up.to.line") }
            }
            if model.canUpdate(source) {
                Button { model.update(source) } label: { Label(L10n.text("Update"), menuIcon: "arrow.clockwise") }
            }
            Button(role: .destructive) { model.remove(source) } label: { Label(L10n.text("Remove"), menuIcon: "trash") }
        }
        .swipeActions {
            Button(role: .destructive) { model.remove(source) } label: { Label(L10n.text("Remove"), systemImage: "trash") }
        }
        .accessibilityAction(named: L10n.text("Move to Top")) { model.moveToTop(source) }
        .accessibilityIdentifier("music.lx." + source.info.name)
    }
}

/// One LX Music source's page: what it says about itself, its catalogs with their qualities, and what can be done.
struct MusicLXSourceDetail: View {
    let model: MusicLXSourcesModel
    let id: String
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsRemove = false

    static func byline(_ source: LXSource) -> String {
        [source.info.version.isEmpty ? nil : L10n.text("Version %@", source.info.version),
         source.info.author.isEmpty ? nil : source.info.author].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        if let source = model.sources.first(where: { $0.id == id }) {
            SettingsPage(title: source.info.name, symbol: "music.note", glassCards: true) {
                SettingsGroup {
                    MusicSourceHeader(name: source.info.name, byline: Self.byline(source), summary: source.info.description)
                }
                SettingsGroup(title: L10n.text("Catalogs")) {
                    ForEach(source.platforms, id: \.self) { platform in
                        let qualities = source.sources[LXSourceKey.key(platform)] ?? []
                        FormLabel(symbol: "music.note.list", tint: MusicSourceKind.lx.tint, title: platform.name,
                                  subtitle: qualities.isEmpty ? nil : qualities.joined(separator: " · "))
                    }
                }
                SettingsGroup(footer: model.message) {
                    Toggle(isOn: model.enabled(source)) { FormLabel(symbol: "power", tint: .green, title: L10n.text("Use This Source")) }
                        .settingsSwitch()
                    if !model.isFirst(source) {
                        Button { model.moveToTop(source) } label: {
                            FormLabel(symbol: "arrow.up.to.line", tint: .indigo, title: L10n.text("Move to Top")).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .formRowButton().tint(.primary)
                    }
                    if model.canUpdate(source) {
                        Button { model.update(source) } label: {
                            FormLabel(symbol: "arrow.clockwise", tint: .blue, title: model.busy ? L10n.text("Updating…") : L10n.text("Update"))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .formRowButton().tint(.primary).disabled(model.busy)
                    }
                    if let origin = source.origin {
                        FormLabel(symbol: "link", tint: .gray, title: L10n.text("Address"), subtitle: origin.absoluteString)
                            .textSelection(.enabled)
                    }
                }
                MusicLossyFirst.SourceGroup(source: .lxSource(source.id))
                SettingsGroup {
                    Button(role: .destructive) { confirmsRemove = true } label: {
                        FormLabel(symbol: "trash.fill", tint: .red, title: L10n.text("Remove Source")).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .formRowButton().tint(.red)
                    .accessibilityIdentifier("music.lx.remove")
                    // On the button, not the page: on iPad the popover hung at the page's foot and the
                    // Remove button was half off screen (#7236).
                    .confirmationDialog(L10n.text("Remove “%@”?", source.info.name), isPresented: $confirmsRemove, titleVisibility: .visible) {
                        Button(L10n.text("Remove"), role: .destructive) { model.remove(source); dismiss() }
                    }
                }
            }
        }
    }
}

/// The top card of a source's page: its tile, name, version and author, and what it says it is.
struct MusicSourceHeader: View {
    let name: String
    let byline: String
    let summary: String
    var body: some View {
        VStack(spacing: 8) {
            MonogramIcon(seed: name, label: SourceLabel(name), size: MusicSourceMetrics.hero)
            Text(name).font(.title3.weight(.bold)).multilineTextAlignment(.center)
            if !byline.isEmpty { Text(byline).font(.subheadline).foregroundStyle(.secondary) }
            if !summary.isEmpty {
                Text(summary).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}

// MARK: - Music extensions

/// Sources › Music › Music Extensions on iPhone, iPad and Mac, laid out as LX Music sources are.
struct MusicExtensionsPageContent: View {
    @Environment(Store.self) private var store
    @State private var model = MusicExtensionsModel()
    @State private var adding = false
    private let kind = MusicSourceKind.extensions

    var body: some View {
        let isEmpty = model.items.isEmpty
        if isEmpty {
            SettingsGroup {
                MusicSourceEmptyState(icon: kind.icon, symbol: kind.symbol, tint: kind.tint, title: L10n.text("No Music Extensions Yet"), message: MusicExtensionsModel.note)
            }
        } else {
            SettingsGroup(title: L10n.text("Extensions")) {
                ForEach(model.items) { item in card(item) }
            }
        }
        SettingsGroup(footer: isEmpty ? nil : MusicExtensionsModel.note) {
            if model.updateCount > 0 {
                Button { model.updateAll() } label: {
                    FormLabel(symbol: "arrow.clockwise", tint: .blue, title: model.busy ? L10n.text("Updating…") : L10n.text("Update All (%lld)", model.updateCount))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .formRowButton().tint(.primary).disabled(model.busy)
            }
            if let message = model.message, !adding { MusicSourceMessage(text: message, failed: model.failed) }
            addSheet(Button { adding = true } label: {
                FormLabel(symbol: "plus", tint: kind.tint, title: L10n.text("Add Extension…")).frame(maxWidth: .infinity, alignment: .leading)
            }
            .formRowButton().tint(.primary)
            .accessibilityIdentifier("music.extensions.add"))
        }
    }

    /// The Add sheet, and the Music page's shelves fetched again after a change.
    private func addSheet(_ content: some View) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: MusicExtensionLibrary.changed)) { _ in model.reload() }
            #if DEBUG
            .task { if UserDefaults.standard.bool(forKey: "qaMusicSourcesAdd") { try? await Task.sleep(for: .seconds(1)); adding = true } }
            #endif
            .sheet(isPresented: $adding) {
                MusicSourceAddSheet(title: L10n.text("Add Music Extension"), placeholder: L10n.text("Extension address"),
                                    hint: L10n.text("The address of a Listenify extension (.js) or a musicdl source (.py), or choose the file."), tint: kind.tint,
                                    fileTypes: [.javaScript, .pythonScript, .plainText, .data], model: model)
            }
            .onAppear { model.changed = { [store] in Task { @MainActor in store.musicHomes.sourcesChanged(.ext) } } }
    }

    private func card(_ item: MusicExtension) -> some View {
        Toggle(isOn: model.enabled(item)) {
            RouteLink { MusicExtensionDetail(model: model, id: item.id) } label: {
                HStack(spacing: 12) {
                    MonogramIcon(seed: item.name, label: SourceLabel(item.name), size: MusicSourceMetrics.tile)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                        let line = MusicExtensionDetail.byline(item)
                        if !line.isEmpty { Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        MusicSourceTags(tags: MusicExtensionDetail.abilities(item), tint: kind.tint)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .settingsSwitch()
        .padding(.vertical, 4)
        .opacity(item.enabled ? 1 : 0.6)
        .contextMenu {
            if item.origin != nil {
                Button { model.update(item) } label: { Label(L10n.text("Update"), menuIcon: "arrow.clockwise") }
                    .disabled(model.busy)
            }
            Button(role: .destructive) { model.remove(item) } label: { Label(L10n.text("Remove"), menuIcon: "trash") }
        }
        .swipeActions {
            Button(role: .destructive) { model.remove(item) } label: { Label(L10n.text("Remove"), systemImage: "trash") }
        }
        .accessibilityIdentifier("music.extensions." + item.name)
    }
}

struct MusicExtensionDetail: View {
    let model: MusicExtensionsModel
    let id: String
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsRemove = false

    static func byline(_ item: MusicExtension) -> String {
        [item.version.isEmpty ? nil : L10n.text("Version %@", item.version), item.author.isEmpty ? nil : item.author]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// What the extension can do, from the functions it exports.
    static func abilities(_ item: MusicExtension) -> [String] {
        var tags: [String] = []
        if item.has("getConfig") { tags.append(L10n.text("Charts")) }
        if item.has("search") { tags.append(L10n.text("Search")) }
        if item.has("getSongInfo") { tags.append(L10n.text("Plays Songs")) }
        return tags
    }

    var body: some View {
        if let item = model.items.first(where: { $0.id == id }) {
            SettingsPage(title: item.name, symbol: "puzzlepiece.extension.fill", glassCards: true) {
                SettingsGroup {
                    MusicSourceHeader(name: item.name, byline: Self.byline(item), summary: item.summary)
                }
                SettingsGroup(footer: model.message) {
                    Toggle(isOn: model.enabled(item)) { FormLabel(symbol: "power", tint: .green, title: L10n.text("Use This Extension")) }
                        .settingsSwitch()
                    let abilities = Self.abilities(item)
                    if !abilities.isEmpty {
                        FormLabel(symbol: "checklist", tint: MusicSourceKind.extensions.tint, title: L10n.text("Can Do"), subtitle: abilities.joined(separator: " · "))
                    }
                    // Search this extension alone (#9161): Music search asks every enabled extension at once,
                    // so one extension's own results couldn't be seen by themselves.
                    if item.enabled, item.has("search") {
                        RouteLink { MusicExtensionSearchPage(item: item) } label: {
                            FormLabel(symbol: "magnifyingglass", tint: .blue, title: L10n.text("Search in This Extension"))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .formRowButton().tint(.primary)
                    }
                    if let origin = item.origin {
                        Button { model.update(item) } label: {
                            FormLabel(symbol: "arrow.clockwise", tint: .blue, title: model.busy ? L10n.text("Updating…") : L10n.text("Update"))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .formRowButton().tint(.primary).disabled(model.busy)
                        FormLabel(symbol: "link", tint: .gray, title: L10n.text("Address"), subtitle: origin.absoluteString)
                            .textSelection(.enabled)
                    }
                }
                // musicdl (Python) extensions have no `ENV` path.
                if item.format != .musicdl {
                    SettingsGroup(footer: L10n.text("The values and cookies you saved in Source Variables for All Subscriptions. The app sends cookies only to their own sites; the extension can't read them.")) {
                        MusicExtensionAccessRow(id: item.id)
                    }
                }
                SettingsGroup {
                    Button(role: .destructive) { confirmsRemove = true } label: {
                        FormLabel(symbol: "trash.fill", tint: .red, title: L10n.text("Remove Extension")).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .formRowButton().tint(.red)
                    .confirmationDialog(L10n.text("Remove “%@”?", item.name), isPresented: $confirmsRemove, titleVisibility: .visible) {
                        Button(L10n.text("Remove"), role: .destructive) { model.remove(item); dismiss() }
                    }
                }
            }
        }
    }
}

/// One extension's own search (#9161): the same search model Music uses, over a catalog of just this
/// extension, so its results show by themselves. Tapping a song plays it with the rest as its queue.
private struct MusicExtensionSearchPage: View {
    let item: MusicExtension
    @Environment(Store.self) private var store
    @State private var query = ""
    @State private var search: MusicSearchModel

    init(item: MusicExtension) {
        self.item = item
        _search = State(initialValue: MusicSearchModel(catalogs: [MusicExtensionCatalog(only: item.id)]))
    }

    var body: some View {
        List {
            if search.busy, search.results.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(L10n.text("Searching…")).foregroundStyle(.secondary)
                }
            } else if search.failed {
                Text(L10n.text("This extension didn't answer. Try again in a moment.")).foregroundStyle(.secondary)
            } else if search.empty {
                Text(L10n.text("No songs found.")).foregroundStyle(.secondary)
            }
            ForEach(search.results) { track in
                MusicTrackRow(track: track) {
                    let index = search.results.firstIndex(of: track) ?? 0
                    store.music.play(MusicQueue(tracks: search.results, start: index, source: item.name))
                }
            }
        }
        .navigationTitle(item.name)
        .searchable(text: $query, prompt: Text(L10n.text("Song or artist")))
        .onChange(of: query) { _, text in search.search(text) }
        .onSubmit(of: .search) { search.search(query, immediately: true) }
    }
}

/// Whether the extension may read the viewer's Source Variables and cookies for all subscriptions
/// (`MusicExtensionAccess`): Allow, Don't Allow, or Ask First (the extension asks the first time it needs them).
private struct MusicExtensionAccessRow: View {
    let id: String
    @State private var answer: DriveAnswer = .asks

    var body: some View {
        SettingsRow(symbol: "key.fill", tint: .orange, title: L10n.text("Source Variables and Cookies"), subtitle: subtitle) {
            Picker(L10n.text("Source Variables and Cookies"), selection: Binding(get: { answer }, set: { set($0) })) {
                ForEach(DriveAnswer.allCases, id: \.self) { Text(Self.title($0)).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("music.extension.access")
        }
        .task { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: MusicExtensionAccess.changed).receive(on: RunLoop.main)) { _ in
            Task { await reload() }
        }
    }

    private var subtitle: String {
        switch answer {
        case .allowed: L10n.text("Gets your values and cookies for all subscriptions")
        case .denied: L10n.text("Gets no values or cookies")
        case .asks: L10n.text("Asks the first time it needs them")
        }
    }

    private func reload() async { answer = await MusicExtensionAccess.shared.answer(for: id) }

    private func set(_ new: DriveAnswer) {
        answer = new
        Task { await MusicExtensionAccess.shared.set(id, to: new) }
    }

    static func title(_ answer: DriveAnswer) -> String {
        switch answer {
        case .allowed: L10n.text("Allow")
        case .denied: L10n.text("Don't Allow")
        case .asks: L10n.text("Ask First")
        }
    }
}
#endif
