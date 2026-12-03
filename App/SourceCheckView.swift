import SwiftUI
import TVCore

extension Store {
    /// Check Sources (#3626): every listed source's home page, asked once; or only `only`, as the phone list's Check
    /// All does for its group (#3892). Both are this one check, so the page below lists what either found. Cloud Files
    /// drives are the viewer's own accounts, not sources that die, so they are left out.
    func checkSources(_ only: [Site]? = nil) {
        guard let config = subscription else { return }
        let sites = (only ?? orderedSites(config)).filter { !$0.isCloudFiles }
        let origin = config.origin, jarURL = config.spiderURL
        sourceCheck.start(sites) { site in
            let client = CatalogClient(site: site, origin: origin, jarURL: jarURL)
            let timeout = SourceCheck.timeout
            let outcome = await SourceCheck.probe(timeout: .seconds(timeout)) { try await client.check() }
            // The request itself records answers and errors; one cut off at the deadline is recorded here.
            if outcome == .timedOut {
                await SourceHealth.shared.record(site, origin: origin, seconds: Double(timeout), error: URLError(.timedOut))
            }
            return outcome
        }
    }

    /// The Manage row's value: the check under way, or what the latest found.
    var sourceCheckSummary: String {
        let check = sourceCheck
        if check.running { return L10n.text("Checking %lld of %lld", check.done, check.total) }
        guard check.finishedAt != nil else { return L10n.text("Find sources that stopped working") }
        let failing = check.failing.count
        return failing == 0 ? L10n.text("All responding") : L10n.text("%lld not responding", failing)
    }
}

/// Sources › Manage › Check Sources (#3626): asks every source for its home page, a few at a time, then lists the ones
/// that failed or didn't answer in time. Hiding them is the viewer's choice, one at a time or all at once; a hidden
/// source is listed again at the end of the Sources page and comes back from there (the owner's rule: nothing is
/// hidden automatically).
struct SourceCheckView: View {
    @Environment(Store.self) private var store
    @State private var confirmsHiding = false

    var body: some View {
        let check = store.sourceCheck
        let failing = check.failing
        let shown = failing.filter { !isHidden($0) }
        page(check: check, failing: failing, shown: shown)
            .confirmationDialog(L10n.text("Hide %lld Sources?", shown.count), isPresented: $confirmsHiding, titleVisibility: .visible) {
                Button(L10n.text("Hide These")) { setHidden(shown, true) }
                Button(L10n.text("Cancel"), role: .cancel) {}
            } message: {
                Text(L10n.text("They stay listed under Hidden Sources at the end of the Sources page, where they can be shown again."))
            }
            // Opening the page the first time starts a check, once the sources have loaded; coming back shows the latest one.
            .task(id: store.subscription == nil) {
                if store.subscription != nil, !check.running, check.finishedAt == nil { store.checkSources() }
            }
    }

