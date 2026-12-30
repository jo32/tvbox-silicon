import SwiftUI
import TVCore
#if !os(tvOS)
import CryptoKit
import UniformTypeIdentifiers
import WebKit
#endif

/// Comic Sources › Manga Page: which rows of the reader's own comics the page shows (#9804, #6857).
private struct MangaPageRowsGroup: View {
    @StoredSetting(MangaPageRows.historyKey) private var showsHistory = true
    @StoredSetting(MangaPageRows.favoritesKey) private var showsFavorites = true
    private static var footer: String { L10n.text("Hiding a row here only takes it off the Manga page. Reading history and favorites are kept, and favorites stay on the Favorites page.") }

    var body: some View {
        #if os(tvOS)
        SettingsGroup(title: L10n.text("Manga Page"), footer: Self.footer) {
            TVSettingsToggle(title: L10n.text("Continue Reading"), isOn: $showsHistory)
            TVSettingsToggle(title: L10n.text("Favorites"), isOn: $showsFavorites)
        }
        #else
        Section {
            Toggle(isOn: $showsHistory) {
                FormLabel(symbol: "book.fill", tint: Brand.amber, title: L10n.text("Continue Reading"))
            }
            .settingsSwitch()
            .accessibilityIdentifier("mangaSources.showsHistory")
            Toggle(isOn: $showsFavorites) {
                FormLabel(symbol: "heart.fill", tint: Brand.rose, title: L10n.text("Favorites"))
            }
            .settingsSwitch()
            .accessibilityIdentifier("mangaSources.showsFavorites")
        } header: { Text(L10n.text("Manga Page")) } footer: { Text(Self.footer) }
        #endif
    }
}

/// Installed comic sources, the source lists they come from, and adding one by its address.
struct MangaSourcesView: View {
    @State private var store = MangaStore.shared
    @State private var address = ""
    @State private var komgaName = ""
    @State private var komgaAddress = ""
    @State private var komgaAccount = ""
    @State private var komgaSecret = ""
    @State private var repository = ""
    @State private var working = false
    @State private var importingFile = false
    @State private var message: String?
    /// What updating an installed source from its address came to, under the Installed list.
    @State private var updateMessage: String?
    @State private var filter = ""
    #if !os(tvOS)
    @State private var selecting = false
    @State private var selected = Set<MangaInstalledSource>()
    @State private var confirmingRemoval = false
    @State private var selectionGeneration = 0
    #endif
    private let failures = RefreshFailures.shared

    private var canUpdate: Bool { store.sources.contains { $0.origin != nil && !$0.isKomga } }

    private func updateAll() {
        guard !working else { return }
        working = true; updateMessage = nil
        Task {
            let failed = await MangaSources.shared.refreshAll()
            store.reloadSources()
            failures.replace([.comicSource, .comicSourceList], with: failed)
            updateMessage = SourceRefresh.notice(failed) ?? L10n.text("Refreshed.")
            working = false
        }
    }

    var body: some View {
        #if os(tvOS)
        tvBody
        #else
        listBody
        #endif
    }

