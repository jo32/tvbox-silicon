import SwiftUI
import TVCore

/// What Python and JavaScript sources get through `ENV` (drpy-node's), for each subscription: the drive sign-ins it was
/// allowed (`DriveAccess`) and the viewer's own values (`SourceVariables`), a site's cookie say, for every subscription
/// or for one, and the cookies their requests send (`SourceCookies`). Opened from the Sources tab's Manage section.
struct SourceVariablesView: View {
    @Environment(Store.self) private var store
    @State private var variables: [SourceVariable] = []
    @State private var cookies: [SourceCookie] = []
    @State private var configs: [String] = []
    /// The configs a subscription still answers from; the rest are a removed subscription's leftovers.
    @State private var current: Set<String> = []
    @State private var deleting: String?
    @State private var sent: [String: Int] = [:]
    @State private var hasTVSignIn = false
    @State private var configCenterSubs: [(entry: SubscriptionEntry, document: Subscription)] = []
    @State private var error: String?

    var body: some View {
        SettingsPage(title: L10n.text("Source Variables"), symbol: "curlybraces") {
            SettingsGroup(title: L10n.text("All Subscriptions"),
                          footer: L10n.text("Python and JavaScript sources read these with ENV, a site's cookie say. A value for one subscription replaces one for all, and either replaces a drive sign-in of the same name. JAR sources don't read them.")) {
                ForEach(variables.filter { $0.config == nil }) { variable in
                    SourceVariableLink(variable: variable, showsScope: false)
                }
                AddSourceVariableLink(config: nil)
            }
            SettingsGroup(title: L10n.text("Cookies"),
                          footer: L10n.text("Python and JavaScript sources send these with every request to the site and its subdomains, in place of a cookie of the same name. A subscription's own cookie replaces the same one for all. JAR sources don't send them.")) {
                ForEach(SourceCookies.sites(in: cookies, config: nil), id: \.self) { site in
                    SourceCookieSiteLink(site: site, config: nil, cookies: cookies)
                }
                AddSourceCookiesLink(config: nil)
            }
            SettingsGroup(title: L10n.text("Subscriptions"),
                          footer: configs.isEmpty ? L10n.text("No subscription has Python or JavaScript sources.") : nil) {
                ForEach(configs, id: \.self) { config in
                    RouteLink { SubscriptionVariablesView(config: config) } label: {
                        SourceVariableRowLabel(symbol: "list.bullet.rectangle.fill", tint: .indigo, title: DriveAccess.title(config),
                                               subtitle: current.contains(config)
                                                   ? L10n.text("%lld sent to sources", sent[config] ?? 0)
                                                   : L10n.text("Removed subscription") + " · " + L10n.text("%lld sent to sources", sent[config] ?? 0))
                    }
                    .sourceVariableRow()
                    .accessibilityIdentifier("sourceVariables.subscription")
                    .contextMenu {
                        if !current.contains(config) {
                            // Apple TV deletes at once: a dialog over a pushed page there never goes away (tvOS 27).
                            Button(role: .destructive) {
                                #if os(tvOS)
                                deleteAll(config)
                                #else
                                deleting = config
                                #endif
                            } label: {
                                Label(L10n.text("Delete All Values"), menuIcon: "trash")
                            }
                        }
                    }
                }
            }
            if !configCenterSubs.isEmpty {
                SettingsGroup(title: L10n.text("Uses Source Config Center"),
                              footer: L10n.text("JAR and CatPawOpen subscriptions don't read Source Variables or unified cloud drive sign-ins. Sign in through the source's own Config Center instead.")) {
                    ForEach(configCenterSubs, id: \.entry.address) { item in
                        // Only with a UC TV or Quark TV sign-in to share, and only for JAR sources, which read it.
                        if hasTVSignIn, item.document.sites.contains(where: { $0.type == 3 && $0.api.hasPrefix("csp_") }) {
                            RouteLink { SubscriptionVariablesView(config: item.document.origin.absoluteString, tvOnly: true) } label: {
                                SourceVariableRowLabel(symbol: "4k.tv.fill", tint: .orange, title: item.entry.title,
                                                       subtitle: L10n.text("Original Quality TV Sign-Ins"))
                            }
                            .sourceVariableRow()
                            .accessibilityIdentifier("sourceVariables.tvToken.\(item.entry.address)")
                        }
                        if let center = SubscriptionAuthMode.configCenterSite(in: item.document.sites) {
                            RouteLink { SiteView(site: center, origin: item.document.origin, jarURL: item.document.spiderURL) } label: {
                                SourceVariableRowLabel(symbol: "gearshape", tint: .indigo, title: item.entry.title,
                                                       subtitle: L10n.text("Source Config Center") + " · " + L10n.text("Open Config Center"))
                            }
                            .sourceVariableRow()
                            .accessibilityIdentifier("sourceVariables.configCenter")
                        } else {
                            RouteLink { SitesView(only: item.entry.address) } label: {
                                SourceVariableRowLabel(symbol: "gearshape", tint: .indigo, title: item.entry.title,
                                                       subtitle: L10n.text("Source Config Center") + " · " + L10n.text("Open sources to use Config Center"))
                            }
                            .sourceVariableRow()
                            .accessibilityIdentifier("sourceVariables.configCenter")
                        }
                    }
                }
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Brand.rose) }
        }
        .task { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: SourceVariables.changed).receive(on: RunLoop.main)) { _ in Task { await reload() } }
        .onReceive(NotificationCenter.default.publisher(for: SourceCookies.changed).receive(on: RunLoop.main)) { _ in Task { await reload() } }
        .onReceive(NotificationCenter.default.publisher(for: DriveAccess.changed).receive(on: RunLoop.main)) { _ in Task { await reload() } }
        #if !os(tvOS)
        .confirmationDialog(L10n.text("Delete this removed subscription's variables, cookies and drive access answers?"),
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button(L10n.text("Delete"), role: .destructive) {
                if let config = deleting { deleteAll(config) }
                deleting = nil
            }
            Button(L10n.text("Cancel"), role: .cancel) { deleting = nil }
        }
        #endif
    }

    /// A removed subscription's leftovers, all at once: its variables, its cookies and its drive answers.
    private func deleteAll(_ config: String) {
        SourceVariables.forget(configs: [config])
        SourceCookies.forget(configs: [config])
        Task {
            await DriveAccess.shared.revoke(configs: [config])
            await reload()
        }
    }

    /// The subscriptions whose sources read `ENV` now, and any the viewer answered for or gave values or cookies to before.
    private func reload() async {
        do { variables = try SourceVariables.load(); cookies = try SourceCookies.load(); error = nil } catch { self.error = error.localizedDescription }
        var found: [String] = []
        if let subscription = store.subscription {
            for site in subscription.sites where DriveAccess.applies(to: site) {
                let config = site.origin(or: subscription.origin).absoluteString
                if !found.contains(config) { found.append(config) }
            }
        }
        // Every subscription still in the list, enabled or not, keeps its row unmarked.
        var live = Set(found).union(store.subscriptions.map(\.address))
        for (address, document) in store.documents {
            live.insert(address)
            live.insert(document.origin.absoluteString)
            for site in document.sites { live.insert(site.origin(or: document.origin).absoluteString) }
        }
        for grant in await DriveAccess.shared.grants() where !found.contains(grant.config) {
            // JAR sources' TV sign-ins have their own row below, while the subscription is still there.
            if live.contains(grant.config), grant.allowed.union(grant.denied).isSubset(of: [.ucTV, .quarkTV]) { continue }
            found.append(grant.config)
        }
        for case let config? in variables.map(\.config) + cookies.map(\.config) where !found.contains(config) { found.append(config) }
        var counts: [String: Int] = [:]
        for config in found { counts[config] = await DriveAccess.shared.entries(config: config).filter(\.sent).count }
        configs = found
        hasTVSignIn = QuarkTV.account(.uc) != nil || QuarkTV.account(.quark) != nil
        current = live
        sent = counts
        let listed = Set(found)
        configCenterSubs = store.subscriptions.compactMap { entry in
            guard let document = store.documents[entry.address],
                  SubscriptionAuthMode.mode(for: document.sites) == .configCenter,
                  !listed.contains(entry.address),
                  !listed.contains(document.origin.absoluteString) else { return nil }
            return (entry: entry, document: document)
        }
    }
}

