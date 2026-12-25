import SwiftUI
import TVCore

/// What the last updates couldn't update, each with why: the Sources page's notice and list, and the warning on each
/// library's rows. A full check of a kind replaces that kind's entries; updating one item replaces only its own.
@MainActor @Observable final class RefreshFailures {
    static let shared = RefreshFailures()
    private(set) var all: [SourceRefresh.Failure] = []

    var notice: String? { SourceRefresh.notice(all) }

    func failure(_ kind: SourceRefresh.Kind, _ item: String) -> SourceRefresh.Failure? {
        all.first { $0.kind == kind && $0.item == item }
    }

    func replace(_ kinds: Set<SourceRefresh.Kind>, with failures: [SourceRefresh.Failure]) {
        all = all.filter { !kinds.contains($0.kind) } + failures
    }

    func update(_ kind: SourceRefresh.Kind, _ item: String, failure: SourceRefresh.Failure?) {
        all.removeAll { $0.kind == kind && $0.item == item }
        if let failure { all.append(failure) }
    }

    /// The viewer has seen this one and doesn't want it hanging over the Sources page (#9661): drop it until the
    /// next update checks it again and, if it still fails, reports it afresh.
    func dismiss(_ failure: SourceRefresh.Failure) {
        all.removeAll { $0.kind == failure.kind && $0.item == failure.item }
    }

    /// The notice's close button (#9036): the viewer doesn't want to open the list just to clear the banner.
    /// Like dismissing one by one, the next update reports whatever still fails afresh.
    func dismissAll() { all = [] }

    /// Another profile has its own sources.
    func reset() { all = [] }
}

/// The Sources page's line about what the last update couldn't update; it opens the list of them. The small
/// close button clears the banner without opening the list (#9036); the chevron still says the line itself opens.
struct RefreshFailuresNotice: View {
    private let failures = RefreshFailures.shared
    var body: some View {
        if let notice = failures.notice {
            RouteLink { RefreshFailuresPage() } label: { StatusNotice(text: notice, disclosure: true) }
                .panelCardButton(cornerRadius: 14)
                .overlay(alignment: .trailing) {
                    Button { failures.dismissAll() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.text("Dismiss"))
                    .accessibilityIdentifier("sources.refreshFailures.dismiss")
                    .padding(.trailing, 30)
                }
        }
    }
}

/// Everything the last update left on its last copy, by kind, each with why, and one action to try them again.
struct RefreshFailuresPage: View {
    @Environment(Store.self) private var store
    private let failures = RefreshFailures.shared
    @State private var retrying = false

    var body: some View {
        SettingsPage(title: L10n.text("Couldn't Update"), symbol: "exclamationmark.triangle") {
            SettingsGroup(footer: failures.all.isEmpty ? L10n.text("Up to Date") : L10n.text("They keep their last copies until an update works.")) {
                SettingsActionRow(symbol: "arrow.clockwise", title: L10n.text("Try Again"), busy: retrying) { retry() }
                    .disabled(retrying)
            }
            ForEach(sections, id: \.title) { section in
                SettingsGroup(title: section.title) {
                    ForEach(section.failures) { RefreshFailureRow(failure: $0) }
                }
            }
        }
    }

    /// One heading per title in the kinds' order: a source list sits with the sources it serves.
    private var sections: [(title: String, failures: [SourceRefresh.Failure])] {
        var sections: [(title: String, failures: [SourceRefresh.Failure])] = []
        for failure in failures.all.sorted(by: { $0.kind < $1.kind }) {
            if sections.last?.title == failure.kind.title { sections[sections.count - 1].failures.append(failure) }
            else { sections.append((failure.kind.title, [failure])) }
        }
        return sections
    }

    private func retry() {
        retrying = true
        Task { await store.refreshAllSources(); retrying = false }
    }
}

/// A failed item: its name, then why in amber, as a failed row reads elsewhere in Settings. Tapping it goes to
/// where that item lives, so it can be fixed or removed without hunting through its library (#9661); swiping
/// dismisses the warning until the next update checks it again.
private struct RefreshFailureRow: View {
    let failure: SourceRefresh.Failure
    private let failures = RefreshFailures.shared
    var body: some View {
        #if os(tvOS)
        // A button only so the remote can move down a long list; holding it dismisses the warning.
        Button {} label: { TVSettingsRowLabel(title: failure.name, value: failure.reason, warning: true) }
            .buttonStyle(TVReadingRowStyle())
            .contextMenu {
                Button(L10n.text("Dismiss"), menuIcon: "xmark") { failures.dismiss(failure) }
            }
        #else
        RouteLink { destination } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(failure.name)
                Text(failure.reason).font(.caption).foregroundStyle(Brand.amber).lineLimit(3)
            }
            .accessibilityElement(children: .combine)
        }
        .swipeActions {
            Button(L10n.text("Dismiss"), systemImage: "xmark") { failures.dismiss(failure) }
        }
        .contextMenu {
            Button(L10n.text("Dismiss"), menuIcon: "xmark") { failures.dismiss(failure) }
        }
        #endif
    }

    /// Where this item lives: its own page when it has one, else its library's page.
    @ViewBuilder private var destination: some View {
        switch failure.kind {
        case .subscription:
            SourcesLibraryView(page: .subscriptions)
        case .bookSourceList:
            if let url = URL(string: failure.item) { NovelListView(url: url) } else { NovelSourcesView() }
        case .lxSource:
            MusicSourcesPage(kind: .lx)
        case .musicExtension:
            MusicSourcesPage(kind: .extensions)
        case .comicSource, .comicSourceList:
            MangaSourcesView()
        case .livePlugin, .livePluginSource:
            LivePluginsView()
        }
    }
}