    #if os(tvOS)
    /// Apple TV: a Settings subpage like the others under Settings, with glass rows rather than the system's list.
    private var tvBody: some View {
        SettingsPage(title: L10n.text("Comic Sources"), symbol: "books.vertical",
                     subtitle: L10n.text("Comic sources are Venera scripts (.js), TVBox Python spiders (.py) or Tachiyomi/Mihon extensions (.jar). Each one reads a website; the website's content is its own."),
                     wide: true) {
            SettingsGroup(title: L10n.text("Installed"),
                          footer: store.sources.isEmpty ? nil : updateMessage) {
                if store.sources.isEmpty {
                    // The page's only focusable row: with none, Back left the app (#10493).
                    Button {} label: { TVSettingsRowLabel(title: L10n.text("No comic sources yet. Open a comic source list in Subscriptions and install the sources you want.")) }.buttonStyle(TVReadingRowStyle())
                }
                if canUpdate {
                    TVSettingsAction(title: L10n.text("Refresh All"), busy: working, action: updateAll).disabled(working)
                }
                if !store.sources.isEmpty {
                    TVSettingsLink(title: L10n.text("Check Comic Sources"),
                                   value: MangaSourceCheck.shared.summary(store.sources)) { MangaSourceCheckView() }
                }
                TVSettingsColumns { ForEach(store.sources) { source in
                    let failure = failures.failure(.comicSource, source.key)
                    RouteLink { MangaSourceSettingsView(key: source.key) } label: {
                        TVSettingsRowLabel(title: source.name, detail: source.version.isEmpty ? nil : source.version,
                                           value: failure?.reason ?? (store.hiddenSourceKeys.contains(source.key) ? L10n.text("Hidden") : MangaSources.shared.hasAccount(source) ? L10n.text("Signed In") : nil),
                                           warning: failure != nil, chevron: true)
                    }
                    .glassRow()
                } }
            }
            if !store.repositories.isEmpty {
                SettingsGroup(title: L10n.text("Install From")) {
                    ForEach(store.repositories, id: \.self) { url in
                        let failure = failures.failure(.comicSourceList, url.absoluteString)
                        TVSettingsLink(title: MangaSources.title(of: url), value: failure?.reason, warning: failure != nil) { MangaRepositoryView(url: url) }
                    }
                }
            }
            SettingsGroup(title: L10n.text("Add by Address"), footer: message) {
                // A plain field: an alert or sheet on a pushed page hangs tvOS 27 (#272).
                TextField(L10n.text("Source or comic file address (.js/.py/.jar/.zip/.cbz/.epub)"), text: $address)
                    .textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onSubmit(installAddress)
                    .padding(.horizontal, 12)
                TVSettingsAction(title: L10n.text("Install"), busy: working, action: installAddress)
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || working)
            }
            SettingsGroup(title: L10n.text("Add Komga Server"),
                          footer: L10n.text("A Komga server's libraries become categories and its series comics. An address without a scheme uses HTTPS; an http:// address sends the account unencrypted. Leave Account empty to use an API key as the password. The account is kept in the Keychain, for this profile and server only.")) {
                TextField(L10n.text("Name"), text: $komgaName)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding(.horizontal, 12)
                TextField(L10n.text("Address"), text: $komgaAddress)
                    .textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding(.horizontal, 12)
                TextField(L10n.text("Account"), text: $komgaAccount)
                    .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding(.horizontal, 12)
                SecureField(L10n.text("Password"), text: $komgaSecret).textContentType(.password)
                    .padding(.horizontal, 12)
                TVSettingsAction(title: L10n.text("Add"), busy: working, action: addKomga)
                    .disabled(komgaAddress.trimmingCharacters(in: .whitespaces).isEmpty || working)
            }
            MangaPageRowsGroup()
            // The reader on the TV has no menu of its own. Split Wide Pages isn't here: a TV is never a portrait screen.
            SettingsGroup(title: L10n.text("Comic Reader"), footer: L10n.text("Crops the blank paper around each page so the picture fills the screen.")
                           + (MangaPageUpscaling.available ? " " + L10n.text("Upscale Pages sharpens pages smaller than the screen with Anime4K or Waifu2x.") : "")) {
                TVSettingsToggle(title: L10n.text("Trim Margins"), isOn: $store.trimsMargins)
                TVMangaUpscalingRow()
                TVMangaColoringRow()
            }
        }
        .onAppear { store.reloadSources() }
    }
    #endif

    #if !os(tvOS)
    /// The installed sources the filter shows (#2740), as a list's own page filters its sources.
    private var shown: [MangaInstalledSource] {
        guard !filter.isEmpty else { return store.sources }
        return store.sources.filter { $0.name.localizedCaseInsensitiveContains(filter) || $0.key.localizedCaseInsensitiveContains(filter) }
    }

    private var shownRepositories: [URL] {
        guard !filter.isEmpty else { return store.repositories }
        return store.repositories.filter { MangaSources.title(of: $0).localizedCaseInsensitiveContains(filter) || $0.absoluteString.localizedCaseInsensitiveContains(filter) }
    }

    private var listBody: some View {
        let shown = self.shown
        let shownRepositories = self.shownRepositories
        return List {
            Section {
                if canUpdate {
                    SettingsActionRow(symbol: "arrow.clockwise", title: L10n.text("Refresh All"), busy: working, action: updateAll)
                        .disabled(working)
                }
                if !store.sources.isEmpty {
                    RouteLink { MangaSourceCheckView() } label: {
                        FormLabel(symbol: "checklist", tint: .purple, title: L10n.text("Check Comic Sources"),
                                  subtitle: MangaSourceCheck.shared.summary(store.sources))
                    }
                    .accessibilityIdentifier("mangaSources.check")
                }
                if store.sources.isEmpty {
                    Text(L10n.text("No comic sources yet. Open a comic source list in Subscriptions and install the sources you want.")).foregroundStyle(.secondary)
                } else if shown.isEmpty {
                    Text(L10n.text("No results")).foregroundStyle(.secondary)
                }
                if !shown.isEmpty || selecting {
                    SettingsActionRow(symbol: "checklist", tint: .purple, title: L10n.text(selecting ? "Done" : "Select")) {
                        withAnimation(ContinuousMotion.rows) { selecting.toggle(); selected.removeAll() }
                        selectionGeneration = store.generation
                    }
                    .disabled(working)
                    if selecting {
                        SettingsActionRow(symbol: "checkmark.circle", tint: .green, title: L10n.text("Select All")) { selected = Set(shown) }
                            .disabled(working)
                        SettingsActionRow(symbol: "trash", title: L10n.text("Delete selected (%lld)", shown.filter { selected.contains($0) }.count), destructive: true) {
                            confirmingRemoval = true
                        }
                        .disabled(!shown.contains { selected.contains($0) } || working)
                    }
                }
                ForEach(shown) { source in
                    if selecting {
                        Button {
                            if !selected.insert(source).inserted { selected.remove(source) }
                        } label: {
                            Label(source.name, systemImage: selected.contains(source) ? "checkmark.circle.fill" : "circle")
                        }
                        .disabled(working)
                        .accessibilityAddTraits(selected.contains(source) ? [.isSelected] : [])
                    } else {
                        RouteLink { MangaSourceSettingsView(key: source.key) } label: {
                            HStack {
                                let failure = failures.failure(.comicSource, source.key)
                                FormLabel(symbol: "book.closed.fill", tint: .orange, title: source.name,
                                          subtitle: failure?.reason ?? (store.hiddenSourceKeys.contains(source.key) ? L10n.text("Hidden") + " · " : "")
                                            + (source.version.isEmpty ? source.key : "\(source.key) · \(source.version)"),
                                          warning: failure != nil)
                                Spacer()
                                if MangaSources.shared.hasAccount(source) {
                                    Image(systemName: "person.crop.circle.badge.checkmark").foregroundStyle(.secondary)
                                        .accessibilityLabel(L10n.text("Signed In"))
                                }
                            }
                        }
                        #if !os(tvOS)
                        .contextMenu {
                            // A source installed by address (or from a list) can be fetched again from where it
                            // came from; install replaces it in place, keeping its settings and place in the list.
                            // Pasted or imported sources have no origin, so they offer no update.
                            if source.origin != nil, !source.isKomga {
                                Button(L10n.text("Update")) { update(source) }
                                    .disabled(working)
                            }
                            Button(L10n.text("Remove"), role: .destructive) { Task { await store.remove(source.key) } }
                        }
                        #endif
                        .disabled(working)
                    }
                }
                #if !os(tvOS)
                .onDelete(perform: selecting || working ? nil : { offsets in
                    let keys = offsets.map { shown[$0].key }
                    Task { for key in keys { await store.remove(key) } }
                })
                // Reordering is by the full list's places, so it waits until the filter is cleared.
                .onMove(perform: !selecting && !working && filter.isEmpty ? { offsets, destination in store.move(offsets, destination) } : nil)
                #endif
            } header: { Text(L10n.text("Installed")) } footer: {
                #if !os(tvOS)
                if let updateMessage { Text(updateMessage) }
                if filter.isEmpty, store.sources.count > 1 { Text(L10n.text("Drag to reorder. Search lists sources in this order.")) }
                #endif
            }

            if filter.isEmpty { MangaPageRowsGroup() }

            if !shownRepositories.isEmpty {
                Section {
                    ForEach(shownRepositories, id: \.self) { url in
                        RouteLink { MangaRepositoryView(url: url) } label: {
                            let failure = failures.failure(.comicSourceList, url.absoluteString)
                            FormLabel(symbol: "books.vertical.fill", tint: .orange, title: MangaSources.title(of: url), subtitle: failure?.reason, warning: true)
                        }
                        #if !os(tvOS)
                        .contextMenu {
                            // The repository's address to share or paste elsewhere (#3501).
                            Button(L10n.text("Copy")) { copyToPasteboard(url.absoluteString) }
                            Button(L10n.text("Remove Source List"), role: .destructive) { store.removeRepository(url) }
                        }
                        #endif
                    }
                    #if !os(tvOS)
                    .onDelete { offsets in
                        let urls = offsets.map { shownRepositories[$0] }
                        for url in urls { store.removeRepository(url) }
                    }
                    #endif
                } header: { Text(L10n.text("Install From")) } footer: {
                    Text(L10n.text("Comic sources are Venera scripts (.js), TVBox Python spiders (.py), Tachiyomi/Mihon extensions (.jar) or one comic file (.zip, .cbz, .rar, .cbr, .7z, .cb7, .epub). A script reads a website; the website's content is its own."))
                }
            }

            Section {
                TextField(L10n.text("Source address (.js/.py/.jar)"), text: $address)
                    .textContentType(.URL)
                    #if os(iOS)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    #endif
                    .onSubmit(installAddress)
                SettingsActionRow(symbol: "arrow.down.circle", title: L10n.text("Install"), busy: working, action: installAddress)
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || working)
                // A script or comic file already on the device (sent from a chat app, say) installs from
                // the file itself, the way music sources do; `.data` too, so a file the picker doesn't
                // type isn't greyed out.
                SettingsActionRow(symbol: "doc.badge.plus", title: L10n.text("Add from File…"), busy: working) { importingFile = true }
                    .disabled(working)
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            } header: { Text(L10n.text("Add by Address")) }

            Section {
                TextField(L10n.text("Name"), text: $komgaName)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                TextField(L10n.text("Address"), text: $komgaAddress)
                    .textContentType(.URL)
                    #if os(iOS)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    #endif
                TextField(L10n.text("Account"), text: $komgaAccount)
                    .textContentType(.username).autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                SecureField(L10n.text("Password"), text: $komgaSecret).textContentType(.password)
                SettingsActionRow(symbol: "server.rack", title: L10n.text("Add"), busy: working, action: addKomga)
                    .disabled(komgaAddress.trimmingCharacters(in: .whitespaces).isEmpty || working)
            } header: { Text(L10n.text("Add Komga Server")) } footer: {
                Text(L10n.text("A Komga server's libraries become categories and its series comics. An address without a scheme uses HTTPS; an http:// address sends the account unencrypted. Leave Account empty to use an API key as the password. The account is kept in the Keychain, for this profile and server only."))
            }
        }
        .onChange(of: filter) { _, _ in selected.removeAll(); confirmingRemoval = false }
        .onChange(of: store.generation) { _, _ in
            selecting = false; selected.removeAll(); confirmingRemoval = false
        }
        .confirmationDialog(L10n.text("Delete %lld selected items?", shown.filter { selected.contains($0) }.count), isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button(L10n.text("Remove"), role: .destructive) { removeSelected() }
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
        .pageSearchable(text: $filter, prompt: L10n.text("Filter comic sources"))
        .screenTitle(L10n.text("Comic Sources"))
        .onAppear { store.reloadSources() }
        // The copying picker, as every other import uses: in a sideloaded app run inside another one
        // (LiveContainer) the plain picker greys local files out, or Open does nothing (#3608, #3683).
        .copyingFileImporter(isPresented: $importingFile,
                             allowedContentTypes: [.javaScript, .pythonScript, .plainText, .data, .zip]
                                 + ["cbz", "rar", "cbr", "7z", "cb7", "epub"].compactMap { UTType(filenameExtension: $0) },
                             allowsMultipleSelection: true) { result in
            switch result {
            case .success(let files) where !files.isEmpty: installFiles(files)
            case .success: message = L10n.text("Import failed: %@", L10n.text("No file was handed over."))
            case .failure(let error as CocoaError) where error.code == .userCancelled: break
            case .failure(let error): message = L10n.text("Import failed: %@", error.localizedDescription)
            }
        }
    }
    private func removeSelected() {
        guard !working, selectionGeneration == store.generation else { return }
        let pending = shown.filter { selected.contains($0) }
        guard !pending.isEmpty else { return }
        let profile = MangaSources.shared.root
        let generation = store.generation
        working = true
        Task {
            defer { working = false; selecting = false; selected.removeAll() }
            for source in pending {
                guard !Task.isCancelled, store.generation == generation,
                      MangaSources.shared.root == profile else { break }
                // If the source was replaced meanwhile, leave the replacement untouched.
                guard MangaSources.shared.installed(source.key) == source else { continue }
                await store.remove(source.key, profile: profile)
            }
        }
    }
    #endif

    private func addRepository() {
        guard let url = URL(string: repository.trimmingCharacters(in: .whitespaces)), url.scheme?.hasPrefix("http") == true else {
            message = L10n.text("Enter a web address that starts with http:// or https://."); return
        }
        store.addRepository(url)
        repository = ""
    }

    /// Fetches an installed source again from its origin. A failed fetch leaves the installed
    /// script untouched: `install(from:)` only replaces it after the new script inspects cleanly.
    private func update(_ source: MangaInstalledSource) {
        working = true; updateMessage = nil
        Task {
            defer { working = false }
            do {
                try await MangaSources.shared.update(source)
                store.reloadSources()
                failures.update(.comicSource, source.key, failure: nil)
                updateMessage = L10n.text("Updated “%@”.", source.name)
            } catch {
                failures.update(.comicSource, source.key, failure: SourceRefresh.failure(.comicSource, item: source.key, name: source.name, error))
                updateMessage = error.mangaMessage
            }
        }
    }

    /// Installs each picked file in turn, with no origin — like a pasted one, it has no address to
    /// update from: a script as a source, a comic file (ZIP, CBZ, RAR, CBR, 7z, CB7 or EPUB) as a
    /// comic of its own. A file that doesn't inspect cleanly is reported and the rest still install.
    private func installFiles(_ files: [URL]) {
        working = true; message = nil
        Task {
            defer { working = false }
            var installed = 0
            var failures: [String] = []
            for file in files {
                do {
                    if ComicNames.isComicFile(file.lastPathComponent) {
                        try await MangaSources.shared.install(fileAt: file, name: file.lastPathComponent)
                    } else {
                        let code = try String(contentsOf: file, encoding: .utf8)
                        try await MangaSources.shared.install(code: code, origin: nil, fileName: file.lastPathComponent)
                    }
                    installed += 1
                } catch { failures.append("\(file.lastPathComponent): \(error.mangaMessage)") }
            }
            store.reloadSources()
            message = failures.isEmpty ? (installed > 0 ? L10n.text("Installed.") : nil)
                : failures.joined(separator: "\n")
        }
    }

    /// Adds the Komga server as a comic source; the server is asked for its libraries
    /// first, so a wrong address or account adds nothing and says why. An address
    /// without a scheme means HTTPS (`MangaSources.komgaAddress`).
    private func addKomga() {
        guard let url = MangaSources.komgaAddress(from: komgaAddress) else {
            message = L10n.text("Enter a web address that starts with http:// or https://."); return
        }
        working = true; message = nil
        Task {
            defer { working = false }
            do {
                try await MangaSources.shared.addKomga(name: komgaName, address: url,
                                                      username: komgaAccount.trimmingCharacters(in: .whitespaces),
                                                      secret: komgaSecret)
                store.reloadSources()
                message = L10n.text("Installed.")
                komgaName = ""; komgaAddress = ""; komgaAccount = ""; komgaSecret = ""
            } catch { message = error.mangaMessage }
        }
    }

    private func installAddress() {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespaces)), url.scheme?.hasPrefix("http") == true else {
            message = L10n.text("Enter a web address that starts with http:// or https://."); return
        }
        working = true; message = nil
        let profile = MangaSources.shared.root
        Task {
            defer { working = false }
            do {
                try await store.install(url, profile: profile)
                message = L10n.text("Installed."); address = ""
            } catch is CancellationError {
            } catch { message = error.mangaMessage }
        }
    }
}