/// One subscription's `ENV`: every value its sources get, and the sign-ins they don't, with their answers.
struct SubscriptionVariablesView: View {
    let config: String
    /// For a subscription of JAR sources, only the original-quality TV sign-ins apply; the rest of its sign-ins
    /// live in the source's own Config Center.
    var tvOnly = false
    @State private var entries: [SourceVariableEntry] = []
    @State private var cookies: [SourceCookie] = []

    var body: some View {
        SettingsPage(title: DriveAccess.title(config), symbol: "curlybraces") {
            SettingsGroup(title: L10n.text("Variables"),
                          footer: tvOnly
                          ? L10n.text("Lets this subscription's JAR sources play original quality with your UC TV or Quark TV sign-in. Other sign-ins stay in the source's own Config Center.")
                          : L10n.text("Sources from this subscription read these with ENV. Drive sign-ins go only where you allow them; a source asks the first time it reads one.")) {
                ForEach(entries) { entry in
                    switch entry.origin {
                    case .drive(let drive, let answer):
                        DriveAnswerRow(config: config, entry: entry, drive: drive, answer: answer) { Task { await reload() } }
                    case .custom(let variable):
                        SourceVariableLink(variable: variable, sent: entry.sent)
                    }
                }
                if !tvOnly { AddSourceVariableLink(config: config) }
            }
            if !tvOnly {
                SettingsGroup(title: L10n.text("Cookies"),
                              footer: L10n.text("Sources from this subscription send these with every request to the site and its subdomains, in place of a cookie of the same name.")) {
                    ForEach(SourceCookies.sites(in: cookies, config: config), id: \.self) { site in
                        SourceCookieSiteLink(site: site, config: config, cookies: cookies)
                    }
                    AddSourceCookiesLink(config: config)
                }
            }
        }
        .task { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: SourceVariables.changed).receive(on: RunLoop.main)) { _ in Task { await reload() } }
        .onReceive(NotificationCenter.default.publisher(for: SourceCookies.changed).receive(on: RunLoop.main)) { _ in Task { await reload() } }
        .onReceive(NotificationCenter.default.publisher(for: QuarkTV.tokensChanged).receive(on: RunLoop.main)) { _ in Task { await reload() } }
    }

    private func reload() async {
        let all = await DriveAccess.shared.entries(config: config)
        entries = tvOnly ? all.filter { $0.key == "uc_tv_token" || $0.key == "quark_tv_token" } : all
        cookies = (try? SourceCookies.load()) ?? []
    }
}

