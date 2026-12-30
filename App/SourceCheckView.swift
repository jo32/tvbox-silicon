import SwiftUI
import TVCore
#if os(iOS)
import UIKit
#endif

/// How long a source has to answer Check Sources (#5793). Twenty seconds is the deadline a check has always had; on a
/// subscription of a hundred plugins a check runs for minutes, so a shorter one finds the dead sources sooner, and a
/// longer one gives a slow plugin the benefit of the doubt.
enum SourceCheckDeadline: Int, CaseIterable, Identifiable {
    case quick = 10, normal = 20, patient = 30
    static let key = "sourceCheck.deadline"
    var id: Int { rawValue }
    var title: String { L10n.text("%@ seconds", "\(rawValue)") }
    /// The deadline in force: the viewer's choice, or the twenty seconds a check has always had.
    static var current: Int {
        let stored = UserDefaults.standard.integer(forKey: key)
        return allCases.first { $0.rawValue == stored }?.rawValue ?? normal.rawValue
    }
    /// The deadline the latest check or Check These Again gave each source: what "No answer in %lld seconds" says,
    /// even after the choice changes.
    @MainActor static var inUse = normal.rawValue
}

extension Store {
    /// Check Sources (#3626): every listed source's home page, asked once; or only `only`, as the phone list's Check
    /// All does for its group (#3892). Both are this one check, so the page below lists what either found. Cloud Files
    /// drives are the viewer's own accounts, not sources that die, so they are left out.
    func checkSources(_ only: [Site]? = nil) {
        guard let config = subscription else { return }
        let sites = (only ?? orderedSites(config)).filter { !$0.isCloudFiles }
        sourceCheck.start(sites, origin: config.origin, deadline: SourceCheckDeadline.current, probe: Self.sourceProbe(config))
        keepCheckRunningInBackground()
    }

    /// The sources the viewer hid, less the Cloud Files drives a check leaves out.
    var hiddenCheckableSources: [Site] {
        guard let config = subscription else { return [] }
        return config.sites.filter { !$0.isCloudFiles && hiddenSources.contains($0, origin: config.origin) }
    }

    /// Check Hidden Sources (#4580): the usual check leaves them out, so one that works again was never found. Asked for
    /// on its own, so hundreds of hidden sources don't slow the usual check.
    func checkHiddenSources() {
        let hidden = hiddenCheckableSources
        if !hidden.isEmpty { checkSources(hidden) }
    }

    /// A check of a hundred sources runs for minutes; leaving the app suspended it where it stood, and the requests cut
    /// off counted as failures (#4705). iOS gives about half a minute more: the check goes on for that long, then waits,
    /// and asks the rest once the app is back.
    private func keepCheckRunningInBackground() {
        #if os(iOS)
        guard sourceCheck.running else { return }
        let lease = SourceCheckLease()
        lease.begin { [weak self] in self?.pauseSourceCheck() }
        Task { [weak self] in
            while let check = self?.sourceCheck, check.running, !check.paused { try? await Task.sleep(for: .seconds(1)) }
            lease.end()
        }
        #endif
    }

    #if os(iOS)
    private func pauseSourceCheck() {
        guard sourceCheck.running, !sourceCheck.paused else { return }
        sourceCheck.pause()
        Task { [weak self] in
            if UIApplication.shared.applicationState != .active {
                for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification).map({ _ in }) { break }
            }
            // Stopped, started again or in another profile meanwhile: there is nothing to go on with.
            guard let self, self.sourceCheck.paused else { return }
            guard let config = self.subscription else { self.sourceCheck.stop(); return }
            self.sourceCheck.resume(probe: Self.sourceProbe(config, timeout: self.sourceCheck.deadline ?? SourceCheckDeadline.current))
            self.keepCheckRunningInBackground()
        }
    }
    #endif

    /// Check These Again (#4418): asks only the sources the check listed as not responding, hidden ones too, since
    /// many are only briefly down. The others keep their answers; a source that answers now moves to Response Times.
    func recheckFailingSources() {
        guard let config = subscription else { return }
        sourceCheck.recheck(sourceCheck.failing, deadline: SourceCheckDeadline.current, probe: Self.sourceProbe(config))
        keepCheckRunningInBackground()
    }

    /// One source's home page against the check's deadline.
    private static func sourceProbe(_ config: Subscription,
                                    timeout: Int = SourceCheckDeadline.current) -> @Sendable (Site) async -> SourceCheck.Outcome {
        let origin = config.origin, jarURL = config.spiderURL
        // Read once, as the check starts: a check under way keeps its deadline when the choice changes.
        SourceCheckDeadline.inUse = timeout
        return { site in
            let client = CatalogClient(site: site, origin: origin, jarURL: jarURL)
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
        if let partial = check.partialStatus { return partial }
        let failing = check.failing.count
        return failing == 0 ? L10n.text("All responding") : L10n.text("%lld not responding", failing)
    }
}