/// The sources one list offers, each with Install, Update or Installed.
struct MangaRepositoryView: View {
    let url: URL
    #if os(tvOS)
    /// The installed source whose row was pressed once: the next press removes it.
    @State private var removing: String?
    @FocusState private var focusedEntry: String?
    #endif
    @State private var store = MangaStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [MangaRepositoryEntry]?
    @State private var failure: String?
    @State private var refreshing = false
    @State private var busy: Set<String> = []
    @State private var errors: [String: String] = [:]
    @State private var filter = ""
    /// The language the list is filtered to (#8387); empty shows every language.
    @State private var language = ""
    #if !os(tvOS)
    @State private var selecting = false
    @State private var selected = Set<String>()
    @State private var selectionGeneration = 0
    #endif

    private var shown: [MangaRepositoryEntry] {
        (entries ?? []).filter { entry in
            // A source that reads in every language ("all") stays under any one of them.
            (language.isEmpty || entry.languages.contains(language) || entry.languages.contains("all"))
                && (filter.isEmpty || entry.name.localizedCaseInsensitiveContains(filter)
                    || entry.description.localizedCaseInsensitiveContains(filter)
                    || (entry.key ?? "").localizedCaseInsensitiveContains(filter))
        }
    }

    /// The languages this list's sources read in, the app's own first, then by how many
    /// sources read in each: a keiyoushi list holds thousands across dozens of languages (#8387).
    private var languages: [String] {
        var counts: [String: Int] = [:]
        for entry in entries ?? [] {
            for code in entry.languages where code != "all" { counts[code, default: 0] += 1 }
        }
        let own = TMDBMatch.language.split(separator: "-").first.map(String.init) ?? ""
        return counts.keys.sorted { a, b in
            let aOwn = a == own || a.hasPrefix(own + "-"), bOwn = b == own || b.hasPrefix(own + "-")
            if aOwn != bOwn { return aOwn }
            if counts[a] != counts[b] { return (counts[a] ?? 0) > (counts[b] ?? 0) }
            return a < b
        }
    }

