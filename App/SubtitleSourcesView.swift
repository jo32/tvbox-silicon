import SwiftUI
import TVCore

/// Settings › Subtitle Sources (#576 M2): the services subtitle search asks, each switched on or off, with the key
/// it needs; and scripts added by address. Keys go to the Keychain, never to the app's files or its logs.
struct SubtitleSourcesView: View {
    var availabilityChanged: ((Bool) -> Void)?
    @State private var sources: [SubtitleSourceSettings] = []
    @State private var address = ""
    @State private var adding = false
    @State private var failure: String?
    @AppStorage(SubtitleSearchPolicy.timeLimitKey) private var timeLimit = SubtitleSearchPolicy.defaultTimeLimit

    var body: some View {
        page
            .task { await reload() }
            .onChange(of: sources.contains(where: \.enabled)) { _, any in availabilityChanged?(any) }
    }

    @ViewBuilder private var page: some View {
        #if os(tvOS)
        TVSettingsSubpage(symbol: "captions.bubble", title: L10n.text("Subtitle Sources"), subtitle: Self.note) {
            TVSettingsSection {
                ForEach(sources, id: \.item.id) { source in
                    TVSettingsLink(title: source.item.name, value: source.status, warning: source.needsKey) {
                        detail(source)
                    }
                }
            }
            TVSettingsSection(footer: Self.timeLimitNote) {
                TVSettingsAction(title: L10n.text("Search Time Limit"), value: Self.seconds(timeLimit)) {
                    let limits = SubtitleSearchPolicy.timeLimits
                    timeLimit = limits[((limits.firstIndex(of: timeLimit) ?? 0) + 1) % limits.count]
                }
            }
            TVSettingsSection(title: L10n.text("Add a Source"), footer: failure ?? Self.addNote) {
                TVSettingsField(title: L10n.text("Script Address"), text: $address)
                TVSettingsAction(title: L10n.text("Add"), busy: adding) { add() }
                    .disabled(address.isEmpty || adding)
            }
        }
        #else
        Form {
            Section {
                ForEach(sources, id: \.item.id) { source in
                    let item = source.item
                    RouteLink { detail(source) } label: {
                        LabeledContent {
                            Text(source.status).foregroundStyle(source.needsKey ? AnyShapeStyle(Brand.amber) : AnyShapeStyle(.secondary))
                        } label: {
                            FormLabel(symbol: "captions.bubble.fill", tint: .orange, title: item.name,
                                      subtitle: item.builtIn ? nil : item.origin?.host())
                        }
                    }
                }
            } footer: {
                Text(Self.note)
            }
            Section {
                Picker(selection: $timeLimit) {
                    ForEach(SubtitleSearchPolicy.timeLimits, id: \.self) { Text(Self.seconds($0)).tag($0) }
                } label: {
                    FormLabel(symbol: "timer", tint: .blue, title: L10n.text("Search Time Limit"))
                }
            } footer: {
                Text(Self.timeLimitNote)
            }
            Section {
                TextField(L10n.text("Script Address"), text: $address, prompt: Text("https://…"))
                    #if os(iOS)
                    .keyboardType(.URL).textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .onSubmit(add)
                SettingsActionRow(symbol: "plus", tint: .green, title: L10n.text("Add"), busy: adding) { add() }
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || adding)
            } header: {
                Text(L10n.text("Add a Source"))
            } footer: {
                if let failure { Text(failure).foregroundStyle(Brand.rose) } else { Text(Self.addNote) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(L10n.text("Subtitle Sources"))
        #endif
    }

    static var note: String { L10n.text("Search Online in the player's subtitle menu asks the sources that are on. Most need a free key from their site.") }
    static var timeLimitNote: String { L10n.text("How long Search Online waits for the sources. Results show as each source answers, so a longer limit only waits longer for slow ones.") }
    static func seconds(_ value: Double) -> String { L10n.text("%@ seconds", String(Int(value))) }
    static var addNote: String { L10n.text("A source script reaches only the sites it lists, and can't read your files or other sources' keys.") }

    private func detail(_ source: SubtitleSourceSettings) -> some View {
        SubtitleSourcePage(source: source) {
            sources.removeAll { $0.item.id == source.item.id }
        }
    }

    private func reload() async {
        let library = SubtitleSourceLibrary.shared
        var listed: [SubtitleSourceSettings] = []
        for item in await library.items() {
            listed.append(SubtitleSourceSettings(item: item, values: await library.values(for: item.id)))
        }
        guard !Task.isCancelled else { return }
        sources = listed
    }

    private func add() {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !adding else { return }
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            failure = L10n.text("Enter an address that starts with http:// or https://.")
            return
        }
        adding = true; failure = nil
        Task {
            do {
                try await SubtitleSourceLibrary.shared.add(address: url)
                address = ""
            } catch {
                failure = L10n.text("The source wasn't added. %@", error.localizedDescription)
            }
            adding = false
            await reload()
        }
    }
}

/// The list can stay mounted while a source is open. Its row and the editor share the same settings.
@MainActor @Observable private final class SubtitleSourceSettings {
    let item: SubtitleSourceItem
    var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            Task { [enabled] in await SubtitleSourceLibrary.shared.setEnabled(item.id, enabled) }
        }
    }
    var values: [String: String] {
        didSet {
            guard values != oldValue else { return }
            Task { [values] in await SubtitleSourceLibrary.shared.setValues(values, for: item.id) }
        }
    }

    init(item: SubtitleSourceItem, values: [String: String]) {
        self.item = item
        self.enabled = item.enabled
        self.values = values
    }

    var needsKey: Bool {
        enabled && item.credentials.contains { field in
            field.required && (values[field.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var status: String {
        guard enabled else { return L10n.text("Off") }
        return needsKey ? L10n.text("Needs a Key") : L10n.text("On")
    }
}

/// One source: on or off, its key, what it reaches; an added one can be removed.
private struct SubtitleSourcePage: View {
    @Bindable var source: SubtitleSourceSettings
    let removed: () -> Void
    @Environment(\.dismiss) private var dismiss
    private var item: SubtitleSourceItem { source.item }
    private var reaches: String { L10n.text("Reaches %@.", item.domains.joined(separator: ", ")) }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { source.values[key] ?? "" }, set: { source.values[key] = $0 })
    }

    var body: some View {
        #if os(tvOS)
        TVSettingsSubpage(symbol: "captions.bubble", title: item.name, subtitle: reaches) {
            TVSettingsSection {
                TVSettingsToggle(title: L10n.text("Search This Source"), isOn: $source.enabled)
            }
            if !item.credentials.isEmpty {
                TVSettingsSection(title: L10n.text("Account"), footer: item.credentials.compactMap(\.note).joined(separator: "\n")) {
                    ForEach(item.credentials) { field in
                        TVSettingsField(title: Self.title(field), text: binding(field.key), secret: field.secret)
                    }
                }
            }
            if !item.builtIn {
                TVSettingsSection {
                    TVSettingsAction(title: L10n.text("Remove Source"), destructive: true) { remove() }
                }
            }
        }
        #else
        Form {
            Section {
                Toggle(isOn: $source.enabled) {
                    FormLabel(symbol: "magnifyingglass", tint: .blue, title: L10n.text("Search This Source"))
                }
                .settingsSwitch()
            } footer: {
                Text(reaches)
            }
            if !item.credentials.isEmpty {
                Section {
                    ForEach(item.credentials) { field in
                        // The name on the leading edge, the value on the trailing one, as in the Settings app.
                        LabeledContent {
                            let prompt = Text(field.required ? L10n.text("Required") : L10n.text("Optional"))
                            Group {
                                if field.secret {
                                    SecureField(Self.title(field), text: binding(field.key), prompt: prompt)
                                } else {
                                    TextField(Self.title(field), text: binding(field.key), prompt: prompt)
                                        #if os(iOS)
                                        .textInputAutocapitalization(.never)
                                        #endif
                                        .autocorrectionDisabled()
                                }
                            }
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                        } label: {
                            FormLabel(symbol: field.secret ? "key.fill" : "person.fill", tint: field.secret ? .orange : .gray, title: Self.title(field))
                        }
                    }
                } header: {
                    Text(L10n.text("Account"))
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(item.credentials.compactMap(\.note), id: \.self) { Text($0) }
                        if let homepage = item.homepage { Link(L10n.text("Get a Key"), destination: homepage) }
                    }
                }
            }
            if !item.builtIn {
                Section {
                    SettingsActionRow(symbol: "trash", title: L10n.text("Remove Source"), destructive: true) { remove() }
                } footer: {
                    if let origin = item.origin { Text(origin.absoluteString) }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(item.name)
        #endif
    }

    /// The field's name as the source gives it, in the viewer's language when it is one the app knows.
    static func title(_ field: SubtitleProviderManifest.Credential) -> String { L10n.text(field.title) }

    private func remove() {
        Task {
            await SubtitleSourceLibrary.shared.remove(item.id)
            removed()
            dismiss()
        }
    }
}

#if !os(tvOS)
/// The player's Search Online sheet on iPhone, iPad and the Mac: the video's title, season and episode (editable),
/// each source's progress, and the results best first with why they rank there. Choosing one downloads it and shows it.
struct SubtitleSearchSheet: View {
    let subtitles: ExternalSubtitles
    var slot: ExternalSubtitles.Slot = .primary
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var season = ""
    @State private var episode = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L10n.text("Title"), text: $title)
                        .onSubmit(search)
                        .autocorrectionDisabled()
                    HStack {
                        TextField(L10n.text("Season"), text: $season)
                        TextField(L10n.text("Episode"), text: $episode)
                    }
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    Button(L10n.text("Search"), action: search)
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                results
            }
            .formStyle(.grouped)
            .navigationTitle(slot == .secondary ? L10n.text("Search Secondary Subtitles") : L10n.text("Search Subtitles"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Done")) { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    // Value links only: a value link on a page pushed by a destination link doesn't push.
                    RouteLink { SubtitleSourcesView(availabilityChanged: subtitles.sourcesChanged) } label: {
                        Label(L10n.text("Subtitle Sources"), systemImage: "gearshape")
                    }
                }
            }
            .routeDestinations()
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 520)
        #endif
        .onAppear {
            let hint = subtitles.hint
            title = hint?.title ?? ""
            season = hint?.season.map(String.init) ?? ""
            episode = hint?.episode.map(String.init) ?? ""
            if subtitles.onlineState == .idle || subtitles.onlineState == .noSources { search() }
        }
    }

    @ViewBuilder private var results: some View {
        switch subtitles.onlineState {
        case .idle:
            EmptyView()
        case .noSources:
            Section {
                Text(L10n.text("No subtitle sources are on."))
                RouteLink { SubtitleSourcesView(availabilityChanged: subtitles.sourcesChanged) } label: {
                    Text(L10n.text("Subtitle Sources"))
                }
            } footer: {
                Text(SubtitleSourcesView.note)
            }
        case .searching, .done:
            Section {
                ForEach(subtitles.sourceNames, id: \.id) { source in
                    LabeledContent(source.name) { status(subtitles.online.statuses[source.id]) }
                }
            }
            // In the viewer's Subtitle Languages, in their order; the rest behind Show All Languages (#6262).
            let arranged = subtitles.arrangedOnline
            Section {
                if subtitles.online.candidates.isEmpty {
                    if subtitles.online.finished { Text(L10n.text("No subtitles found.")).foregroundStyle(.secondary) }
                } else {
                    ForEach(arranged.shown.prefix(60)) { candidate in result(candidate) }
                    if !arranged.hidden.isEmpty, !subtitles.showsAllLanguages {
                        Button { subtitles.showAllLanguages() } label: {
                            Label(L10n.text("Show All Languages (%@)", String(arranged.hidden.count)), menuIcon: "globe")
                        }
                        .accessibilityIdentifier("subtitleSearch.showAllLanguages")
                    }
                }
            } header: {
                if !subtitles.online.candidates.isEmpty { Text(L10n.text("Results")) }
            }
            if !arranged.hidden.isEmpty, subtitles.showsAllLanguages {
                Section {
                    ForEach(arranged.hidden.prefix(60)) { candidate in result(candidate) }
                } header: {
                    Text(L10n.text("Other Languages"))
                } footer: {
                    RouteLink { SubtitleLanguagesView() } label: { Text(L10n.text("Subtitle Languages")) }
                }
            }
        }
    }

    private func result(_ candidate: SubtitleCandidate) -> some View {
        Button { subtitles.download(candidate, to: slot); dismiss() } label: { SubtitleCandidateRow(candidate: candidate, chosen: subtitles.selected(in: slot) == candidate.id) }
            .buttonStyle(.plain)
    }

    @ViewBuilder private func status(_ status: SubtitleSearchProgress.Status?) -> some View {
        switch status {
        case .searching?, nil: ProgressView().appControlSize(.small)
        case .found(let count)?: Text(count == 0 ? L10n.text("None") : L10n.text("%@ found", String(count))).foregroundStyle(.secondary)
        case .failed(let error)?: Text(error.localizedDescription).foregroundStyle(Brand.amber).multilineTextAlignment(.trailing).lineLimit(3)
        }
    }

    private func search() {
        guard let hint = (subtitles.hint ?? SubtitleHint(title: title)).edited(title: title, season: season, episode: episode) else { return }
        subtitles.search(hint)
    }
}

/// A search result: its name, then language, source and format, then why it ranks where it does.
struct SubtitleCandidateRow: View {
    let candidate: SubtitleCandidate
    var chosen = false
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(candidate.title).lineLimit(2)
                Text(candidate.detail).font(.caption).foregroundStyle(.secondary)
                if !candidate.tags.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(candidate.tags, id: \.self) { tag in
                            Text(tag).font(.caption2.weight(.medium)).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            if chosen { Image(systemName: "checkmark").foregroundStyle(.tint) }
        }
        .contentShape(Rectangle())
    }
}
#endif

extension SubtitleCandidate {
    /// "Chinese (Simplified) · OpenSubtitles · SRT"
    var detail: String {
        var parts: [String] = []
        if !language.isEmpty { parts.append(L10n.locale.localizedString(forIdentifier: language) ?? language) }
        parts.append(providerName.isEmpty ? provider : providerName)
        if let format, !format.isEmpty { parts.append(format.uppercased()) }
        return parts.joined(separator: " · ")
    }

    /// Why it ranks where it does, then what kind of subtitles they are.
    var tags: [String] {
        reasons.map(\.title) + (forced ? [L10n.text("Forced")] : []) + (hearingImpaired ? [L10n.text("SDH")] : [])
    }
}