#if os(iOS)
/// The background time a check has once the app is left; handed back when the check ends or the system asks.
@MainActor private final class SourceCheckLease {
    private var identifier = UIBackgroundTaskIdentifier.invalid
    func begin(expired: @escaping @MainActor () -> Void) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: "Check Sources") { [weak self] in
            Task { @MainActor [weak self] in expired(); self?.end() }
        }
    }
    func end() {
        guard identifier != .invalid else { return }
        let finished = identifier
        identifier = .invalid
        UIApplication.shared.endBackgroundTask(finished)
    }
}
#endif

/// Sources › Manage › Check Sources (#3626): asks every source for its home page, a few at a time, then lists the ones
/// that failed or didn't answer in time. Hiding them is the viewer's choice, one at a time or all at once; a hidden
/// source is listed again at the end of the Sources page and comes back from there (the owner's rule: nothing is
/// hidden automatically).
struct SourceCheckView: View {
    @Environment(Store.self) private var store
    @State private var confirmsHiding = false
    @State private var confirmsRemoving = false
    #if os(tvOS)
    @FocusState private var focusedSite: Site.ID?
    /// Only an explicit Hide requests a focus move. The check and normal browsing must not steal focus.
    @State private var focusAfterHide = false
    #endif
    /// The deadline the next check gives each source (#5793). A check under way keeps the one it started with.
    @StoredSetting(SourceCheckDeadline.key) private var deadline = SourceCheckDeadline.normal.rawValue

