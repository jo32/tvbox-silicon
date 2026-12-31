import ImageIO
import SwiftUI
import TVCore
import UniformTypeIdentifiers

/// Settings › Live Plugins: live platforms added as AngelLive plugins. A source (an index address, an
/// `angellive://install-source` link or a short key from plugins.carsonn.works) lists plugins; installed ones are
/// platforms in the Live tab beside the built-in ones.
struct LivePluginsView: View {
    /// A source to open at once (a `yingxia://install-source` link).
    var initialSource: String? = nil
    @State private var installed = LivePlugins.shared.installed
    @State private var sources = LivePlugins.shared.sources
    @State private var address = ""
    @FocusState private var addressFocused: Bool
    @State private var adding = false
    @State private var failure: String?
    /// The source just added, its plugins listed for installing.
    @State private var offered: Offer?
    @State private var updates: [String: LivePlugins.Entry] = [:]
    @State private var updating = false
    private let failures = RefreshFailures.shared
    #if !os(tvOS)
    // Only this visit's checks, one plugin at a time. The results are not stored or synced.
    @State private var loginChecks: [String: LoginCheck] = [:]
    @State private var loginTask: Task<Void, Never>?
    @State private var loginRequest: UUID?
    @State private var checkingPlugin: String?
    @Environment(Store.self) private var store: Store?
    @State private var pickingFavorites = false
    @State private var importingFavorites = false
    @State private var favoritesResult: String?

    private struct LoginScope: Equatable {
        let profile: String
        let account: String?
    }

    private struct LoginCheck {
        let scope: LoginScope
        let plugin: LivePlugins.Installed
        let revision: UInt64
        let evidence: LivePluginSignInEvidence
    }

    private var loginScope: LoginScope {
        LoginScope(profile: Profiles.shared.currentID, account: AccountStore.shared.account?.id)
    }
    #endif

    struct Offer: Equatable { var address: URL; var name: String; var entries: [LivePlugins.Entry] }

    static var note: String { L10n.text("Live plugins add platforms to Live TV, such as Huya, Douyu, Twitch and YouTube. They use the AngelLive plugin format: add a source by its address, its install link, or its short key.") }
    static var addNote: String { L10n.text("A plugin's scripts run inside Yingxia and reach only the internet. Add sources you trust.") }

    var body: some View {
        page
            .task {
                if let initialSource, offered == nil { address = initialSource; add() }
                await checkUpdates()
            }
            .onReceive(NotificationCenter.default.publisher(for: LivePlugins.changed).receive(on: RunLoop.main)) { _ in
                installed = LivePlugins.shared.installed; sources = LivePlugins.shared.sources
                #if !os(tvOS)
                clearLoginChecks()
                #endif
                updates = updates.filter { id, entry in
                    guard let plugin = installed.first(where: { $0.id == id }) else { return false }
                    return LivePlugins.hasUpdate(entry, for: plugin)
                }
            }
            #if !os(tvOS)
            .copyingFileImporter(isPresented: $pickingFavorites, allowedContentTypes: [.json, .data]) { result in
                switch result {
                case .success(let files): if let file = files.first { importFavorites(file) }
                case .failure(let error): favoritesResult = L10n.text("Import failed: %@", error.localizedDescription)
                }
            }
            .onChange(of: loginScope) { _, _ in clearLoginChecks() }
            .onReceive(NotificationCenter.default.publisher(for: LivePluginAccounts.changed).receive(on: RunLoop.main)) { _ in
                clearLoginChecks()
            }
            .onDisappear { loginTask?.cancel(); loginTask = nil; loginRequest = nil; checkingPlugin = nil }
            #endif
    }

