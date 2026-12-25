import Foundation
import TVCore
import UserNotifications
#if os(iOS)
import BackgroundTasks
#endif

/// Telling the viewer when a followed series airs new episodes (#1186) and when a followed film opens (#9110): a local
/// notification, worked out by comparing the air schedules with the last check's baseline (TVCore's `FollowUpdates`), and
/// the followed films' opening days with theirs (TVCore's `ReleaseUpdates`). The dates are TMDB's — the original
/// network's — so an alert says an episode is out there, or a film is out, not that a given source has it yet.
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

    /// The one entry point, for the foreground and the background alike. Each baseline advances even with the
    /// alerts off or permission denied, so switching them on later never announces an old episode or a film that
    /// opened while the alerts were off.
    @MainActor static func checkNow(store: Store) async {
        #if os(iOS) || os(macOS)
        let defaults = UserDefaults.standard
        if let last = defaults.object(forKey: lastCheckKey) as? Date, Date().timeIntervalSince(last) < checkInterval { return }
        defaults.set(Date(), forKey: lastCheckKey)
        let today = AirSchedule.day(Date())
        // Only the series: the list holds the followed films too (#9110), and a film has no episodes to schedule.
        let shows = store.followedShows.series
        let schedules = await AirSchedules.shared.schedules(shows.map(\.id))
        let result = FollowUpdates.evaluate(shows: shows, schedules: schedules,
                                            baseline: FollowUpdates.loadBaseline(), today: today)
        FollowUpdates.saveBaseline(result.baseline)
        // The films' own check (#9110), on the same run and its own baseline: an opening day is not an episode.
        let releases = ReleaseUpdates.evaluate(films: store.followedShows.films, baseline: ReleaseUpdates.loadBaseline(), today: today)
        ReleaseUpdates.saveBaseline(releases.baseline)
        guard alertsEnabled else { return }
        if !result.updates.isEmpty { await deliver(result.updates, shows: shows, today: today) }
        if !releases.updates.isEmpty { await deliver(releases.updates, films: store.followedShows.films, today: today) }
        #endif
    }

    /// Told when a followed film opens (#9110), once, on its opening day; a tap opens its page (`NotificationRouter`).
    #if os(iOS) || os(macOS)
    private static func deliver(_ updates: [ReleaseUpdate], films: [FollowedShow], today: String) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        // A handful of films get a word each; a flood becomes one summary instead of a stack of banners.
        if updates.count > 5 {
            let content = UNMutableNotificationContent()
            content.title = L10n.text("Now in Theaters")
            content.body = L10n.text("%@ films open today", String(updates.count))
            content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: "release-summary-\(today)", content: content, trigger: nil))
            return
        }
        let names = Dictionary(films.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        for update in updates {
            let content = UNMutableNotificationContent()
            content.title = names[update.movieID] ?? ""
            content.body = L10n.text("Out today")
            content.sound = .default
            // One request per film and opening day: a later check that finds the same day replaces, not repeats.
            content.userInfo = [NotificationRouter.key: "movie:\(update.movieID)"]
            try? await center.add(UNNotificationRequest(identifier: "release-\(update.movieID)-\(update.date)", content: content,
                                                        trigger: nil))
        }
    }
    #endif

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
            // A tap opens the series' page (`NotificationRouter`).
            content.userInfo = [NotificationRouter.key: "tv:\(update.showID)"]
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
            // Podcasts' new episodes ride the same run, after the series (#8219): one task, one schedule.
            await PodcastNotifications.checkNow(store: Store.shared)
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

/// Telling the listener when a subscribed podcast publishes new episodes (#8219), as followed series do
/// (`FollowNotifications`, #1186): a local notification, worked out by comparing the episodes the podcast library
/// fetched with the last check's baseline (TVCore's `PodcastUpdates`).
///
/// It runs at the follow check's moments and no others: when the app comes to the front, and on iOS inside the follow
/// check's background refresh, one after the other, so there is no second background task or schedule. The feeds are
/// fetched four at a time, only when the listener has opted in.
@MainActor enum PodcastNotifications {
    static let alertsEnabledKey = "podcastUpdateAlertsEnabled"
    static var alertsEnabled: Bool { UserDefaults.standard.bool(forKey: alertsEnabledKey) }

    private static let lastCheckKey = "podcastUpdateLastCheck"
    /// Checks are at most this frequent, as the follow check's are.
    private static let checkInterval: TimeInterval = 6 * 3600

    private static var work: Task<Void, Never>?
    private static var active: Bool { alertsEnabled && Incognito.remembers && !Task.isCancelled }

    static func setEnabled(_ enabled: Bool, store: Store) {
        work?.cancel()
        work = nil
        clear()
        guard enabled else { return }
        Task { await checkNow(store: store, requestPermission: true) }
    }

    private static func clear() {
        PodcastUpdates.saveBaseline([:], to: .standard)
        UserDefaults.standard.removeObject(forKey: lastCheckKey)
    }

    static func checkNow(store: Store, requestPermission: Bool = false) async {
        #if os(iOS) || os(macOS)
        guard active, work == nil, store.podcasts.isSaved else { return }
        let task = Task { await run(store.podcasts, requestPermission: requestPermission) }
        work = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if work == task { work = nil }
        #endif
    }

    #if os(iOS) || os(macOS)
    private static func authorized() async -> Bool {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return active && (settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional)
    }

    private static func run(_ library: PodcastLibrary, requestPermission: Bool) async {
        guard active else { return }
        if requestPermission {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        }
        guard active else { return }
        guard await authorized(), !library.shows.isEmpty else {
            if active { clear() }
            return
        }
        let defaults = UserDefaults.standard
        if let last = defaults.object(forKey: lastCheckKey) as? Date, Date().timeIntervalSince(last) < checkInterval { return }
        guard let updates = await PodcastUpdates.scan(shows: library.shows, defaults: defaults, now: Date(),
                                                      allowed: { active }, read: { await library.alertEpisodes($0) }),
              active else { return }
        guard await authorized() else { if active { clear() }; return }
        defaults.set(Date(), forKey: lastCheckKey)
        await deliver(updates.filter { library.show($0.feed)?.isEnabled == true })
    }

    private static func deliver(_ updates: [PodcastUpdate]) async {
        guard active else { return }
        let center = UNUserNotificationCenter.current()
        // A handful of shows get a word each; more become one summary instead of a stack of banners.
        if updates.count > 5 {
            let content = UNMutableNotificationContent()
            content.title = L10n.text("New Episodes")
            content.body = L10n.text("%@ podcasts have new episodes", String(updates.count))
            content.sound = .default
            let newest = updates.compactMap { $0.episodes.first?.published }.max() ?? Date()
            try? await center.add(UNNotificationRequest(identifier: "podcast-summary-\(Int(newest.timeIntervalSince1970))",
                                                         content: content, trigger: nil))
            return
        }
        for update in updates {
            guard await authorized() else { return }
            guard let first = update.episodes.first else { continue }
            let content = UNMutableNotificationContent()
            // The show's and the episode's names only: never the feed's address.
            content.title = update.show
            content.body = update.episodes.count == 1
                ? first.title
                : L10n.text("%@ and %@ more", first.title, String(update.episodes.count - 1))
            content.sound = .default
            // One request per show and newest episode: a later check that finds the same episode replaces, not repeats.
            try? await center.add(UNNotificationRequest(identifier: "podcast-\(PodcastUpdates.key(update.id))-\(PodcastUpdates.key(first.guid))",
                                                         content: content, trigger: nil))
        }
    }
    #endif
}
