#if os(iOS) || os(macOS)
import SwiftUI
import TVCore
import UserNotifications

/// What a tap on the app's own alerts opens (#9110): the work the alert is about, so a reminder leads to the page it can
/// be watched from instead of merely the app. Every alert about a work carries its key in `userInfo`
/// ("movie:693134", "tv:1399", the same `FollowedShow.key` the list is kept by); a summary of several alerts carries
/// none and opens nothing in particular.
///
/// The centre's delegate is the app's own, installed as the app starts: before this, a tap brought the app forward and
/// nothing else, and an alert arriving while the app was open was never shown at all.
@MainActor final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRouter()

    /// The `userInfo` key of the work an alert is about, as `FollowedShow.key` spells it.
    nonisolated static let key = "work"

    /// Makes this the centre's delegate. Called as the app starts, before the first alert can be tapped.
    static func install() { UNUserNotificationCenter.current().delegate = shared }

    /// An alert whose moment has come while the app is open still shows: the viewer asked for it when they followed the
    /// work, and the page it opens is not what they were looking at.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                           willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await open(response.notification.request.content.userInfo[Self.key] as? String)
    }

    /// Opens the work's page. An alert about a work no longer followed, or one without a work (a summary), leaves
    /// Discover on screen, which is where every work here was followed from.
    private func open(_ key: String?) async {
        guard let key else { return }
        // A tap that started the app arrives before the scene has its store: wait for it a moment rather than drop it.
        var store = AppLinkBridge.store
        var waited = 0
        while store == nil, waited < 30 {
            try? await Task.sleep(for: .milliseconds(100))
            store = AppLinkBridge.store
            waited += 1
        }
        guard let store else { return }
        guard let show = store.followedShows.show(key) else {
            try? AgentNavigator.open(.discover, in: store)
            return
        }
        try? await AgentNavigator.push(Route { AnyView(DiscoverDetailView(item: show.catalogItem)) }, in: .discover, store: store)
    }
}
#endif