    @ViewBuilder private var page: some View {
        #if os(tvOS)
        TVSettingsSubpage(symbol: "puzzlepiece.extension", title: L10n.text("Live Plugins"), subtitle: Self.note) {
            if let offered { offerSection(offered) }
            if !installed.isEmpty {
                TVSettingsSection(title: L10n.text("Installed")) {
                    if !updates.isEmpty {
                        TVSettingsAction(title: L10n.text("Update All (%lld)", updates.count), busy: updating) { updateAll() }
                    }
                    ForEach(installed) { plugin in
                        let failure = failures.failure(.livePlugin, plugin.id)
                        TVSettingsLink(title: plugin.name, value: failure?.reason ?? version(plugin),
                                       warning: failure != nil || updates[plugin.pluginId] != nil) { LivePluginPage(plugin: plugin) }
                    }
                }
            }
            if !sources.isEmpty {
                TVSettingsSection(title: L10n.text("Sources")) {
                    ForEach(sources) { source in
                        let failure = failures.failure(.livePluginSource, source.url.absoluteString)
                        TVSettingsLink(title: source.name, value: failure?.reason ?? source.url.host(), warning: failure != nil) {
                            LivePluginSourcePage(source: source)
                        }
                    }
                }
            }
            TVSettingsSection(title: L10n.text("Add a Source"), footer: failure ?? Self.addNote) {
                TVSettingsField(title: L10n.text("Source Address or Key"), text: $address)
                TVSettingsAction(title: L10n.text("Add"), busy: adding) { add() }
                    .disabled(address.isEmpty || adding)
            }
        }
        #else
        Form {
            if let offered { offerSection(offered) }
            if !installed.isEmpty {
                Section {
                    if !updates.isEmpty {
                        SettingsActionRow(symbol: "arrow.down.circle", title: L10n.text("Update All (%lld)", updates.count), busy: updating) {
                            updateAll()
                        }
                        .disabled(updating)
                    }
                    ForEach(installed) { plugin in
                        let failure = failures.failure(.livePlugin, plugin.id)
                        HStack {
                            RouteLink { LivePluginPage(plugin: plugin) } label: {
                                let status = loginLabel(for: plugin)
                                LivePluginRow(name: plugin.name, icon: LivePlugins.shared.iconFile(plugin),
                                              detail: failure?.reason ?? version(plugin), needsSignIn: plugin.requiresLogin,
                                              highlighted: failure != nil || updates[plugin.pluginId] != nil,
                                              checkedLabel: status?.label, checkedTint: status?.tint)
                            }
                            // Asks the platform whether the saved sign-in still counts.
                            if plugin.requiresLogin, LivePluginAccounts.isSignedIn(plugin.id) {
                                Button(L10n.text("Check")) { checkLogin(plugin) }
                                    .buttonStyle(.borderless)
                                    .disabled(checkingPlugin != nil)
                                    .accessibilityLabel(L10n.text("Check") + ": " + plugin.name)
                                    .accessibilityIdentifier("live.plugins.checkLogin.\(plugin.id)")
                            }
                        }
                    }
                } header: {
                    Text(L10n.text("Installed"))
                } footer: {
                    Text(Self.note)
                }
            }
            if !sources.isEmpty {
                Section(L10n.text("Sources")) {
                    ForEach(sources) { source in
                        RouteLink { LivePluginSourcePage(source: source) } label: {
                            LabeledContent {
                                Text(source.url.host() ?? "").foregroundStyle(.secondary)
                            } label: {
                                let failure = failures.failure(.livePluginSource, source.url.absoluteString)
                                FormLabel(symbol: "dot.radiowaves.left.and.right", tint: .red, title: source.name, subtitle: failure?.reason, warning: true)
                            }
                        }
                    }
                }
            }
            // Above the address field, which stays at the foot of the form (#10312).
            if store != nil {
                Section {
                    SettingsActionRow(symbol: "doc.badge.plus", tint: .green, title: L10n.text("Import AngelLive Favorites"), busy: importingFavorites) {
                        pickingFavorites = true
                    }
                    .disabled(installed.isEmpty || importingFavorites)
                    .accessibilityIdentifier("live.plugins.importFavorites")
                } header: {
                    Text(L10n.text("Favorites"))
                } footer: {
                    Text(favoritesResult ?? L10n.text("Adds the rooms in a favorites backup exported from AngelLive. Install the plugins for their platforms first."))
                }
            }
            Section {
                TextField(L10n.text("Source Address or Key"), text: $address, prompt: Text("https://… · angellive://…"))
                    #if os(iOS)
                    .keyboardType(.URL).textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .focused($addressFocused)
                    .onSubmit(add)
                SettingsActionRow(symbol: "plus", tint: .green, title: L10n.text("Add"), busy: adding) { add() }
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || adding)
            } header: {
                Text(L10n.text("Add a Source"))
            } footer: {
                if let failure { Text(failure).foregroundStyle(Brand.rose) } else { Text(installed.isEmpty ? Self.note + "\n\n" + Self.addNote : Self.addNote) }
            }
        }
        .formStyle(.grouped)
        // Scrolling puts the keyboard down, and Done on its toolbar does too (#10312): the field is at
        // the foot of the form, and the keyboard covered the Add row it was typed for.
        .scrollDismissesKeyboard(.interactively)
        #if os(iOS)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button(L10n.text("Done")) { addressFocused = false }
            }
        }
        #endif
        .navigationTitle(L10n.text("Live Plugins"))
        #endif
    }

    #if !os(tvOS)
    private func importFavorites(_ file: URL) {
        guard let favorites = store?.favorites, !importingFavorites else { return }
        importingFavorites = true
        favoritesResult = nil
        Task {
            defer { importingFavorites = false }
            do {
                let report = try await AngelLiveFavorites.importBackup(file, into: favorites)
                var lines = [L10n.text("Added: %1$lld. Already in Favorites: %2$lld.", report.added, report.existing)]
                if report.missing > 0 {
                    lines.append(L10n.text("No plugin installed for %1$lld rooms (%2$@). Install it and import again.", report.missing, report.missingPlatforms.prefix(8).joined(separator: ", ")))
                }
                if report.skipped > 0 { lines.append(L10n.text("Skipped: %lld.", report.skipped)) }
                favoritesResult = lines.joined(separator: "\n")
            } catch {
                favoritesResult = L10n.text("Import failed: %@", error.localizedDescription)
            }
        }
    }
    #endif

    @ViewBuilder private func offerSection(_ offer: Offer) -> some View {
        LivePluginOfferSection(title: offer.name, address: offer.address, entries: offer.entries)
    }

    private func version(_ plugin: LivePlugins.Installed) -> String {
        if let update = updates[plugin.pluginId] { return "\(plugin.version) → \(update.version)" }
        return plugin.version
    }

    private func add() {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !adding else { return }
        guard let url = LivePlugins.sourceAddress(text) else { failure = LivePlugins.Failure.notASource.localizedDescription; return }
        adding = true; failure = nil
        Task {
            do {
                let (name, entries) = try await LivePlugins.shared.index(url)
                LivePlugins.shared.addSource(url, name: name)
                offered = Offer(address: url, name: name, entries: entries)
                address = ""
            } catch {
                failure = L10n.text("The source wasn't added. %@", error.localizedDescription)
            }
            adding = false
        }
    }

    #if !os(tvOS)
    private func loginLabel(for plugin: LivePlugins.Installed) -> (label: String, tint: Color)? {
        guard plugin.requiresLogin else { return nil }
        if checkingPlugin == plugin.id { return (L10n.text("Checking…"), .secondary) }
        guard let checked = loginChecks[plugin.id], checked.scope == loginScope, checked.plugin == plugin,
              checked.revision == LivePluginAccounts.revision(plugin.id) else {
            // Seen at a glance, without a check: whether a sign-in is saved here (#4586). Nil leaves "Sign-In Needed".
            return LivePluginAccounts.isSignedIn(plugin.id) ? (L10n.text("Signed In"), .green) : nil
        }
        switch checked.evidence {
        case .missing: return (L10n.text("Not Signed In"), .secondary)
        case .valid: return (L10n.text("Signed In"), .green)
        case .expired: return (L10n.text("Sign-In Expired"), .orange)
        case .unknown: return (L10n.text("Unknown"), .secondary)
        }
    }

    private func checkLogin(_ plugin: LivePlugins.Installed) {
        guard checkingPlugin == nil, LivePlugins.shared.installed(plugin.id) == plugin else { return }
        let request = UUID(), scope = loginScope, revision = LivePluginAccounts.revision(plugin.id)
        loginRequest = request; checkingPlugin = plugin.id
        loginChecks[plugin.id] = nil
        loginTask = Task {
            let evidence = await LivePlugins.shared.checkSignInEvidence(plugin.id)
            guard !Task.isCancelled, loginRequest == request else { return }
            defer { checkingPlugin = nil; loginRequest = nil; loginTask = nil }
            guard scope == loginScope, LivePluginAccounts.revision(plugin.id) == revision,
                  LivePlugins.shared.installed(plugin.id) == plugin else { return }
            loginChecks[plugin.id] = LoginCheck(scope: scope, plugin: plugin, revision: revision, evidence: evidence)
        }
    }

    private func clearLoginChecks() {
        loginTask?.cancel(); loginTask = nil
        loginRequest = nil; checkingPlugin = nil
        loginChecks.removeAll()
    }
    #endif

    private func checkUpdates() async {
        guard !LivePlugins.shared.installed.isEmpty else { return }
        let found = await LivePlugins.shared.updates()
        updates = Dictionary(found.map { ($0.installed.pluginId, $0.entry) }, uniquingKeysWith: { first, _ in first })
    }

    private func updateAll() {
        guard !updating else { return }
        updating = true
        Task {
            var failed: [SourceRefresh.Failure] = []
            for (id, entry) in updates {
                guard let current = LivePlugins.shared.installed(id), let source = current.source,
                      LivePlugins.hasUpdate(entry, for: current) else { continue }
                do {
                    try await LivePlugins.shared.install(entry, from: source)
                    updates[id] = nil
                    failures.update(.livePlugin, current.id, failure: nil)
                } catch {
                    let failure = SourceRefresh.failure(.livePlugin, item: current.id, name: current.name, error)
                    failures.update(.livePlugin, current.id, failure: failure)
                    if let failure { failed.append(failure) }
                }
            }
            failure = SourceRefresh.notice(failed)
            updating = false
        }
    }
}

