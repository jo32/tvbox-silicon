import SwiftUI
import TVCore
#if !os(tvOS)
import UniformTypeIdentifiers
#endif
#if os(macOS)
import AppKit
#endif
#if !os(tvOS)
import CryptoKit
import WebKit
#endif

/// Sources › Book Sources: the subscribed Legado lists, and how many of their sources are on.
struct NovelSourcesView: View {
    @State private var store = NovelStore.shared
    @State private var check = NovelSourceCheck.shared
    @State private var refreshing = false
    @State private var refreshNotice: String?
    @State private var adding: Set<URL> = []
    @State private var offerErrors: [URL: String] = [:]
    #if !os(tvOS)
    @State private var importingFile = false
    @State private var importing = false
    @State private var importMessage: String?
    #endif
    @State private var filter = ""
    private let failures = RefreshFailures.shared

    /// The source lists the filter shows (#2740), as one list's own page filters its sources.
    private var shownLists: [NovelSourceList] {
        guard !filter.isEmpty else { return store.lists }
        return store.lists.filter { NovelSources.title(of: $0).localizedCaseInsensitiveContains(filter) || $0.address.absoluteString.localizedCaseInsensitiveContains(filter) }
    }

    private var shownOffers: [NovelSourceOffer] {
        guard !filter.isEmpty else { return store.offers }
        return store.offers.filter { $0.name.localizedCaseInsensitiveContains(filter) || $0.address.absoluteString.localizedCaseInsensitiveContains(filter) }
    }

    private let about = L10n.text("Book sources are Legado (阅读) sources. Add a list as a subscription in Settings › Subscriptions. Each source reads a website; the website's content is its own.")