    private func languageName(_ code: String) -> String {
        Locale(identifier: TMDBMatch.language).localizedString(forIdentifier: code) ?? code
    }

    var body: some View {
        #if os(tvOS)
        tvBody
        #else
        listBody
        #endif
    }

    #if os(tvOS)
    /// Apple TV: every source as a glass row; selecting one installs or updates it, and an installed one asks for a
    /// second press before it goes (moving away takes the question back).
    private var tvBody: some View {
        TVSettingsListPage(symbol: "books.vertical", title: MangaSources.title(of: url),
                          subtitle: entries.map { L10n.text("%lld sources", $0.count) }) {
            if let entries, !entries.isEmpty {
                if languages.count > 1 {
                    SettingsGroup {
                        TVSettingsAction(title: L10n.text("Language"),
                                         value: language.isEmpty ? L10n.text("All") : languageName(language)) {
                            let options = [""] + languages
                            language = options[((options.firstIndex(of: language) ?? 0) + 1) % options.count]
                        }
                        .accessibilityIdentifier("manga.repository.language")
                    }
                }
                SettingsGroup(footer: entries.contains { ["jar", "apk"].contains($0.address.pathExtension.lowercased()) }
                    ? L10n.text("Tachiyomi/Mihon extensions run in Yingxia's plugin runtime; each source inside one installs as its own entry. An extension with no JAR build cannot be installed.")
                    : nil) {
                    if missing.count > 1 {
                        TVSettingsAction(title: L10n.text("Install All (%lld)", missing.count), busy: !busy.isEmpty) { installAll() }
                    }
                    TVSettingsColumns { ForEach(shown) { tvRow($0) } }
                }
                SettingsGroup(footer: failure) {
                    TVSettingsAction(title: L10n.text("Refresh List"), busy: refreshing) { refresh() }.disabled(refreshing)
                    TVSettingsAction(title: L10n.text("Remove Source List"), destructive: true) { store.removeRepository(url); dismiss() }
                }
            } else if entries != nil {
                EmptyResults(symbol: "tray", title: L10n.text("This list has no sources."))
            } else if let failure {
                EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Unable to Load"), message: failure, action: L10n.text("Try Again")) {
                    Task { await load() }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 300)
            }
        }
        .onChange(of: focusedEntry) { _, _ in removing = nil }
        .task { if entries == nil { await load() } }
    }

    private func tvRow(_ entry: MangaRepositoryEntry) -> some View {
        let installed = isInstalled(entry)
        let update = MangaSources.shared.hasUpdate(entry)
        let working = busy.contains(entry.id)
        let error = errors[entry.id]
        let asks = removing == entry.id && installed && !update
        let status = !entry.installable ? L10n.text("Not Yet Supported") : asks ? L10n.text("Press Again to Remove")
            : update ? L10n.text("Update") : installed ? L10n.text("Installed") : L10n.text("Install")
        let symbol = !entry.installable ? "info.circle" : asks ? "trash"
            : update ? "arrow.triangle.2.circlepath" : installed ? "checkmark" : "arrow.down.circle"
        let detail = error ?? [entry.version, entry.description].filter { !$0.isEmpty }.joined(separator: " · ")
        return Button {
            guard entry.installable, !working else { return }
            if installed, !update {
                if removing == entry.id { removing = nil; uninstall(entry) } else { removing = entry.id }
            } else { install(entry) }
        } label: {
            HStack(spacing: 18) {
                if let icon = entry.icon { sourceIcon(icon, size: 52) }
                TVSettingsRowLabel(title: entry.name, detail: detail.isEmpty ? nil : detail, value: working ? nil : status,
                                   warning: error != nil || asks, busy: working) {
                    if !working {
                        Image(systemName: symbol).font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(installed && !update ? HierarchicalShapeStyle.secondary : HierarchicalShapeStyle.primary)
                    }
                }
            }
        }
        .glassRow()
        .focused($focusedEntry, equals: entry.id)
        .accessibilityValue(status)
    }
    #endif

    #if !os(tvOS)
    private var listBody: some View {
        Group {
            if let entries, !entries.isEmpty {
                List {
                    if languages.count > 1 {
                        Section {
                            Picker(selection: $language) {
                                Text(L10n.text("All")).tag("")
                                ForEach(languages, id: \.self) { code in Text(languageName(code)).tag(code) }
                            } label: {
                                FormLabel(symbol: "translate", tint: .blue, title: L10n.text("Language"))
                            }
                            .accessibilityIdentifier("manga.repository.language")
                        }
                    }
                    if shown.isEmpty {
                        Text(L10n.text("No results")).foregroundStyle(.secondary)
                    }
                    if !selecting, missing.count > 1 {
                        SettingsActionRow(symbol: "arrow.down.circle", title: L10n.text("Install All (%lld)", missing.count), busy: !busy.isEmpty) {
                            installAll()
                        }
                        .disabled(!busy.isEmpty)
                        .accessibilityIdentifier("manga.repository.installAll")
                    }
                    if !missing.isEmpty || selecting {
                        SettingsActionRow(symbol: "checklist", tint: .purple, title: L10n.text(selecting ? "Done" : "Select")) {
                            withAnimation(ContinuousMotion.rows) { selecting.toggle(); selected.removeAll() }
                            selectionGeneration = store.generation
                        }
                        .disabled(!busy.isEmpty)
                        if selecting {
                            SettingsActionRow(symbol: "checkmark.circle", tint: .green, title: L10n.text("Select All")) { selected = Set(missing.map(\.id)) }
                                .disabled(!busy.isEmpty)
                            SettingsActionRow(symbol: "arrow.down.circle", title: L10n.text("Install") + " (\(missing.filter { selected.contains($0.id) }.count))") {
                                guard selectionGeneration == store.generation else { return }
                                installAll(missing.filter { selected.contains($0.id) })
                                withAnimation(ContinuousMotion.rows) { selecting = false; selected.removeAll() }
                            }
                            .disabled(!busy.isEmpty || !missing.contains { selected.contains($0.id) })
                        }
                    }
                    ForEach(shown) { entry in
                        if selecting {
                            if entry.installable && !isInstalled(entry) {
                                Button {
                                    if !selected.insert(entry.id).inserted { selected.remove(entry.id) }
                                } label: {
                                    Label(entry.name, systemImage: selected.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                                }
                                .accessibilityAddTraits(selected.contains(entry.id) ? [.isSelected] : [])
                            } else {
                                row(entry).disabled(true)
                            }
                        } else { row(entry) }
                    }
                    if entries.contains(where: { ["jar", "apk"].contains($0.address.pathExtension.lowercased()) }) {
                        Section {
                            Text(L10n.text("Tachiyomi/Mihon extensions run in Yingxia's plugin runtime; each source inside one installs as its own entry. An extension with no JAR build cannot be installed."))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Section {
                        SettingsActionRow(symbol: "arrow.clockwise", title: L10n.text("Refresh List"), busy: refreshing) { refresh() }
                            .disabled(refreshing)
                        SettingsActionRow(symbol: "trash", title: L10n.text("Remove Source List"), destructive: true) {
                            store.removeRepository(url); dismiss()
                        }
                        .disabled(!busy.isEmpty || selecting)
                    } footer: {
                        if let failure { Text(failure) }
                    }
                }
                    .pageSearchable(text: $filter, prompt: L10n.text("Filter comic sources"))
            } else if entries != nil {
                EmptyResults(symbol: "tray", title: L10n.text("This list has no sources."))
            } else if let failure {
                EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Unable to Load"), message: failure, action: L10n.text("Try Again")) {
                    Task { await load() }
                }
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .onChange(of: language) { _, _ in selected.removeAll() }
        .onChange(of: filter) { _, _ in selected.removeAll() }
        .onChange(of: store.generation) { _, _ in selecting = false; selected.removeAll() }
        .screenTitle(MangaSources.title(of: url))
        .task { if entries == nil { await load() } }
    }

    private func row(_ entry: MangaRepositoryEntry) -> some View {
        let installed = isInstalled(entry) ? entry : nil
        let update = MangaSources.shared.hasUpdate(entry)
        return HStack(alignment: .center, spacing: 16) {
            if let icon = entry.icon {
                sourceIcon(icon)
            } else {
                SettingsIcon(symbol: "book.closed.fill", tint: .orange)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(ContentText.display(entry.name)).font(.body.weight(.semibold))
                    if !entry.version.isEmpty { Text(entry.version).font(.caption).foregroundStyle(.secondary) }
                }
                if !entry.description.isEmpty { Text(entry.description).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
                if let error = errors[entry.id] { Text(error).font(.caption).foregroundStyle(.red).lineLimit(3) }
            }
            Spacer(minLength: 8)
            if busy.contains(entry.id) {
                ProgressView()
            } else if !entry.installable {
                Label(L10n.text("Not Yet Supported"), systemImage: "info.circle").font(.callout).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
            } else if installed != nil, !update {
                // Installed: one tap removes it again (owner, 12-22); Install brings it back.
                Button(L10n.text("Remove")) { uninstall(entry) }
                    .buttonStyle(.bordered).appControlSize(.small)
                    .accessibilityIdentifier("manga.repository.remove")
            } else {
                Button(update ? L10n.text("Update") : L10n.text("Install")) { install(entry) }
                    .prominentButton().appControlSize(.small)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
    #endif

    /// The extension's own icon (#10807), as the index names it; a list that names none, or an
    /// icon that doesn't load, keeps the row's plain book. Decorative: the name beside it says
    /// what the row is.
    @ViewBuilder private func sourceIcon(_ icon: URL) -> some View {
        #if os(macOS)
        sourceIcon(icon, size: 22)
        #else
        sourceIcon(icon, size: 30)
        #endif
    }

    @ViewBuilder private func sourceIcon(_ icon: URL, size: CGFloat) -> some View {
        AsyncImage(url: icon) { phase in
            if let image = phase.image {
                image.resizable().scaledToFit()
            } else if size > 40 {
                Image(systemName: "book.closed.fill").font(.system(size: size * 0.55)).foregroundStyle(.orange)
            } else {
                #if os(tvOS)
                Image(systemName: "book.closed.fill").foregroundStyle(.orange)
                #else
                SettingsIcon(symbol: "book.closed.fill", tint: .orange)
                #endif
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        .accessibilityHidden(true)
    }

    /// Whether the entry is installed. A Tachiyomi entry's key is its package, so any of the
    /// extension's sources installed under it counts.
    private func isInstalled(_ entry: MangaRepositoryEntry) -> Bool { MangaRepositoryInstalls.isInstalled(entry, in: store) }

    private func install(_ entry: MangaRepositoryEntry) {
        busy.insert(entry.id); errors[entry.id] = nil
        // The profile this install was asked for, as Add by Address captures it (#8333): switching
        // profile while it downloads must not land the source in the new one.
        let profile = MangaSources.shared.root
        Task {
            defer { busy.remove(entry.id) }
            do { try await store.install(entry, profile: profile) }
            catch is CancellationError {
            } catch { errors[entry.id] = error.mangaMessage }
        }
    }

    /// The shown sources that can be installed and aren't yet.
    private var missing: [MangaRepositoryEntry] { shown.filter { $0.installable && !isInstalled($0) } }

    /// Installs `missing` one after another, so a list of dozens doesn't open dozens of downloads at once.
    /// The whole run belongs to the profile it was started in (#8333): switching profile part-way stops
    /// it quietly instead of installing the rest into the new profile.
    private func installAll(_ selectedEntries: [MangaRepositoryEntry]? = nil) {
        guard busy.isEmpty else { return }
        let pending = selectedEntries ?? missing
        let profile = MangaSources.shared.root
        let generation = store.generation
        busy.formUnion(pending.map(\.id))
        Task {
            defer { busy.subtract(pending.map(\.id)) }
            for entry in pending {
                guard !Task.isCancelled, store.generation == generation,
                      MangaSources.shared.root == profile else { break }
                errors[entry.id] = nil
                guard !isInstalled(entry) else { busy.remove(entry.id); continue }
                do { try await store.install(entry, profile: profile) }
                catch is CancellationError { break }
                catch { errors[entry.id] = error.mangaMessage }
                busy.remove(entry.id)
            }
        }
    }

    private func uninstall(_ entry: MangaRepositoryEntry) {
        busy.insert(entry.id); errors[entry.id] = nil
        Task {
            defer { busy.remove(entry.id) }
            await MangaRepositoryInstalls.remove(entry, from: store)
        }
    }

    private func load() async {
        failure = nil
        do { entries = try await MangaSources.shared.entries(of: url) }
        catch { failure = error.mangaMessage }
    }

    /// Re-downloads this list in place, as the novel source list page does: the shown
    /// entries, filter and selection stay until the fresh list lands, and a failure
    /// keeps the old list with the reason under it.
    private func refresh() {
        guard !refreshing else { return }
        refreshing = true
        Task {
            await load()
            refreshing = false
        }
    }
}

/// One source: its settings, its account, and removing it.
struct MangaSourceSettingsView: View {
    let key: String
    @State private var store = MangaStore.shared
    @State private var info: MangaSourceInfo?
    @State private var failure: String?
    @State private var signedIn = false
    @State private var account = ""
    @State private var password = ""
    @State private var cookies: [String] = []
    @State private var working = false
    @State private var message: String?
    @State private var revision = 0
    #if !os(tvOS)
    @State private var website: MangaSignInPage?
    #endif
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        #if os(tvOS)
        tvBody
        #else
        listBody
        #endif
    }

    #if os(tvOS)
    /// Apple TV: the source's settings, account and removal as glass rows; choices step through on each press.
    private var tvBody: some View {
        let source = store.sources.first { $0.key == key }
        return TVSettingsSubpage(symbol: "book", title: store.name(of: key),
                                 subtitle: source.map { $0.version.isEmpty ? $0.key : L10n.text("Version %@", $0.version) }) {
            if let info {
                if !info.settings.isEmpty {
                    SettingsGroup(title: L10n.text("Settings")) {
                        ForEach(info.settings, id: \.key) { setting in tvSettingRow(setting, info: info) }
                    }
                }
                if info.canSignIn || !info.cookieFields.isEmpty { tvAccount(info) }
            } else if let failure {
                SettingsGroup(footer: failure) { EmptyView() }
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            }
            SettingsGroup(footer: message ?? source?.origin?.absoluteString) {
                TVSettingsAction(title: L10n.text("Remove Source"), destructive: true) { Task { await store.remove(key); dismiss() } }
            }
        }
        .task(id: revision) { await loadInfo() }
    }

    @ViewBuilder private func tvSettingRow(_ setting: MangaSourceInfo.Setting, info: MangaSourceInfo) -> some View {
        let title = info.text(setting.title)
        let saved = MangaSourceData.shared.setting(key, setting.key)
        switch setting.type {
        case "select":
            let current = (saved as? String) ?? (saved.map { "\($0)" }) ?? setting.defaultValue ?? setting.options.first ?? ""
            let index = setting.options.firstIndex(of: current) ?? 0
            let shown = info.text(setting.optionTexts.indices.contains(index) ? setting.optionTexts[index] : current)
            TVSettingsAction(title: title, value: shown) {
                guard !setting.options.isEmpty else { return }
                change(setting.key, setting.options[(index + 1) % setting.options.count])
            }
        case "switch":
            TVSettingsToggle(title: title, isOn: Binding(
                get: { (saved as? Bool) ?? (setting.defaultValue.map { $0 == "true" || $0 == "1" }) ?? false },
                set: { change(setting.key, $0) }))
        case "callback":
            TVSettingsAction(title: title) {
                Task {
                    do { try await MangaRuntime.shared.runSettingCallback(key, setting: setting.key) }
                    catch { message = error.mangaMessage }
                }
            }
        default:
            MangaSettingField(title: title, value: (saved as? String) ?? (saved.map { "\($0)" }) ?? setting.defaultValue ?? "") { change(setting.key, $0) }
        }
    }

    @ViewBuilder private func tvAccount(_ info: MangaSourceInfo) -> some View {
        SettingsGroup(title: L10n.text("Account"),
                      footer: L10n.text("Your account and password are sent only to this source's website, and kept on this device.")) {
            if signedIn {
                SettingsRow(symbol: "person.crop.circle", title: L10n.text("Signed In")) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 28)).foregroundStyle(.green)
                }
                TVSettingsAction(title: L10n.text("Sign Out"), destructive: true) {
                    Task { await MangaRuntime.shared.signOut(key); signedIn = false; message = nil }
                }
            } else {
                if info.canSignIn {
                    TextField(L10n.text("Account"), text: $account)
                        .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .padding(.horizontal, 12)
                    SecureField(L10n.text("Password"), text: $password).textContentType(.password)
                        .padding(.horizontal, 12)
                    TVSettingsAction(title: L10n.text("Sign In"), busy: working) {
                        signIn { try await MangaRuntime.shared.signIn(key, account: account, password: password) }
                    }
                    .disabled(account.isEmpty || password.isEmpty || working)
                }
                if !info.cookieFields.isEmpty {
                    ForEach(Array(info.cookieFields.enumerated()), id: \.offset) { index, field in
                        TextField(field, text: Binding(get: { cookies.indices.contains(index) ? cookies[index] : "" },
                                                       set: { if cookies.indices.contains(index) { cookies[index] = $0 } }))
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .padding(.horizontal, 12)
                    }
                    TVSettingsAction(title: L10n.text("Sign In with Cookies"), busy: working) {
                        signIn { try await MangaRuntime.shared.signIn(key, cookies: cookies) }
                    }
                    .disabled(cookies.contains(where: \.isEmpty) || working)
                }
            }
        }
    }
    #endif

    #if !os(tvOS)
    private var listBody: some View {
        List {
            if let info {
                if !info.settings.isEmpty {
                    Section(L10n.text("Settings")) {
                        ForEach(info.settings, id: \.key) { setting in settingRow(setting, info: info) }
                    }
                }
                if info.canSignIn || !info.cookieFields.isEmpty || info.signInPage != nil { accountSection(info) }
            } else if let failure {
                Section { Text(failure).foregroundStyle(.secondary) }
            } else {
                Section { ProgressView() }
            }
            Section {
                if let source = store.sources.first(where: { $0.key == key }) {
                    LabeledContent {
                        Text(source.version.isEmpty ? "–" : source.version)
                    } label: {
                        FormLabel(symbol: "number", tint: .gray, title: L10n.text("Version"))
                    }
                    if let origin = source.origin {
                        LabeledContent {
                            Text(origin.absoluteString).lineLimit(1)
                        } label: {
                            FormLabel(symbol: "link", tint: .blue, title: L10n.text("Address"))
                        }
                    }
                }
                SettingsActionRow(symbol: "trash", title: L10n.text("Remove Source"), destructive: true) {
                    Task { await store.remove(key); dismiss() }
                }
            }
            if let message { Section { Text(message).font(.footnote).foregroundStyle(.secondary) } }
        }
        .screenTitle(store.name(of: key))
        .task(id: revision) { await loadInfo() }
        .sheet(item: $website) { page in
            MangaWebSignIn(key: key, name: store.name(of: key), page: page.url,
                           cookieFields: info?.cookieFields ?? []) {
                signedIn = true; message = L10n.text("Signed in.")
            }
        }
    }
    #endif

    private func loadInfo() async {
        do {
            info = try await MangaRuntime.shared.info(key)
            signedIn = MangaSources.shared.installed(key).map { MangaSources.shared.hasAccount($0) } ?? false
            if cookies.count != info?.cookieFields.count { cookies = Array(repeating: "", count: info?.cookieFields.count ?? 0) }
        } catch is CancellationError { return }
        catch { failure = error.mangaMessage }
    }

    #if !os(tvOS)
    @ViewBuilder private func settingRow(_ setting: MangaSourceInfo.Setting, info: MangaSourceInfo) -> some View {
        let title = info.text(setting.title)
        let saved = MangaSourceData.shared.setting(key, setting.key)
        switch setting.type {
        case "select":
            Picker(selection: Binding(
                get: { (saved as? String) ?? (saved.map { "\($0)" }) ?? setting.defaultValue ?? setting.options.first ?? "" },
                set: { change(setting.key, $0) })) {
                ForEach(Array(setting.options.enumerated()), id: \.offset) { index, value in
                    Text(info.text(setting.optionTexts.indices.contains(index) ? setting.optionTexts[index] : value)).tag(value)
                }
            } label: {
                FormLabel(symbol: "list.bullet", tint: .blue, title: title)
            }
        case "switch":
            Toggle(isOn: Binding(
                get: { (saved as? Bool) ?? (setting.defaultValue.map { $0 == "true" || $0 == "1" }) ?? false },
                set: { change(setting.key, $0) })) {
                FormLabel(symbol: "switch.2", tint: .green, title: title)
            }
            .settingsSwitch()
        case "callback":
            SettingsActionRow(symbol: "hand.tap", title: title) {
                Task {
                    do { try await MangaRuntime.shared.runSettingCallback(key, setting: setting.key) }
                    catch { message = error.mangaMessage }
                }
            }
        default:
            MangaSettingField(title: title, value: (saved as? String) ?? (saved.map { "\($0)" }) ?? setting.defaultValue ?? "") { change(setting.key, $0) }
        }
    }
    #endif

    private func change(_ name: String, _ value: Any) {
        MangaSourceData.shared.setSetting(key, name, value)
        // Sources read some settings once, when they load (a site's address, a language): start them again.
        Task {
            // A Tachiyomi source keeps its preferences in the extension: write the change
            // there too, before it is asked again.
            if store.sources.first(where: { $0.key == key })?.isTachiyomi == true {
                let text = (value as? Bool).map { $0 ? "true" : "false" } ?? (value as? String) ?? "\(value)"
                do { try await MangaRuntime.shared.applyTachiyomiPreferences(key, values: [name: text]) }
                catch { message = error.mangaMessage }
            }
            await MangaRuntime.shared.reset(key); revision += 1
        }
    }

    #if !os(tvOS)
    @ViewBuilder private func accountSection(_ info: MangaSourceInfo) -> some View {
        Section {
            if signedIn {
                FormLabel(symbol: "checkmark.circle.fill", tint: .green, title: L10n.text("Signed In"))
                SettingsActionRow(symbol: "rectangle.portrait.and.arrow.right", title: L10n.text("Sign Out"), destructive: true) {
                    Task {
                        await MangaRuntime.shared.signOut(key)
                        await MangaWebSignIn.clearSession(for: key)
                        if let page = info.signInPage, let url = URL(string: page) { MangaCookieJar.shared.remove(for: url) }
                        signedIn = false; message = nil
                    }
                }
            } else {
                if info.canSignIn {
                    TextField(L10n.text("Account"), text: $account)
                        .textContentType(.username)
                        #if os(iOS)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        #endif
                    SecureField(L10n.text("Password"), text: $password).textContentType(.password)
                    SettingsActionRow(symbol: "person.crop.circle", title: L10n.text("Sign In"), busy: working) {
                        signIn { try await MangaRuntime.shared.signIn(key, account: account, password: password) }
                    }
                    .disabled(account.isEmpty || password.isEmpty || working)
                }
                if !info.cookieFields.isEmpty {
                    ForEach(Array(info.cookieFields.enumerated()), id: \.offset) { index, field in
                        TextField(field, text: Binding(get: { cookies.indices.contains(index) ? cookies[index] : "" },
                                                       set: { if cookies.indices.contains(index) { cookies[index] = $0 } }))
                            #if os(iOS)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            #endif
                    }
                    SettingsActionRow(symbol: "key.fill", tint: .orange, title: L10n.text("Sign In with Cookies"), busy: working) {
                        signIn { try await MangaRuntime.shared.signIn(key, cookies: cookies) }
                    }
                    .disabled(cookies.contains(where: \.isEmpty) || working)
                }
                if let page = info.signInPage, let url = URL(string: page) {
                    SettingsActionRow(symbol: "safari", title: L10n.text("Sign In on the Website")) {
                        website = MangaSignInPage(url: url)
                    }
                }
            }
        } header: { Text(L10n.text("Account")) } footer: {
            Text(L10n.text("Your account and password are sent only to this source's website, and kept on this device."))
        }
    }
    #endif

    private func signIn(_ action: @escaping () async throws -> Void) {
        working = true; message = nil
        Task {
            defer { working = false }
            do {
                try await action()
                signedIn = true; password = ""
                message = L10n.text("Signed in.")
            } catch { message = error.mangaMessage }
        }
    }
}

#if !os(tvOS)
private struct MangaSignInPage: Identifiable { let url: URL; var id: String { url.absoluteString } }

/// A comic source's sign-in page in a sheet, as a book source's is: the reader passes the
/// site's own checks (Cloudflare, a captcha) on the page, and Done keeps the site's cookies
/// in the jar the source's requests read (#10508). Opening the page in Safari kept them there.
private struct MangaWebSignIn: View {
    let key: String
    let name: String
    let page: URL
    let cookieFields: [String]
    let signedIn: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var webView: WKWebView?
    @State private var saving = false
    @State private var failure: String?

    private static var stores: [String: WKWebsiteDataStore] = [:]

    private static func dataStore(for key: String) -> WKWebsiteDataStore {
        if let store = stores[key] { return store }
        let bytes = Array(SHA256.hash(data: Data(key.utf8)).prefix(16))
        let identifier = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                                     bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        let store = WKWebsiteDataStore(forIdentifier: identifier)
        stores[key] = store
        return store
    }

    static func clearSession(for key: String) async {
        let store = dataStore(for: key)
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        stores[key] = nil
    }

    private func open() async {
        guard webView == nil else { return }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = Self.dataStore(for: key)
        // What an earlier sign-in kept, so the page opens as the reader left it.
        let store = configuration.websiteDataStore.httpCookieStore
        let existing = await store.allCookies()
        for cookie in MangaCookieJar.shared.cookies(for: page)
        where !existing.contains(where: { $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path }) {
            await store.setCookie(cookie)
        }
        guard !Task.isCancelled else { return }
        webView = WKWebView(frame: .zero, configuration: configuration)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let webView { MangaSignInBrowser(webView: webView, page: page) }
                else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
                .overlay(alignment: .bottom) { if let failure { Text(failure).font(.footnote).padding(10).background(.regularMaterial, in: Capsule()).padding() } }
                .navigationTitle(L10n.text("Sign In to %@", name))
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() }.disabled(saving) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.text("Done")) { Task { await keep() } }.disabled(webView == nil || saving)
                    }
                }
        }
        .task { await open() }
        .interactiveDismissDisabled(saving)
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 720, minHeight: 600, idealHeight: 760)
        #endif
    }

    private func keep() async {
        guard let webView, !saving else { return }
        saving = true
        defer { saving = false }
        // Only the login site's own cookies, the same filter a book source's sign-in uses.
        guard let host = page.host() else { failure = L10n.text("Not signed in yet."); return }
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
            .filter { NovelSignInCookies.applies(cookieDomain: $0.domain, pageHost: host) }
        guard !cookies.isEmpty else { failure = L10n.text("Not signed in yet."); return }
        let agent = try? await webView.evaluateJavaScript("navigator.userAgent") as? String
        do {
            try await MangaRuntime.shared.signInOnWebsite(key, cookies: cookies, cookieFields: cookieFields, userAgent: agent)
            signedIn()
            dismiss()
        } catch { failure = error.mangaMessage }
    }
}