    @ViewBuilder
    private func page(check: SourceCheck, failing: [Site], shown: [Site]) -> some View {
        #if os(tvOS)
        TVSettingsSubpage(symbol: "checkmark.circle", title: L10n.text("Check Sources")) {
            TVSettingsSection(footer: Self.note) {
                TVSettingsRowLabel(title: status(check), value: counts(check), busy: check.running)
                TVSettingsAction(title: L10n.text(check.running ? "Stop" : check.finishedAt == nil ? "Check Now" : "Check Again"), action: toggle)
                    .accessibilityIdentifier("sourceCheck.run")
            }
            if !failing.isEmpty {
                TVSettingsSection(title: L10n.text("Not Responding")) {
                    TVSettingsAction(title: L10n.text("Hide These"), value: "\(shown.count)") { confirmsHiding = true }
                        .disabled(shown.isEmpty)
                        .accessibilityIdentifier("sourceCheck.hideAll")
                    ForEach(failing) { site in
                        Button { setHidden([site], !isHidden(site)) } label: {
                            TVSettingsRowLabel(title: site.name, detail: reason(site), value: L10n.text(isHidden(site) ? "Hidden" : "Hide"))
                        }
                        .glassRow()
                    }
                }
            }
            if !check.responding.isEmpty {
                TVSettingsSection(title: L10n.text("Response Times")) {
                    ForEach(check.responding) { response in
                        TVSettingsRowLabel(title: response.site.name, value: responseTime(response.seconds))
                    }
                }
            }
        }
        #else
        Form { Group {
            Section {
                SourceCheckProgress(title: status(check), counts: counts(check), done: check.done, total: check.total, running: check.running)
                SettingsActionRow(symbol: check.running ? "stop.circle" : "arrow.clockwise", title: L10n.text(check.running ? "Stop" : check.finishedAt == nil ? "Check Now" : "Check Again"),
                                  action: toggle)
                    .accessibilityIdentifier("sourceCheck.run")
            } footer: { Text(Self.note) }
            if !failing.isEmpty {
                Section {
                    SettingsActionRow(symbol: "eye.slash", tint: Brand.rose, title: L10n.text("Hide These (%lld)", shown.count)) { confirmsHiding = true }
                        .disabled(shown.isEmpty)
                        .accessibilityIdentifier("sourceCheck.hideAll")
                    ForEach(failing) { site in row(site) }
                } header: { Text(L10n.text("Not Responding")) }
            }
            if !check.responding.isEmpty {
                Section {
                    ForEach(check.responding) { response in
                        HStack(spacing: 12) {
                            Text(response.site.name).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(responseTime(response.seconds)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                } header: { Text(L10n.text("Response Times")) }
            }
        }.settingsRows() }
        .settingsForm(L10n.text("Check Sources"))
        #endif
    }

    #if !os(tvOS)
    private func row(_ site: Site) -> some View {
        let hidden = isHidden(site)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(site.name).lineLimit(1).foregroundStyle(hidden ? .secondary : .primary)
                Text(reason(site)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            Button(L10n.text(hidden ? "Unhide" : "Hide")) { setHidden([site], !hidden) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("sourceCheck.hide." + site.key)
        }
    }
    #endif

    private static var note: String {
        L10n.text("Each source is asked for its home page, %lld at a time. Sources that fail or don't answer in time are listed here; nothing is hidden unless you choose to.", SourceCheck.width)
    }

    private func status(_ check: SourceCheck) -> String {
        if check.running { return L10n.text("Checking %lld of %lld", check.done, check.total) }
        guard let date = check.finishedAt else { return L10n.text("Not checked yet") }
        return L10n.text("Last checked %@", date.formatted(date: .omitted, time: .shortened))
    }

    private func counts(_ check: SourceCheck) -> String {
        let failing = check.failing.count
        let working = check.outcomes.values.filter { if case .working = $0 { true } else { false } }.count
        return L10n.text("%lld responding", working) + " · " + L10n.text("%lld not responding", failing)
    }

    /// How long a responding source took, as the check measured it (#4105).
    private func responseTime(_ seconds: Double) -> String {
        L10n.text("%@ seconds", String(format: "%.1f", seconds))
    }

    /// Why a source is listed, and which subscription it came from.
    private func reason(_ site: Site) -> String {
        let why: String = switch store.sourceCheck.outcome(site) {
        case .timedOut: L10n.text("No answer in %lld seconds", SourceCheck.timeout)
        case .failed(let message): message
        default: ""
        }
        guard let entry = store.subscriptionEntry(of: site) else { return why }
        return entry.title + " · " + why
    }

    private func toggle() {
        if store.sourceCheck.running { store.sourceCheck.stop() } else { store.checkSources() }
    }

    private func isHidden(_ site: Site) -> Bool {
        store.subscription.map { store.hiddenSources.contains(site, origin: $0.origin) } ?? false
    }

    private func setHidden(_ sites: [Site], _ hidden: Bool) {
        guard let config = store.subscription else { return }
        withAnimation(.smooth) { store.hiddenSources.setHidden(sites, origin: config.origin, hidden: hidden) }
    }
}

#if !os(tvOS)
/// The check's progress: where it is, a bar, and how many answered.
private struct SourceCheckProgress: View {
    let title: String
    let counts: String
    let done: Int
    let total: Int
    let running: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            if running || total > 0 {
                ProgressView(value: Double(done), total: Double(max(total, 1)))
            }
            if done > 0 { Text(counts).font(.footnote).foregroundStyle(.secondary).monospacedDigit() }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
#endif