    var body: some View {
        #if os(tvOS)
        SettingsPage(title: L10n.text("Book Sources"), symbol: "text.book.closed", subtitle: about) {
            SettingsGroup(title: L10n.text("Source Lists")) {
                if store.lists.isEmpty {
                    // The page's only focusable row: with none, Back left the app (#10493).
                    Button {} label: { TVSettingsRowLabel(title: L10n.text("No book source lists yet.")) }.buttonStyle(TVReadingRowStyle())
                }
                ForEach(store.lists) { list in
                    let failure = listFailure(list)
                    TVSettingsLink(title: NovelSources.title(of: list), value: failure?.reason ?? count(list), warning: failure != nil) {
                        NovelListView(url: list.address)
                    }
                }
            }
            if !store.lists.isEmpty {
                SettingsGroup(footer: refreshNotice) {
                    TVSettingsAction(title: L10n.text("Refresh All"), busy: refreshing) { refresh() }.disabled(refreshing)
                }
            }
            if !store.sources.isEmpty {
                SettingsGroup {
                    TVSettingsLink(title: L10n.text("Check Book Sources"), value: check.summary(store.sources)) { NovelSourceCheckView() }
                }
            }
            if !store.offers.isEmpty {
                SettingsGroup(title: L10n.text("Lists You Can Add"), footer: offersFooter) {
                    ForEach(store.offers) { offer in
                        let added = isAdded(offer)
                        Button { if !added { add(offer) } } label: {
                            TVSettingsRowLabel(title: offer.name, detail: offerErrors[offer.address] ?? offer.address.lastPathComponent,
                                               value: added ? L10n.text("Added") : adding.contains(offer.address) ? L10n.text("Adding…") : L10n.text("Add"))
                        }
                        .glassRow()
                    }
                }
                SettingsGroup {
                    TVSettingsAction(title: L10n.text("Clear Lists You Can Add")) { store.offer([]) }
                }
            }
        }
        .onAppear { store.reloadSources() }
        #else
        List {
            Section {
                if store.lists.isEmpty { Text(L10n.text("No book source lists yet.")).foregroundStyle(.secondary) }
                else if shownLists.isEmpty { Text(L10n.text("No results")).foregroundStyle(.secondary) }
                ForEach(shownLists) { list in
                    RouteLink { NovelListView(url: list.address) } label: {
                        HStack {
                            let failure = listFailure(list)
                            FormLabel(symbol: "text.book.closed.fill", tint: .green, title: NovelSources.title(of: list),
                                      subtitle: failure?.reason ?? L10n.text("Updated %@", list.updated.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: L10n.locale))),
                                      warning: failure != nil)
                                .lineLimit(1)
                            Spacer()
                            Text(count(list)).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    .contextMenu {
                        // The list's address to share or paste elsewhere (#3501).
                        Button(L10n.text("Copy")) { copyToPasteboard(list.address.absoluteString) }
                        Button(L10n.text("Remove Source List"), role: .destructive) { store.removeList(list.address) }
                    }
                }
                .onDelete { offsets in
                    let urls = offsets.map { shownLists[$0].address }
                    for url in urls { store.removeList(url) }
                }
            } header: {
                HStack {
                    Text(L10n.text("Source Lists"))
                    Spacer()
                    if refreshing { ProgressView().appControlSize(.small) }
                    else if !store.lists.isEmpty {
                        Button { refresh() } label: { Label(L10n.text("Refresh All"), systemImage: "arrow.clockwise") }
                            .font(.footnote.weight(.semibold)).textCase(nil).tint(.secondary)
                    }
                }
            } footer: {
                if let refreshNotice { Text(refreshNotice) }
                Text(about)
            }
            Section {
                // A book source list already on the device imports from the file itself, as comic
                // sources do on their page (#10717): this page only took lists by subscription or
                // from the offers below, so a list sent as a file had no way in here.
                Button { importingFile = true } label: {
                    FormLabel(symbol: "doc.badge.plus", tint: .orange, title: L10n.text("Add from File…"))
                        .foregroundStyle(.primary)
                }
                .disabled(importing)
                .accessibilityIdentifier("novelSources.addFromFile")
                if let importMessage { Text(importMessage).font(.footnote).foregroundStyle(.secondary) }
            } footer: {
                Text(L10n.text("A Legado book source list file (.json). Adding a file with the same name again replaces its list."))
            }
            if !store.sources.isEmpty, filter.isEmpty {
                Section {
                    RouteLink { NovelSourceCheckView() } label: {
                        FormLabel(symbol: "checklist", tint: .purple, title: L10n.text("Check Book Sources"), subtitle: check.summary(store.sources))
                    }
                    .accessibilityIdentifier("novelSources.check")
                }
            }
            if !shownOffers.isEmpty {
                Section {
                    ForEach(shownOffers) { offer in offerRow(offer) }
                } header: {
                    HStack {
                        Text(L10n.text("Lists You Can Add"))
                        Spacer()
                        Button(L10n.text("Clear")) { store.offer([]) }
                            .font(.footnote.weight(.semibold)).textCase(nil).tint(.secondary)
                    }
                } footer: { Text(offersFooter) }
            }
        }
        .pageSearchable(text: $filter, prompt: L10n.text("Filter book sources"))
        .screenTitle(L10n.text("Book Sources"))
        .onAppear { store.reloadSources() }
        // The copying picker, as every other import uses: in a sideloaded app run inside another one
        // (LiveContainer) the plain picker greys local files out, or Open does nothing (#3608, #3683).
        // `.data` too, so a list the picker doesn't type isn't greyed out.
        .copyingFileImporter(isPresented: $importingFile,
                             allowedContentTypes: [.json, .plainText, .data],
                             allowsMultipleSelection: true) { result in
            switch result {
            case .success(let files) where !files.isEmpty: importFiles(files)
            case .success: importMessage = L10n.text("Import failed: %@", L10n.text("No file was handed over."))
            case .failure(let error as CocoaError) where error.code == .userCancelled: break
            case .failure(let error): importMessage = L10n.text("Import failed: %@", error.localizedDescription)
            }
        }
        #endif
    }