/// A source's plugins, each installed (or updated) with one press, or all at once.
struct LivePluginOfferSection: View {
    let title: String
    let address: URL
    let entries: [LivePlugins.Entry]
    @State private var busy: Set<String> = []
    @State private var failures: [String: String] = [:]
    @State private var revision = 0
    /// Icons of the plugins not installed yet, read from their ZIPs.
    @State private var previews: [String: URL] = [:]

    var body: some View {
        content
            #if !os(tvOS)
            .task(id: entries) { await loadPreviews() }
            #endif
            #if DEBUG
            // `-qaInstallAll 1` with `-qaPage live-plugins -qaQuery <key>` installs the source's plugins without a tap.
            .task { if UserDefaults.standard.bool(forKey: "qaInstallAll") { install(entries.filter { state($0) != .installed }) } }
            #endif
    }

    @ViewBuilder private var content: some View {
        let missing = entries.filter { state($0) != .installed }
        #if os(tvOS)
        TVSettingsSection(title: title, footer: failures.values.first) {
            if missing.count > 1 {
                TVSettingsAction(title: L10n.text("Install All (%lld)", missing.count), busy: !busy.isEmpty) { install(missing) }
            }
            ForEach(entries) { entry in
                TVSettingsAction(title: entry.name, value: label(entry), busy: busy.contains(entry.pluginId)) { install([entry]) }
                    .disabled(state(entry) == .installed)
            }
        }
        .id(revision)
        #else
        Section {
            if missing.count > 1 {
                SettingsActionRow(symbol: "arrow.down.circle", title: L10n.text("Install All (%lld)", missing.count), busy: !busy.isEmpty) {
                    install(missing)
                }
                .disabled(!busy.isEmpty)
            }
            ForEach(entries) { entry in
                HStack(spacing: 12) {
                    LivePluginRow(name: entry.name, icon: installedIcon(entry) ?? previews[entry.pluginId], detail: failures[entry.pluginId] ?? (entry.summary.isEmpty ? entry.version : entry.summary),
                                  needsSignIn: entry.requiresLogin, highlighted: failures[entry.pluginId] != nil, placeholder: entry.name)
                    Spacer(minLength: 8)
                    if busy.contains(entry.pluginId) { ProgressView().appControlSize(.small) }
                    else {
                        Button(label(entry)) { install([entry]) }
                            .buttonStyle(.bordered).appControlSize(.small)
                            .disabled(state(entry) == .installed)
                    }
                }
            }
        } header: {
            Text(title)
        }
        .id(revision)
        #endif
    }

