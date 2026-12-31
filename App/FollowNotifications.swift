import SwiftUI
import TVCore
import UserNotifications
#if os(iOS)
import BackgroundTasks
#endif

/// Telling the viewer when a followed series airs new episodes (#1186): a local notification, worked out by
/// comparing the air schedules with the last check's baseline (TVCore's FollowUpdates). The dates are TMDB's —
/// the original network's — so an alert says an episode is out there, not that a given source has it yet.
///
/// The coming two weeks' alerts are handed to the system ahead of time (`planAhead`), so they come with the app closed.
/// What the plan didn't know (a date TMDB added late) is found when the app comes to the front, and on iOS also by a
/// background refresh: whether the system grants that, and when, is out of the app's hands.
///
/// A movie favorited before it opens is announced the same way, on its day (#9110, `FilmReleases`).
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
        await refreshFilmDates(store: store)
        let shows = store.followedShows.shows
        let schedules = await AirSchedules.shared.schedules(shows.map(\.id))
        let today = AirSchedule.day(Date())
        // The planned alerts that came are no news.
        let baseline = FollowUpdates.counting(FollowUpdates.loadPlan(), into: FollowUpdates.loadBaseline(), now: Date())
        let result = FollowUpdates.evaluate(shows: shows, schedules: schedules, baseline: baseline, today: today)
        FollowUpdates.saveBaseline(result.baseline)
        guard alertsEnabled, !result.updates.isEmpty else { return }
        await deliver(result.updates, shows: shows, today: today)
        #endif
    }

    #if os(iOS) || os(macOS)
    /// Asks Coming Soon for the days of the favorited movies still to come: a day moves, and a favorite another device
    /// added comes without one. Not asked with nothing favorited.
    @MainActor static func refreshFilmDates(store: Store) async {
        guard !store.followedTitles.titles.isEmpty, let items = try? await TMDBUpcoming.list() else { return }
        noteFilmDates(items, store: store)
    }

    @MainActor static func noteFilmDates(_ items: [TMDBCatalog.Item], replacing: Bool = true, store: Store) {
        let old = FilmReleases.load()
        let new = FilmReleases.updated(old, from: items, favorites: Set(store.followedTitles.titles.map(\.id)), replacing: replacing)
        if new != old { FilmReleases.save(new) }
    }

    private static let filmPlanKey = "filmReleasePlan"

    /// The favorited movies' reminders, in place of the ones the system had.
    @MainActor private static func planFilms(store: Store, allowed: Bool) async {
        let center = UNUserNotificationCenter.current(), defaults = UserDefaults.standard
        center.removePendingNotificationRequests(withIdentifiers: defaults.stringArray(forKey: filmPlanKey) ?? [])
        let reminders = allowed ? FilmReleases.reminders(store.followedTitles.titles, dates: FilmReleases.load(), now: Date()) : []
        defaults.set(reminders.map { "film-\($0.id)" }, forKey: filmPlanKey)
        for reminder in reminders {
            let content = UNMutableNotificationContent()
            content.title = ContentText.display(reminder.name)
            content.body = L10n.text("In theaters today")
            content.sound = .default
            content.userInfo = [workKey: "movie:\(reminder.id)"]
            let time = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour], from: reminder.date)
            try? await center.add(UNNotificationRequest(identifier: "film-\(reminder.id)", content: content,
                                                         trigger: UNCalendarNotificationTrigger(dateMatching: time, repeats: false)))
        }
    }

    @MainActor private static var planning: Task<Void, Never>?

    /// Hands the coming days' alerts to the system, in place of the ones it had: after each check, when the followed
    /// list or the switch changes, and as the app leaves the screen. One at a time, each with the list as it is then.
    @MainActor static func planAhead(store: Store) async {
        let earlier = planning
        let task = Task { @MainActor in
            await earlier?.value
            await plan(store: store)
        }
        planning = task
        await task.value
    }

    /// The system's permission was refused, as the last plan found it: nothing then promises a reminder.
    @MainActor private(set) static var refused = false

    @MainActor private static func plan(store: Store) async {
        let shows = store.followedShows.shows
        let schedules = alertsEnabled ? await AirSchedules.shared.schedules(shows.map(\.id)) : [:]
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        refused = settings.authorizationStatus == .denied
        let now = Date(), old = FollowUpdates.loadPlan()
        // What came is written down before the plan that says so is replaced.
        let baseline = FollowUpdates.counting(old, into: FollowUpdates.loadBaseline(), now: now)
        FollowUpdates.saveBaseline(baseline)
        center.removePendingNotificationRequests(withIdentifiers: old.flatMap { [identifier($0.update), summaryIdentifier($0.day)] })
        let allowed = alertsEnabled && (settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional)
        await planFilms(store: store, allowed: allowed)
        guard allowed else { return FollowUpdates.savePlan([]) }
        let alerts = FollowUpdates.plan(shows: shows, schedules: schedules, baseline: baseline, now: now)
        FollowUpdates.savePlan(alerts)
        let names = names(shows)
        for (day, alerts) in Dictionary(grouping: alerts, by: \.day) {
            guard let date = alerts.first?.date() else { continue }
            let time = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour], from: date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: time, repeats: false)
            if alerts.count > ownAlerts {
                try? await center.add(UNNotificationRequest(identifier: summaryIdentifier(day), content: summary(alerts.count), trigger: trigger))
                continue
            }
            for alert in alerts {
                try? await center.add(UNNotificationRequest(identifier: identifier(alert.update), content: content(alert.update, names: names),
                                                             trigger: trigger))
            }
        }
    }

    /// A handful of series get a word each; a flood becomes one summary instead of a stack of banners.
    private static let ownAlerts = FollowUpdates.ownAlertLimit

    /// One request per state of a series: a later check that finds the same episodes replaces, not repeats.
    private static func identifier(_ update: FollowUpdate) -> String { "follow-\(update.showID)-\(update.season)-\(update.airedCount)" }
    private static func summaryIdentifier(_ day: String) -> String { "follow-summary-\(day)" }

    private static func names(_ shows: [FollowedShow]) -> [Int: String] {
        Dictionary(shows.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    private static func summary(_ count: Int) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = L10n.text("New Episodes")
        content.body = L10n.text("%@ shows have new episodes", String(count))
        content.sound = .default
        return content
    }

    private static func content(_ update: FollowUpdate, names: [Int: String]) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = names[update.showID] ?? ""
        content.body = update.isNewSeason
            ? L10n.text("Season %@", String(update.season)) + " · " + L10n.text("Episode %@", update.range)
            : L10n.text("Episode %@", update.range)
        content.sound = .default
        content.userInfo = [workKey: "tv:\(update.showID)"]
        return content
    }

    private static func deliver(_ updates: [FollowUpdate], shows: [FollowedShow], today: String) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        if updates.count > ownAlerts {
            try? await center.add(UNNotificationRequest(identifier: summaryIdentifier(today), content: summary(updates.count), trigger: nil))
            return
        }
        let names = names(shows)
        for update in updates {
            try? await center.add(UNNotificationRequest(identifier: identifier(update), content: content(update, names: names), trigger: nil))
        }
    }

    #endif

    // MARK: While the app is open

    #if os(iOS) || os(macOS)
    /// Shows the alerts while the app is in front, when most checks run: the system drops a notification that comes
    /// then unless the app says to show it, so what a check found at opening was never seen (#9801). Called at launch.
    static func showWhileOpen() { UNUserNotificationCenter.current().delegate = OpenAppAlerts.shared }

    /// The title an alert is about ("movie:603", "tv:1399"), in its `userInfo`.
    private static let workKey = "work"

    @MainActor private static func open(_ work: String) async {
        // A tap that started the app comes before its store is there.
        for _ in 0..<50 where AppLinkBridge.store == nil { try? await Task.sleep(for: .milliseconds(100)) }
        guard let store = AppLinkBridge.store,
              let item = store.followedTitles.titles.first(where: { $0.key == work })?.catalogItem
                ?? store.followedShows.shows.first(where: { $0.key == work })?.catalogItem else { return }
        try? await AgentNavigator.push(Route { AnyView(DiscoverDetailView(item: item)) }, in: .discover, store: store)
    }

    private final class OpenAppAlerts: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
        static let shared = OpenAppAlerts()
        /// Without the sound: something may be playing.
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
            completionHandler([.banner, .list])
        }
        /// A tap opens the title the alert is about (#9110); a summary of several only opens the app.
        func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                    withCompletionHandler completionHandler: @escaping () -> Void) {
            let work = response.notification.request.content.userInfo[workKey] as? String
            completionHandler()
            if let work { Task { @MainActor in await open(work) } }
        }
    }
    #endif

    // MARK: Permission

    /// Asks for permission to notify, once, while the viewer's intent is plainest: just after they follow a
    /// series, or favorite a movie still to come. A refusal is final here — the check reads the setting and stays silent; nothing asks twice.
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
            await planAhead(store: Store.shared)
            // Podcasts' new episodes ride the same run, after the series (#8219): one task, one schedule.
            await PodcastNotifications.checkNow(store: Store.shared)
            // And the Bookshelf's and favorite comics' new chapters (#8139).
            await ShelfNotifications.checkNow()
            // And favorited live rooms that came on air (#11044), when the viewer asked for those alerts.
            await LiveRoomNotifications.checkNow(store: Store.shared)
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

