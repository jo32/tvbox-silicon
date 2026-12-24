import AVFoundation
import SwiftUI
import TVCore

/// Stops playback after a while, when the song or episode playing ends, or after a chosen number of them
/// have played to their end (#1157, #1198, #5292, #7285), for people who listen as they fall asleep. One
/// timer for the whole app: music and the video player both obey it. When the time is up the sound fades
/// out over a few seconds and playback pauses where it is, to continue in the morning.
@MainActor @Observable final class SleepTimer {
    enum Mode: Equatable {
        case off
        /// Pauses at this moment.
        case at(Date)
        /// Pauses when the song or episode playing ends.
        case endOfItem
        /// Pauses after this many more songs or episodes have played to their end, the one playing
        /// included. Only a natural end counts down (`itemEnded`): skipping to the next one by hand
        /// leaves the number where it was.
        case afterItems(Int)
    }

    static let shared = SleepTimer()
    /// Posted when the timer runs out: each player fades its sound and pauses.
    static let fired = Notification.Name("SleepTimerFired")
    /// Posted when the mode changes, so the video player stops queueing the next episode.
    static let changed = Notification.Name("SleepTimerChanged")
    /// The choices, in minutes.
    static let durations = [15, 30, 45, 60, 90]
    /// The choices, in songs or episodes. Presets only: no stepper for an arbitrary number (#7285).
    static let itemCounts = [2, 3, 5, 10]
    private(set) var revision = UUID()
    private(set) var mode: Mode = .off
    @ObservationIgnored private var task: Task<Void, Never>?

    var isOn: Bool { mode != .off }
    /// Playback stops at the end of the item playing now, so nothing may queue, preload or crossfade
    /// into the one after it. With more items still to go those guards stay off, and only the last
    /// item is held back.
    var endsWithItem: Bool { mode == .endOfItem || mode == .afterItems(1) }
    /// The minutes picked last, which the menu ticks while they run.
    private(set) var minutes: Int?

    func start(minutes: Int) {
        set(.at(Date().addingTimeInterval(Double(minutes) * 60)), minutes: minutes)
    }

    func stopAtEndOfItem() { set(.endOfItem, minutes: nil) }

    func stopAfterItems(_ count: Int) {
        guard count > 0 else { return }
        set(.afterItems(count), minutes: nil)
    }

    #if DEBUG
    /// `-qaSleepTimer <seconds>` runs out that many seconds after launch; `-qaSleepTimer end` stops at the end of the item.
    func qaStart() {
        guard let value = UserDefaults.standard.string(forKey: "qaSleepTimer") else { return }
        if value == "end" { stopAtEndOfItem() } else if let seconds = Double(value) { set(.at(Date().addingTimeInterval(seconds)), minutes: nil) }
    }
    #endif

    func cancel() { set(.off, minutes: nil) }

    private func set(_ new: Mode, minutes: Int?) {
        task?.cancel(); task = nil
        revision = UUID()
        mode = new; self.minutes = minutes
        Diagnostics.shared.record(.info, "sleep", "timer \(Self.describe(new))")
        NotificationCenter.default.post(name: Self.changed, object: self)
        guard case .at(let deadline) = new else { return }
        task = Task { [weak self] in
            // Sleeping to a moment in a loop survives the clock changing and the app waiting in the background.
            while !Task.isCancelled {
                let left = deadline.timeIntervalSinceNow
                if left <= 0 { break }
                try? await Task.sleep(for: .seconds(min(left, 30)))
            }
            guard !Task.isCancelled, let self else { return }
            self.fire()
        }
    }

    /// A song or episode played to its end: true when the timer was waiting for that end, and has now
    /// stopped playback. With items still to go it counts one down and returns false so playback
    /// moves on as usual; no `changed` is posted, because the guards read `endsWithItem` when they
    /// next decide, and posting here could flip the video player's end action for the item that
    /// just ended, before its queued successor has taken over. Callers reach this only
    /// from a natural end (played out, outro skipped, crossfaded away), never from a manual skip.
    func itemEnded() -> Bool {
        switch mode {
        case .endOfItem, .afterItems(1):
            fire()
            return true
        case .afterItems(let left) where left > 1:
            mode = .afterItems(left - 1)
            Diagnostics.shared.record(.info, "sleep", "timer \(Self.describe(mode))")
            return false
        case .off, .at, .afterItems:
            return false
        }
    }