    var body: some View {
        let check = store.sourceCheck
        let failing = check.failing
        let shown = failing.filter { !isHidden($0) }
        // A source hidden here sinks below the ones still needing a decision, so hiding has a visible effect and a
        // long list keeps the actionable sources at the top instead of leaving greyed-out rows mixed in (#5745).
        let ordered = shown + failing.filter { isHidden($0) }
        resultsPage(check: check, failing: ordered, shown: shown)
            .confirmationDialog(L10n.text("Hide %lld Sources?", shown.count), isPresented: $confirmsHiding, titleVisibility: .visible) {
                Button(L10n.text("Hide These")) { setHidden(shown, true) }
                Button(L10n.text("Cancel"), role: .cancel) {}
            } message: {
                Text(L10n.text("They stay listed under Hidden Sources at the end of the Sources page, where they can be shown again."))
            }
            .confirmationDialog(L10n.text("Remove %lld Sources?", removable.count), isPresented: $confirmsRemoving, titleVisibility: .visible) {
                Button(L10n.text("Remove"), role: .destructive) { removeRemovable() }
                Button(L10n.text("Cancel"), role: .cancel) {}
            } message: {
                Text(L10n.text("Each of these sources is a subscription of its own, so removing them removes those subscriptions and any files imported for them. This cannot be undone. A source that shares its subscription with others isn't removed here; hide it instead."))
            }
            // Opening the page the first time starts a check, once the sources have loaded; coming back shows the latest one.
            .task(id: store.subscription == nil) {
                if store.subscription != nil, !check.running, check.outcomes.isEmpty { store.checkSources() }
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

    /// The other checks show only when there is something for them to ask.
    private var checksBooks: Bool { !NovelStore.shared.sources.isEmpty }
    private var checksComics: Bool { !MangaStore.shared.sources.isEmpty }
    private var checksLive: Bool { !store.checkablePlaylists.isEmpty }
    private var checksMusic: Bool { !store.lxSources.isEmpty }

    /// The row that was hidden moves to the bottom immediately. Keep the next actionable decision on screen
    /// instead of following that row down the hidden tail (#8430).
    @ViewBuilder
    private func resultsPage(check: SourceCheck, failing: [Site], shown: [Site]) -> some View {
        #if os(tvOS)
        ScrollViewReader { proxy in
            page(check: check, failing: failing, shown: shown)
                .onChange(of: shown.map(\.id)) { _, _ in
                    guard focusAfterHide else { return }
                    focusAfterHide = false
                    // If everything is hidden or still being asked, leave the remaining controls reachable.
                    guard let next = shown.first(where: { !check.isAsking($0) }) else { return }
                    proxy.scrollTo(next.id, anchor: .top)
                    focusedSite = next.id
                }
        }
        #else
        page(check: check, failing: failing, shown: shown)
        #endif
    }

    @ViewBuilder
    private func page(check: SourceCheck, failing: [Site], shown: [Site]) -> some View {
        let againRunning = check.running && check.rechecking
        let hiddenSites = store.hiddenCheckableSources
        // Hidden ones that answered, to bring back all at once (#4580); nothing is shown again by itself.
        let working = check.responding.map(\.site).filter { isHidden($0) }
        #if os(tvOS)
        TVSettingsSubpage(symbol: "checkmark.circle", title: L10n.text("Check Sources")) {
            TVSettingsSection(footer: Self.note) {
                TVSettingsRowLabel(title: status(check), value: counts(check), busy: check.running)
                if let summary = recheckSummary(check) {
                    Text(summary).font(.system(size: 24, weight: .medium)).foregroundStyle(.secondary)
                        .lineLimit(2).padding(.bottom, 6)
                }
                TVSettingsAction(title: runTitle(check), action: toggle)
                    .accessibilityIdentifier("sourceCheck.run")
                if !hiddenSites.isEmpty {
                    TVSettingsAction(title: L10n.text("Check Hidden Sources"), value: "\(hiddenSites.count)") { store.checkHiddenSources() }
                        .disabled(check.running)
                        .accessibilityIdentifier("sourceCheck.checkHidden")
                }
            }
            // The other kinds' checks, one tap away instead of buried in their own pages (#9235).
            if checksBooks || checksComics || checksLive || checksMusic {
                TVSettingsSection(title: L10n.text("Other Source Checks")) {
                    if checksBooks {
                        TVSettingsLink(title: L10n.text("Check Book Sources"),
                                       value: NovelSourceCheck.shared.summary(NovelStore.shared.sources)) { NovelSourceCheckView() }
                    }
                    if checksComics {
                        TVSettingsLink(title: L10n.text("Check Comic Sources"),
                                       value: MangaSourceCheck.shared.summary(MangaStore.shared.sources)) { MangaSourceCheckView() }
                    }
                    if checksLive {
                        TVSettingsLink(title: L10n.text("Check Live Sources"), value: store.liveSourceCheckSummary) { LiveSourceCheckView() }
                    }
                    if checksMusic {
                        TVSettingsLink(title: L10n.text("Check Music Sources"),
                                       value: MusicSourceCheck.shared.summary(store.lxSources)) { MusicSourceCheckView() }
                    }
                }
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
                    if !removable.isEmpty {
                        TVSettingsAction(title: L10n.text("Remove These (%lld)", removable.count)) { confirmsRemoving = true }
                            .disabled(check.running)
                            .accessibilityIdentifier("sourceCheck.removeAll")
                    }
                    ForEach(failing) { site in
                        let asking = check.isAsking(site)
                        Button {
                            let hidden = isHidden(site)
                            if !hidden, store.subscription != nil { focusAfterHide = true }
                            setHidden([site], !hidden)
                        } label: {
                            TVSettingsRowLabel(title: site.name, detail: asking ? L10n.text("Checking…") : reason(site),
                                               value: asking ? nil : L10n.text(isHidden(site) ? "Hidden" : "Hide"), busy: asking)
                        }
                        .glassRow()
                        .disabled(asking)
                        .focused($focusedSite, equals: site.id)
                        .id(site.id)
                    }
                }
            }
            if !check.responding.isEmpty {
                TVSettingsSection(title: L10n.text("Response Times")) {
                    if !working.isEmpty {
                        TVSettingsAction(title: L10n.text("Unhide"), value: "\(working.count)") { setHidden(working, false) }
                            .disabled(check.running)
                            .accessibilityIdentifier("sourceCheck.unhideAll")
                    }
                    ForEach(check.responding) { response in
                        TVSettingsRowLabel(title: response.site.name, value: responseTime(response.seconds))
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
                if !hiddenSites.isEmpty {
                    SettingsActionRow(symbol: "eye", title: L10n.text("Check Hidden Sources") + " (\(hiddenSites.count))") { store.checkHiddenSources() }
                        .disabled(check.running)
                        .accessibilityIdentifier("sourceCheck.checkHidden")
                }
                // #5793: over a hundred sources, the twenty seconds each failing one waits adds up; a check under way
                // keeps the deadline it started with, so this counts from the next one.
                Picker(selection: $deadline) {
                    ForEach(SourceCheckDeadline.allCases) { Text($0.title).tag($0.rawValue) }
                } label: {
                    Label(L10n.text("Respond Within"), systemImage: "timer")
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("sourceCheck.deadline")
            } footer: { Text(Self.note) }
            // The other kinds' checks, one tap away instead of buried in their own pages (#9235).
            if checksBooks || checksComics || checksLive || checksMusic {
                Section {
                    if checksBooks {
                        RouteLink { NovelSourceCheckView() } label: {
                            FormLabel(symbol: "text.book.closed.fill", tint: .green, title: L10n.text("Check Book Sources"),
                                      subtitle: NovelSourceCheck.shared.summary(NovelStore.shared.sources))
                        }
                        .accessibilityIdentifier("sourceCheck.books")
                    }
                    if checksComics {
                        RouteLink { MangaSourceCheckView() } label: {
                            FormLabel(symbol: "checklist", tint: .purple, title: L10n.text("Check Comic Sources"),
                                      subtitle: MangaSourceCheck.shared.summary(MangaStore.shared.sources))
                        }
                        .accessibilityIdentifier("sourceCheck.comics")
                    }
                    if checksLive {
                        RouteLink { LiveSourceCheckView() } label: {
                            FormLabel(symbol: "dot.radiowaves.left.and.right", tint: .red, title: L10n.text("Check Live Sources"),
                                      subtitle: store.liveSourceCheckSummary)
                        }
                        .accessibilityIdentifier("sourceCheck.live")
                    }
                    if checksMusic {
                        RouteLink { MusicSourceCheckView() } label: {
                            FormLabel(symbol: "music.note", tint: .pink, title: L10n.text("Check Music Sources"),
                                      subtitle: MusicSourceCheck.shared.summary(store.lxSources))
                        }
                        .accessibilityIdentifier("sourceCheck.music")
                    }
                } header: { Text(L10n.text("Other Source Checks")) }
            }
            if !failing.isEmpty {
                Section {
                    SettingsActionRow(symbol: "arrow.clockwise", title: L10n.text(againRunning ? "Checking…" : "Check These Again"),
                                      busy: againRunning) { store.recheckFailingSources() }
                        .disabled(check.running)
                        .accessibilityIdentifier("sourceCheck.recheck")
                    SettingsActionRow(symbol: "eye.slash", tint: Brand.rose, title: L10n.text("Hide These (%lld)", shown.count)) { confirmsHiding = true }
                        .disabled(check.running || shown.isEmpty)
                        .accessibilityIdentifier("sourceCheck.hideAll")
                    if !removable.isEmpty {
                        SettingsActionRow(symbol: "trash", tint: Brand.rose, title: L10n.text("Remove These (%lld)", removable.count)) { confirmsRemoving = true }
                            .disabled(check.running)
                            .accessibilityIdentifier("sourceCheck.removeAll")
                    }
                    ForEach(failing) { site in row(site, asking: check.isAsking(site)) }
                } header: { Text(L10n.text("Not Responding")) }
            }
            if !check.responding.isEmpty {
                Section {
                    if !working.isEmpty {
                        SettingsActionRow(symbol: "eye", title: L10n.text("Unhide") + " (\(working.count))") { setHidden(working, false) }
                            .disabled(check.running)
                            .accessibilityIdentifier("sourceCheck.unhideAll")
                    }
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
        if let partial = check.partialStatus { return partial }
        return L10n.text("Last checked %@", date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: L10n.locale)))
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
        case .timedOut: L10n.text("No answer in %lld seconds", store.sourceCheck.timeout(for: site) ?? SourceCheckDeadline.inUse)
        case .failed(let message): message
        default: ""
        }
        guard let entry = store.subscriptionEntry(of: site) else { return why }
        return entry.title + " · " + why
    }

    /// The page's main button: it checks every source.
    private func runTitle(_ check: SourceCheck) -> String {
        L10n.text(check.running ? "Stop" : check.finishedAt == nil ? "Check Now" : "Check Again")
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

    /// The not-responding sources that can be removed outright, as their subscriptions' addresses
    /// (#10671, #10996): each is its subscription's only source, as a lone script file imports. The rest
    /// share a subscription with other sources and can only be hidden.
    private var removable: [String] {
        RemovableFailingSources.addresses(failing: store.sourceCheck.failing,
                                          entries: store.subscriptions, documents: store.documents)
    }

    /// Removes those subscriptions for good, then drops their sources from the check's list so the page
    /// stops asking for a decision about sources that are gone.
    private func removeRemovable() {
        let addresses = Set(removable)
        guard !addresses.isEmpty else { return }
        let removed = store.sourceCheck.failing.filter { site in
            site.provenance.map { origin in
                store.subscriptions.contains { addresses.contains($0.address) && store.documents[$0.address]?.origin == origin.origin }
            } ?? false
        }
        withAnimation(.smooth) {
            store.removeSubscriptions(addresses)
            store.sourceCheck.forget(removed)
        }
    }

    private func setHidden(_ sites: [Site], _ hidden: Bool) {
        guard let config = store.subscription else { return }
        withAnimation(.smooth) { store.hiddenSources.setHidden(sites, origin: config.origin, hidden: hidden) }
    }
}

#if !os(tvOS)
/// The check's progress: where it is, a bar, and how many answered.
struct SourceCheckProgress: View {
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

private extension SourceCheck {
    var partialStatus: String? {
        let unchecked = sites.filter { outcomes[$0.id] == nil || waiting.contains($0.id) }.count
        guard stopped || unchecked > 0 else { return nil }
        let count = L10n.text("%lld not checked", unchecked)
        return stopped ? L10n.text("Stopped.") + " " + count : count
    }
}

extension MusicSourceCheck {
    /// The row's value: the check under way, or what the latest found.
    func summary(_ sources: [LXSource]) -> String {
        if running { return L10n.text("Checking %lld of %lld", done, total) }
        guard finishedAt != nil else { return L10n.text("Find sources that stopped working") }
        let failing = failing(in: sources).count, unchecked = unchecked(in: sources).count
        if failing > 0 { return L10n.text("%lld not responding", failing) }
        // Offline or out of requests, a check can end knowing nothing: that is no "All responding".
        if unchecked == sources.count { return L10n.text("Not checked yet") }
        return unchecked == 0 ? L10n.text("All responding") : L10n.text("%lld responding", sources.count - unchecked)
    }
}

/// Check Sources › Check Music Sources (#6340), as Check Book Sources is for books: asks every LX Music source for a
/// song, then lists the ones that failed or didn't answer in time, and how long the others took. Turning one off is the
/// listener's choice; none is deleted.
struct MusicSourceCheckView: View {
    @Environment(Store.self) private var store
    @State private var check = MusicSourceCheck.shared
    @State private var confirmsTurningOff = false

    var body: some View {
        let failing = check.failing(in: store.lxSources)
        let on = failing.filter(\.enabled)
        page(failing: failing, on: on, responding: check.responding(in: store.lxSources))
            .confirmationDialog(L10n.text("Turn Off %lld Music Sources?", on.count), isPresented: $confirmsTurningOff, titleVisibility: .visible) {
                Button(L10n.text("Turn Off")) { for source in on { LXSourceLibrary.shared.setEnabled(source.id, false) } }
                Button(L10n.text("Cancel"), role: .cancel) {}
            } message: {
                Text(L10n.text("They stay in their lists, where they can be turned on again."))
            }
    }

    @ViewBuilder private func page(failing: [LXSource], on: [LXSource], responding: [(source: LXSource, seconds: Double)]) -> some View {
        #if os(tvOS)
        TVSettingsListPage(symbol: "checklist", title: L10n.text("Check Music Sources"), subtitle: Self.note) {
            SettingsGroup {
                TVSettingsRowLabel(title: status, value: counts(responding.count, failing.count), busy: check.running)
                TVSettingsAction(title: runTitle, action: toggle)
                    .accessibilityIdentifier("musicSourceCheck.run")
            }
            if !failing.isEmpty {
                SettingsGroup(title: L10n.text("Not Responding")) {
                    TVSettingsAction(title: L10n.text("Turn Off These Music Sources (%lld)", on.count)) { confirmsTurningOff = true }
                        .disabled(check.running || on.isEmpty)
                    ForEach(failing) { source in
                        Button { LXSourceLibrary.shared.setEnabled(source.id, !source.enabled) } label: {
                            TVSettingsRowLabel(title: source.info.name, detail: reason(source), value: L10n.text(source.enabled ? "On" : "Off"))
                        }
                        .glassRow()
                    }
                }
            }
            if !responding.isEmpty {
                SettingsGroup(title: L10n.text("Response Times")) {
                    ForEach(responding, id: \.source.id) { answer in
                        TVSettingsRowLabel(title: answer.source.info.name, value: time(answer.seconds))
                    }
                }
            }
        }
        #else
        List {
            Section {
                SourceCheckProgress(title: status, counts: counts(responding.count, failing.count), done: check.done, total: check.total, running: check.running)
                SettingsActionRow(symbol: check.running ? "stop.circle" : "arrow.clockwise", title: runTitle, action: toggle)
                    .accessibilityIdentifier("musicSourceCheck.run")
            } footer: { Text(Self.note) }
            if !failing.isEmpty {
                Section {
                    SettingsActionRow(symbol: "xmark.circle", tint: .gray, title: L10n.text("Turn Off These Music Sources (%lld)", on.count)) { confirmsTurningOff = true }
                        .disabled(check.running || on.isEmpty)
                        .accessibilityIdentifier("musicSourceCheck.turnOff")
                    ForEach(failing) { source in
                        Toggle(isOn: Binding(get: { source.enabled }, set: { LXSourceLibrary.shared.setEnabled(source.id, $0) })) {
                            FormLabel(symbol: "music.note", tint: .pink, title: source.info.name, subtitle: reason(source))
                                .lineLimit(2)
                        }
                        .settingsSwitch()
                    }
                } header: { Text(L10n.text("Not Responding")) }
            }
            if !responding.isEmpty {
                Section {
                    ForEach(responding, id: \.source.id) { answer in
                        HStack(spacing: 12) {
                            Text(answer.source.info.name).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(time(answer.seconds)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                } header: { Text(L10n.text("Response Times")) }
            }
        }
        .screenTitle(L10n.text("Check Music Sources"))
        #endif
    }

    private static var note: String {
        L10n.text("Each LX Music source is asked for the address of up to three well-known songs, %lld sources at a time. Sources that fail or don't answer in time are listed here; nothing is turned off unless you choose to.", MusicSourceCheck.width)
    }
    private var status: String {
        if check.running { return L10n.text("Checking %lld of %lld", check.done, check.total) }
        guard let date = check.finishedAt, check.unchecked(in: store.lxSources).count < store.lxSources.count else { return L10n.text("Not checked yet") }
        return L10n.text("Last checked %@", date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: L10n.locale)))
    }
    private func counts(_ responding: Int, _ failing: Int) -> String {
        let known = L10n.text("%lld responding", responding) + " · " + L10n.text("%lld not responding", failing)
        let unchecked = check.unchecked(in: store.lxSources).count
        return check.running || check.finishedAt == nil || unchecked == 0 ? known : known + " · " + L10n.text("%lld not checked", unchecked)
    }
    private var runTitle: String { L10n.text(check.running ? "Stop" : check.finishedAt == nil ? "Check Now" : "Check Again") }
    private func toggle() { if check.running { check.stop() } else { check.start(store.lxSources) } }
    private func time(_ seconds: Double) -> String { L10n.text("%@ seconds", String(format: "%.1f", seconds)) }
    private func reason(_ source: LXSource) -> String {
        switch check.outcome(source) {
        case .timedOut: L10n.text("No answer in %lld seconds", MusicSourceCheck.deadline)
        case .failed(let message): message
        default: ""
        }
    }
}