/// Telling the reader when a book on the Bookshelf or a favorite comic gets new chapters (#8139): off until turned on in
/// Settings › Watch Now. It runs at the follow check's moments, as `PodcastNotifications` does: when the app comes to the
/// front, and on iOS inside the follow check's background refresh. What the Novels and Comics pages find while they're
/// open shows on their covers and isn't announced as well.
@MainActor enum ShelfNotifications {
    static let alertsEnabledKey = "shelfUpdateAlertsEnabled"
    static var alertsEnabled: Bool { UserDefaults.standard.bool(forKey: alertsEnabledKey) }

    private static let lastCheckKey = "shelfUpdateLastCheck"
    private static let nextBookKey = "shelfUpdateNextBook"
    private static let checkInterval: TimeInterval = 6 * 3600
    /// Books asked about in one check, three at a time; a longer shelf takes turns.
    private static let booksPerCheck = 40
    /// This many get a notification of their own in one check; the rest share one.
    private static let ownAlerts = 5

    private static var running = false
    private static var announced = 0
    private static var sending: [Task<Void, Never>] = []

    /// The switch, already saved: asks for permission as it's turned on.
    static func changed(_ enabled: Bool) {
        guard enabled else { return }
        FollowNotifications.requestAuthorizationIfNeeded()
    }

