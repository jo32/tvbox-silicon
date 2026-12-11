#if os(iOS)
import ActivityKit
import Foundation
import WidgetData

/// Owns the single playback Live Activity shared by music lyrics and video subtitles.
@MainActor
final class PlaybackLiveActivity {
    static let shared = PlaybackLiveActivity()

    private var activity: Activity<PlaybackActivityAttributes>?
    private var sourceID: String?
    private var pendingSourceID: String?
    private var last: PlaybackActivityAttributes.ContentState?
    private var queue: Task<Void, Never>?
    private var cleaned = false

    private init() {
        cleaned = true
        enqueue { [weak self] in
            for other in Activity<PlaybackActivityAttributes>.activities where other.id != self?.activity?.id {
                await other.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    func sync(enabled: Bool, sourceID: String, title: String, subtitle: String, kind: String,
              line: String, next: String, playing: Bool, hasContent: Bool, pending: Bool) {
        if let activity, activity.activityState == .ended || activity.activityState == .dismissed {
            self.activity = nil
            self.sourceID = nil
            last = nil
        }
        let prefix = kind + ":"
        guard enabled, playing else {
            end(matchingPrefix: prefix)
            return
        }
        if pending {
            if let activity, let current = self.sourceID {
                if current.hasPrefix(prefix) {
                    update(activity, sourceID: sourceID,
                           state: .init(title: title, subtitle: subtitle, kind: kind, line: "", next: "", isPlaying: true))
                } else {
                    end(matchingPrefix: String(current.prefix(while: { $0 != ":" })) + ":")
                    pendingSourceID = sourceID
                }
            } else {
                pendingSourceID = sourceID
            }
            return
        }
        guard hasContent else {
            end(matchingPrefix: prefix)
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = PlaybackActivityAttributes.ContentState(
            title: title, subtitle: subtitle, kind: kind, line: line, next: next, isPlaying: playing)
        if let activity {
            update(activity, sourceID: sourceID, state: state)
            return
        }
        do {
            let started = try Activity.request(
                attributes: PlaybackActivityAttributes(),
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil)
            activity = started
            self.sourceID = sourceID
            pendingSourceID = nil
            last = state
            cleaned = false
            sweepOthers()
        } catch {
            // Keep activity nil so a later sync can retry; never end an existing one here.
        }
    }

    func end(matchingPrefix prefix: String) {
        if pendingSourceID?.hasPrefix(prefix) == true { pendingSourceID = nil }
        guard let activity else {
            if !cleaned {
                cleaned = true
                sweepOthers()
            }
            return
        }
        guard sourceID?.hasPrefix(prefix) == true else { return }
        self.activity = nil
        sourceID = nil
        last = nil
        cleaned = true
        enqueue {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        sweepOthers()
    }

    private func update(_ activity: Activity<PlaybackActivityAttributes>, sourceID: String,
                        state: PlaybackActivityAttributes.ContentState) {
        self.sourceID = sourceID
        pendingSourceID = nil
        guard state != last else { return }
        last = state
        enqueue {
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
    }

    private func sweepOthers() {
        enqueue { [weak self] in
            for other in Activity<PlaybackActivityAttributes>.activities where other.id != self?.activity?.id {
                await other.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = queue
        queue = Task {
            await previous?.value
            await work()
        }
    }
}
#else
@MainActor
final class PlaybackLiveActivity {
    static let shared = PlaybackLiveActivity()
    func sync(enabled: Bool, sourceID: String, title: String, subtitle: String, kind: String,
              line: String, next: String, playing: Bool, hasContent: Bool, pending: Bool) {}
    func end(matchingPrefix prefix: String) {}
}
#endif
