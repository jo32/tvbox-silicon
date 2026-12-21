import SwiftUI
import TVCore

/// Check Lines (#3219, #2585): asks each line of a channel (its own, and with Merge Channels Across Playlists the other
/// playlists' ones of the same name) whether it answers, and hides the ones that don't for that channel, so the player
/// stops trying them. Nothing is deleted, and a playlist is never touched: Show Hidden Lines brings them back. When no
/// line answers (no network, say), nothing is hidden. What it found shows under the channel count of the list.
@MainActor @Observable final class LiveLineCheck {
    static let shared = LiveLineCheck()
    /// The channel being checked (`Channel.id`).
    private(set) var checking: String?
    /// What the last check found, with the channel's name.
    private(set) var message: String?
    /// Bumped when lines are hidden or shown again, so menus read the hidden lines afresh.
    private(set) var revision = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    func check(_ channel: Channel) {
        task?.cancel()
        let name = channel.displayName
        checking = channel.id
        message = name + " · " + L10n.text("Checking lines…")
        // Every line, the hidden ones too: one that answers again is shown again.
        let lines = LiveLineIndex.shared.lines(for: channel, merging: LiveLineIndex.isOn, hidden: [])
        task = Task {
            let result = await ChannelLineCheck.check(lines)
            guard !Task.isCancelled else { return }
            checking = nil
            let hidden = HiddenChannelLines()
            if result.dead.isEmpty {
                hidden.showAll(for: channel)
                message = name + " · " + L10n.text("All %lld lines answered.", result.total)
            } else if result.dead.count == result.total {
                message = name + " · " + L10n.text("No line answered, so none was hidden. Try again later.")
            } else {
                hidden.showAll(for: channel)
                hidden.hide(result.dead, for: channel)
                message = name + " · " + L10n.text("%lld of %lld lines answered. The others are hidden for this channel.", result.answered, result.total)
            }
            revision += 1
        }
    }

    func showHidden(_ channel: Channel) {
        HiddenChannelLines().showAll(for: channel)
        message = channel.displayName + " · " + L10n.text("Hidden lines are shown again.")
        revision += 1
    }

    /// The line a playlist's channel starts on (`PlaybackSession.start`), for its preview.
    static func firstLine(of channel: Channel) -> Channel {
        guard !LiveCatalog.isRoom(channel.url) else { return channel }
        return LiveLineIndex.shared.lines(for: channel, merging: LiveLineIndex.isOn, hidden: HiddenChannelLines().hidden(for: channel)).first ?? channel
    }

    func hasHidden(_ channel: Channel) -> Bool {
        _ = revision
        return !HiddenChannelLines().hidden(for: channel).isEmpty
    }
}

/// Check Lines and Show Hidden Lines, in a channel's menu.
struct ChannelLineMenuItems: View {
    let channel: Channel
    var body: some View {
        let check = LiveLineCheck.shared
        Button { check.check(channel) } label: { Label(L10n.text("Check Lines"), menuIcon: "checklist") }
        if check.hasHidden(channel) {
            Button { check.showHidden(channel) } label: { Label(L10n.text("Show Hidden Lines"), menuIcon: "eye") }
        }
    }
}

/// What the last Check Lines found, under a list's channel count.
struct LineCheckNote: View {
    var body: some View {
        let check = LiveLineCheck.shared
        if let message = check.message {
            HStack(spacing: 6) {
                if check.checking != nil { ProgressView().appControlSize(.small) }
                Text(message).lineLimit(2)
            }
            .accessibilityIdentifier("live.lineCheck")
        }
    }
}

extension Store {
    /// Merge Channels Across Playlists: reads the shown playlists' lines in the background when the index is missing
    /// or old (`LiveLineIndex.refresh`); lets it go when the switch is off.
    func refreshLiveLineIndex() {
        guard LiveLineIndex.isOn else { LiveLineIndex.shared.clear(); return }
        LiveLineIndex.shared.refresh(liveSources) { source in try await HTTPClient().playlist(source).channels }
    }
}

extension Store {
    /// Check Live Sources (#5985): every shown live playlist, asked once for its channels, a few at a time; or only
    /// `only`. Built-in platforms have no playlist of their own to ask and are left out, as Cloud Files drives are
    /// left out of Check Sources.
    func checkLiveSources(_ only: [LiveSource]? = nil) {
        let sources = (only ?? liveSources).filter { !$0.isBuiltIn }
        liveSourceCheck.start(sources) { source in
            await LiveSourceCheck.probe(timeout: .seconds(15)) {
                try await HTTPClient().playlist(source).channels.count
            }
        }
    }