    static func checkNow() async {
        #if os(iOS) || os(macOS)
        guard alertsEnabled, !running, !Task.isCancelled else { return }
        let defaults = UserDefaults.standard
        if let last = defaults.object(forKey: lastCheckKey) as? Date, Date().timeIntervalSince(last) < checkInterval { return }
        running = true
        defer { running = false }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        announced = 0
        sending = []
        // Side by side, so a slow book source doesn't use up the comics' share of a background run.
        async let books: Void = checkBooks()
        async let comics: Void = checkComics()
        _ = await (books, comics)
        if !Task.isCancelled { defaults.set(Date(), forKey: lastCheckKey) }
        if announced > ownAlerts {
            let content = UNMutableNotificationContent()
            content.title = L10n.text("New Chapters")
            content.body = L10n.text("%@ more books and comics have new chapters", String(announced - ownAlerts))
            content.sound = .default
            send(content, id: "shelf-summary-\(Int(Date().timeIntervalSince1970 / 3600))")
        }
        for task in sending { await task.value }
        sending = []
        #endif
    }

    #if os(iOS) || os(macOS)
    private static func checkBooks() async {
        guard Incognito.remembers(.novels) else { return }
        let store = NovelStore.shared, defaults = UserDefaults.standard
        let books = store.shelf.map(\.book).filter { !NovelLibrary.isLocal($0) }
        let generation = store.shelfGeneration
        guard !books.isEmpty else { return }
        let start = defaults.integer(forKey: nextBookKey) % books.count
        var queue = (0..<min(booksPerCheck, books.count)).map { books[(start + $0) % books.count] }[...]
        var answered = 0
        await withTaskGroup(of: (NovelBook, [NovelChapter]).self) { group in
            func next() {
                guard !Task.isCancelled, let book = queue.popFirst() else { return }
                group.addTask { (book, (try? await NovelBooks.shared.checkChapters(book)) ?? []) }
            }
            for _ in 0..<3 { next() }
            for await (book, chapters) in group {
                // Nor past a profile switch (#7599).
                guard !Task.isCancelled, store.shelfGeneration == generation else { break }
                answered += 1
                if let entry = store.syncChapters(chapters, for: book) {
                    announce("novel-\(entry.id)-\(entry.chapterCount)", title: entry.book.name, newChapters: entry.newChapters)
                }
                next()
            }
            group.cancelAll()
        }
        defaults.set((start + answered) % books.count, forKey: nextBookKey)
    }

