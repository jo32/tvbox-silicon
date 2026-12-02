import Foundation
import TVCore
import UserNotifications
#if os(iOS)
import BackgroundTasks
#endif

/// Telling the viewer when a followed series airs new episodes (#1186): a local notification, worked out by
/// comparing the air schedules with the last check's baseline (TVCore's FollowUpdates). The dates are TMDB's —
/// the original network's — so an alert says an episode is out there, not that a given source has it yet.
///
/// Checked when the app comes to the front, the moment that covers most viewing, and on iOS also by a
/// background refresh: whether the system grants that, and when, is out of the app's hands, so it is only ever
/// a second leg and nothing promises an alert's timing.
enum FollowNotifications {
    /// Whether the viewer wants the alerts; the switch lives with the list it belongs to, in the Following
    /// Calendar's menu. Delivery also needs the system's permission, asked for when a series is followed.
    static let alertsEnabledKey = "followUpdateAlertsEnabled"
    static var alertsEnabled: Bool { UserDefaults.standard.object(forKey: alertsEnabledKey) as? Bool ?? true }

    private static let lastCheckKey = "followUpdateLastCheck"
    /// Checks are at most this frequent; the schedules themselves are cached for twelve hours, so a check
    /// usually asks TMDB nothing.
    private static let checkInterval: TimeInterval = 6 * 3600

    #if os(iOS)
    private static var taskIdentifier: String { "\(Bundle.main.bundleIdentifier ?? "com.tvbox.yingxia").followrefresh" }
    #endif

    // MARK: Checking

    /// The one entry point, for the foreground and the background alike. The baseline advances even with the
    /// alerts off or permission denied, so switching them on later never announces old episodes.
    @MainActor static func checkNow(store: Store) async {
        #if os(iOS) || os(macOS)
        let defaults = UserDefaults.standard
        if let last = defaults.object(forKey: lastCheckKey) as? Date, Date().timeIntervalSince(last) < checkInterval { return }
        defaults.set(Date(), forKey: lastCheckKey)
        let shows = store.followedShows.shows
        let schedules = await AirSchedules.shared.schedules(shows.map(\.id))
        let today = AirSchedule.day(Date())
        let result = FollowUpdates.evaluate(shows: shows, schedules: schedules,
                                            baseline: FollowUpdates.loadBaseline(), today: today)
        FollowUpdates.saveBaseline(result.baseline)
        guard alertsEnabled, !result.updates.isEmpty else { return }
        await deliver(result.updates, shows: shows, today: today)
        #endif
    }

    #if os(iOS) || os(macOS)
    private static func deliver(_ updates: [FollowUpdate], shows: [FollowedShow], today: String) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        // A handful of series get a word each; a flood becomes one summary instead of a stack of banners.
        if updates.count > 5 {
            let content = UNMutableNotificationContent()
            content.title = L10n.text("New Episodes")
            content.body = L10n.text("%@ shows have new episodes", String(updates.count))
            content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: "follow-summary-\(today)", content: content, trigger: nil))
            return
        }
        let names = Dictionary(shows.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        for update in updates {
            let content = UNMutableNotificationContent()
            content.title = names[update.showID] ?? ""
            content.body = update.isNewSeason
                ? L10n.text("Season %@", String(update.season)) + " · " + L10n.text("Episode %@", update.range)
                : L10n.text("Episode %@", update.range)
            content.sound = .default
            // One request per state of a series: a later check that finds the same episodes replaces, not repeats.
            try? await center.add(UNNotificationRequest(identifier: "follow-\(update.showID)-\(update.season)-\(update.airedCount)",
                                                         content: content, trigger: nil))
        }
    }

    #endif

    // MARK: Permission

    /// Asks for permission to notify, once, while the viewer's intent is plainest: just after they follow a
    /// series. A refusal is final here — the check reads the setting and stays silent; nothing asks twice.
    static func requestAuthorizationIfNeeded() {
        #if os(iOS) || os(macOS)
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        }
        #endif
    }

    // MARK: Background refresh (iOS)

    #if os(iOS)
    /// Registers the refresh task; the scheduler wants this before the app finishes launching, so the app's
    /// init calls it.
    static func registerBackgroundTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: .main) { task in
            guard let refresh = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
            // The scheduler delivers this handler on the main queue (the `using: .main` above), so the task
            // is only ever touched on the main actor; the compiler cannot see the queue choice, so this one
            // hand-off opts out of the sending check explicitly.
            nonisolated(unsafe) let refreshTask = refresh
            MainActor.assumeIsolated { handle(refreshTask) }
        }
    }

    /// Asks the system for another look in about six hours. Called as the app goes to the background and again
    /// from each run, so the chain survives whatever the system grants.
    static func scheduleBackgroundTask() {
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: checkInterval)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// The run in hand and its work, kept as state (as DownloadsLifecycle keeps its task) rather than captured.
    @MainActor private static var running: BGAppRefreshTask?
    @MainActor private static var work: Task<Void, Never>?

    @MainActor private static func handle(_ task: BGAppRefreshTask) {
        scheduleBackgroundTask()
        running = task
        task.expirationHandler = { Task { @MainActor in expire() } }
        work = Task { @MainActor in
            await checkNow(store: Store.shared)
            finish(success: true)
        }
    }

    /// The system is taking the run back: stop the check and say so, rather than be ended mid-write.
    @MainActor private static func expire() {
        work?.cancel()
        finish(success: false)
    }

    @MainActor private static func finish(success: Bool) {
        running?.setTaskCompleted(success: success)
        running = nil
        work = nil
    }
    #endif
}