    #if !os(tvOS)
    private func offerRow(_ offer: NovelSourceOffer) -> some View {
        let error = offerErrors[offer.address]
        return HStack {
            SettingsIcon(symbol: "text.book.closed.fill", tint: .green)
            VStack(alignment: .leading, spacing: 2) {
                Text(offer.name).lineLimit(1)
                Text(error ?? offer.address.lastPathComponent).font(.caption).foregroundStyle(error == nil ? Color.secondary : Brand.amber).lineLimit(2)
            }
            Spacer()
            if isAdded(offer) {
                // Not a Label: a Label would move the row's separator to its title.
                (Text(Image(systemName: "checkmark")) + Text(" " + L10n.text("Added"))).font(.callout).foregroundStyle(.secondary)
            } else if adding.contains(offer.address) {
                ProgressView().appControlSize(.small)
            } else {
                Button(L10n.text("Add")) { add(offer) }.buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
        }
    }
    #endif

    private var offersFooter: String {
        L10n.text("Found on %@. Lists you add appear under Source Lists.", store.offers.first?.address.host() ?? "")
    }
    private func isAdded(_ offer: NovelSourceOffer) -> Bool { store.lists.contains { $0.address == offer.address } }
    private func add(_ offer: NovelSourceOffer) {
        guard !adding.contains(offer.address) else { return }
        adding.insert(offer.address); offerErrors[offer.address] = nil
        Task {
            defer { adding.remove(offer.address) }
            do { try await store.add(offer) } catch { offerErrors[offer.address] = error.novelMessage }
        }
    }

    #if !os(tvOS)
    /// Installs each picked file in turn, as the comic sources page installs its files: a file that
    /// isn't a book source list is reported and the rest still go in. The file is read and checked
    /// before its copy replaces an earlier one of the same name, so a bad pick leaves the list that
    /// was there untouched; the copy then gets the imported-file address a subscription's file gets,
    /// which refresh reads again and a backup carries.
    private func importFiles(_ files: [URL]) {
        importing = true
        Task {
            defer { importing = false }
            var installed = 0
            var failures: [String] = []
            for file in files {
                do {
                    let data = try ImportedFiles.read(file)
                    guard let sources = NovelSource.list(from: data), !sources.isEmpty else {
                        throw TVError.unsupported(L10n.text("This address is not a Legado book source list."))
                    }
                    let address = try ImportedFiles.add(file)
                    try store.addList(address, data: data)
                    installed += 1
                } catch { failures.append("\(file.lastPathComponent): \(error.novelMessage)") }
            }
            importMessage = failures.isEmpty ? (installed > 0 ? L10n.text("Installed.") : nil)
                : failures.joined(separator: "\n")
        }
    }
    #endif

    /// "12 of 340 on".
    private func count(_ list: NovelSourceList) -> String {
        // Read the store first: saved lists load in the background, and an empty list never reads `enabledKeys` in the
        // filter, so the row would not update when they arrive.
        let keys = store.enabledKeys
        let sources = NovelSources.shared.sources(in: list.address)
        return L10n.text("%lld of %lld on", sources.filter { keys.contains($0.key) }.count, sources.count)
    }

    private func listFailure(_ list: NovelSourceList) -> SourceRefresh.Failure? { failures.failure(.bookSourceList, list.address.absoluteString) }

    private func refresh() {
        refreshing = true
        Task {
            let failed = await store.refreshLists()
            failures.replace([.bookSourceList], with: failed)
            refreshNotice = SourceRefresh.notice(failed)
            refreshing = false
        }
    }
}

/// One list's sources, each switched on or off; search and explore use the ones that are on.
struct NovelListView: View {
    let url: URL
    @State private var store = NovelStore.shared
    @State private var filter = ""
    @State private var working = false
    @State private var message: String?
    /// The Name field's text, saved when it's submitted or the page closes rather than per keystroke.
    @State private var name: String
    @Environment(\.dismiss) private var dismiss

    init(url: URL) {
        self.url = url
        _name = State(initialValue: NovelStore.shared.lists.first { $0.address == url }?.name ?? "")
    }

    private var sources: [NovelSource] {
        _ = store.sources
        let all = NovelSources.shared.sources(in: url)
        guard !filter.isEmpty else { return all }
        return all.filter { $0.name.localizedCaseInsensitiveContains(filter) || $0.group.localizedCaseInsensitiveContains(filter) || $0.key.localizedCaseInsensitiveContains(filter) }
    }

    /// The sources that sign in (#970), whichever are on.
    private var signing: [NovelSource] { sources.filter(\.signsIn) }

    private func detail(_ source: NovelSource) -> String {
        var parts: [String] = []
        if !source.group.isEmpty { parts.append(source.group) }
        if !source.searchable { parts.append(L10n.text("No search")) }
        if source.explorable { parts.append(L10n.text("Explore")) }
        parts.append(URL(string: source.key)?.host() ?? source.key)
        return parts.joined(separator: " · ")
    }