    private static func checkComics() async {
        guard Incognito.remembers(.manga) else { return }
        await MangaStore.shared.checkUpdatesForAlerts { comic, newChapters, count in
            announce("manga-\(comic.identity)-\(count)", title: comic.title, newChapters: newChapters)
        }
    }

    /// At once, not at the end: a background run can be cut short, and what it found is no longer news to the next.
    private static func announce(_ id: String, title: String, newChapters: Int) {
        guard alertsEnabled else { return }
        announced += 1
        guard announced <= ownAlerts else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = L10n.text("%lld new chapters", newChapters)
        content.sound = .default
        send(content, id: id)
    }

    private static func send(_ content: UNMutableNotificationContent, id: String) {
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        sending.append(Task { try? await UNUserNotificationCenter.current().add(request) })
    }
    #endif
}

/// Telling the viewer when a favorited live room comes on air (#11044): a local notification, worked out by
/// comparing `LiveStatusProbe`'s answers with the last check's baseline (`LiveOnAirTransitions`). It runs at the
/// follow check's moments and no others — when the app comes to the front, and on iOS inside the follow check's
/// background refresh — so there is no second background task and no polling of its own: an alert can come a
/// while after the room started, and only for rooms a platform answers for (`LiveStatusProbe.probes`); playlist
/// channels are never asked. Off unless the viewer turns it on in Favorites' View Options; turning it on takes
/// the baseline silently, so rooms already broadcasting are not announced.
@MainActor enum LiveRoomNotifications {
    static let alertsEnabledKey = "liveRoomAlertsEnabled"
    static var alertsEnabled: Bool { UserDefaults.standard.bool(forKey: alertsEnabledKey) }

    private static let baselineKey = "liveRoomAlertsBaseline"
    private static let lastCheckKey = "liveRoomAlertsLastCheck"
    /// Checks are at most this frequent in the foreground; the probe keeps an answer for five minutes, and a
    /// room's stream lookup is the platform's own call, not a cheap one.
    private static let checkInterval: TimeInterval = 15 * 60
    /// The most rooms one check asks about, in favorites order; past that the rest wait for a later check.
    private static let mostRooms = 30
    /// This many get a notification of their own in one check; the rest share one.
    private static let ownAlerts = 3

    /// The View Options switch: turning it on asks for notification permission while the intent is plainest,
    /// and forgets the old baseline and check time so the next check starts from what is on air then.
    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: alertsEnabledKey)
        UserDefaults.standard.removeObject(forKey: baselineKey)
        UserDefaults.standard.removeObject(forKey: lastCheckKey)
        if enabled { FollowNotifications.requestAuthorizationIfNeeded() }
    }

    static func checkNow(store: Store) async {
        #if os(iOS) || os(macOS)
        guard alertsEnabled else { return }
        let defaults = UserDefaults.standard
        if let last = defaults.object(forKey: lastCheckKey) as? Date, Date().timeIntervalSince(last) < checkInterval { return }
        defaults.set(Date(), forKey: lastCheckKey)
        let rooms = Array(store.favorites.liveChannels.filter(LiveStatusProbe.probes).prefix(mostRooms))
        guard !rooms.isEmpty else { return }
        var current: [(channel: Channel, status: LiveStatusProbe.Status?)] = []
        for room in rooms {
            current.append((room, await LiveStatusProbe.shared.probe(room, evenWhenBadgesOff: true)))
        }
        let previous = (defaults.dictionary(forKey: baselineKey) as? [String: String] ?? [:])
            .compactMapValues { LiveStatusProbe.Status(rawValue: $0) }
        let result = LiveOnAirTransitions.evaluate(previous: previous, current: current)
        defaults.set(result.baseline.mapValues(\.rawValue), forKey: baselineKey)
        guard !result.started.isEmpty else { return }
        await deliver(result.started)
        #endif
    }

    #if os(iOS) || os(macOS)
    private static func deliver(_ started: [Channel]) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        if started.count > ownAlerts {
            let content = UNMutableNotificationContent()
            content.title = L10n.text("Live TV")
            content.body = L10n.text("%lld favorite live rooms are on air", started.count)
            content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: "live-room-summary", content: content, trigger: nil))
            return
        }
        for room in started {
            let content = UNMutableNotificationContent()
            content.title = room.name
            content.body = L10n.text("This live room is on air now")
            content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: "live-room-\(room.url.absoluteString)",
                                                        content: content, trigger: nil))
        }
    }
    #endif
}