#if os(iOS)
private typealias MangaBrowserRepresentable = UIViewRepresentable
#else
private typealias MangaBrowserRepresentable = NSViewRepresentable
#endif

private struct MangaSignInBrowser: MangaBrowserRepresentable {
    let webView: WKWebView
    let page: URL
    final class Coordinator: NSObject, WKUIDelegate {
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
            return nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    #if os(iOS)
    func makeUIView(context: Context) -> WKWebView { make(context.coordinator) }
    func updateUIView(_ view: WKWebView, context: Context) {}
    #else
    func makeNSView(context: Context) -> WKWebView { make(context.coordinator) }
    func updateNSView(_ view: WKWebView, context: Context) {}
    #endif
    private func make(_ coordinator: Coordinator) -> WKWebView {
        webView.uiDelegate = coordinator
        webView.load(URLRequest(url: page))
        return webView
    }
}
#endif

/// A text setting, saved when editing ends rather than on every key.
private struct MangaSettingField: View {
    let title: String
    let value: String
    let save: (String) -> Void
    @State private var draft: String?
    var body: some View {
        #if os(tvOS)
        // The title over a plain field: a focused tvOS field draws its own white platter.
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 25, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 28)
            TextField(title, text: Binding(get: { draft ?? value }, set: { draft = $0 }))
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .onSubmit { if let draft, draft != value { save(draft) } }
                .padding(.horizontal, 12)
        }
        #else
        LabeledContent {
            TextField(title, text: Binding(get: { draft ?? value }, set: { draft = $0 }))
                .multilineTextAlignment(.trailing)
                #if os(iOS)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                #endif
                .onSubmit { if let draft, draft != value { save(draft) } }
        } label: {
            FormLabel(symbol: "text.cursor", tint: .gray, title: title)
        }
        #endif
    }
}

