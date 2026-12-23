import SwiftUI
import TVCore

/// Every book source from all subscribed lists in one place: switch them on or off, delete dead ones, and check which
/// sources still answer (#8840). Checking asks each searchable source for one short probe search through the same
/// `NovelBooks.search` lanes the Novels section uses, so a big list stays responsive and checking can be stopped.
struct NovelSourceManagerView: View {
    @State private var store = NovelStore.shared
    @State private var health = NovelSourceHealthStore.shared
    @State private var results: [String: NovelSourceHealth] = [:]
    @State private var filter = ""
    @State private var statusFilter = Status.all
    @State private var checking = false
    @State private var checked = 0
    @State private var total = 0
    @State private var notice: String?
    @State private var confirmingDeleteInvalid = false
    @State private var checkTask: Task<Void, Never>?

    private static let probe = "a"

    enum Status: String, CaseIterable, Identifiable {
        case all, valid, invalid, unchecked
        var id: String { rawValue }
        var label: String {
            switch self {
            case .all: return L10n.text("All")
            case .valid: return L10n.text("Valid")
            case .invalid: return L10n.text("Invalid")
            case .unchecked: return L10n.text("Not Checked")
            }
        }
    }

    private var summary: (valid: Int, invalid: Int, unchecked: Int) {
        var valid = 0, invalid = 0, unchecked = 0
        for source in store.sources {
            switch results[source.key]?.state {
            case .valid: valid += 1
            case .invalid: invalid += 1
            case nil: unchecked += 1
            }
        }
        return (valid, invalid, unchecked)
    }

    private var invalidKeys: [String] {
        store.sources.filter { results[$0.key]?.state == .invalid }.map(\.key)
    }

    private var invalidEnabledKeys: [String] {
        store.sources.filter { results[$0.key]?.state == .invalid && store.enabledKeys.contains($0.key) }.map(\.key)
    }

    private func count(_ status: Status) -> Int {
        switch status {
        case .all: return store.sources.count
        case .valid: return summary.valid
        case .invalid: return summary.invalid
        case .unchecked: return summary.unchecked
        }
    }

    private var shownSources: [NovelSource] {
        store.sources.filter { source in
            if !filter.isEmpty,
               !(source.name.localizedCaseInsensitiveContains(filter)
                 || source.group.localizedCaseInsensitiveContains(filter)
                 || source.key.localizedCaseInsensitiveContains(filter)) { return false }
            switch statusFilter {
            case .all: return true
            case .valid: return results[source.key]?.state == .valid
            case .invalid: return results[source.key]?.state == .invalid
            case .unchecked: return results[source.key] == nil
            }
        }
    }

    private var about: String {
        L10n.text("Checking searches every source with a short probe word. Only sources that can be searched are checked; results are saved on this device.")
    }

    private var summaryText: String {
        L10n.text("%lld valid · %lld invalid · %lld not checked", summary.valid, summary.invalid, summary.unchecked)
    }

