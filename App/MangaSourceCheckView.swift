import SwiftUI
import TVCore

extension MangaSourceCheck {
    /// The Comic Sources row's value: the check under way, or what the latest found.
    func summary(_ sources: [MangaInstalledSource]) -> String {
        if running { return L10n.text("Checking %lld of %lld", done, total) }
        guard finishedAt != nil else { return L10n.text("Find sources that stopped working") }
        let failing = failing(in: sources).count
        if failing > 0 { return L10n.text("%lld not responding", failing) }
        let unchecked = unchecked(in: sources).count
        return unchecked == 0 ? L10n.text("All responding") : L10n.text("%lld not checked", unchecked)
    }
}

/// Comic Sources › Check Comic Sources (#7182), as Check Book Sources is for book sources: asks every source,
/// then lists the ones that failed or didn't answer in time, and apart the ones asking for a sign-in that
/// hasn't been given. Hiding them is the viewer's choice; none is removed, since a source may come back.
struct MangaSourceCheckView: View {
    @State private var store = MangaStore.shared
    @State private var check = MangaSourceCheck.shared
    #if !os(tvOS)
    @State private var confirmsHiding = false
    @State private var hiding: [MangaInstalledSource] = []
    #endif

    var body: some View {
        let failing = check.failing(in: store.sources)
        let signIn = check.needingSignIn(in: store.sources)
        page(failing: failing, signIn: signIn)
            // Apple TV hides at once (a dialog on a pushed page can hang there); each row shows its source again.
            #if !os(tvOS)
            .confirmationDialog(L10n.text("Hide %lld Comic Sources?", hiding.count), isPresented: $confirmsHiding, titleVisibility: .visible) {
                Button(L10n.text("Hide")) { store.setHidden(true, hiding.map(\.key)) }
                Button(L10n.text("Cancel"), role: .cancel) {}
            } message: {
                Text(L10n.text("They stay installed, where they can be shown again."))
            }
            #endif
    }

    @ViewBuilder private func page(failing: [MangaInstalledSource], signIn: [MangaInstalledSource]) -> some View {
        #if os(tvOS)
        TVSettingsListPage(symbol: "checklist", title: L10n.text("Check Comic Sources"), subtitle: Self.note) {
            SettingsGroup {
                TVSettingsRowLabel(title: status, value: counts(failing.count), busy: check.running)
                TVSettingsAction(title: runTitle, action: toggle)
                    .accessibilityIdentifier("mangaSourceCheck.run")
            }
            if !failing.isEmpty {
                SettingsGroup(title: L10n.text("Not Responding")) {
                    TVSettingsAction(title: L10n.text("Check These Again")) { check.recheckFailing(in: store.sources) }
                        .disabled(check.running)
                        .accessibilityIdentifier("mangaSourceCheck.recheckFailing")
                    TVSettingsAction(title: L10n.text("Hide These (%lld)", shown(failing).count)) { confirm(failing) }
                        .disabled(check.running || shown(failing).isEmpty)
                    TVSettingsColumns {
                        ForEach(failing) { source in row(source, detail: reason(source)) }
                    }
                }
            }
            if !signIn.isEmpty {
                SettingsGroup(title: L10n.text("Needs Sign-In")) {
                    TVSettingsAction(title: L10n.text("Hide These (%lld)", shown(signIn).count)) { confirm(signIn) }
                        .disabled(check.running || shown(signIn).isEmpty)
                    TVSettingsColumns {
                        ForEach(signIn) { source in row(source, detail: L10n.text("Needs Sign-In")) }
                    }
                }
            }
            let others = hiddenElsewhere(failing + signIn)
            if !others.isEmpty {
                SettingsGroup(title: L10n.text("Hidden")) {
                    TVSettingsColumns { ForEach(others) { source in row(source, detail: "") } }
                }
            }
        }
        #else
        List {
            Section {
                SourceCheckProgress(title: status, counts: counts(failing.count), done: check.done, total: check.total, running: check.running)
                SettingsActionRow(symbol: check.running ? "stop.circle" : "arrow.clockwise", title: runTitle, action: toggle)
                    .accessibilityIdentifier("mangaSourceCheck.run")
            } footer: { Text(Self.note) }
            if !failing.isEmpty {
                Section {
                    SettingsActionRow(symbol: "arrow.clockwise", title: L10n.text("Check These Again")) { check.recheckFailing(in: store.sources) }
                        .disabled(check.running)
                        .accessibilityIdentifier("mangaSourceCheck.recheckFailing")
                    SettingsActionRow(symbol: "eye.slash", tint: .gray, title: L10n.text("Hide These (%lld)", shown(failing).count)) { confirm(failing) }
                        .disabled(check.running || shown(failing).isEmpty)
                        .accessibilityIdentifier("mangaSourceCheck.hideFailing")
                    ForEach(failing) { source in toggleRow(source, detail: reason(source)) }
                } header: { Text(L10n.text("Not Responding")) }
            }
            if !signIn.isEmpty {
                Section {
                    SettingsActionRow(symbol: "eye.slash", tint: .gray, title: L10n.text("Hide These (%lld)", shown(signIn).count)) { confirm(signIn) }
                        .disabled(check.running || shown(signIn).isEmpty)
                        .accessibilityIdentifier("mangaSourceCheck.hideSignIn")
                    ForEach(signIn) { source in toggleRow(source, detail: L10n.text("Needs Sign-In")) }
                } header: { Text(L10n.text("Needs Sign-In")) }
            }
            let others = hiddenElsewhere(failing + signIn)
            if !others.isEmpty {
                Section {
                    ForEach(others) { source in toggleRow(source, detail: "") }
                } header: { Text(L10n.text("Hidden")) }
            }
        }
        .screenTitle(L10n.text("Check Comic Sources"))
        #endif
    }