    var body: some View {
        #if os(tvOS)
        TVSettingsListPage(symbol: "text.book.closed", title: store.title(of: url), subtitle: L10n.text("%lld sources", sources.count)) {
            // Like a subscription's: a name of the viewer's own instead of the address's (#1099).
            SettingsGroup {
                TVSettingsField(title: L10n.text("Name"), text: Binding(get: { name }, set: { name = $0; store.renameList(url, to: $0) }), prose: true,
                                emptyValue: NovelSources.title(of: url))
                // A list can hold thousands; its switches came after 158 Downs (QA, 12-22).
                TVSettingsField(title: L10n.text("Search Sources"), text: $filter, prose: true, emptyValue: L10n.text("All"))
            }
            SettingsGroup(footer: message) {
                TVSettingsAction(title: L10n.text("Turn All On")) { store.setEnabled(true, sources.map(\.key)) }
                TVSettingsAction(title: L10n.text("Turn All Off")) { store.setEnabled(false, sources.map(\.key)) }
                // Sources that ask for an account, turned off in one step (#5733).
                if signing.contains(where: { store.enabledKeys.contains($0.key) }) {
                    TVSettingsAction(title: L10n.text("Turn Off Sources That Sign In")) { store.setEnabled(false, signing.map(\.key)) }
                }
                TVSettingsAction(title: L10n.text("Refresh List"), busy: working) { refresh() }.disabled(working)
            }
            if !signing.isEmpty {
                SettingsGroup(title: L10n.text("Sign In"), footer: L10n.text("These sources can sign in to an account on their website.")) {
                    TVSettingsColumns {
                        ForEach(signing) { source in TVSettingsLink(title: source.name) { NovelSignInView(source: source) } }
                    }
                }
            }
            SettingsGroup {
                // Lazy: a list can hold thousands of sources (2,126 in one, owner 12-22), and drawing every row at once
                // froze the page as it opened.
                TVSettingsColumns {
                    ForEach(sources) { source in
                        let on = store.enabledKeys.contains(source.key)
                        Button { store.setEnabled(!on, [source.key]) } label: {
                            TVSettingsRowLabel(title: source.name, detail: detail(source), value: on ? L10n.text("On") : L10n.text("Off"))
                        }
                        .glassRow()
                    }
                }
            }
            SettingsGroup {
                TVSettingsAction(title: L10n.text("Remove Source List"), destructive: true) { store.removeList(url); dismiss() }
            }
        }
        #else
        List {
            // Like a subscription's: a name of the viewer's own instead of the address's (#1099). Empty shows that one.
            Section {
                LabeledContent {
                    TextField(L10n.text("Name"), text: $name, prompt: Text(NovelSources.title(of: url)))
                        .labelsHidden().multilineTextAlignment(.trailing)
                        .onSubmit { store.renameList(url, to: name) }
                } label: {
                    FormLabel(symbol: "pencil", tint: .gray, title: L10n.text("Name"))
                }
            }
            Section {
                SettingsActionRow(symbol: "checkmark.circle", tint: .green, title: L10n.text("Turn All On")) {
                    store.setEnabled(true, sources.map(\.key))
                }
                SettingsActionRow(symbol: "xmark.circle", tint: .gray, title: L10n.text("Turn All Off")) {
                    store.setEnabled(false, sources.map(\.key))
                }
                // Sources that ask for an account, turned off in one step (#5733).
                if signing.contains(where: { store.enabledKeys.contains($0.key) }) {
                    SettingsActionRow(symbol: "person.crop.circle.badge.xmark", tint: .gray, title: L10n.text("Turn Off Sources That Sign In")) {
                        store.setEnabled(false, signing.map(\.key))
                    }
                }
            } footer: {
                Text(L10n.text("Search asks every source that is on. Turn off the ones that never answer to make it faster.") + " "
                     + L10n.text("Turn All On and Turn All Off change only the sources the filter shows, such as one group."))
            }
            if !signing.isEmpty {
                Section {
                    ForEach(signing) { source in
                        RouteLink { NovelSignInView(source: source) } label: {
                            FormLabel(symbol: "person.crop.circle", tint: .blue, title: source.name)
                        }
                    }
                } header: { Text(L10n.text("Sign In")) } footer: {
                    Text(L10n.text("These sources can sign in to an account on their website."))
                }
            }
            Section {
                ForEach(sources) { source in
                    Toggle(isOn: Binding(get: { store.enabledKeys.contains(source.key) }, set: { store.setEnabled($0, [source.key]) })) {
                        FormLabel(symbol: "text.book.closed", tint: .green, title: source.name, subtitle: detail(source))
                            .lineLimit(1)
                    }
                    .settingsSwitch()
                }
            } header: { Text(L10n.text("%lld sources", sources.count)) }
            Section {
                SettingsActionRow(symbol: "arrow.clockwise", title: L10n.text("Refresh List"), busy: working) { refresh() }
                    .disabled(working)
                SettingsActionRow(symbol: "trash", title: L10n.text("Remove Source List"), destructive: true) {
                    store.removeList(url); dismiss()
                }
            } footer: {
                if let message { Text(message) } else { Text(url.absoluteString).textSelection(.enabled) }
            }
        }
        .pageSearchable(text: $filter, prompt: L10n.text("Filter book sources"))
        .screenTitle(store.title(of: url))
        .onDisappear { store.renameList(url, to: name) }
        #endif
    }