/// A drive sign-in in a subscription's `ENV`, with the subscription's answer for that drive.
private struct DriveAnswerRow: View {
    let config: String
    let entry: SourceVariableEntry
    let drive: DriveKind
    let answer: DriveAnswer
    let changed: () -> Void

    var body: some View {
        #if os(tvOS)
        // A press steps to the next answer, as the other Apple TV choice rows do.
        Button { set(next) } label: {
            TVSettingsRowLabel(title: entry.key, detail: detail, value: Self.title(answer))
        }
        .glassRow()
        .accessibilityIdentifier("sourceVariables.drive.\(entry.key)")
        #else
        SettingsRow(symbol: "externaldrive.fill", tint: entry.sent ? .green : .gray, title: entry.key, subtitle: detail) {
            Picker(L10n.text("Drive Access"), selection: Binding(get: { answer }, set: { set($0) })) {
                ForEach(DriveAnswer.allCases, id: \.self) { Text(Self.title($0)).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("sourceVariables.drive.\(entry.key)")
        }
        #endif
    }

    /// "Quark sign-in · __pus=abcd…", or why it isn't sent.
    private var detail: String {
        let from = drive == .yingxia ? drive.name : L10n.text("%@ sign-in", drive.name)
        if entry.sent { return from + " · " + SourceVariables.masked(entry.value) }
        if answer == .allowed { return from + " · " + L10n.text("Replaced by your own value") }
        return from + " · " + L10n.text("Not sent")
    }

    private var next: DriveAnswer {
        let all = DriveAnswer.allCases
        return all[(all.firstIndex(of: answer).map { $0 + 1 } ?? 0) % all.count]
    }

    private func set(_ answer: DriveAnswer) {
        Task {
            await DriveAccess.shared.set(config: config, drive: drive, to: answer)
            changed()
        }
    }

    static func title(_ answer: DriveAnswer) -> String {
        switch answer {
        case .allowed: L10n.text("Allow")
        case .denied: L10n.text("Don't Allow")
        case .asks: L10n.text("Ask First")
        }
    }
}

/// One of the viewer's own values; opens it to edit.
private struct SourceVariableLink: View {
    let variable: SourceVariable
    var sent = true
    /// Off under All Subscriptions, where every row is for all of them.
    var showsScope = true

    var body: some View {
        RouteLink { SourceVariableEditor(original: variable, config: variable.config) } label: {
            SourceVariableRowLabel(symbol: "key.fill", tint: sent ? .orange : .gray, title: variable.key, subtitle: detail)
        }
        .sourceVariableRow()
        .accessibilityIdentifier("sourceVariables.custom.\(variable.key)")
    }

    private var detail: String {
        let scope = variable.config == nil ? L10n.text("All Subscriptions") : L10n.text("This Subscription")
        guard sent else { return scope + " · " + L10n.text("Replaced by this subscription's value") }
        return showsScope ? scope + " · " + SourceVariables.masked(variable.value) : SourceVariables.masked(variable.value)
    }
}

private struct AddSourceVariableLink: View {
    let config: String?
    var body: some View {
        RouteLink { SourceVariableEditor(original: nil, config: config) } label: {
            SourceVariableRowLabel(symbol: "plus", tint: Brand.accent, title: L10n.text("Add Variable"))
        }
        .sourceVariableRow()
        .accessibilityIdentifier(config == nil ? "sourceVariables.addShared" : "sourceVariables.add")
    }
}

private struct SourceVariableRowLabel: View {
    let symbol: String
    let tint: Color
    let title: String
    var subtitle: String? = nil
    var body: some View {
        #if os(tvOS)
        TVSettingsRowLabel(title: title, detail: subtitle, chevron: true)
        #else
        FormLabel(symbol: symbol, tint: tint, title: title, subtitle: subtitle)
        #endif
    }
}

private extension View {
    @ViewBuilder func sourceVariableRow() -> some View {
        #if os(tvOS)
        glassRow()
        #else
        self
        #endif
    }
}

/// Adds or edits one of the viewer's own values. A page, not a sheet: a sheet on a pushed page hangs tvOS 27.
struct SourceVariableEditor: View {
    let original: SourceVariable?
    /// The subscription it is for; nil for every subscription.
    let config: String?
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var value = ""
    @State private var error: String?

    var body: some View {
        SettingsPage(title: original?.key ?? L10n.text("Add Variable"), symbol: "curlybraces") {
            SettingsGroup(title: L10n.text("Name"),
                          footer: L10n.text("Sources ask ENV for it by this name, for example quark_cookie or bili_cookie. A drive's name replaces that drive's sign-in.")) {
                SourceVariableField(title: L10n.text("Name"), text: $key, identifier: "sourceVariables.key")
            }
            SettingsGroup(title: L10n.text("Value"), footer: config.map { L10n.text("For %@ only.", DriveAccess.title($0)) }
                          ?? L10n.text("For every subscription.")) {
                SourceVariableField(title: L10n.text("Value"), text: $value, identifier: "sourceVariables.value", long: true)
            }
            SettingsGroup(footer: error) {
                #if os(tvOS)
                TVSettingsAction(title: L10n.text("Save"), action: save).disabled(!canSave)
                if original != nil { TVSettingsAction(title: L10n.text("Delete"), destructive: true, action: delete) }
                #else
                Button(L10n.text("Save"), action: save).disabled(!canSave).accessibilityIdentifier("sourceVariables.save")
                if original != nil {
                    Button(L10n.text("Delete"), role: .destructive, action: delete).accessibilityIdentifier("sourceVariables.delete")
                }
                #endif
            }
        }
        .onAppear {
            key = original?.key ?? ""
            value = original?.value ?? ""
        }
    }

    private var savedValue: String {
        // Renaming an existing variable should not silently reinterpret an unchanged credential.
        if let original, value == original.value { return value }
        return SourceVariables.cleanValue(value, forKey: key.trimmingCharacters(in: .whitespaces))
    }

    private var canSave: Bool {
        !key.trimmingCharacters(in: .whitespaces).isEmpty && !savedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func save() {
        let key = key.trimmingCharacters(in: .whitespaces)
        let value = savedValue
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard SourceVariables.isValidKey(key) else {
            error = L10n.text("A name can use letters, digits, _, - and ., up to 64 of them.")
            return
        }
        guard !DriveAccess.isAccountKey(key) else {
            error = L10n.text("%@ comes from your Yingxia account and can't be set here.", key)
            return
        }
        do {
            var all = try SourceVariables.load()
            if all.contains(where: { $0.key == key && $0.config == config && $0.id != original?.id }) {
                error = L10n.text("%@ already has a value here.", key)
                return
            }
            if let original, let index = all.firstIndex(where: { $0.id == original.id }) {
                all[index].key = key
                all[index].value = value
            } else {
                all.append(SourceVariable(key: key, value: value, config: config))
            }
            try SourceVariables.save(all)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func delete() {
        do {
            try SourceVariables.save(try SourceVariables.load().filter { $0.id != original?.id })
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// A text field of the Source Variables editors: no autocorrection or capitals, several lines for a value.
private struct SourceVariableField: View {
    let title: String
    @Binding var text: String
    let identifier: String
    var long = false

    var body: some View {
        Group {
            if long { TextField(title, text: $text, axis: .vertical).lineLimit(3...8) }
            else { TextField(title, text: $text) }
        }
        .autocorrectionDisabled()
        #if os(iOS) || os(tvOS)
        .textInputAutocapitalization(.never)
        #endif
        #if os(tvOS)
        .padding(.horizontal, 12)
        #endif
        .accessibilityIdentifier(identifier)
    }
}

/// A site the viewer gave cookies for, with their names; opens them.
private struct SourceCookieSiteLink: View {
    let site: String
    let config: String?
    let cookies: [SourceCookie]

    var body: some View {
        RouteLink { SourceCookieSiteView(site: site, config: config) } label: {
            SourceVariableRowLabel(symbol: "globe", tint: .teal, title: site, subtitle: names)
        }
        .sourceVariableRow()
        .accessibilityIdentifier("sourceCookies.site.\(site)")
    }

    /// "SESSDATA, bili_jct, buvid3…": names only, never a value.
    private var names: String {
        let names = cookies.filter { $0.config == config && $0.domain == site }.map(\.name).sorted()
        return names.prefix(4).joined(separator: ", ") + (names.count > 4 ? "…" : "")
    }
}

private struct AddSourceCookiesLink: View {
    let config: String?
    var site: String? = nil

    var body: some View {
        RouteLink { SourceCookiesEditor(config: config, site: site, original: nil) } label: {
            SourceVariableRowLabel(symbol: "plus", tint: Brand.accent, title: L10n.text("Add Cookies"))
        }
        .sourceVariableRow()
        .accessibilityIdentifier(config == nil ? "sourceCookies.addShared" : "sourceCookies.add")
    }
}

/// One site's cookies, for every subscription or for one: each opens to edit, and more can be pasted.
struct SourceCookieSiteView: View {
    let site: String
    let config: String?
    @Environment(\.dismiss) private var dismiss
    @State private var cookies: [SourceCookie] = []
    @State private var error: String?

    var body: some View {
        SettingsPage(title: site, symbol: "globe") {
            SettingsGroup(title: L10n.text("Cookies"), footer: config.map { L10n.text("For %@ only.", DriveAccess.title($0)) }
                          ?? L10n.text("For every subscription.")) {
                ForEach(cookies) { cookie in
                    RouteLink { SourceCookiesEditor(config: config, site: site, original: cookie) } label: {
                        SourceVariableRowLabel(symbol: "key.fill", tint: .orange, title: cookie.name, subtitle: SourceVariables.masked(cookie.value))
                    }
                    .sourceVariableRow()
                    .accessibilityIdentifier("sourceCookies.cookie.\(cookie.name)")
                }
                AddSourceCookiesLink(config: config, site: site)
            }
            SettingsGroup(footer: error) {
                #if os(tvOS)
                TVSettingsAction(title: L10n.text("Delete All Cookies"), destructive: true, action: deleteAll)
                #else
                Button(L10n.text("Delete All Cookies"), role: .destructive, action: deleteAll).accessibilityIdentifier("sourceCookies.deleteAll")
                #endif
            }
        }
        .task { reload() }
        .onReceive(NotificationCenter.default.publisher(for: SourceCookies.changed).receive(on: RunLoop.main)) { _ in reload() }
    }

    private func reload() {
        do {
            cookies = try SourceCookies.load().filter { $0.config == config && $0.domain == site }.sorted { $0.name < $1.name }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func deleteAll() {
        do {
            try SourceCookies.save(try SourceCookies.load().filter { !($0.config == config && $0.domain == site) })
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Pastes one or many cookies, or edits one. What is pasted is merged into the saved cookies: one of the same site and
/// name takes the new value, and the others stay. A page, not a sheet: a sheet on a pushed page hangs tvOS 27.
struct SourceCookiesEditor: View {
    /// The subscription they are for; nil for every subscription.
    let config: String?
    /// The site to start with; a pasted line or export can name its own.
    let site: String?
    /// The cookie being edited, which a save replaces; nil to add.
    let original: SourceCookie?
    @Environment(\.dismiss) private var dismiss
    @State private var domain = ""
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        SettingsPage(title: original?.name ?? L10n.text("Add Cookies"), symbol: "globe") {
            SettingsGroup(title: L10n.text("Site"),
                          footer: L10n.text("An address or domain, for example haijiao.com. Its subdomains get the cookies too. A pasted line can start with its own site: example.com a=1; b=2")) {
                SourceVariableField(title: L10n.text("Site"), text: $domain, identifier: "sourceCookies.domain")
            }
            SettingsGroup(title: L10n.text("Cookies"),
                          footer: L10n.text("Paste one or many: name=value pairs split by ; or new lines, a Cookie header, a cookies.txt file or a browser extension's JSON export. A saved cookie with the same name takes the new value, and the others stay.")) {
                SourceVariableField(title: L10n.text("Cookies"), text: $text, identifier: "sourceCookies.text", long: true)
            }
            SettingsGroup(footer: error ?? config.map { L10n.text("For %@ only.", DriveAccess.title($0)) } ?? L10n.text("For every subscription.")) {
                #if os(tvOS)
                TVSettingsAction(title: L10n.text("Save"), action: save).disabled(!canSave)
                if original != nil { TVSettingsAction(title: L10n.text("Delete"), destructive: true, action: delete) }
                #else
                Button(L10n.text("Save"), action: save).disabled(!canSave).accessibilityIdentifier("sourceCookies.save")
                if original != nil {
                    Button(L10n.text("Delete"), role: .destructive, action: delete).accessibilityIdentifier("sourceCookies.delete")
                }
                #endif
            }
        }
        .onAppear {
            domain = site ?? ""
            text = original.map { "\($0.name)=\($0.value)" } ?? ""
        }
    }

    private var canSave: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func save() {
        do {
            let pasted = try SourceCookies.parse(text, site: domain)
            var all = try SourceCookies.load()
            if let original { all.removeAll { $0.id == original.id } }
            try SourceCookies.save(SourceCookies.merge(pasted, into: all, config: config))
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func delete() {
        do {
            try SourceCookies.save(try SourceCookies.load().filter { $0.id != original?.id })
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