    private func shown(_ sources: [MangaInstalledSource]) -> [MangaInstalledSource] {
        sources.filter { !store.hiddenSourceKeys.contains($0.key) }
    }
    /// Hidden sources neither list above shows: one that answers again, or was never checked, could not be shown again.
    private func hiddenElsewhere(_ listed: [MangaInstalledSource]) -> [MangaInstalledSource] {
        let keys = Set(listed.map(\.key))
        return store.sources.filter { store.hiddenSourceKeys.contains($0.key) && !keys.contains($0.key) }
    }
    private func confirm(_ sources: [MangaInstalledSource]) {
        #if os(tvOS)
        store.setHidden(true, shown(sources).map(\.key))
        #else
        hiding = shown(sources)
        confirmsHiding = true
        #endif
    }
    #if os(tvOS)
    private func row(_ source: MangaInstalledSource, detail: String) -> some View {
        let hidden = store.hiddenSourceKeys.contains(source.key)
        return Button { store.setHidden(!hidden, [source.key]) } label: {
            TVSettingsRowLabel(title: source.name, detail: detail.isEmpty ? nil : detail, value: L10n.text(hidden ? "Hidden" : "Hide"))
        }
        .glassRow()
    }
    #else
    private func toggleRow(_ source: MangaInstalledSource, detail: String) -> some View {
        Toggle(isOn: Binding(get: { !store.hiddenSourceKeys.contains(source.key) },
                             set: { store.setHidden(!$0, [source.key]) })) {
            FormLabel(symbol: "books.vertical", tint: .purple, title: source.name, subtitle: detail)
                .lineLimit(2)
        }
        .settingsSwitch()
    }
    #endif

    private static var note: String {
        L10n.text("Each source is asked for one search, %lld at a time. Sources that fail or don't answer in time are listed here; nothing is hidden unless you choose to.", MangaSourceCheck.width)
    }
    private var status: String {
        if check.running { return L10n.text("Checking %lld of %lld", check.done, check.total) }
        guard let date = check.finishedAt else { return L10n.text("Not checked yet") }
        return L10n.text("Last checked %@", date.formatted(date: .abbreviated, time: .shortened))
    }
    private func counts(_ failing: Int) -> String {
        var text = L10n.text("%lld responding", check.working(in: store.sources)) + " · " + L10n.text("%lld not responding", failing)
        let unchecked = check.unchecked(in: store.sources).count
        if unchecked > 0 { text += " · " + L10n.text("%lld not checked", unchecked) }
        return text
    }
    private var runTitle: String { L10n.text(check.running ? "Stop" : check.finishedAt == nil ? "Check Now" : "Check Again") }
    private func toggle() { if check.running { check.stop() } else { check.start(store.sources) } }
    private func reason(_ source: MangaInstalledSource) -> String {
        switch check.outcome(source) {
        case .timedOut: L10n.text("No answer in %lld seconds", MangaSourceCheck.deadline)
        case .failed(let message): message
        default: ""
        }
    }
}
