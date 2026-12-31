import GroupActivities
import SwiftUI
import TVCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// SharePlay for a room: everyone on the FaceTime call, or in the Messages conversation, comes into the same room with one tap
/// on Join. The room's own server keeps the picture together and carries the chat, so people on the call and people with the
/// link watch side by side, and it works the same with every player engine.
struct WatchTogetherActivity: GroupActivity {
    static let activityIdentifier = "com.jo32.yingxia.watch-together"
    let code: String
    /// Lets the people on the call in without a Yingxia account.
    let pass: String
    let title: String
    let subtitle: String?

    var metadata: GroupActivityMetadata {
        var data = GroupActivityMetadata()
        data.type = .watchTogether
        data.title = title
        data.subtitle = subtitle
        data.fallbackURL = WatchRoomService.home.appending(path: code)
        #if os(tvOS)
        data.supportsContinuationOnTV = true
        #endif
        return data
    }
}

@MainActor @Observable final class WatchSharePlay {
    static let shared = WatchSharePlay()
    /// Builds get the `com.apple.developer.group-session` entitlement with GROUP_ACTIVITIES=YES (Info.plist
    /// `YingxiaGroupActivities`) once the App IDs and profiles have the capability. Without it, SharePlay isn't offered.
    static let supported = (Bundle.main.object(forInfoDictionaryKey: "YingxiaGroupActivities") as? String)?.uppercased() == "YES"

    private(set) var active = false
    /// On a FaceTime call: SharePlay starts at once instead of asking who to call.
    @ObservationIgnored private let calls = GroupStateObserver()
    @ObservationIgnored private var session: GroupSession<WatchTogetherActivity>?
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private var watching: Task<Void, Never>?

    /// From launch on: someone on the call pressed Play Together, or this viewer did.
    func listen(_ store: Store) {
        guard Self.supported, listening == nil else { return }
        listening = Task { [weak self, weak store] in
            for await session in WatchTogetherActivity.sessions() {
                guard let self, let store else { return }
                self.take(session, store)
            }
        }
    }

    private func take(_ session: GroupSession<WatchTogetherActivity>, _ store: Store) {
        self.session = session
        active = true
        session.join()
        WatchTogether.shared.join(session.activity.code, pass: session.activity.pass, store: store)
        watching?.cancel()
        watching = Task { [weak self] in
            for await state in session.$state.values {
                if case .invalidated = state {
                    guard let self, self.session === session else { return }
                    self.session = nil
                    self.active = false
                    return
                }
            }
        }
    }

    private var activity: WatchTogetherActivity? {
        let together = WatchTogether.shared
        guard let room = together.room, !room.pass.isEmpty else { return nil }
        return WatchTogetherActivity(code: room.code, pass: room.pass, title: ContentText.display(room.title.name), subtitle: room.title.isLive ? L10n.text("LIVE") : WatchTogether.episodeText(room.title))
    }

    /// The SharePlay button: the call this device is on, or the system's sheet to start one.
    func begin() {
        guard Self.supported, !active, let activity else { return }
        if calls.isEligibleForGroupSession {
            Task {
                do { _ = try await activity.activate() } catch { Diagnostics.shared.failure("watch", "SharePlay", error) }
            }
            return
        }
        #if os(iOS)
        guard let sheet = try? GroupActivitySharingController(activity), var top = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        top.present(sheet, animated: true)
        #elseif os(macOS)
        guard let sheet = try? GroupActivitySharingController(activity) else { return }
        NSApp.keyWindow?.contentViewController?.presentAsSheet(sheet)
        #else
        Task { _ = try? await activity.activate() }
        #endif
    }

    /// The host leaving ends it for the call; anyone else only leaves it.
    func end(everyone: Bool) {
        guard let session else { return }
        if everyone { session.end() } else { session.leave() }
        self.session = nil
        active = false
    }
}
