import SwiftUI
import TVCore

/// What watching on a source, or on a whole subscription, leaves behind: one choice of three in its menu, instead of a
/// hiding switch and an Incognito switch side by side.
enum SourceHistoryMode: String, CaseIterable, Hashable {
    /// Saved, and shown in Playback History and Continue Watching.
    case shown
    /// Saved and synced, so it still resumes, but not shown (`HiddenHistorySources`, #4497).
    case hidden
    /// Nothing is saved, synced or reported (`Incognito.coversSource`). What was saved before isn't shown any more, and
    /// comes back with Save and Show.
    case off

    var title: String {
        switch self {
        case .shown: L10n.text("Save and Show")
        case .hidden: L10n.text("Save, but Hide")
        case .off: L10n.text("Don't Save (Incognito)")
        }
    }
    var symbol: String {
        switch self {
        case .shown: "clock.arrow.circlepath"
        case .hidden: "eye"
        case .off: "eye.slash"
        }
    }
}

extension Store {
    func historyMode(of site: Site, origin: URL) -> SourceHistoryMode {
        if Incognito.shared.coversSource(origin: site.origin(or: origin), sourceKey: site.sourceKey) { return .off }
        return hiddenHistorySources.contains(site, origin: origin) ? .hidden : .shown
    }

    func setHistoryMode(_ mode: SourceHistoryMode, for site: Site, origin: URL) {
        Incognito.shared.setSource(origin: site.origin(or: origin), sourceKey: site.sourceKey, covered: mode == .off)
        if hiddenHistorySources.contains(site, origin: origin) != (mode != .shown) { hiddenHistorySources.toggle(site, origin: origin) }
    }

    /// The subscription's own choice, or the one all its sources share; nil where they differ.
    func historyMode(of subscription: Subscription) -> SourceHistoryMode? {
        if Incognito.shared.coversSubscription(origin: subscription.origin) { return .off }
        guard let first = subscription.sites.first else { return .shown }
        let mode = historyMode(of: first, origin: subscription.origin)
        return subscription.sites.dropFirst().allSatisfy { historyMode(of: $0, origin: subscription.origin) == mode } ? mode : nil
    }

    /// Every source of it at once, later ones too where nothing is saved: one save and one sync.
    func setHistoryMode(_ mode: SourceHistoryMode, for subscription: Subscription) {
        Incognito.shared.setSubscription(origin: subscription.origin, covered: mode == .off)
        Incognito.shared.uncoverSources(of: subscription.origin)
        hiddenHistorySources.setHidden(subscription.sites, origin: subscription.origin, hidden: mode != .shown)
    }
}

/// Playback History in a source's or a subscription's menu: a submenu with the current choice ticked, and named under the
/// row on iPhone and iPad.
struct SourceHistoryMenu: View {
    @Environment(Store.self) private var store
    private enum Subject { case site(Site, URL), subscription(Subscription) }
    private let subject: Subject
    private let id: String

    init(site: Site, origin: URL) { subject = .site(site, origin); id = "source.history." + site.key }
    init(subscription: Subscription, title: String) { subject = .subscription(subscription); id = "sources.subscription.history." + title }

    private var mode: SourceHistoryMode? {
        switch subject {
        case .site(let site, let origin): store.historyMode(of: site, origin: origin)
        case .subscription(let subscription): store.historyMode(of: subscription)
        }
    }
    /// Its subscription saves nothing, so the source has no choice of its own.
    private var inherited: Bool {
        guard case .site(let site, let origin) = subject else { return false }
        return Incognito.shared.coversSubscription(origin: site.origin(or: origin))
    }
    private func choose(_ mode: SourceHistoryMode) {
        withAnimation(ContinuousMotion.rows) {
            switch subject {
            case .site(let site, let origin): store.setHistoryMode(mode, for: site, origin: origin)
            case .subscription(let subscription): store.setHistoryMode(mode, for: subscription)
            }
        }
    }

    var body: some View {
        let mode = mode
        #if os(tvOS)
        // Apple TV's menus don't nest: the choices it isn't, in place.
        if inherited {
            Button {} label: { Label(L10n.text("Playback History: %@", SourceHistoryMode.off.title), menuIcon: SourceHistoryMode.off.symbol) }
                .disabled(true)
        } else {
            ForEach(SourceHistoryMode.allCases.filter { $0 != mode }, id: \.self) { choice in
                Button { choose(choice) } label: { Label(L10n.text("Playback History: %@", choice.title), menuIcon: choice.symbol) }
                    .accessibilityIdentifier(id + "." + choice.rawValue)
            }
        }
        #else
        Menu {
            if inherited { Text(L10n.text("Set for the whole subscription")) }
            ForEach(SourceHistoryMode.allCases, id: \.self) { choice in
                Toggle(isOn: Binding { choice == mode } set: { _ in choose(choice) }) { Label(choice.title, menuIcon: choice.symbol) }
                    .disabled(inherited)
                    .accessibilityIdentifier(id + "." + choice.rawValue)
            }
        } label: {
            Label(L10n.text("Playback History"), menuIcon: SourceHistoryMode.shown.symbol)
            #if os(iOS)
            Text(mode?.title ?? L10n.text("Varies by Source"))
            #endif
        }
        .accessibilityIdentifier(id)
        #endif
    }
}

/// Beside the name of a source or subscription that saves nothing, so the choice isn't forgotten.
struct UnsavedHistoryMark: View {
    let color: Color
    var body: some View {
        MenuIcon.image("eye.slash").font(.caption.weight(.semibold)).foregroundStyle(color)
            .transition(.opacity)
            .accessibilityLabel(SourceHistoryMode.off.title)
    }
}