    private func refresh() {
        working = true; message = nil
        Task {
            defer { working = false }
            do { try await store.refresh(url); message = L10n.text("Refreshed.") }
            catch { message = error.novelMessage }
        }
    }
}

/// A Legado source's sign-in (#970), as Legado's SourceLoginDialog: its form (`loginUi`), whose values are kept as the
/// source's login info for its login script, and the form's buttons. A source with no form signs in on its website
/// (iPhone, iPad, Mac), whose cookies then go with its requests.
struct NovelSignInView: View {
    let source: NovelSource
    @State private var store = NovelStore.shared
    @State private var form: NovelSignInForm?
    @State private var values: [String: String] = [:]
    @State private var loadError: String?
    @State private var working = false
    /// What the source said (its toasts), or what went wrong.
    @State private var message: String?
    /// A verification-code picture the source's script is waiting on (#5384), and what was typed for it.
    @State private var captcha: String?
    @State private var captchaCode = ""
    /// Whether the waiting script was a sign-in rather than a button of the form.
    @State private var captchaSubmitted = false
    #if !os(tvOS)
    @State private var website: NovelSignInPage?
    @Environment(\.openURL) private var openURL
    #endif

    private let privacy = L10n.text("Your account and password are sent only to this book source's website, and kept on this device.")

    var body: some View {
        #if os(tvOS)
        TVSettingsSubpage(symbol: "person.crop.circle", title: source.name, subtitle: URL(string: source.key)?.host() ?? source.key) {
            // Always one row to focus: a page of only text gave Back nothing to leave from, so it quit the app (owner, 12-22).
            SettingsGroup {
                TVSettingsToggle(title: L10n.text("Use This Source"), isOn: Binding(get: { store.enabledKeys.contains(source.key) },
                                                                                    set: { store.setEnabled($0, [source.key]) }))
            }
            if let captcha {
                SettingsGroup(title: L10n.text("Verification Code"), footer: captchaNote) {
                    captchaPicture(captcha)
                    TVSettingsField(title: L10n.text("Verification Code"), text: $captchaCode, secret: false)
                    TVSettingsAction(title: L10n.text("Continue"), busy: working) { sendCaptcha() }.disabled(captchaEmpty || working)
                }
            }
            if let form { tvForm(form) }
            else if let loadError { SettingsGroup(footer: loadError) { TVSettingsAction(title: L10n.text("Retry")) { Task { await load() } } } }
            else { ProgressView() }
        }
        .task { await load() }
        #else
        List {
            if let captcha {
                Section {
                    captchaPicture(captcha)
                    TextField(L10n.text("Verification Code"), text: $captchaCode)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                        .onSubmit { if !captchaEmpty, !working { sendCaptcha() } }
                    SettingsActionRow(symbol: "checkmark", title: L10n.text("Continue"), busy: working) { sendCaptcha() }
                        .disabled(captchaEmpty || working)
                } header: { Text(L10n.text("Verification Code")) } footer: { Text(captchaNote) }
            }
            if let form { formSections(form) }
            else if let loadError {
                Section {
                    SettingsActionRow(symbol: "arrow.clockwise", title: L10n.text("Retry")) { Task { await load() } }
                } footer: { Text(loadError) }
            } else { HStack { Spacer(); ProgressView(); Spacer() } }
        }
        .screenTitle(source.name)
        .task { await load() }
        .sheet(item: $website) { page in
            NovelWebSignIn(source: source, page: page.url) { outcome in
                if let changed = outcome.values { values.merge(changed) { $1 } }
                if let picture = outcome.captcha { ask(picture, submitted: true); sourceChanged(); return }
                message = outcome.said.isEmpty ? L10n.text("Signed in.") : outcome.said.joined(separator: "\n")
                // The source's script went on to another page.
                if let address = outcome.browser, let next = URL(string: address) { website = NovelSignInPage(url: next) }
                sourceChanged()
                Task { await refresh() }
            }
        }
        #endif
    }

    private var status: String { form?.signedIn == true ? L10n.text("Signed In") : L10n.text("Not Signed In") }
    private var settingsOnly: Bool {
        guard let rows = form?.rows else { return false }
        return !rows.contains { $0.type == "text" || $0.type == "password" }
    }
    private var formTitle: String { settingsOnly && form?.signedIn == false ? L10n.text("Settings") : status }
    private var submitTitle: String { L10n.text(settingsOnly ? "Save" : "Sign In") }

