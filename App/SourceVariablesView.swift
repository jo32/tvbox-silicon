import SwiftUI
import TVCore

/// What Python and JavaScript sources get through `ENV` (drpy-node's), for each subscription: the drive sign-ins it was
/// allowed (`DriveAccess`) and the viewer's own values (`SourceVariables`), a site's cookie say, for every subscription
/// or for one. Opened from the Sources tab's Manage section.
struct SourceVariablesView: View {
    @Environment(Store.self) private var store
    @State private var variables: [SourceVariable] = []
    @State private var configs: [String] = []
    @State private var sent: [String: Int] = [:]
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
            SettingsGroup(title: L10n.text("Subscriptions"),
                          footer: configs.isEmpty ? L10n.text("No subscription has Python or JavaScript sources.") : nil) {
                ForEach(configs, id: \.self) { config in
                    RouteLink { SubscriptionVariablesView(config: config) } label: {
                        SourceVariableRowLabel(symbol: "list.bullet.rectangle.fill", tint: .indigo, title: DriveAccess.title(config),
                                               subtitle: L10n.text("%lld sent to sources", sent[config] ?? 0))
                    }
                    .sourceVariableRow()
                    .accessibilityIdentifier("sourceVariables.subscription")
                }
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Brand.rose) }
        }
        .task { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: SourceVariables.changed).receive(on: RunLoop.main)) { _ in Task { await reload() } }
        .onReceive(NotificationCenter.default.publisher(for: DriveAccess.changed).receive(on: RunLoop.main)) { _ in Task { await reload() } }
    }

    /// The subscriptions whose sources read `ENV` now, and any the viewer answered for or gave values to before.
    private func reload() async {
        do { variables = try SourceVariables.load(); error = nil } catch { self.error = error.localizedDescription }
        var found: [String] = []
        if let subscription = store.subscription {
            for site in subscription.sites where DriveAccess.applies(to: site) {
                let config = site.origin(or: subscription.origin).absoluteString
                if !found.contains(config) { found.append(config) }
            }
        }
        for grant in await DriveAccess.shared.grants() where !found.contains(grant.config) { found.append(grant.config) }
        for case let config? in variables.map(\.config) where !found.contains(config) { found.append(config) }
        var counts: [String: Int] = [:]
        for config in found { counts[config] = await DriveAccess.shared.entries(config: config).filter(\.sent).count }
        configs = found
        sent = counts
    }
}

/// One subscription's `ENV`: every value its sources get, and the sign-ins they don't, with their answers.
struct SubscriptionVariablesView: View {
    let config: String
    @State private var entries: [SourceVariableEntry] = []

    var body: some View {
        SettingsPage(title: DriveAccess.title(config), symbol: "curlybraces") {
            SettingsGroup(title: L10n.text("Variables"),
                          footer: L10n.text("Sources from this subscription read these with ENV. Drive sign-ins go only where you allow them; a source asks the first time it reads one.")) {
                ForEach(entries) { entry in
                    switch entry.origin {
                    case .drive(let drive, let answer):
                        DriveAnswerRow(config: config, entry: entry, drive: drive, answer: answer) { Task { await reload() } }
                    case .custom(let variable):
                        SourceVariableLink(variable: variable, sent: entry.sent)
                    }
                }
                AddSourceVariableLink(config: config)
            }
        }
        .task { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: SourceVariables.changed).receive(on: RunLoop.main)) { _ in Task { await reload() } }
    }

    private func reload() async {
        entries = await DriveAccess.shared.entries(config: config)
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
        let from = L10n.text("%@ sign-in", drive.name)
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
                field(L10n.text("Name"), text: $key, identifier: "sourceVariables.key")
            }
            SettingsGroup(title: L10n.text("Value"), footer: config.map { L10n.text("For %@ only.", DriveAccess.title($0)) }
                          ?? L10n.text("For every subscription.")) {
                field(L10n.text("Value"), text: $value, identifier: "sourceVariables.value", long: true)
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

    @ViewBuilder private func field(_ title: String, text: Binding<String>, identifier: String, long: Bool = false) -> some View {
        Group {
            if long { TextField(title, text: text, axis: .vertical).lineLimit(3...8) }
            else { TextField(title, text: text) }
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

    private var canSave: Bool {
        !key.trimmingCharacters(in: .whitespaces).isEmpty && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func save() {
        let key = key.trimmingCharacters(in: .whitespaces)
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SourceVariables.isValidKey(key) else {
            error = L10n.text("A name can use letters, digits, _, - and ., up to 64 of them.")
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