/// Text on the pasteboard: the menus that use it are not compiled for tvOS, which has no pasteboard.
#if !os(tvOS)
private func copyToPasteboard(_ text: String) {
    #if os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #else
    UIPasteboard.general.string = text
    #endif
}
#endif

/// Installing and removing a source list's entries, shared by its page and the assistant.
@MainActor enum MangaRepositoryInstalls {
    static func isExtension(_ entry: MangaRepositoryEntry) -> Bool { ["jar", "apk"].contains(entry.address.pathExtension.lowercased()) }

    /// Whether the entry is installed. A Tachiyomi entry's key is its package, so any of the extension's sources
    /// installed under it counts.
    static func isInstalled(_ entry: MangaRepositoryEntry, in store: MangaStore) -> Bool {
        guard let key = entry.key else { return false }
        if isExtension(entry) { return MangaSources.shared.installedExtension(key) != nil }
        return store.sources.contains { $0.key == key }
    }

    /// Removes what the entry installed: its source, or every source of a Tachiyomi extension.
    static func remove(_ entry: MangaRepositoryEntry, from store: MangaStore) async {
        guard let key = entry.key else { return }
        guard isExtension(entry) else { await store.remove(key); return }
        for _ in 0..<64 {
            guard let source = MangaSources.shared.installedExtension(key) else { break }
            await store.remove(source.key)
        }
    }
}
