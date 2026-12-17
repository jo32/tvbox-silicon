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