    private func fire() {
        Diagnostics.shared.record(.info, "sleep", "timer fired")
        task = nil; mode = .off; minutes = nil
        // Players consume the event before Off can re-enable automatic queue advancement.
        NotificationCenter.default.post(name: Self.fired, object: self)
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    /// Time left, for the label: "23:41" or "1:05:00".
    func remaining(at now: Date = Date()) -> String? {
        guard case .at(let deadline) = mode else { return nil }
        let seconds = max(0, Int(deadline.timeIntervalSince(now).rounded(.up)))
        let h = seconds / 3600, m = seconds / 60 % 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// The menu's subtitle: when playback stops ("Until 1:45 AM", which stays true while a menu is open), or "End of Song".
    func status(item: SleepTimerItem) -> String {
        switch mode {
        case .off: L10n.text("Off")
        case .at(let deadline): L10n.text("Until %@", deadline.formatted(date: .omitted, time: .shortened))
        case .endOfItem: item.title
        case .afterItems(1): item.title
        case .afterItems(let left): item.afterTitle(left)
        }
    }

    /// The badge's text: the time left, ticking, or "End of Song".
    func countdown(item: SleepTimerItem, at now: Date) -> String {
        remaining(at: now) ?? item.title
    }

    static func label(minutes: Int) -> String {
        minutes < 60 || minutes % 60 != 0
            ? L10n.text("%d Minutes", minutes)
            : (minutes == 60 ? L10n.text("1 Hour") : L10n.text("%d Hours", minutes / 60))
    }

    private static func describe(_ mode: Mode) -> String {
        switch mode {
        case .off: "off"
        case .at(let date): "at +\(Int(date.timeIntervalSinceNow))s"
        case .endOfItem: "end of item"
        case .afterItems(let left): "after \(left) items"
        }
    }
}

/// What "the end" means in the menu: the song for music, the episode for video.
enum SleepTimerItem {
    case song, episode
    var title: String { self == .song ? L10n.text("End of Song") : L10n.text("End of Episode") }
    /// "After 3 Episodes": the count choices, and how many are still to go while they run.
    func afterTitle(_ count: Int) -> String {
        self == .song ? L10n.text("After %d Songs", count) : L10n.text("After %d Episodes", count)
    }
}

#if !os(tvOS)
/// A video player's live countdown. Only timed mode needs a clock; item-based modes
/// retain their existing labels in the timer menu. A passive label never intercepts seek gestures.
struct VideoSleepTimerCountdown: View {
    private var timer: SleepTimer { .shared }

    var body: some View {
        if case .at = timer.mode {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if let remaining = timer.remaining(at: context.date) {
                    Label(remaining, systemImage: "moon.zzz.fill")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.35), in: Capsule())
                        .accessibilityLabel(L10n.text("Sleep Timer"))
                        .accessibilityValue(remaining)
                }
            }
            .allowsHitTesting(false)
            .accessibilityIdentifier("player.sleepTimerCountdown")
        }
    }
}

/// The Sleep Timer submenu, for the music player's and the video player's menus.
struct SleepTimerMenu: View {
    var item: SleepTimerItem
    /// Live channels never end, so they have no "End of Episode".
    var offersEnd = true
    /// The choices alone, as a list on the player panel's page (`PlayerPanel`), without the submenu around them.
    var inline = false
    private var timer: SleepTimer { .shared }

    var body: some View {
        if inline { picker } else { menu }
    }