    private func sourceChanged() {
        store.exploreRevisions[source.key, default: 0] += 1
    }

    private func binding(_ name: String) -> Binding<String> {
        Binding(get: { values[name] ?? "" }, set: { values[name] = $0 })
    }

    #if !os(tvOS)
    @ViewBuilder private func formSections(_ form: NovelSignInForm) -> some View {
        if !form.rows.isEmpty {
            Section {
                ForEach(Array(form.rows.enumerated()), id: \.offset) { _, row in field(row) }
            } header: { Text(formTitle) } footer: {
                // What the source said goes here, by the fields, where the keyboard leaves it in view.
                VStack(alignment: .leading, spacing: 6) {
                    if let message { Text(message).foregroundStyle(.primary) }
                    if !settingsOnly { Text(privacy) }
                }
            }
            if !form.values.isEmpty || form.signedIn {
                Section {
                    if !form.values.isEmpty {
                        SettingsActionRow(symbol: settingsOnly ? "checkmark" : "person.crop.circle", title: submitTitle, busy: working) { signIn() }
                            .disabled(working)
                    }
                    if form.signedIn { signOutRow }
                }
            }
        } else if let page = form.web.flatMap(URL.init(string:)) {
            Section {
                SettingsActionRow(symbol: "safari", title: L10n.text("Sign In on the Website")) { website = NovelSignInPage(url: page) }
                if form.signedIn { signOutRow }
            } header: { Text(status) } footer: {
                Text([message, L10n.text("Sign in on the page, then tap Done. This source then reads the website as you.")].compactMap { $0 }.joined(separator: "\n"))
            }
        } else {
            Section { Text(L10n.text("This source has nothing to fill in to sign in.")).foregroundStyle(.secondary) }
        }
    }

    private var signOutRow: some View {
        SettingsActionRow(symbol: "rectangle.portrait.and.arrow.right", title: L10n.text("Sign Out"), destructive: true) { signOut() }
            .disabled(working)
    }

    @ViewBuilder private func field(_ row: NovelSignInForm.Field) -> some View {
        switch row.type {
        case "password":
            SecureField(row.name, text: binding(row.name))
        case "select", "toggle":
            Picker(selection: binding(row.name)) {
                ForEach(row.chars, id: \.self) { Text($0).tag($0) }
            } label: {
                FormLabel(symbol: "list.bullet", tint: .blue, title: row.name)
            }
            .onChange(of: values[row.name]) { old, new in
                // A toggle's script runs when it changes, as a tap on it does in Legado.
                if row.type == "toggle", old != nil, old != new, let action = row.action { press(action) }
            }
        case "button":
            SettingsActionRow(symbol: "hand.tap", title: row.name) { if let action = row.action { press(action) } }
                .disabled(working || row.action == nil)
        case "label":
            Text(row.name).font(.footnote).foregroundStyle(.secondary)
        default:
            TextField(row.name, text: binding(row.name))
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
        }
    }
    #else
    @ViewBuilder private func tvForm(_ form: NovelSignInForm) -> some View {
        if !form.rows.isEmpty {
            SettingsGroup(title: formTitle, footer: settingsOnly ? nil : privacy) {
                ForEach(Array(form.rows.enumerated()), id: \.offset) { _, row in
                    switch row.type {
                    case "text", "password":
                        TVSettingsField(title: row.name, text: binding(row.name), secret: row.type == "password")
                    case "select", "toggle":
                        // Each press moves to the next choice, as Legado's toggle does.
                        TVSettingsAction(title: row.name, value: values[row.name] ?? "") {
                            guard !row.chars.isEmpty else { return }
                            let at = row.chars.firstIndex(of: values[row.name] ?? "") ?? -1
                            values[row.name] = row.chars[(at + 1) % row.chars.count]
                            if row.type == "toggle", let action = row.action { press(action) }
                        }
                    case "button":
                        TVSettingsAction(title: row.name) { if let action = row.action { press(action) } }.disabled(working || row.action == nil)
                    default:
                        Text(row.name).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 28)
                    }
                }
            }
            SettingsGroup(footer: message) {
                if !form.values.isEmpty {
                    TVSettingsAction(title: submitTitle, busy: working) { signIn() }.disabled(working)
                }
                if form.signedIn { TVSettingsAction(title: L10n.text("Sign Out"), destructive: true) { signOut() }.disabled(working) }
            }
        } else {
            SettingsGroup(title: status, footer: form.web != nil ? L10n.text("This source signs in on its website, which Apple TV can't open.")
                                                              : L10n.text("This source has nothing to fill in to sign in.")) {
                if form.signedIn { TVSettingsAction(title: L10n.text("Sign Out"), destructive: true) { signOut() }.disabled(working) }
            }
        }
    }
    #endif

