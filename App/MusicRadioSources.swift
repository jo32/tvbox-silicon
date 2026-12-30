import SwiftUI
import TVCore

// MARK: Sources › Music › Radio

/// The stations and radio playlists Music › Radio plays: add them, refresh a playlist, or let one go.
struct MusicRadioSourcesSection: View {
    /// Opened from an empty Radio page, to add the first one: the Add sheet comes up with it.
    var adds = false
    private let kind = MusicSourceKind.radio
    private var library: RadioStations { RadioStations.shared }
    #if os(tvOS)
    @State private var model = RadioAdding()
    #else
    @State private var adding = false
    @State private var offered = false
    @State private var arrangingPlaylists = false
    @State private var arrangingOwn = false
    #endif

    var body: some View {
        #if os(tvOS)
        TVSettingsSection(title: L10n.text("Add Station"), footer: model.failure ?? RadioAdding.note) {
            TVSettingsField(title: L10n.text("Station or Playlist Address"), text: $model.address)
            TVSettingsField(title: L10n.text("Name (optional)"), text: $model.name)
            TVSettingsAction(title: model.busy ? L10n.text("Adding…") : L10n.text("Add Station"), busy: model.busy) { model.add {} }
                .disabled(!model.ready)
        }
        .onDisappear { model.cancel() }
        if !library.playlists.isEmpty {
            TVSettingsSection(title: L10n.text("Radio Playlists")) {
                TVSettingsAction(title: L10n.text("Refresh All"), busy: !library.refreshing.isEmpty) { Task { await library.refreshAll() } }
                ForEach(Array(library.playlists.enumerated()), id: \.element.id) { index, playlist in
                    if index > 0 {
                        TVSettingsAction(title: L10n.text("Move “%@” Up", playlist.title)) {
                            var addresses = library.playlists.map { $0.address.absoluteString }
                            addresses.swapAt(index, index - 1)
                            library.arrangePlaylists(as: addresses)
                        }
                    }
                    TVSettingsAction(title: L10n.text("Unsubscribe from “%@”", playlist.title), value: value(playlist)) { library.remove(playlist) }
                }
            }
        }
        if !library.own.isEmpty {
            TVSettingsSection(title: L10n.text("My Stations")) {
                ForEach(Array(library.own.enumerated()), id: \.element.id) { index, station in
                    if index > 0 {
                        TVSettingsAction(title: L10n.text("Move “%@” Up", station.name)) {
                            var streams = library.own.map { $0.stream.absoluteString }
                            streams.swapAt(index, index - 1)
                            library.arrangeOwn(as: streams)
                        }
                    }
                    TVSettingsAction(title: L10n.text("Remove “%@”", station.name)) { library.remove(station) }
                }
            }
        }
        #else
        let isEmpty = library.playlists.isEmpty && library.own.isEmpty
        if isEmpty {
            SettingsGroup {
                MusicSourceEmptyState(icon: kind.icon, symbol: kind.symbol, tint: kind.tint, title: L10n.text("No Radio Stations Yet"), message: RadioAdding.note)
            }
        }
        if !library.playlists.isEmpty {
            SettingsGroup(title: L10n.text("Radio Playlists")) {
                ForEach(library.playlists) { row($0) }
                if library.playlists.count > 1 {
                    Button { arrangingPlaylists = true } label: {
                        FormLabel(symbol: "arrow.up.arrow.down", tint: kind.tint, title: L10n.text("Arrange Playlists"))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .formRowButton().tint(.primary)
                    .accessibilityIdentifier("music.radio.arrangePlaylists")
                }
            }
        }
        if !library.own.isEmpty {
            SettingsGroup(title: L10n.text("My Stations")) {
                ForEach(library.own) { row($0) }
                if library.own.count > 1 {
                    Button { arrangingOwn = true } label: {
                        FormLabel(symbol: "arrow.up.arrow.down", tint: kind.tint, title: L10n.text("Arrange Stations"))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .formRowButton().tint(.primary)
                    .accessibilityIdentifier("music.radio.arrangeStations")
                }
            }
        }
        // The same row before and after the first station: the sheet hangs on it, and a sheet whose row went away with
        // what it added could not be opened a second time.
        SettingsGroup(footer: isEmpty ? nil : RadioAdding.note) {
            addSheet(Button { adding = true } label: {
                FormLabel(symbol: "plus", tint: kind.tint, title: L10n.text("Add Station")).frame(maxWidth: .infinity, alignment: .leading)
            }
            .formRowButton().tint(.primary)
            .accessibilityIdentifier("music.radio.add"))
            if !library.playlists.isEmpty {
                SettingsActionRow(symbol: "arrow.clockwise", tint: .blue, title: L10n.text("Refresh All"), busy: !library.refreshing.isEmpty) {
                    Task { await library.refreshAll() }
                }
                .disabled(!library.refreshing.isEmpty)
            }
        }
        #endif
    }

    private func value(_ playlist: RadioPlaylist) -> String {
        library.failed.contains(playlist.id) ? L10n.text("Couldn't Refresh") : L10n.text("%lld stations", library.count(of: playlist))
    }

    #if !os(tvOS)
    private func addSheet(_ content: some View) -> some View {
        content
            .sheet(isPresented: $arrangingPlaylists) {
                RadioArrangeSheet(title: L10n.text("Arrange Playlists"),
                                  items: library.playlists.map { .init(id: $0.address.absoluteString, title: $0.title, detail: value($0)) }) {
                    library.arrangePlaylists(as: $0)
                }
            }
            .sheet(isPresented: $arrangingOwn) {
                RadioArrangeSheet(title: L10n.text("Arrange Stations"),
                                  items: library.own.map { .init(id: $0.stream.absoluteString, title: $0.name, detail: $0.stream.host() ?? "") }) {
                    library.arrangeOwn(as: $0)
                }
            }
            .sheet(isPresented: $adding) { RadioAddSheet() }
            .task {
                #if DEBUG
                let adds = adds || UserDefaults.standard.bool(forKey: "qaMusicSourcesAdd")
                #endif
                guard adds, !offered else { return }
                offered = true
                // Once the page has slid in: a sheet asked for during the push doesn't come up.
                try? await Task.sleep(for: .milliseconds(550))
                if !Task.isCancelled { adding = true }
            }
    }

    private func row(_ playlist: RadioPlaylist) -> some View {
        HStack(spacing: 12) {
            MonogramIcon(seed: playlist.title, label: SourceLabel(playlist.title), size: MusicSourceMetrics.tile)
            VStack(alignment: .leading, spacing: 3) {
                Text(playlist.title).font(.body.weight(.semibold)).lineLimit(1)
                Text(value(playlist)).font(.caption).monospacedDigit()
                    .foregroundStyle(library.failed.contains(playlist.id) ? AnyShapeStyle(Brand.amber) : AnyShapeStyle(.secondary))
            }
            Spacer(minLength: 8)
            if library.refreshing.contains(playlist.id) { ProgressView().appControlSize(.small) }
            Menu {
                Button { Task { await library.refresh(playlist) } } label: { Label(L10n.text("Refresh"), menuIcon: "arrow.clockwise") }
                Button(role: .destructive) { unsubscribe(playlist) } label: { Label(L10n.text("Unsubscribe"), menuIcon: "minus.circle") }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3).foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(L10n.text("More"))
        }
        .padding(.vertical, 4)
        .swipeActions {
            Button(role: .destructive) { unsubscribe(playlist) } label: { Label(L10n.text("Unsubscribe"), systemImage: "minus.circle") }
        }
        .accessibilityIdentifier("music.radio.playlist")
    }

    private func row(_ station: RadioStation) -> some View {
        HStack(spacing: 12) {
            MonogramIcon(seed: station.name, label: SourceLabel(station.name), size: MusicSourceMetrics.tile)
            VStack(alignment: .leading, spacing: 3) {
                Text(station.name).font(.body.weight(.semibold)).lineLimit(1)
                Text(station.stream.host() ?? station.stream.absoluteString).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Menu {
                Button(role: .destructive) { remove(station) } label: { Label(L10n.text("Remove Station"), menuIcon: "trash") }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3).foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(L10n.text("More"))
        }
        .padding(.vertical, 4)
        .swipeActions {
            Button(role: .destructive) { remove(station) } label: { Label(L10n.text("Remove Station"), systemImage: "trash") }
        }
        .accessibilityIdentifier("music.radio.station")
    }

    private func unsubscribe(_ playlist: RadioPlaylist) { withAnimation(ContinuousMotion.rows) { library.remove(playlist) } }
    private func remove(_ station: RadioStation) { withAnimation(ContinuousMotion.rows) { library.remove(station) } }
    #endif
}

/// Adds what was typed and says how it went, for the sheet and Apple TV's page.
@MainActor @Observable private final class RadioAdding {
    var name = ""
    var address = ""
    private(set) var busy = false
    private(set) var failure: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    var ready: Bool { !busy && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    static var note: String { L10n.text("Paste one station's stream, or a playlist (M3U or TXT) of many. A playlist's stations are refreshed every day.") }

    func add(done: @escaping () -> Void) {
        guard ready else { return }
        busy = true; failure = nil
        task = Task {
            defer { busy = false }
            do {
                _ = try await RadioStations.shared.add(name: name, address: address)
                name = ""; address = ""
                done()
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }
    /// The page closed while the address was being asked: nothing is added behind it.
    func cancel() { task?.cancel() }
}

#if !os(tvOS)
private struct RadioAddSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model = RadioAdding()
    var body: some View {
        MusicSheet(title: L10n.text("Add Station"), symbol: "antenna.radiowaves.left.and.right") {
            Form {
                Section {
                    TextField(L10n.text("Station or Playlist Address"), text: $model.address)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                        .submitLabel(.go).onSubmit(add)
                        .accessibilityIdentifier("radio.address")
                    TextField(L10n.text("Name (optional)"), text: $model.name).onSubmit(add)
                    if let failure = model.failure { Text(failure).font(.footnote).foregroundStyle(.red) }
                } footer: {
                    Text(RadioAdding.note)
                }
                Section {
                    Button(model.busy ? L10n.text("Adding…") : L10n.text("Add Station"), action: add)
                        .disabled(!model.ready)
                        .accessibilityIdentifier("radio.address.add")
                }
            }
            .formStyle(.grouped)
            #if os(iOS)
            // Sources hides its Form's background, and a sheet opened from it inherits that (#6665).
            .scrollContentBackground(.visible)
            #endif
        }
        .onDisappear { model.cancel() }
    }
    private func add() { model.add { dismiss() } }
}
#endif

#if !os(tvOS)
/// Arrange Playlists / Arrange Stations (#10891), as Arrange Songs does it: drag in edit mode, one-tap
/// moves in a row's menu, saved on Done; Cancel leaves the order as it was. The Radio page's sections
/// follow the playlists' order, My Stations the stations'.
private struct RadioArrangeSheet: View {
    struct Item: Identifiable { let id: String; let title: String; let detail: String }
    let title: String
    let save: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var items: [Item]

    init(title: String, items: [Item], save: @escaping ([String]) -> Void) {
        self.title = title; self.save = save
        _items = State(initialValue: items)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title).font(.body.weight(.medium)).lineLimit(1)
                            if !item.detail.isEmpty {
                                Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .contextMenu {
                            if index > 0 {
                                Button(L10n.text("Move to Top"), menuIcon: "arrow.up.to.line") { move(index, to: 0) }
                                Button(L10n.text("Move Up"), menuIcon: "arrow.up") { move(index, to: index - 1) }
                            }
                            if index < items.count - 1 {
                                Button(L10n.text("Move Down"), menuIcon: "arrow.down") { move(index, to: index + 2) }
                                Button(L10n.text("Move to Bottom"), menuIcon: "arrow.down.to.line") { move(index, to: items.count) }
                            }
                        }
                    }
                    .onMove { items.move(fromOffsets: $0, toOffset: $1) }
                }
            }
            #if os(iOS)
            .environment(\.editMode, .constant(.active))
            #endif
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done")) { save(items.map(\.id)); dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 520, idealHeight: 640)
        #endif
    }

    private func move(_ index: Int, to offset: Int) {
        withAnimation(.smooth) { items.move(fromOffsets: IndexSet(integer: index), toOffset: offset) }
    }
}
#endif
