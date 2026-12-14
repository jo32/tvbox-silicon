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
                    Label(Self.title(kind), systemImage: kind == current ? "checkmark" : Self.symbol(kind))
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
        self.marked = marked; self.suggested = suggested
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
                ForEach(rows.marked) { row in markedRow(row) }
            }
        }
        if !rows.suggested.isEmpty {
            SettingsGroup(title: L10n.text("Suggested"), footer: L10n.text("Named like music sources. Add one to use its search and charts in Music.")) {
                ForEach(rows.suggested) { row in suggestedRow(row) }
            }
        }
    }

    @ViewBuilder private func markedRow(_ row: MusicSpiderRows.Row) -> some View {
        let name = SourceLabel(row.site.name).text
        #if os(tvOS)
        TVSettingsAction(title: L10n.text("Stop Using “%@” for Music", name)) { store.setMediaKind(.automatic, for: row.site, origin: row.origin) }
        #else
        HStack(spacing: 12) {
            MonogramIcon(seed: row.site.name, label: SourceLabel(row.site.name), size: MusicSourceMetrics.tile)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.body.weight(.semibold)).lineLimit(1)
                MusicSourceTags(tags: [L10n.text("Search"), L10n.text("Charts"), L10n.text("Plays Songs")], tint: MusicSourceKind.spiders.tint)
            }
            Spacer(minLength: 8)
            Menu {
                Button { store.setMediaKind(.video, for: row.site, origin: row.origin) } label: { Label(L10n.text("Use As Video Source"), systemImage: "film") }
                Button(role: .destructive) { store.setMediaKind(.automatic, for: row.site, origin: row.origin) } label: {
                    Label(L10n.text("Remove from Music"), systemImage: "minus.circle")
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
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.small)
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
/// A page with nothing on it yet: its artwork, what it is for, and the way to add one.
struct MusicSourceEmptyState: View {
    let icon: String
    let symbol: String
    let tint: Color
    let title: String
    let message: String
    var action: (title: String, run: () -> Void)? = nil
    var body: some View {
        VStack(spacing: 10) {
            KubaiArt(artwork: icon, side: MusicSourceMetrics.hero) { IconTile(symbol: symbol, tint: tint, size: MusicSourceMetrics.hero) }
            Text(title).font(.headline)
            Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let action {
                Button(action: action.run) {
                    Label(action.title, systemImage: "plus").font(.body.weight(.semibold)).foregroundStyle(.white).padding(.horizontal, 6)
                }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(tint)
                    .padding(.top, 4)
                    .accessibilityIdentifier("music.sources.emptyAdd")
            }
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
    func add(file: URL)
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

    // The Add sheets everywhere else (Sources › Add a Source, subscription forms) sit on the app's themed canvas
    // with rounded cards. A plain Form with .formStyle(.grouped) paints its own white grouped background, which
    // ignores that canvas and reads as a blank board on a themed device — the same sheet drawn two different ways.
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    addressCard
                    addButton
                    fileCard
                    if let message = model.message, model.failed {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout).foregroundStyle(Brand.amber)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 20)
                .frame(maxWidth: 640).frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background { Backdrop() }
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
        #else
        .presentationDetents([.medium, .large])
        #endif
        .fileImporter(isPresented: $importing, allowedContentTypes: fileTypes) { result in
            if case .success(let file) = result { model.add(file: file) }
        }
        .onAppear { startCount = model.addedCount; focused = true }
        .onChange(of: model.addedCount) { _, count in if count > startCount { dismiss() } }
    }

    /// The pasted address, its hint underneath, in the same card the Add-a-Source sheet draws.
    private var addressCard: some View {
        VStack(alignment: .leading, spacing: 10) {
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
                    .labelStyle(.titleAndIcon).buttonBorderShape(.capsule).appControlSize(.small).tint(tint)
                }
                #endif
            }
            Text(hint).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .musicAddSheetCard()
    }

    private var addButton: some View {
        Button(action: add) {
            HStack(spacing: 8) {
                if model.busy { ProgressView().appControlSize(.small) }
                Text(L10n.text("Add")).fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(tint)
        .disabled(model.busy || address.trimmingCharacters(in: .whitespaces).isEmpty)
        .accessibilityIdentifier("music.sources.addAddress")
    }

    private var fileCard: some View {
        Button { importing = true } label: {
            FormLabel(symbol: "doc.fill", tint: .orange, title: L10n.text("Choose File…"))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .musicAddSheetCard()
        .contentShape(Rectangle())
        .disabled(model.busy)
        .accessibilityIdentifier("music.sources.addFile")
    }

    private func add() {
        guard !model.busy else { return }
        model.add(address: address)
    }
}

/// The rounded card the Add-a-Source sheet uses for its fields, so the music Add sheets match it instead of
/// showing a white system Form. Defined locally because the Sources sheet's own card is private to its file.
private struct MusicAddSheetCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(14)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 1) }
    }
}
private extension View {
    func musicAddSheetCard() -> some View { modifier(MusicAddSheetCard()) }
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
    // with two sheets bound to one switch none opened.
    var body: some View {
        if model.sources.isEmpty {
            SettingsGroup {
                addSheet(MusicSourceEmptyState(icon: kind.icon, symbol: kind.symbol, tint: kind.tint, title: L10n.text("No LX Music Sources Yet"),
                                               message: MusicLXSourcesModel.note, action: (L10n.text("Add Source…"), { adding = true })))
            }
        } else {
                SettingsGroup(title: L10n.text("Asked in This Order"), footer: orderNote) {
                    ForEach(Array(model.sources.enumerated()), id: \.element.id) { index, source in
                        card(source, order: index + 1)
                    }
                }
                SettingsGroup(footer: MusicLXSourcesModel.note) {
                    if let message = model.message, !adding { MusicSourceMessage(text: message, failed: model.failed) }
                    addSheet(Button { adding = true } label: {
                        FormLabel(symbol: "plus", tint: kind.tint, title: L10n.text("Add Source…")).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .formRowButton().tint(.primary)
                    .accessibilityIdentifier("music.lx.add"))
                }
        }
    }

    private func addSheet(_ content: some View) -> some View {
        content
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
                Button { model.moveToTop(source) } label: { Label(L10n.text("Move to Top"), systemImage: "arrow.up.to.line") }
            }
            if model.canUpdate(source) {
                Button { model.update(source) } label: { Label(L10n.text("Update"), systemImage: "arrow.clockwise") }
            }
            Button(role: .destructive) { model.remove(source) } label: { Label(L10n.text("Remove"), systemImage: "trash") }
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
                SettingsGroup {
                    Button(role: .destructive) { confirmsRemove = true } label: {
                        FormLabel(symbol: "trash.fill", tint: .red, title: L10n.text("Remove Source")).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .formRowButton().tint(.red)
                    .accessibilityIdentifier("music.lx.remove")
                }
            }
            .confirmationDialog(L10n.text("Remove “%@”?", source.info.name), isPresented: $confirmsRemove, titleVisibility: .visible) {
                Button(L10n.text("Remove"), role: .destructive) { model.remove(source); dismiss() }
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
        if model.items.isEmpty {
            SettingsGroup {
                addSheet(MusicSourceEmptyState(icon: kind.icon, symbol: kind.symbol, tint: kind.tint, title: L10n.text("No Music Extensions Yet"),
                                               message: MusicExtensionsModel.note, action: (L10n.text("Add Extension…"), { adding = true })))
            }
        } else {
                SettingsGroup(title: L10n.text("Extensions")) {
                    ForEach(model.items) { item in card(item) }
                }
                SettingsGroup(footer: MusicExtensionsModel.note) {
                    if let message = model.message, !adding { MusicSourceMessage(text: message, failed: model.failed) }
                    addSheet(Button { adding = true } label: {
                        FormLabel(symbol: "plus", tint: kind.tint, title: L10n.text("Add Extension…")).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .formRowButton().tint(.primary)
                    .accessibilityIdentifier("music.extensions.add"))
                }
        }
    }

    /// The Add sheet, and the Music page's shelves fetched again after a change.
    private func addSheet(_ content: some View) -> some View {
        content
            #if DEBUG
            .task { if UserDefaults.standard.bool(forKey: "qaMusicSourcesAdd") { try? await Task.sleep(for: .seconds(1)); adding = true } }
            #endif
            .sheet(isPresented: $adding) {
                MusicSourceAddSheet(title: L10n.text("Add Music Extension"), placeholder: L10n.text("Extension address"),
                                    hint: L10n.text("The address of a Listenify extension (.js) or a musicdl source (.py), or choose the file."), tint: kind.tint,
                                    fileTypes: [.javaScript, .pythonScript, .plainText, .data], model: model)
            }
            .onAppear { model.changed = { [store] in Task { await store.musicBrowse.reload(.ext) } } }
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
            Button(role: .destructive) { model.remove(item) } label: { Label(L10n.text("Remove"), systemImage: "trash") }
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
                SettingsGroup {
                    Toggle(isOn: model.enabled(item)) { FormLabel(symbol: "power", tint: .green, title: L10n.text("Use This Extension")) }
                        .settingsSwitch()
                    let abilities = Self.abilities(item)
                    if !abilities.isEmpty {
                        FormLabel(symbol: "checklist", tint: MusicSourceKind.extensions.tint, title: L10n.text("Can Do"), subtitle: abilities.joined(separator: " · "))
                    }
                    if let origin = item.origin {
                        FormLabel(symbol: "link", tint: .gray, title: L10n.text("Address"), subtitle: origin.absoluteString)
                            .textSelection(.enabled)
                    }
                }
                SettingsGroup {
                    Button(role: .destructive) { confirmsRemove = true } label: {
                        FormLabel(symbol: "trash.fill", tint: .red, title: L10n.text("Remove Extension")).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .formRowButton().tint(.red)
                }
            }
            .confirmationDialog(L10n.text("Remove “%@”?", item.name), isPresented: $confirmsRemove, titleVisibility: .visible) {
                Button(L10n.text("Remove"), role: .destructive) { model.remove(item); dismiss() }
            }
        }
    }
}
#endif