    private func load() async {
        loadError = nil
        do {
            let shown = try await NovelRuntime.shared.signInForm(source)
            values = shown.values; form = shown
        } catch { loadError = error.novelMessage }
    }

    /// The signed-in state again, keeping what was typed.
    private func refresh() async {
        if let shown = try? await NovelRuntime.shared.signInForm(source) { form = shown }
    }

    // The picture the source's script asks about, on the page itself: Apple TV can't show a sheet over a pushed page.
    private var captchaNote: String { L10n.text("Type the code in the picture to finish signing in to this source.") }
    private var captchaEmpty: Bool { captchaCode.trimmingCharacters(in: .whitespaces).isEmpty }

    @ViewBuilder private func captchaPicture(_ picture: String) -> some View {
        if let image = Self.captchaImage(picture) {
            image.resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 120)
                .accessibilityLabel(L10n.text("Verification Code"))
        } else {
            Text(L10n.text("Unable to Load")).foregroundStyle(.secondary)
        }
    }

    private func ask(_ picture: String, submitted: Bool) {
        captchaCode = ""; captchaSubmitted = submitted; captcha = picture
    }

    /// The code goes back to the script, which carries on from where it asked.
    private func sendCaptcha() {
        let code = captchaCode.trimmingCharacters(in: .whitespaces)
        run(submitted: captchaSubmitted) { try await NovelRuntime.shared.verificationCode(source, code: code) }
    }

    private static func captchaImage(_ dataAddress: String) -> Image? {
        guard let comma = dataAddress.firstIndex(of: ","),
              let data = Data(base64Encoded: String(dataAddress[dataAddress.index(after: comma)...])) else { return nil }
        #if os(macOS)
        return NSImage(data: data).map { Image(nsImage: $0) }
        #else
        return UIImage(data: data).map { Image(uiImage: $0) }
        #endif
    }

    private func signIn() {
        let typed = values
        run(submitted: true) { try await NovelRuntime.shared.signIn(source, values: typed) }
    }

    private func press(_ action: String) {
        let typed = values
        run { try await NovelRuntime.shared.signInAction(source, values: typed, action: action) }
    }

    private func signOut() {
        working = true; message = nil; captcha = nil
        Task {
            defer { working = false }
            do {
                try await NovelRuntime.shared.signOut(source)
                #if !os(tvOS)
                await NovelWebSignIn.clearSession(for: source)
                #endif
                sourceChanged()
                await load()
            } catch { message = error.novelMessage }
        }
    }

    private func run(submitted: Bool = false, _ work: @escaping () async throws -> NovelSignInOutcome) {
        working = true; message = nil; captcha = nil
        Task {
            defer { working = false }
            do {
                let outcome = try await work()
                if let changed = outcome.values { values.merge(changed) { $1 } }
                if submitted { sourceChanged(); await refresh() }
                if let picture = outcome.captcha {
                    ask(picture, submitted: submitted)
                    if !outcome.said.isEmpty { message = outcome.said.joined(separator: "\n") }
                    return
                }
                if let address = outcome.browser, let url = URL(string: address) {
                    #if os(tvOS)
                    message = L10n.text("This source signs in on its website, which Apple TV can't open.")
                    #else
                    website = NovelSignInPage(url: url)
                    #endif
                    return
                }
                #if !os(tvOS)
                if let open = outcome.open, let url = URL(string: open) { openURL(url) }
                #endif
                if !outcome.said.isEmpty { message = outcome.said.joined(separator: "\n") }
                else if submitted && !settingsOnly { message = L10n.text("Signed in.") }
            } catch { message = error.novelMessage }
        }
    }
}

#if !os(tvOS)
private struct NovelSignInPage: Identifiable { let url: URL; var id: String { url.absoluteString } }

/// A source's website in a sheet, to sign in on; Done keeps the site's cookies for the source's requests.
private struct NovelWebSignIn: View {
    let source: NovelSource
    let page: URL
    let signedIn: (NovelSignInOutcome) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var webView: WKWebView?
    @State private var saving = false
    @State private var failure: String?

    private static let sessionCookies = KeychainSubtitleCredentials(service: "com.jo32.yingxia.novel-web-sessions")
    private static var restoredStores: [String: WKWebsiteDataStore] = [:]