    /// The installed plugin's icon, while its file is there.
    private func installedIcon(_ entry: LivePlugins.Entry) -> URL? {
        LivePlugins.shared.installed(entry.pluginId).flatMap(LivePlugins.shared.iconFile).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    private func loadPreviews() async {
        let wanted = entries.filter { installedIcon($0) == nil && previews[$0.pluginId] == nil }
        await withTaskGroup(of: (String, URL?).self) { group in
            for entry in wanted { group.addTask { (entry.pluginId, await LivePlugins.shared.previewIcon(entry)) } }
            for await (id, file) in group { if let file { previews[id] = file } }
        }
    }

    private enum State { case available, update, installed }

    private func state(_ entry: LivePlugins.Entry) -> State {
        guard let current = LivePlugins.shared.installed(entry.pluginId) else { return .available }
        return current.source != nil && LivePlugins.hasUpdate(entry, for: current) ? .update : .installed
    }

    private func label(_ entry: LivePlugins.Entry) -> String {
        switch state(entry) {
        case .available: L10n.text("Install")
        case .update: L10n.text("Update")
        case .installed: L10n.text("Installed")
        }
    }

    private func install(_ list: [LivePlugins.Entry]) {
        let list = list.filter { !busy.contains($0.pluginId) }
        guard !list.isEmpty else { return }
        list.forEach { busy.insert($0.pluginId); failures[$0.pluginId] = nil }
        Task {
            // One after another: a failure leaves the rest to install.
            for entry in list {
                do { try await LivePlugins.shared.install(entry, from: address) }
                catch { failures[entry.pluginId] = error.localizedDescription }
                busy.remove(entry.pluginId)
                revision += 1
            }
        }
    }
}

/// A source: its plugins to install or update, and removing it (with the plugins it installed).
struct LivePluginSourcePage: View {
    let source: LivePlugins.Source
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [LivePlugins.Entry]?
    @State private var failure: String?