    var body: some View {
        #if os(tvOS)
        TVSettingsListPage(symbol: "checklist", title: L10n.text("Source Manager"), subtitle: summaryText) {
            SettingsGroup(footer: notice ?? about) {
                TVSettingsAction(title: checking ? L10n.text("Stop Check") : L10n.text("Check All Sources"), busy: checking) {
                    if checking { checkTask?.cancel() } else { startCheck() }
                }
                .disabled(checking)
                if !invalidEnabledKeys.isEmpty {
                    TVSettingsAction(title: L10n.text("Turn Off Invalid Sources")) { turnOffInvalid() }
                }
                if !invalidKeys.isEmpty {
                    TVSettingsAction(title: L10n.text("Delete Invalid Sources"), destructive: true) {
                        confirmingDeleteInvalid = true
                    }
                }
            }
            if checking {
                SettingsGroup(footer: L10n.text("Checked %lld of %lld sources", checked, total)) { ProgressView() }
            }
            SettingsGroup(title: L10n.text("Status")) {
                ForEach(Status.allCases) { status in
                    TVSettingsAction(title: status.label, value: "\(count(status))") { statusFilter = status }
                }
            }
            SettingsGroup(title: L10n.text("%lld sources", shownSources.count)) {
                TVSettingsColumns {
                    ForEach(shownSources) { source in tvRow(source) }
                }
            }
        }
        .alert(L10n.text("Delete %lld invalid book sources?", invalidKeys.count), isPresented: $confirmingDeleteInvalid) {
            Button(L10n.text("Delete"), role: .destructive) { delete(Set(invalidKeys)) }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("Deleted sources are removed from their lists and turned off, so refreshing a list will not switch them back on."))
        }
        .task { results = health.snapshot() }
        .onDisappear { health.save(); checkTask?.cancel() }
        #else
        List {
            Section {
                Text(summaryText).font(.footnote).foregroundStyle(.secondary)
                if checking {
                    HStack {
                        ProgressView()
                        Text(L10n.text("Checked %lld of %lld sources", checked, total)).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                SettingsActionRow(symbol: "arrow.clockwise", tint: .green,
                                  title: checking ? L10n.text("Stop Check") : L10n.text("Check All Sources"), busy: checking) {
                    if checking { checkTask?.cancel() } else { startCheck() }
                }
                if !invalidEnabledKeys.isEmpty {
                    SettingsActionRow(symbol: "xmark.circle", tint: .gray, title: L10n.text("Turn Off Invalid Sources")) {
                        turnOffInvalid()
                    }
                }
                if !invalidKeys.isEmpty {
                    SettingsActionRow(symbol: "trash", tint: .red, title: L10n.text("Delete Invalid Sources"), destructive: true) {
                        confirmingDeleteInvalid = true
                    }
                }
            } header: {
                Text(L10n.text("Availability"))
            } footer: {
                if let notice { Text(notice) }
                Text(about)
            }
            Section {
                Picker(L10n.text("Status"), selection: $statusFilter) {
                    ForEach(Status.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Section {
                if shownSources.isEmpty { Text(L10n.text("No results")).foregroundStyle(.secondary) }
                ForEach(shownSources) { source in row(source) }
            } header: {
                Text(L10n.text("%lld sources", shownSources.count))
            }
        }
        .pageSearchable(text: $filter, prompt: L10n.text("Filter book sources"))
        .screenTitle(L10n.text("Source Manager"))
        .alert(L10n.text("Delete %lld invalid book sources?", invalidKeys.count), isPresented: $confirmingDeleteInvalid) {
            Button(L10n.text("Delete"), role: .destructive) { delete(Set(invalidKeys)) }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("Deleted sources are removed from their lists and turned off, so refreshing a list will not switch them back on."))
        }
        .task { results = health.snapshot() }
        .onDisappear { health.save(); checkTask?.cancel() }
        #endif
    }

    private func startCheck() {
        guard !checking else { return }
        let targets = store.sources.filter(\.searchable)
        guard !targets.isEmpty else {
            notice = L10n.text("No searchable book sources to check.")
            return
        }
        notice = nil
        checked = 0; total = targets.count; checking = true
        checkTask?.cancel()
        checkTask = Task {
            defer { checking = false; results = health.snapshot(); health.save() }
            var batch = 0
            for await answer in NovelBooks.search(Self.probe, in: targets) {
                if Task.isCancelled { break }
                checked += 1
                let result: NovelSourceHealth
                switch answer.result {
                case .success:
                    result = .valid(key: answer.source.key)
                case .failure(let error):
                    result = .invalid(key: answer.source.key, reason: NovelSourceHealth.reason(from: error))
                }
                health.record(result)
                // A list can hold thousands of sources: publish and save in batches, not on every answer.
                batch += 1
                if batch >= 10 {
                    results = health.snapshot()
                    health.save()
                    batch = 0
                }
            }
            results = health.snapshot()
            if Task.isCancelled {
                notice = L10n.text("Check stopped after %lld sources.", checked)
            } else {
                let targetKeys = Set(targets.map(\.key))
                let invalid = results.filter { $0.value.state == .invalid && targetKeys.contains($0.key) }.count
                notice = L10n.text("Checked %lld sources: %lld valid, %lld invalid.", checked, checked - invalid, invalid)
            }
        }
    }

    private func turnOffInvalid() {
        let keys = invalidEnabledKeys
        guard !keys.isEmpty else { return }
        store.setEnabled(false, keys)
        notice = L10n.text("Turned off %lld invalid book sources.", keys.count)
    }

    private func delete(_ keys: Set<String>) {
        guard !keys.isEmpty else { return }
        store.removeSources(keys: keys)
        results = health.snapshot()
        notice = L10n.text("Removed %lld book sources.", keys.count)
    }

    private func detail(_ source: NovelSource) -> String {
        var parts: [String] = []
        if !source.group.isEmpty { parts.append(source.group) }
        parts.append(URL(string: source.key)?.host() ?? source.key)
        if !source.searchable { parts.append(L10n.text("No search")) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func badge(_ check: NovelSourceHealth?) -> some View {
        switch check?.state {
        case .valid:
            Text(L10n.text("Valid")).font(.caption2.weight(.semibold)).foregroundStyle(.green)
        case .invalid:
            Text(L10n.text("Invalid")).font(.caption2.weight(.semibold)).foregroundStyle(.red)
        case nil:
            Text(L10n.text("Not Checked")).font(.caption2).foregroundStyle(.secondary)
        }
    }

    #if !os(tvOS)
    private func row(_ source: NovelSource) -> some View {
        let check = results[source.key]
        return Toggle(isOn: Binding(get: { store.enabledKeys.contains(source.key) },
                                    set: { store.setEnabled($0, [source.key]) })) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(source.name).lineLimit(1)
                    badge(check)
                    Spacer()
                }
                Text(detail(source)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let check {
                    Text(L10n.text("Checked at %@", check.checkedAt.formatted(date: .abbreviated, time: .shortened)))
                        .font(.caption2).foregroundStyle(.secondary)
                    if check.state == .invalid, let reason = check.reason, !reason.isEmpty {
                        Text(reason).font(.caption2).foregroundStyle(Brand.amber).lineLimit(2)
                    }
                }
            }
        }
        .settingsSwitch()
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(L10n.text("Delete"), role: .destructive) { delete([source.key]) }
        }
    }
    #else
    private func tvRow(_ source: NovelSource) -> some View {
        let check = results[source.key]
        let on = store.enabledKeys.contains(source.key)
        var parts: [String] = [detail(source)]
        if let check {
            parts.append(L10n.text("Checked at %@", check.checkedAt.formatted(date: .abbreviated, time: .shortened)))
            if check.state == .invalid, let reason = check.reason, !reason.isEmpty { parts.append(reason) }
        }
        return VStack(alignment: .leading, spacing: 4) {
            Button { store.setEnabled(!on, [source.key]) } label: {
                TVSettingsRowLabel(title: source.name, detail: parts.joined(separator: " · "),
                                   value: on ? L10n.text("On") : L10n.text("Off"))
            }
            .glassRow()
            if check?.state == .invalid {
                Button(L10n.text("Delete")) { delete([source.key]) }.font(.caption).foregroundStyle(.red)
            }
        }
    }
    #endif
}