    private static func dataStore(for source: NovelSource) -> WKWebsiteDataStore {
        let bytes = Array(SHA256.hash(data: Data(source.key.utf8)).prefix(16))
        let identifier = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                                     bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        return WKWebsiteDataStore(forIdentifier: identifier)
    }

    static func clearSession(for source: NovelSource) async {
        sessionCookies.set([:], for: source.key)
        let store = restoredStores[source.key] ?? dataStore(for: source)
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        restoredStores[source.key] = nil
    }

    private func open() async {
        guard webView == nil else { return }
        let configuration = WKWebViewConfiguration()
        let existingStore = Self.restoredStores[source.key]
        let websiteDataStore = existingStore ?? Self.dataStore(for: source)
        configuration.websiteDataStore = websiteDataStore
        let store = websiteDataStore.httpCookieStore
        // WebKit persists site storage and dated cookies. Session-only cookies also need restoring after a relaunch.
        if existingStore == nil,
           let encoded = Self.sessionCookies.values(for: source.key)["cookies"],
           let data = Data(base64Encoded: encoded),
           let records = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [[String: Any]] {
            let existing = await store.allCookies()
            for record in records {
                let properties = Dictionary(uniqueKeysWithValues: record.map { (HTTPCookiePropertyKey(rawValue: $0.key), $0.value) })
                guard let cookie = HTTPCookie(properties: properties), appliesToLoginHost(cookie),
                      !existing.contains(where: { $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path })
                else { continue }
                await store.setCookie(cookie)
            }
        }
        guard !Task.isCancelled else { return }
        Self.restoredStores[source.key] = websiteDataStore
        let view = WKWebView(frame: .zero, configuration: configuration)
        // A source that signs in on Douyin: with the phone's own agent Douyin serves its app-download
        // landing page, which has no sign-in on it. Present as Mac Safari, as the Douyin account
        // sign-in does, so the desktop page with its sign-in button is what loads.
        if DouyinAccount.isDouyinPage(page) { view.customUserAgent = DouyinAccount.signInUserAgent }
        webView = view
    }

    var body: some View {
        NavigationStack {
            Group {
                if let webView { NovelSignInBrowser(webView: webView, page: page) }
                else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            #if os(iOS)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                // Douyin's desktop page needs about 1000pt: scale it to the sheet, as the Douyin
                // account sign-in does, instead of showing the sign-in box cut off at the side.
                guard width > 0, DouyinAccount.isDouyinPage(page) else { return }
                webView?.pageZoom = min(1, width / 1000)
            }
            #endif
                .overlay(alignment: .bottom) { if let failure { Text(failure).font(.footnote).padding(10).background(.regularMaterial, in: Capsule()).padding() } }
                .navigationTitle(L10n.text("Sign In to %@", source.name))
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

    private func appliesToLoginHost(_ cookie: HTTPCookie) -> Bool {
        guard let host = page.host() else { return false }
        return NovelSignInCookies.applies(cookieDomain: cookie.domain, pageHost: host)
    }

    private func keep() async {
        guard let webView, !saving else { return }
        saving = true
        defer { saving = false }
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies().filter(appliesToLoginHost)
        let header = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        guard !header.isEmpty else { failure = L10n.text("Not signed in yet."); return }
        do {
            let records = cookies.filter(\.isSessionOnly).compactMap { cookie -> [String: Any]? in
                guard let properties = cookie.properties else { return nil }
                let record = Dictionary(uniqueKeysWithValues: properties.map { key, value -> (String, Any) in
                    if let url = value as? URL { return (key.rawValue, url.absoluteString) }
                    return (key.rawValue, value)
                })
                return PropertyListSerialization.propertyList(record, isValidFor: .binary) ? record : nil
            }
            let data = try PropertyListSerialization.data(fromPropertyList: records, format: .binary, options: 0)
            let outcome = try await NovelRuntime.shared.keepSignInCookies(source, page: page.absoluteString, cookies: header)
            Self.sessionCookies.set(records.isEmpty ? [:] : ["cookies": data.base64EncodedString()], for: source.key)
            signedIn(outcome)
            if outcome.browser == nil { dismiss() }
        } catch { failure = error.novelMessage }
    }
}

#if os(iOS)
private typealias NovelBrowserRepresentable = UIViewRepresentable
#else
private typealias NovelBrowserRepresentable = NSViewRepresentable
#endif

private struct NovelSignInBrowser: NovelBrowserRepresentable {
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