    var body: some View {
        content
            .task { await load() }
    }

    @ViewBuilder private var content: some View {
        #if os(tvOS)
        TVSettingsSubpage(symbol: "shippingbox", title: source.name, subtitle: source.url.absoluteString) {
            if let entries { LivePluginOfferSection(title: L10n.text("Plugins"), address: source.url, entries: entries) }
            else if let failure { TVSettingsSection(footer: failure) { TVSettingsAction(title: L10n.text("Try Again")) { Task { await load() } } } }
            TVSettingsSection {
                TVSettingsAction(title: L10n.text("Remove Source"), destructive: true) { remove() }
            }
        }
        #else
        Form {
            if let entries { LivePluginOfferSection(title: L10n.text("Plugins"), address: source.url, entries: entries) }
            else if let failure {
                Section {
                    SettingsActionRow(symbol: "arrow.clockwise", title: L10n.text("Try Again")) { Task { await load() } }
                } footer: { Text(failure).foregroundStyle(Brand.rose) }
            } else {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
            }
            Section {
                SettingsActionRow(symbol: "trash", title: L10n.text("Remove Source"), destructive: true) { remove() }
            } footer: {
                Text(L10n.text("Removing the source also removes the plugins installed from it."))
            }
        }
        .formStyle(.grouped)
        .navigationTitle(source.name)
        #endif
    }