    private var picker: some View {
        Picker(L10n.text("Sleep Timer"), selection: selection) {
            Text(L10n.text("Off")).tag(Choice.off)
            ForEach(SleepTimer.durations, id: \.self) { Text(SleepTimer.label(minutes: $0)).tag(Choice.minutes($0)) }
            if offersEnd {
                Text(item.title).tag(Choice.endOfItem)
                ForEach(SleepTimer.itemCounts, id: \.self) { Text(item.afterTitle($0)).tag(Choice.afterItems($0)) }
            }
        }
        .pickerStyle(.inline)
    }

    private var menu: some View {
        Menu {
            picker
        } label: {
            Label {
                Text(L10n.text("Sleep Timer"))
                if timer.isOn { Text(timer.status(item: item)) }
            } icon: {
                MenuIcon.image(timer.isOn ? "moon.zzz.fill" : "moon.zzz")
            }
        }
        .accessibilityIdentifier("sleepTimer.menu")
    }

    private enum Choice: Hashable { case off, minutes(Int), endOfItem, afterItems(Int) }

    private var selection: Binding<Choice> {
        Binding {
            switch timer.mode {
            case .off: .off
            case .at: timer.minutes.map(Choice.minutes) ?? .off
            case .endOfItem: .endOfItem
            // The last one left reads as End of Song/Episode, which is what it now is; a remainder
            // between presets ticks nothing, and the status line carries the exact number.
            case .afterItems(1): .endOfItem
            case .afterItems(let left): .afterItems(left)
            }
        } set: { choice in
            switch choice {
            case .off: timer.cancel()
            case .minutes(let minutes): timer.start(minutes: minutes)
            case .endOfItem: timer.stopAtEndOfItem()
            case .afterItems(let count): timer.stopAfterItems(count)
            }
        }
    }
}

/// The time left, ticking, with the moon: shown while a timer runs. A tap opens the same choices.
struct SleepTimerBadge: View {
    var item: SleepTimerItem
    /// On a light ground (the Studio skin), where the white capsule would vanish.
    var onLight = false
    private var timer: SleepTimer { .shared }

    var body: some View {
        if timer.isOn {
            Menu {
                SleepTimerMenu(item: item)
                Button(L10n.text("Turn Off Sleep Timer"), menuIcon: "xmark") { timer.cancel() }
            } label: {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Label(timer.countdown(item: item, at: context.date), systemImage: "moon.zzz.fill")
                        .font(.caption.weight(.semibold)).monospacedDigit().lineLimit(1)
                }
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(onLight ? Color.primary.opacity(0.08) : Color.white.opacity(0.1), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("Sleep Timer"))
            .accessibilityValue(timer.status(item: item))
            .accessibilityIdentifier("sleepTimer.badge")
            .transition(.opacity.combined(with: .scale(scale: 0.9)))
        }
    }
}
#endif

#if canImport(UIKit)
extension SleepTimer {
    /// The Sleep Timer submenu for AVKit's transport bar on Apple TV, and other UIKit menus.
    func uiMenu(item: SleepTimerItem, offersEnd: Bool = true) -> UIMenu {
        let title = L10n.text("Sleep Timer") + (isOn ? " · " + status(item: item) : "")
        var options: [UIMenuElement] = [UIAction(title: L10n.text("Off"), state: mode == .off ? .on : .off) { _ in SleepTimer.shared.cancel() }]
        for minutes in Self.durations {
            let on = self.minutes == minutes && isOn
            options.append(UIAction(title: Self.label(minutes: minutes), state: on ? .on : .off) { _ in SleepTimer.shared.start(minutes: minutes) })
        }
        if offersEnd {
            options.append(UIAction(title: item.title, state: endsWithItem ? .on : .off) { _ in SleepTimer.shared.stopAtEndOfItem() })
            for count in Self.itemCounts {
                options.append(UIAction(title: item.afterTitle(count), state: mode == .afterItems(count) ? .on : .off) { _ in
                    SleepTimer.shared.stopAfterItems(count)
                })
            }
        }
        return UIMenu(title: title, image: UIImage(systemName: isOn ? "moon.zzz.fill" : "moon.zzz"), children: options)
    }
}
#endif
