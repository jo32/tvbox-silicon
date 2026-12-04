import SwiftUI
import TVCore

extension Store {
    /// Check Sources (#3626): every listed source's home page, asked once; or only `only`, as the phone list's Check
    /// All does for its group (#3892). Both are this one check, so the page below lists what either found. Cloud Files
    /// drives are the viewer's own accounts, not sources that die, so they are left out.
    func checkSources(_ only: [Site]? = nil) {
        guard let config = subscription else { return }
        let sites = (only ?? orderedSites(config)).filter { !$0.isCloudFiles }
        sourceCheck.start(sites, probe: Self.sourceProbe(config))
    }

    /// Check These Again (#4418): asks only the sources the check listed as not responding, hidden ones too, since
    /// many are only briefly down. The others keep their answers; a source that answers now moves to Response Times.
    func recheckFailingSources() {
        guard let config = subscription else { return }
        sourceCheck.recheck(sourceCheck.failing, probe: Self.sourceProbe(config))
    }

    /// One source's home page against the check's deadline.
    private static func sourceProbe(_ config: Subscription) -> @Sendable (Site) async -> SourceCheck.Outcome {
        let origin = config.origin, jarURL = config.spiderURL
        return { site in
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
            #if DEBUG
            // `-qaRecheckSources <seconds>`: once the first check is done, Check These Again that many seconds later (#4418).
            .task(id: check.finishedAt == nil) {
                let wait = UserDefaults.standard.integer(forKey: "qaRecheckSources")
                guard wait > 0, check.finishedAt != nil, !check.rechecking else { return }
                try? await Task.sleep(for: .seconds(wait))
                store.recheckFailingSources()
            }
            #endif
    }

    @ViewBuilder
    private func page(check: SourceCheck, failing: [Site], shown: [Site]) -> some View {
        let againRunning = check.running && check.rechecking
        #if os(tvOS)
        TVSettingsSubpage(symbol: "checkmark.circle", title: L10n.text("Check Sources")) {
            TVSettingsSection(footer: Self.note) {
                // Rows that can't be focused take the focusable rows' inset, so every title lines up.
                TVSettingsRowLabel(title: status(check), value: counts(check), busy: check.running)
                    .padding(.horizontal, 28)
                if let summary = recheckSummary(check) {
                    Text(summary).font(.system(size: 24, weight: .medium)).foregroundStyle(.secondary)
                        .lineLimit(2).padding(.horizontal, 28).padding(.bottom, 6)
                }
                TVSettingsAction(title: runTitle(check), action: toggle)
                    .accessibilityIdentifier("sourceCheck.run")
            }
            if !failing.isEmpty {
                TVSettingsSection(title: L10n.text("Not Responding")) {
                    TVSettingsAction(title: L10n.text(againRunning ? "Checking…" : "Check These Again"), value: "\(failing.count)",
                                     busy: againRunning) { store.recheckFailingSources() }
                        .disabled(check.running)
                        .accessibilityIdentifier("sourceCheck.recheck")
                    TVSettingsAction(title: L10n.text("Hide These"), value: "\(shown.count)") { confirmsHiding = true }
                        .disabled(check.running || shown.isEmpty)
                        .accessibilityIdentifier("sourceCheck.hideAll")
                    ForEach(failing) { site in
                        let asking = check.isAsking(site)
                        Button { setHidden([site], !isHidden(site)) } label: {
                            TVSettingsRowLabel(title: site.name, detail: asking ? L10n.text("Checking…") : reason(site),
                                               value: asking ? nil : L10n.text(isHidden(site) ? "Hidden" : "Hide"), busy: asking)
                        }
                        .glassRow()
                        .disabled(asking)
                    }
                }
            }
            if !check.responding.isEmpty {
                TVSettingsSection(title: L10n.text("Response Times")) {
                    ForEach(check.responding) { response in
                        if isHidden(response.site) {
                            // Hidden, yet answering again: it can come back from here.
                            Button { setHidden([response.site], false) } label: {
                                TVSettingsRowLabel(title: response.site.name,
                                                   detail: responseTime(response.seconds) + " · " + L10n.text("Hidden"),
                                                   value: L10n.text("Unhide"))
                            }
                            .glassRow()
                        } else {
                            TVSettingsRowLabel(title: response.site.name, value: responseTime(response.seconds))
                                .padding(.horizontal, 28)
                        }
                    }
                }
            }
        }
        #else
        Form { Group {
            Section {
                SourceCheckProgress(title: status(check), counts: counts(check), summary: recheckSummary(check),
                                    done: check.done, total: check.total, running: check.running)
                SettingsActionRow(symbol: check.running ? "stop.circle" : "arrow.clockwise", title: runTitle(check), action: toggle)
                    .accessibilityIdentifier("sourceCheck.run")
            } footer: { Text(Self.note) }
            if !failing.isEmpty {
                Section {
                    NotRespondingActions(checking: againRunning, busy: check.running, hideCount: shown.count,
                                         recheck: { store.recheckFailingSources() }, hide: { confirmsHiding = true })
                    ForEach(failing) { site in row(site, asking: check.isAsking(site)) }
                } header: { Text(L10n.text("Not Responding")) }
            }
            if !check.responding.isEmpty {
                Section {
                    ForEach(check.responding) { response in responseRow(response) }
                } header: { Text(L10n.text("Response Times")) }
            }
        }.settingsRows() }
        .settingsForm(L10n.text("Check Sources"))
        // A source that answers when asked again leaves the list for Response Times, smoothly.
        .animation(.smooth, value: failing.map(\.id))
        .animation(.smooth, value: check.waiting)
        #endif
    }

    #if !os(tvOS)
    /// A not-responding source: why, and Hide; while it's asked again a spinner stands where Hide was, so the row
    /// keeps its size.
    private func row(_ site: Site, asking: Bool) -> some View {
        let hidden = isHidden(site)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(site.name).lineLimit(1).foregroundStyle(hidden ? .secondary : .primary)
                Text(asking ? L10n.text("Checking…") : reason(site)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            ZStack {
                Button(L10n.text(hidden ? "Unhide" : "Hide")) { setHidden([site], !hidden) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .opacity(asking ? 0 : 1)
                    .disabled(asking)
                    .accessibilityIdentifier("sourceCheck.hide." + site.key)
                if asking { ProgressView().controlSize(.small) }
            }
        }
    }

    /// A source that answered, and how long it took. One that is hidden but answers again can be shown from here.
    private func responseRow(_ response: SourceCheck.Response) -> some View {
        let hidden = isHidden(response.site)
        return HStack(spacing: 12) {
            Text(response.site.name).lineLimit(1).foregroundStyle(hidden ? .secondary : .primary)
            Spacer(minLength: 8)
            Text(responseTime(response.seconds)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            if hidden {
                Button(L10n.text("Unhide")) { setHidden([response.site], false) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("sourceCheck.unhide." + response.site.key)
            }
        }
    }
    #endif

    private static var note: String {
        L10n.text("Each source is asked for its home page, %lld at a time. Sources that fail or don't answer in time are listed here; nothing is hidden unless you choose to.", SourceCheck.width)
    }

    private func status(_ check: SourceCheck) -> String {
        if check.running {
            return check.rechecking ? L10n.text("Checking again %lld of %lld", check.done, check.total)
                : L10n.text("Checking %lld of %lld", check.done, check.total)
        }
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

    /// The page's main button: it starts a check of every source, also after one ran, so it says so beside Check These
    /// Again.
    private func runTitle(_ check: SourceCheck) -> String {
        L10n.text(check.running ? "Stop" : check.finishedAt == nil ? "Check Now" : "Check All Again")
    }

    /// What asking the not-responding sources again found, once it finished.
    private func recheckSummary(_ check: SourceCheck) -> String? {
        guard !check.running, let found = check.rechecked else { return nil }
        return L10n.text("Checked again: %lld responding · %lld still not responding", found.responding, found.failing)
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
    /// What asking the not-responding sources again found.
    var summary: String? = nil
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
            if let summary {
                Text(summary)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .monospacedDigit()
                    .transition(.opacity)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
#endif

#if !os(tvOS)
/// Check These Again and Hide These, side by side as two equal buttons at the top of the not-responding list, or one
/// above the other when they don't fit (a narrow window, a long translation).
private struct NotRespondingActions: View {
    /// Asking them again right now.
    let checking: Bool
    /// Any check running: the list is changing, so neither action makes sense yet.
    let busy: Bool
    let hideCount: Int
    let recheck: () -> Void
    let hide: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { again; hideAll }
            VStack(spacing: 10) { again; hideAll }
        }
        .padding(.vertical, 6)
        // The line below runs from the row's edge, not from the buttons' titles.
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }

    private var again: some View {
        Button(action: recheck) {
            // Sized for the longer title either way, so the buttons don't jump between side by side and stacked when
            // "Checking…" takes its place.
            ZStack {
                HStack(spacing: 7) { Image(systemName: "arrow.clockwise"); Text(L10n.text("Check These Again")) }.hidden()
                HStack(spacing: 7) {
                    if checking { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                    Text(L10n.text(checking ? "Checking…" : "Check These Again"))
                }
            }
            .lineLimit(1)
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 22)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(.accentColor)
        .disabled(busy)
        .accessibilityIdentifier("sourceCheck.recheck")
    }

    private var hideAll: some View {
        Button(action: hide) {
            HStack(spacing: 7) {
                Image(systemName: "eye.slash")
                Text(L10n.text("Hide These (%lld)", hideCount)).lineLimit(1).monospacedDigit()
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 22)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(Brand.rose)
        .disabled(busy || hideCount == 0)
        .accessibilityIdentifier("sourceCheck.hideAll")
    }
}
#endif