    private func load() async {
        failure = nil
        do { entries = try await LivePlugins.shared.index(source.url).plugins }
        catch { failure = error.localizedDescription }
    }

    private func remove() {
        LivePlugins.shared.removeSource(source.url)
        dismiss()
    }
}

/// One installed plugin: what it is, updating it and removing it.
struct LivePluginPage: View {
    let plugin: LivePlugins.Installed
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var update: LivePlugins.Entry?
    @State private var busy = false
    @State private var failure: String?
    /// The plugin has an account to show: it needs one, holds one, or can sign in here. Platforms that use no
    /// account (Huya, YouTube) show none; Douyu doesn't need one but signs in for better picture.
    @State private var account = false

    var body: some View {
        content
            .task {
                account = plugin.requiresLogin || LivePluginAccounts.isSignedIn(plugin.pluginId)
                if !account { account = await LivePlugins.shared.offersSignIn(plugin.pluginId) }
                update = await LivePlugins.shared.updates().first { $0.installed.pluginId == plugin.pluginId }?.entry
            }
    }

    private var details: String {
        [plugin.summary, L10n.text("Version %@", plugin.version), plugin.source?.host()].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// A shortcut to the exact installed platform already visible in Live TV (#7162).
    /// The plugin row remains its settings page, and hidden or ambiguous room schemes cannot be opened here.
    private var browsePlatform: LivePlatform? {
        guard store.livePlugins.contains(where: { $0.pluginId == plugin.pluginId }),
              let platform = store.livePluginPlatforms.first(where: { $0.plugin == plugin.pluginId }),
              LivePlatform.all.filter({ $0.scheme == platform.scheme }).count == 1,
              store.liveSources.contains(where: { $0.platform?.id == platform.id }) else { return nil }
        return platform
    }

    @ViewBuilder private var content: some View {
        #if os(tvOS)
        TVSettingsSubpage(symbol: "puzzlepiece.extension", title: plugin.name, subtitle: details) {
            if let platform = browsePlatform {
                TVSettingsSection {
                    TVSettingsLink(title: L10n.text("Browse")) { LivePlatformView(platform: platform) }
                        .accessibilityIdentifier("livePlugin.browse")
                }
            }
            if account { LivePluginAccountSection(plugin: plugin) }
            TVSettingsSection(footer: failure) {
                if let update {
                    TVSettingsAction(title: L10n.text("Update to %@", update.version), busy: busy) { install(update) }
                }
                TVSettingsAction(title: L10n.text("Remove Plugin"), destructive: true) { remove() }
            }
        }
        #else
        Form {
            Section {
                LivePluginRow(name: plugin.name, icon: LivePlugins.shared.iconFile(plugin), detail: plugin.summary, needsSignIn: plugin.requiresLogin, large: true)
                LabeledContent {
                    Text(plugin.version)
                } label: {
                    FormLabel(symbol: "number", tint: .gray, title: L10n.text("Version"))
                }
                if let host = plugin.source?.host() {
                    LabeledContent {
                        Text(host)
                    } label: {
                        FormLabel(symbol: "link", tint: .blue, title: L10n.text("Source"))
                    }
                }
            }
            if let platform = browsePlatform {
                Section {
                    FormLink(symbol: "dot.radiowaves.left.and.right", tint: .red, title: L10n.text("Browse")) {
                        LivePlatformView(platform: platform)
                    }
                    .accessibilityIdentifier("livePlugin.browse")
                }
            }
            if account { LivePluginAccountSection(plugin: plugin) }
            Section {
                if let update {
                    SettingsActionRow(symbol: "arrow.down.circle", title: L10n.text("Update to %@", update.version), busy: busy) {
                        install(update)
                    }
                    .disabled(busy)
                }
                SettingsActionRow(symbol: "trash", title: L10n.text("Remove Plugin"), destructive: true) { remove() }
            } footer: {
                if let failure { Text(failure).foregroundStyle(Brand.rose) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(plugin.name)
        #endif
    }

    private func install(_ entry: LivePlugins.Entry) {
        busy = true; failure = nil
        Task {
            do { try await LivePlugins.shared.install(entry, from: plugin.source); update = nil }
            catch { failure = error.localizedDescription }
            busy = false
        }
    }

    private func remove() {
        LivePlugins.shared.uninstall(plugin.pluginId)
        dismiss()
    }
}

/// A plugin as a row: its icon, name, a detail line, and a "Sign In" tag when the platform needs an account.
struct LivePluginRow: View {
    let name: String
    let icon: URL?
    var detail: String = ""
    var needsSignIn = false
    var highlighted = false
    var placeholder: String? = nil
    var large = false
    var checkedLabel: String? = nil
    var checkedTint: Color? = nil

    var body: some View {
        HStack(spacing: 12) {
            PluginIconView(file: icon, fallback: placeholder ?? name, size: large ? 52 : 34)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    // A short name next to the tag shrank to nothing (快手) without the priority.
                    Text(name).lineLimit(1).layoutPriority(1)
                    if needsSignIn {
                        let tint = checkedTint ?? .orange
                        Text(checkedLabel ?? L10n.text("Sign-In Needed"))
                            .font(.caption2.weight(.semibold)).foregroundStyle(tint)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(tint.opacity(0.15), in: Capsule())
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .fixedSize(horizontal: checkedLabel == nil, vertical: true)
                    }
                }
                if !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(highlighted ? AnyShapeStyle(Brand.amber) : AnyShapeStyle(.secondary)).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A plugin's icon file on a white rounded tile, or its initial while there is none.
struct PluginIconView: View {
    let file: URL?
    var fallback = ""
    var size: CGFloat = 34

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
        Group {
            if let image = file.flatMap(PluginIcons.image) {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit().padding(size * 0.12)
            } else {
                // The tile is white in dark mode too, so not `.secondary` (light grey there: the tile looked empty).
                Text(String(fallback.prefix(1))).font(.system(size: size * 0.5, weight: .heavy, design: .rounded)).foregroundStyle(.black.opacity(0.45))
            }
        }
        .frame(width: size, height: size)
        .background(.white, in: shape)
        .overlay { shape.strokeBorder(.black.opacity(0.08), lineWidth: 1) }
        .accessibilityHidden(true)
    }
}

/// Decoded plugin icons, kept while the app runs. Nothing draws one on a tile larger than 56 points, so each
/// is decoded at most 192 pixels on its longer side however large the file a plugin ships: this runs in
/// `PluginIconView.body`, on the main thread, and a full-size decode there is a hitch and a bitmap the
/// tile never shows. The cache is capped the same way — a source can offer more plugins than anyone
/// installs, and their preview icons all pass through here.
@MainActor enum PluginIcons {
    private final class Box { let image: CGImage; init(_ image: CGImage) { self.image = image } }
    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 128
        return cache
    }()
    static func image(_ file: URL) -> CGImage? {
        let key = file.absoluteString as NSString
        if let image = cache.object(forKey: key)?.image { return image }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 192,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        cache.setObject(Box(image), forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }
}
