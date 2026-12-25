import SwiftUI
import TVCore

extension NovelSourceCheck {
    /// The Book Sources row's value: the check under way, or what the latest found.
    func summary(_ sources: [NovelSource]) -> String {
        if running { return L10n.text("Checking %lld of %lld", done, total) }
        guard finishedAt != nil else { return L10n.text("Find sources that stopped working") }
        let failing = failing(in: sources).count
        return failing == 0 ? L10n.text("All responding") : L10n.text("%lld not responding", failing)
    }
}

/// Book Sources › Check Book Sources (#8840), as Check Sources is for video: asks every source, then lists the ones
/// that failed or didn't answer in time. Turning them off is the viewer's choice; none is deleted, since a source may
/// come back.
struct NovelSourceCheckView: View {
    @State private var store = NovelStore.shared
    @State private var check = NovelSourceCheck.shared
    @State private var confirmsTurningOff = false

    var body: some View {
        let failing = check.failing(in: store.sources)
        let on = failing.filter { store.enabledKeys.contains($0.key) }
        page(failing: failing, on: on)
            .confirmationDialog(L10n.text("Turn Off %lld Book Sources?", on.count), isPresented: $confirmsTurningOff, titleVisibility: .visible) {
                Button(L10n.text("Turn Off")) { store.setEnabled(false, on.map(\.key)) }
                Button(L10n.text("Cancel"), role: .cancel) {}
            } message: {
                Text(L10n.text("They stay in their lists, where they can be turned on again."))
            }
    }

    @ViewBuilder private func page(failing: [NovelSource], on: [NovelSource]) -> some View {
        #if os(tvOS)
        TVSettingsListPage(symbol: "checklist", title: L10n.text("Check Book Sources"), subtitle: Self.note) {
            SettingsGroup {
                TVSettingsRowLabel(title: status, value: counts(failing.count), busy: check.running)
                TVSettingsAction(title: runTitle, action: toggle)
                    .accessibilityIdentifier("novelSourceCheck.run")
            }
            if !failing.isEmpty {
                SettingsGroup(title: L10n.text("Not Responding")) {
                    TVSettingsAction(title: L10n.text("Turn Off These (%lld)", on.count)) { confirmsTurningOff = true }
                        .disabled(check.running || on.isEmpty)
                    TVSettingsColumns {
                        ForEach(failing) { source in
                            let enabled = store.enabledKeys.contains(source.key)
                            Button { store.setEnabled(!enabled, [source.key]) } label: {
                                TVSettingsRowLabel(title: source.name, detail: reason(source), value: L10n.text(enabled ? "On" : "Off"))
                            }
                            .glassRow()
                        }
                    }
                }
            }
        }
        #else
        List {
            Section {
                SourceCheckProgress(title: status, counts: counts(failing.count), done: check.done, total: check.total, running: check.running)
                SettingsActionRow(symbol: check.running ? "stop.circle" : "arrow.clockwise", title: runTitle, action: toggle)
                    .accessibilityIdentifier("novelSourceCheck.run")
            } footer: { Text(Self.note) }
            if !failing.isEmpty {
                Section {
                    SettingsActionRow(symbol: "xmark.circle", tint: .gray, title: L10n.text("Turn Off These (%lld)", on.count)) { confirmsTurningOff = true }
                        .disabled(check.running || on.isEmpty)
                        .accessibilityIdentifier("novelSourceCheck.turnOff")
                    ForEach(failing) { source in
                        Toggle(isOn: Binding(get: { store.enabledKeys.contains(source.key) }, set: { store.setEnabled($0, [source.key]) })) {
                            FormLabel(symbol: "text.book.closed", tint: .green, title: source.name, subtitle: reason(source))
                                .lineLimit(2)
                        }
                        .settingsSwitch()
                    }
                } header: { Text(L10n.text("Not Responding")) }
            }
        }
        .screenTitle(L10n.text("Check Book Sources"))
        #endif
    }

    private static var note: String {
        L10n.text("Each source is asked for one search, %lld at a time. Sources that fail or don't answer in time are listed here; nothing is turned off unless you choose to.", NovelSourceCheck.width)
    }
    private var status: String {
        if check.running { return L10n.text("Checking %lld of %lld", check.done, check.total) }
        guard let date = check.finishedAt else { return L10n.text("Not checked yet") }
        return L10n.text("Last checked %@", date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: L10n.locale)))
    }
    private func counts(_ failing: Int) -> String {
        L10n.text("%lld responding", check.working(in: store.sources)) + " · " + L10n.text("%lld not responding", failing)
    }
    private var runTitle: String { L10n.text(check.running ? "Stop" : check.finishedAt == nil ? "Check Now" : "Check Again") }
    private func toggle() { if check.running { check.stop() } else { check.start(store.sources) } }
    private func reason(_ source: NovelSource) -> String {
        switch check.outcome(source) {
        case .timedOut: L10n.text("No answer in %lld seconds", NovelSourceCheck.deadline)
        case .failed(let message): message
        default: ""
        }
    }
}