    /// What Check Live Sources found so far: progress while it runs, else the failing playlists' count.
    var liveSourceCheckSummary: String {
        let check = liveSourceCheck
        if check.running { return L10n.text("Checking %lld of %lld", check.done, check.total) }
        guard check.finishedAt != nil else { return L10n.text("Not checked") }
        let failing = check.failing.count
        return failing == 0 ? L10n.text("All responding") : L10n.text("%lld not responding", failing)
    }
}

/// Check Live Sources (#5985): asks every live playlist for its channels once, then lists them with the answer;
/// hiding the failing ones is the viewer's choice, one at a time or all at once, and Hide or Show Live TV brings
/// them back. Nothing is hidden automatically.
struct LiveSourceCheckView: View {
    @Environment(Store.self) private var store
    @State private var confirmsHiding = false

    var body: some View {
        let check = store.liveSourceCheck
        let failing = check.failing
        let shown = failing.filter { !store.hiddenLiveSources.contains($0) }
        let ordered = shown + failing.filter { store.hiddenLiveSources.contains($0) }
        List {
            Section {
                ForEach(check.sources) { source in
                    row(source)
                }
            } header: {
                HStack {
                    Text(check.running ? L10n.text("Checking %lld of %lld", check.done, check.total) : checkSummary(check))
                    Spacer(minLength: 8)
                    if check.running {
                        Button(L10n.text("Stop")) { check.stop() }
                    } else {
                        Button(L10n.text("Check Again")) { store.checkLiveSources() }
                    }
                }
            } footer: {
                Text(L10n.text("Asks each live playlist for its channels once, a few at a time, with a short deadline. Nothing is hidden automatically."))
            }
            if !ordered.isEmpty {
                Section {
                    Button(L10n.text("Hide These")) { confirmsHiding = true }
                        .accessibilityIdentifier("liveSourceCheck.hideAll")
                } footer: {
                    Text(L10n.text("Hidden playlists stay in Hide or Show Live TV, where they can be shown again."))
                }
            }
        }
        .navigationTitle(L10n.text("Check Live Sources"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .confirmationDialog(L10n.text("Hide %lld Playlists?", shown.count), isPresented: $confirmsHiding, titleVisibility: .visible) {
            Button(L10n.text("Hide These")) { setHidden(shown, true) }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("They stay in Hide or Show Live TV, where they can be shown again."))
        }
        .task(id: check.finishedAt == nil) {
            if !check.running, check.finishedAt == nil { store.checkLiveSources() }
        }
    }

    private func checkSummary(_ check: LiveSourceCheck) -> String {
        guard check.finishedAt != nil else { return L10n.text("Not checked") }
        let failing = check.failing.count
        return failing == 0 ? L10n.text("All responding") : L10n.text("%lld not responding", failing)
    }

    private func setHidden(_ sources: [LiveSource], _ hidden: Bool) {
        withAnimation(.smooth) { store.hiddenLiveSources.setHidden(sources, hidden: hidden) }
    }

    @ViewBuilder
    private func row(_ source: LiveSource) -> some View {
        let outcome = store.liveSourceCheck.outcome(source)
        let hidden = store.hiddenLiveSources.contains(source)
        HStack(spacing: 12) {
            statusIcon(outcome)
            VStack(alignment: .leading, spacing: 2) {
                Text(source.name).lineLimit(1)
                Text(source.url.host() ?? source.url.absoluteString).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(outcomeText(outcome)).font(.caption)
                .foregroundStyle(outcome?.isFailure == true ? AnyShapeStyle(Brand.amber) : AnyShapeStyle(.secondary))
            if hidden { Text(L10n.text("Hidden")).font(.caption).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("liveSourceCheck." + source.id)
    }

    @ViewBuilder
    private func statusIcon(_ outcome: LiveSourceCheck.Outcome?) -> some View {
        if store.liveSourceCheck.running && outcome == nil {
            ProgressView().appControlSize(.small)
        } else if let outcome {
            switch outcome {
            case .working: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed, .timedOut: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Brand.amber)
            case .skipped: Image(systemName: "minus.circle").foregroundStyle(.secondary)
            }
        } else {
            Image(systemName: "circle").foregroundStyle(.secondary)
        }
    }

    private func outcomeText(_ outcome: LiveSourceCheck.Outcome?) -> String {
        guard let outcome else { return store.liveSourceCheck.running ? L10n.text("Checking…") : L10n.text("Not checked") }
        switch outcome {
        case .working(let channels, _): return L10n.text("%lld channels", channels)
        case .failed(let message): return message
        case .timedOut: return L10n.text("No answer in time")
        case .skipped: return L10n.text("Not checked")
        }
    }
}
