import SwiftUI
import TVCore

@main struct TVBoxApp: App {
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @State private var store = Store.shared
    #else
    @State private var store = Store()
    #endif
    @State private var updates = Updates()
    @State private var announcements = Announcements()
    /// Made with the app, so a holiday's theme is on from the first frame.
    @State private var festivals = Festivals.shared
    /// The assistant (App/Agent), shown on Watch Now and Discover once turned on in Settings.
    @State private var assistant = AssistantController()
    #if os(iOS)
    /// An Apple TV's Douyin code, scanned with the Camera.
    @State private var douyinHandoff: DouyinHandoff.Link?
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif
    #if os(iOS) || os(macOS)
    /// A link or an opened file that asks to add a subscription, waiting for the viewer to agree (#167, #983).
    /// Apple TV opens no links or files.
    @State private var subscriptionRequest: SubscriptionImportRequest?
    /// Copy from iPhone or iPad: the QR code another device shows opens this sheet, which sends this device's backup.
    @State private var backupTransfer: BackupTransferLink?
    /// A live plugin source link (`yingxia://install-source`), opened in Live Plugins.
    @State private var pluginSourceLink: LivePluginSourceLink?
    /// A link to a subtitle source, a danmaku server or a badge pack, waiting for the viewer to agree (#7416).
    @State private var settingImport: SettingImportLink?
    @AppStorage(FollowNotifications.alertsEnabledKey) private var followAlerts = true
    #endif
    init() {
        // First: an Apple TV whose preferences a live plugin's channel list made too big stopped at every launch, at the
        // first save of anything (#8059, #8064).
        LivePluginStorage.moveLongValuesAtLaunch()
        // Then the lists of hidden and arranged sources, which grow with them.
        UserDefaults.packLongListsAtLaunch()
        #if os(tvOS)
        Task.detached(priority: .utility) { LivePluginStorage.recordLargePreferences() }
        #endif
        #if os(macOS)
        // Use thin overlay scrollers app-wide. With "Show scroll bars: Always" or a mouse attached,
        // AppKit otherwise draws wide legacy scrollers that crowd poster grids and the episode rail.
        // The app's own defaults domain takes precedence over the global setting.
        UserDefaults.standard.set("WhenScrolling", forKey: "AppleShowScrollBars")
        // Frames an earlier build saved under a name that changed at every launch: ~6 KB a launch, never read again.
        StaleWindowFrames.remove()
        #endif
        #if os(iOS)
        PadAppOnMac.keepSearchFromCrashing()
        PadAppOnMac.keepPictureInPictureFromCrashing()
        _ = MusicRemoteControl.shared
        // A widget's music button can start the app in the background: its intent needs the store before any scene.
        WidgetBridge.connect(Store.shared)
        DownloadsLifecycle.install()
        // The follow-update check's background leg registers before launch ends, as the scheduler requires.
        FollowNotifications.registerBackgroundTask()
        #endif
        #if os(iOS) || os(macOS)
        FollowNotifications.showWhileOpen()
        #endif
        SubtitleTranslationSetup.install()
        // Sign-ins an older build saved in plain text go into the Keychain now, not only when next used (#3782).
        Task.detached(priority: .utility) { SecretMigration.run() }
        // Prepared plugins cleared while they were running go now, before one starts.
        Task.detached(priority: .utility) { PluginCache.finishClearing() }
        // Comic pages coloured days ago and not read since.
        Task.detached(priority: .utility) { MangaColoredPages.device.trim() }
        // The badge pack in Settings, fetched and saved for the player (BadgePacks).
        BadgePacks.refreshAtLaunch()
    }
    var body: some Scene {
        // An id, so the Mac saves the window's frame under a name that stays the same from one launch to the next
        // ("main"): without one, the name held addresses that change at every launch (StaleWindowFrames).
        WindowGroup(id: "main") {
            // Store, Updates and Announcements go in last, below: sheets attached here show outside RootView.
            RootView()
                // Opening another profile starts every page again, so none of the last profile's stays on screen (#1456).
                .id(store.profile.id)
                // App Lock and Profile Lock (#2978, #3000): outside the id, so the lock outlasts a profile switch.
                .appLock(store)
                #if !os(tvOS)
                // tvOS draws plain buttons and section links in the tint, so it keeps the neutral default.
                .modifier(ThemeTint())
                #endif
                .task { Diagnostics.shared.record(.info, "app", "Application scene opened") }
                #if os(macOS)
                // History is written in the background; quitting waits for the last position to reach the disk.
                .onAppear { [store] in PlaybackHistoryLifecycle.saveOnTermination({ store.playbackHistory }, favorites: { store.favorites }) }
                // The main window comes back the size and place it was left at (#1060).
                .background { MacWindowFrameAutosave() }
                #endif
                .task { await ErrorReports.shared.start() }
                // Discover's kept lists, read in the background now so the page opens complete, not built up under the viewer.
                .task { if !store.hiddenSections.contains(.discover) { DiscoverPreload.start() } }
                #if os(iOS) || os(macOS)
                // Home Screen and desktop widgets (Docs/widgets.md): their buttons and links, and the snapshots they show.
                .task {
                    WidgetBridge.connect(store)
                    #if DEBUG
                    if await WidgetGalleryQA.runIfAsked() { return }
                    #endif
                    WidgetPublisher.shared.attach(store)
                    #if DEBUG
                    await WidgetGalleryQA.openLinkIfAsked(store)
                    #endif
                }
                #endif
                .task {
                    #if DEBUG
                    if QALaunch.section != nil || QALaunch.page != nil { await QALaunch.start(store); return }
                    #endif
                    await store.restoreSubscription()
                    // Watch Now's kept rows and homes, read in the background so its first frame has covers (#8845).
                    WatchNowPreload.start(store)
                    // After the saved subscriptions load, so the ones another device added load beside them.
                    store.cloudSync?.start()
                    // A daily WebDAV backup that is due (#3057): checked here and on leaving the app, never on a timer.
                    BackupCenter.shared.backUpIfDue(store)
                }
                .task {
                    #if DEBUG
                    if QALaunch.section != nil, UserDefaults.standard.string(forKey: "qaReleaseFeed") == nil { return }
                    #endif
                    // Builds before 1.1 recorded no version, so earlier use shows as a saved subscription.
                    await updates.launched(returning: UserDefaults.standard.string(forKey: "subscriptionAddress") != nil)
                }
                .task {
                    #if DEBUG
                    if QALaunch.section != nil, UserDefaults.standard.string(forKey: "qaMessageFeed") == nil { return }
                    #endif
                    await announcements.check()
                }
                .task { await festivals.check() }
                #if os(tvOS) || os(macOS)
                .task { BilibiliCastController.shared.start(store) }
                .onChange(of: store.extrasUnlocked) { _, unlocked in if unlocked { BilibiliCastController.shared.start(store) } }
                #endif
                #if os(tvOS) || os(macOS)
                .task { PlayOnController.shared.start(store) }
                #endif
                #if os(macOS)
                // The song in Control Centre and on the keyboard's media keys, and Space for play and pause (#5412, #6115).
                .task {
                    MusicRemoteControl.install(store)
                    MacPlaybackKeys.install(store)
                }
                #endif
                #if os(tvOS)
                // The Top Shelf's rows, and the yingxia://widget links its posters open (#3686).
                .topShelf(store)
                #endif
                #if os(macOS)
                // The Dock icon picked in Settings › App Icon; the bundle's own shows until here.
                .task { AppIcons.shared.apply() }
                // Floating Lyrics (#5169): a window over other apps while a song plays, once switched on.
                .task { MusicFloatingLyricsWindow.shared.start(store) }
                #if DEBUG
                // `-qaAppearance dark|light` draws the app in that appearance whatever the Mac's is, for screenshots.
                .task {
                    if let look = UserDefaults.standard.string(forKey: "qaAppearance") {
                        NSApp.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua)
                    }
                }
                #endif
                #elseif os(iOS)
                // Floating Lyrics (#5169): Picture in Picture while a song plays in the background, once switched on.
                .task { MusicPictureLyrics.shared.start(store) }
                #endif
                #if os(iOS)
                // Both links carry the app's one scheme, and only the action's host tells them apart.
                .onOpenURL { url in
                    if WidgetBridge.handle(url, store: store) { return }
                    // yingxia://transfer, from another device's Copy from iPhone or iPad code.
                    if let link = BackupTransferLink(url) { backupTransfer = link; return }
                    // yingxia://search, source, play and continue (#6550, #3142).
                    if AppLinkBridge.handle(url, store: store) { return }
                    if MusicImportLink.handle(url, store: store) { return }
                    // A video or song from the share sheet or Open In plays (#2755); a .json, .m3u, .txt, .py or .js file
                    // adds a subscription (the document types in project.yml).
                    if Store.playsOpenedFile(url) { store.playLocalFile(url) }
                    // Copied away from the main thread: see `OpenedSubscriptionFile.open`.
                    else if url.isFileURL { Task { if let file = await OpenedSubscriptionFile.open(url) { subscriptionRequest = .file(file) } } }
                    else if let link = DouyinHandoff.Link(url) { douyinHandoff = link }
                    else if let link = SettingImportLink(url) { settingImport = link }
                    else if let link = SubscriptionImportLink(url) { subscriptionRequest = .link(link) }
                    else if let link = LivePluginSourceLink(url), store.extrasUnlocked { pluginSourceLink = link }
                }
                .sheet(item: $pluginSourceLink) { link in LivePluginSourceSheet(link: link).environment(store) }
                .sheet(item: $douyinHandoff) { DouyinHandoffView(link: $0) }
                .sheet(item: $subscriptionRequest) { SubscriptionImportView(request: $0) }
                .sheet(item: $settingImport) { SettingImportView(link: $0) }
                .sheet(item: $backupTransfer) { BackupSendView(link: $0) }
                #elseif os(macOS)
                .onOpenURL { url in
                    if WidgetBridge.handle(url, store: store) { return }
                    // yingxia://transfer, from another device's Copy from iPhone or iPad code.
                    if let link = BackupTransferLink(url) { backupTransfer = link; return }
                    // yingxia://search, source, play and continue (#6550, #3142).
                    if AppLinkBridge.handle(url, store: store) { return }
                    if MusicImportLink.handle(url, store: store) { return }
                    // A file opened with Yingxia from Finder (the document types in project.yml): a video or song plays (#2755).
                    if Store.playsOpenedFile(url) { store.playLocalFile(url) }
                    // Copied away from the main thread: see `OpenedSubscriptionFile.open`.
                    else if url.isFileURL { Task { if let file = await OpenedSubscriptionFile.open(url) { subscriptionRequest = .file(file) } } }
                    else if let link = SettingImportLink(url) { settingImport = link }
                    else if let link = SubscriptionImportLink(url) { subscriptionRequest = .link(link) }
                    else if let link = LivePluginSourceLink(url), store.extrasUnlocked { pluginSourceLink = link }
                }
                .sheet(item: $pluginSourceLink) { link in LivePluginSourceSheet(link: link).environment(store) }
                .sheet(item: $subscriptionRequest) { SubscriptionImportView(request: $0) }
                .sheet(item: $settingImport) { SettingImportView(link: $0) }
                .sheet(item: $backupTransfer) { BackupSendView(link: $0) }
                // Without this, every link opened a second main window, and the sheet showed in both.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                #endif
                // A launch that ends while active, without passing through here, crashed or was ended.
                .onChange(of: scenePhase, initial: true) { _, phase in ErrorReports.shared.onScreen(phase == .active) }
                // Sign-ins another device saved through iCloud Keychain meanwhile are read again.
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { SecretStores.refresh() }
                }
                // Songs played wait on the device and go to the music charts together (MusicListenReporter).
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background { MusicListenReporter.shared.flush() } else if phase == .active { MusicListenReporter.shared.flushIfDue() }
                    // Books read likewise, for the profile.
                    if phase != .inactive { ReadingReporter.shared.flush() }
                    if phase == .background { YearLogStore.shared.save() }
                }
                // The year on this device, for the recap: what the histories know, once the launch is over.
                .task {
                    YearLogStore.shared.records = { Profiles.shared.current.isMain }
                    PlaybackHistory.shared.year = .shared
                    MusicLibrary.shared.year = .shared
                    try? await Task.sleep(for: .seconds(20))
                    YearLogStore.shared.seedFromHistories()
                }
                // A day of use earns a point while signed in (Settings › Account).
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active { Task { await AccountStore.shared.markActiveDay() } }
                }
                // A Telegram sign-in the bot confirmed while the app was away is claimed on return (#5918).
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active { AccountStore.shared.resumeTelegram() }
                }
                .onChange(of: Incognito.shared.sessionID) { _, _ in DiscoverSources.discardStaleSearches() }
                // A followed series may have aired new episodes since the last look (#1186), and a subscribed
                // podcast published some (#8219): one check after the other.
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active {
                        Task {
                            await FollowNotifications.checkNow(store: store)
                            #if os(iOS) || os(macOS)
                            await FollowNotifications.planAhead(store: store)
                            #endif
                            await PodcastNotifications.checkNow(store: store)
                            await ShelfNotifications.checkNow()
                        }
                    }
                }
                #if os(iOS) || os(macOS)
                .onChange(of: store.followedShows.shows.map(\.id)) { _, _ in Task { await FollowNotifications.planAhead(store: store) } }
                .onChange(of: store.followedTitles.titles.map(\.id)) { _, _ in Task { await FollowNotifications.planAhead(store: store) } }
                .onChange(of: followAlerts) { _, _ in Task { await FollowNotifications.planAhead(store: store) } }
                #endif
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background {
                        #if os(iOS) || os(macOS)
                        // The permission asked for on following a series may have been answered since.
                        Task { await FollowNotifications.planAhead(store: store) }
                        WidgetPublisher.shared.flush()
                        #endif
                        #if os(iOS) || os(tvOS)
                        PlaybackHistoryLifecycle.enterBackground(history: store.playbackHistory)
                        #else
                        Task { await store.playbackHistory.flushPersistence() }
                        #endif
                        Task { _ = await Diagnostics.shared.snapshot(); ErrorReports.shared.save() }
                        // The lists saved off the main actor (favorites, the music library, the
                        // bookshelf) are on disk before the app is suspended.
                        MusicLibrary.shared.flush()
                        store.favorites.waitForPendingWrites()
                        NovelStore.shared.flushShelf()
                        store.cloudSync?.flushPending()
                        BackupCenter.shared.backUpIfDue(store)
                    }
                    if phase == .active {
                        Task { await ErrorReports.shared.sendIfDue() }
                        // Another viewer may have taken over the Apple TV: ask iCloud for what changed (#584).
                        store.cloudSync?.refresh()
                        // The device's language is changed in System Settings, with the app away, and the notification
                        // that says so does not always come: read it again on the way back (#9171).
                        LanguageWatch.shared.read()
                    }
                    #if os(tvOS) || os(macOS)
                    // Phones only see the TV while the app is open.
                    if phase == .background { BilibiliCastController.shared.stop() }
                    if phase == .active { BilibiliCastController.shared.start(store) }
                    #endif
                    #if os(tvOS)
                    // As for Bilibili casts: other devices only see the TV while the app is open.
                    if phase == .background { PlayOnController.shared.stop() }
                    if phase == .active { PlayOnController.shared.start(store) }
                    #endif
                    #if !os(macOS)
                    if phase == .background { DownloadsLifecycle.enteredBackground() }
                    if phase == .active { DownloadsLifecycle.becameActive() }
                    if phase == .background { BackgroundMemory.enteredBackground(store) }
                    if phase == .active { BackgroundMemory.becameActive() }
                    #endif
                    #if os(iOS)
                    // Ask for the follow-update check's next background look as the app leaves.
                    if phase == .background { FollowNotifications.scheduleBackgroundTask() }
                    #endif
                    // Apple TV and Mac sessions run for days; look again when the app comes back.
                    if phase == .active { Task { await updates.check(); await announcements.check(); await festivals.check() } }
                }
                #if os(tvOS)
                .preferredColorScheme(.dark)
                #endif
                #if os(macOS)
                .frame(minWidth: 920, minHeight: 640)
                #endif
                // Outside every modifier above, so the import and Douyin sheets get them too: on RootView alone, a
                // yingxia://import link stopped the app ("No Observable object of type Store found", TestFlight 49-51).
                .environment(store).environment(updates).environment(announcements).environment(assistant)
                .modifier(AppLocale())
        }
        #if os(macOS)
        .defaultSize(width: 1240, height: 820)
        .commands {
            CommandGroup(after: .appInfo) {
                if Updates.channel != .none {
                    Button(L10n.text("Check for Updates…")) { Task { await updates.check(manual: true) } }
                        .disabled(updates.checking)
                }
            }
            // File › Open File… plays a video or song from this Mac (#2755).
            CommandGroup(after: .newItem) {
                Button(L10n.text("Open File…")) {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = false
                    panel.allowsMultipleSelection = false
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    store.playLocalFile(url)
                }
                .keyboardShortcut("o")
            }
            // Window › Floating Lyrics (#5169), beside the Mini Player; also in Music Settings and the song's menu.
            CommandGroup(before: .windowList) {
                Button(L10n.text("Mini Player")) { store.music.windows.showMini(store) }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                    .disabled(store.music.track == nil)
                MusicFloatingLyricsMenuItems()
                Divider()
            }
            // Playback, as Apple Music's Controls menu (#6115): the song playing, from anywhere in the app.
            CommandMenu(L10n.text("Playback")) { MacPlaybackMenu(store: store) }
            // ⌘Q held for a moment, with Hold ⌘Q to Quit on (#6078).
            CommandGroup(replacing: .appTermination) {
                Button(L10n.text("Quit %@", MacHoldToQuit.appName)) { MacHoldToQuit.quit() }
                    .keyboardShortcut("q")
            }
        }
        #endif
    }
}

#if os(iOS)
final class AppDelegate: NSObject, UIApplicationDelegate {
    /// The player's rotate button narrows this to landscape (see PlayerOrientation).
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated { PlayerOrientation.mask }
    }
}
#endif

#if !os(tvOS)
/// What a `yingxia://import?url=` link opens: the subscription it names, and the viewer's agreement. A page
/// can point at a subscription, but nothing is downloaded before Add (#167).
#if os(iOS) || os(macOS)
/// Live Plugins in a sheet, adding the linked source.
struct LivePluginSourceSheet: View {
    let link: LivePluginSourceLink
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            LivePluginsView(initialSource: link.source)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 560)
        #endif
    }
}
#endif

/// What asks to add a subscription: a web page's link, or a file opened with the app.
enum SubscriptionImportRequest: Identifiable {
    case link(SubscriptionImportLink)
    case file(OpenedSubscriptionFile)
    var id: String {
        switch self {
        case .link(let link): "link " + link.id
        case .file(let file): "file " + file.id
        }
    }
}

/// A file handed to the app by the share sheet, Open In or Finder (#983). It is copied as soon as it arrives (`open`): the permission to
/// read it may not last, and Open In's own copy in Documents/Inbox shouldn't stay behind.
struct OpenedSubscriptionFile: Identifiable, Sendable {
    let id = UUID().uuidString
    let name: String
    /// The copy in the temporary folder, under the file's own name, which the subscription is named after.
    let copy: URL?
    /// Why the file couldn't be read.
    let failure: String?

    init?(_ url: URL) {
        guard url.isFileURL else { return nil }
        name = url.lastPathComponent
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let folder = URL.temporaryDirectory.appending(path: "OpenedFiles/" + id, directoryHint: .isDirectory)
        do {
            let data = try ImportedFiles.read(url)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appending(path: url.lastPathComponent)
            try data.write(to: target, options: .atomic)
            copy = target; failure = nil
        } catch {
            Diagnostics.shared.failure("subscription", "open file ext=\(url.pathExtension)", error)
            copy = nil; failure = L10n.text("Import failed: %@", error.localizedDescription)
        }
        if url.pathComponents.suffix(3).first == "Inbox" { try? FileManager.default.removeItem(at: url) }
    }

    /// The file at `url` copied off the main thread, or nil when `url` isn't a file. Reading it can wait a long time (an iCloud
    /// Drive file is downloaded first, through a file coordinator): on the main thread that wait ended the app by the
    /// 10 s scene-update watchdog (8BADF00D in `ImportedFiles.read` from `onOpenURL`, report 89b31c5b36f5).
    static func open(_ url: URL) async -> OpenedSubscriptionFile? {
        guard url.isFileURL else { return nil }
        return await Task.detached(priority: .userInitiated) { OpenedSubscriptionFile(url) }.value
    }

    /// Removes the temporary copy; an added subscription keeps its own (`ImportedFiles`).
    func discard() {
        if let copy { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
    }
}

struct SubscriptionImportView: View {
    let request: SubscriptionImportRequest
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var adding = false
    @State private var failure: String?
    /// The page this is to `ImportConflictDialog`: a question about a picked file's name shows here only (#1682).
    @State private var conflictPresenter = UUID()
    /// What the import added, shown before the sheet closes: a directory's subscriptions arrive switched off.
    @State private var added: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: symbol)
                    .font(.system(size: 40)).foregroundStyle(Brand.accent)
                    .frame(maxWidth: .infinity)
                Text(L10n.text("Add This Subscription?"))
                    .font(.title3.weight(.bold)).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 10) {
                    switch request {
                    case .link(let link):
                        field(L10n.text("Subscription URL"), link.address.absoluteString)
                        if let name = link.name { field(L10n.text("Name"), name) }
                    case .file(let file):
                        field(L10n.text("File"), file.name)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentPanel(cornerRadius: 16)
                // Gone once the result shows, which the half-height sheet then has room for.
                if added == nil {
                    Text(note)
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(Brand.amber)
                }
                if let added {
                    Label(added, systemImage: "checkmark.circle.fill")
                        .font(.callout).foregroundStyle(.green)
                }
                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background { Backdrop() }
            .navigationTitle(L10n.text("Subscription"))
            .toolbar {
                if added == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L10n.text("Cancel")) { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if added != nil { Button(L10n.text("Done")) { dismiss() }.fontWeight(.semibold) }
                    // Settings may be importing already, and the store takes one import at a time.
                    else if adding || store.importing { ProgressView() }
                    else { Button(L10n.text("Add"), action: add).fontWeight(.semibold).disabled(unreadable) }
                }
            }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
        .onAppear { if case .file(let file) = request, let reason = file.failure { failure = reason } }
        .onDisappear { if case .file(let file) = request { file.discard() } }
        // A file named like one already added asks Replace or Keep Both (#1682).
        .importConflictDialog(presenter: conflictPresenter)
    }

    /// An opened file that couldn't be read, which there is nothing to add from.
    private var unreadable: Bool {
        if case .file(let file) = request { return file.copy == nil }
        return false
    }

    private var symbol: String {
        if case .file = request { return "doc.badge.plus" }
        return "link.badge.plus"
    }

    private var note: String {
        switch request {
        case .link: L10n.text("A page can only ask: Yingxia adds this subscription after you agree, never on its own.")
        case .file: L10n.text("Yingxia keeps its own copy of this file. Later changes to the original don't reach the app; open it again to update it.")
        }
    }

    private func field(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(.callout).lineLimit(3).truncationMode(.middle).textSelection(.enabled)
        }
    }

    private func add() {
        adding = true; failure = nil
        store.importConflicts.start(conflictPresenter) {
            switch request {
            case .link(let link): await store.importSubscription(address: link.address.absoluteString, name: link.name)
            case .file(let file):
                // Cancelling the question about a clashing name adds nothing: the page stays as it was, with Add (#1682).
                if let copy = file.copy, await store.importSubscriptionFile(copy, presenter: conflictPresenter) == .cancelled {
                    adding = false
                    return
                }
            }
            adding = false
            // Settings shows these too; here they say what did or did not arrive.
            if let error = store.importError { failure = error } else { added = store.notice ?? L10n.text("Done") }
        }
    }
}

/// What a `yingxia://import?type=` link opens (#7416): the subtitle source, danmaku server or badge pack it names. Nothing
/// is fetched or saved before Add, as with a subscription's link.
struct SettingImportView: View {
    let link: SettingImportLink
    @Environment(\.dismiss) private var dismiss
    @StoredSetting(BadgePack.addressKey) private var badgePack = BadgePack.defaultAddress
    @State private var adding = false
    @State private var added = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: symbol)
                    .font(.system(size: 40)).foregroundStyle(Brand.accent)
                    .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.text("Address")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(link.address.absoluteString).font(.callout).lineLimit(3).truncationMode(.middle).textSelection(.enabled)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentPanel(cornerRadius: 16)
                if let note, !added { Text(note).font(.footnote).foregroundStyle(.secondary) }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Brand.amber)
                }
                if added {
                    Label(L10n.text("Done"), systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(.green)
                }
                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background { Backdrop() }
            .navigationTitle(title)
            .toolbar {
                if !added {
                    ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if added { Button(L10n.text("Done")) { dismiss() }.fontWeight(.semibold) }
                    else if adding { ProgressView() }
                    else { Button(L10n.text(replaces ? "Replace" : "Add")) { Task { await add() } }.fontWeight(.semibold) }
                }
            }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
        .interactiveDismissDisabled(adding)
    }

    /// There is one badge pack at a time, so another's address takes its place.
    private var replaces: Bool { link.kind == .badges && !badgePack.isEmpty }

    private var title: String {
        switch link.kind {
        case .subtitle: L10n.text("Subtitle Sources")
        case .danmaku: L10n.text("Danmaku Service")
        case .badges: L10n.text("Badge Pack")
        }
    }

    private var symbol: String {
        switch link.kind {
        case .subtitle: "captions.bubble.fill"
        case .danmaku: "text.bubble.fill"
        case .badges: "tag.fill"
        }
    }

    /// The notes these have on their own Settings pages.
    private var note: String? {
        switch link.kind {
        case .subtitle: SubtitleSourcesView.addNote
        case .danmaku: DanmakuService.serversNote
        // Any other style draws its own tags, so the pack would seem not to have been added.
        case .badges: L10n.text("The badges show when the style in Video Tag Style is Badges.")
        }
    }

    private func add() async {
        adding = true; failure = nil
        defer { adding = false }
        do {
            switch link.kind {
            case .subtitle: try await SubtitleSourceLibrary.shared.add(address: link.address)
            // Saved without a test, as one typed in Settings is (#4492).
            case .danmaku:
                let server = try DanmakuService.normalized(link.address.absoluteString)
                try DanmakuService.save(servers: DanmakuService.servers() + [server])
            case .badges:
                // The pack in use stays unless this address really gives one.
                guard await BadgePacks.shared.refresh(link.address) else { failure = L10n.text("This badge pack can't be read."); return }
                badgePack = link.address.absoluteString
            }
            added = true
        } catch {
            failure = link.kind == .subtitle ? L10n.text("The source wasn't added. %@", error.localizedDescription) : error.localizedDescription
        }
    }
}
#endif

#if os(macOS)
/// Brings the main window back the size and in the place it was left at (#1060). `.defaultSize` still decides the
/// very first launch.
private struct MacWindowFrameAutosave: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { MainWindowFrameView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Keeps the main window's frame itself. A frame autosave name isn't enough: SwiftUI's windows save their frame only
/// under SwiftUI's own name (made from the content's type, so it changes from build to build) and never read it back;
/// `saveFrame(usingName:)` writes nothing for them. Their frame comes back only through state restoration, which
/// macOS skips while "Close windows when quitting an application" is on, as it is by default.
private final class MainWindowFrameView: NSView {
    private static let key = "mainWindow.frame"
    /// The window whose frame is kept: the first main window. Another one (⌘N) opens where macOS puts it.
    private static weak var owner: NSWindow?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        #if DEBUG
        // QA runs share the app's defaults (`-qaIsolatedData` moves files, not defaults): they mustn't move or resize the
        // owner's window next time, nor start from wherever it was left.
        if UserDefaults.standard.bool(forKey: "qaIsolatedData") { return }
        #endif
        if let owner = Self.owner, owner !== window, owner.isVisible || owner.isMiniaturized { return }
        Self.owner = window
        // A turn later: SwiftUI gives the new window its default size after this view joins it.
        DispatchQueue.main.async { [weak self] in self?.restore() }
    }

    private func restore() {
        guard let window, Self.owner === window else { return }
        // AppKit moves a frame saved on a display that's no longer connected onto one that is. When macOS has
        // restored the window itself, this is the frame it already has.
        if let saved = UserDefaults.standard.string(forKey: Self.key) { window.setFrame(from: saved) }
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(save), name: name, object: window)
        }
    }

    @objc private func save(_ notification: Notification) {
        // Full screen ends with the window back at its own frame, which is saved then.
        guard let window, Self.owner === window, !window.styleMask.contains(.fullScreen) else { return }
        UserDefaults.standard.set(window.frameDescriptor, forKey: Self.key)
    }
}
#endif

#if os(macOS)
/// The menu bar's Playback menu (#6115), as Apple Music's Controls menu: the song playing, while no video plays (the
/// player window has its own keys). Space isn't a key equivalent here: a menu item would take every space typed into a
/// text field, so `MacPlaybackKeys` handles it.
struct MacPlaybackMenu: View {
    let store: Store
    var body: some View {
        let music = store.music
        let playing = music.track != nil && store.playing == nil
        Button(L10n.text(music.phase == .playing ? "Pause" : "Play")) { music.toggle() }
            .disabled(!playing)
        Divider()
        Button(L10n.text("Next Song")) { MacPlaybackKeys.unlessEditing(#selector(NSResponder.moveToRightEndOfLine(_:))) { music.next() } }
            .keyboardShortcut(.rightArrow, modifiers: .command)
            .disabled(!playing || !music.canAdvance)
        Button(L10n.text("Previous Song")) { MacPlaybackKeys.unlessEditing(#selector(NSResponder.moveToLeftEndOfLine(_:))) { music.previous() } }
            .keyboardShortcut(.leftArrow, modifiers: .command)
            .disabled(!playing)
        Button(L10n.text("Go to Current Song")) { music.windows.showPlayer(store) }
            .keyboardShortcut("l", modifiers: .command)
            .disabled(!playing)
        Divider()
        Button(L10n.text("Volume Up")) {
            MacPlaybackKeys.unlessEditing(#selector(NSResponder.moveToBeginningOfDocument(_:))) { music.volume = MacPlaybackKeys.volume(music.volume, by: 0.1) }
        }
        .keyboardShortcut(.upArrow, modifiers: .command)
        .disabled(!playing)
        Button(L10n.text("Volume Down")) {
            MacPlaybackKeys.unlessEditing(#selector(NSResponder.moveToEndOfDocument(_:))) { music.volume = MacPlaybackKeys.volume(music.volume, by: -0.1) }
        }
        .keyboardShortcut(.downArrow, modifiers: .command)
        .disabled(!playing)
        Divider()
        if let track = music.track {
            let liked = store.favorites.contains(.music(track))
            Button(L10n.text(liked ? "Remove from Favorites" : "Add to Favorites")) { store.favorites.toggle(.music(track)) }
                .disabled(!playing)
        }
    }
}

/// Space plays and pauses the song (#6115) where it isn't typed: not in a text field, a reader (whose Space turns the
/// page), a sheet or a panel, and not while a video plays (the player window has its own Space).
@MainActor enum MacPlaybackKeys {
    private static var monitor: Any?

    static func install(_ store: Store) {
        guard monitor == nil else { return }
        // Local monitors run on the main thread; the event only passes through, so it need not be Sendable.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak store] event in
            nonisolated(unsafe) let event = event
            let taken = MainActor.assumeIsolated { () -> Bool in
                let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
                guard let store, event.keyCode == 49, modifiers.isEmpty, !event.isARepeat,
                      store.playing == nil, store.music.track != nil, !store.hidesSidebar,
                      let window = event.window, window.isKeyWindow, !(window is NSPanel), window.attachedSheet == nil,
                      !(window.firstResponder is NSText) else { return false }
                store.music.toggle()
                return true
            }
            return taken ? nil : event
        }
    }

    /// The player's volume a tenth up or down, kept to tenths.
    static func volume(_ volume: Double, by step: Double) -> Double {
        min(1, max(0, ((volume + step) * 10).rounded() / 10))
    }

    /// ⌘ and an arrow move the insertion point in a text field: there the menu's shortcut does that instead.
    static func unlessEditing(_ move: Selector, _ action: () -> Void) {
        if NSApp.currentEvent?.type == .keyDown, let text = NSApp.keyWindow?.firstResponder as? NSTextView {
            text.doCommand(by: move)
        } else {
            action()
        }
    }
}

#endif

#if !os(macOS)
/// Gives back the memory idle plugin runtimes hold once the app has stayed in the background a while. iOS ends
/// suspended apps when it needs memory, the largest first, and a suspended app hears no memory warning to free
/// anything: 680 such exits on 249 installs of build 93 in three days (MetricKit, d86271715134), with a few hundred MB
/// of idle Java heap after a Global Search over plugin sources. Not while something plays: a listening source's next
/// episode, or a video's, still needs its plugin. A video left paused, or sound that stops while the app is away, plays
/// nothing: iOS suspends the app then as well. A quick switch to another app and back keeps them open.
@MainActor enum BackgroundMemory {
    static let delay: Duration = .seconds(10)
    private static var task: UIBackgroundTaskIdentifier = .invalid
    private static var pending: Task<Void, Never>?
    /// Counts up each time the app leaves or comes back, so a change seen for an earlier visit does nothing.
    private static var visit = 0
    /// Left with nothing playing, so iOS may have suspended the app and taken its listening sockets.
    private static var mayHaveSlept = false

    static func enteredBackground(_ store: Store) {
        mayHaveSlept = store.playing == nil && !store.videoFloats && !store.music.isPlaying
        visit += 1
        releaseOnceQuiet(store, visit: visit)
    }

    /// Whether sound or picture goes on with the app away, here or on a TV that fetches it through this device.
    private static func playsOn(_ store: Store) -> Bool {
        if store.music.isPlaying { return true }
        guard store.playing != nil || store.videoFloats else { return false }
        #if os(iOS)
        if CastController.shared.device != nil { return true }
        #endif
        guard let session = store.videoSession else { return true }
        return !session.paused || session.player.isExternalPlaybackActive
    }

    /// Releases it all after `delay` without playback, and looks again whenever playback stops or starts meanwhile.
    private static func releaseOnceQuiet(_ store: Store, visit: Int) {
        guard visit == self.visit else { return }
        let plays = withObservationTracking { playsOn(store) } onChange: {
            // Told just before the change: read it after.
            Task { @MainActor in releaseOnceQuiet(store, visit: visit) }
        }
        guard !plays, task == .invalid else { return }
        let id = UIApplication.shared.beginBackgroundTask(withName: "Release plugin memory") { end(nil) }
        guard id != .invalid else { return }
        task = id
        pending = Task {
            try? await Task.sleep(for: delay)
            if !Task.isCancelled, !playsOn(store) { await release(store) }
            end(id)
        }
    }

    private static func release(_ store: Store) async {
        // A paused video that comes through a plugin's own server needs that plugin again on Play.
        let video = store.playing != nil || store.videoFloats ? store.videoSession : nil
        let needsPlugin = await video?.playsThroughPlugin() ?? false
        // A paused cloud video's chunks behind the player: up to 320 MB are kept, and only those ahead are read next.
        await CloudStreams.releasePlayed()
        if !Task.isCancelled, !needsPlugin { await Task.detached(priority: .utility) { EmbeddedJarHost.releaseIdle() }.value }
        // CatPawOpen bundles: each runs in a worker with its own heap, and devices of 5 GB or more keep any number.
        if !Task.isCancelled, !needsPlugin { await EmbeddedNodeHost.shared.releaseIdle() }
        // Comic sources: a QuickJS runtime each, on its own large-stack thread (#8116).
        if !Task.isCancelled { await MangaRuntime.shared.releaseIdle() }
        // Python sources: one interpreter, where each source keeps its spider and the last response its proxy sent.
        if !Task.isCancelled, !needsPlugin { await EmbeddedPythonHost.shared.releaseIdle() }
    }

    static func becameActive() {
        visit += 1
        pending?.cancel(); pending = nil
        end(nil)
        // Not after Control Center or a video that played on: a proxy busy with four streams fails the health check,
        // and rebuilding it would cut them off.
        guard mayHaveSlept else { return }
        mayHaveSlept = false
        // It waits for the plugin runtime, so not on one of Swift's own threads.
        DispatchQueue.global(qos: .utility).async { EmbeddedJarHost.recoverListenersIfStarted() }
    }

    /// Ends the background task: `id`'s only, or whichever is open.
    private static func end(_ id: UIBackgroundTaskIdentifier?) {
        guard task != .invalid, id == nil || id == task else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}
#endif

#if os(iOS)
/// The iPad app running on a Mac.
enum PadAppOnMac {
    /// Opening a search field closed the app before macOS 27.3 (#10653, #10672). To lay the field out, UIKit takes the
    /// screen's bounds: from the screen itself in an app with several windows, but in an app with one window from the
    /// screen's focused window, which raises "Accessing the focus system through UIScreen is no longer supported".
    /// Said to have several windows, the app gets the first answer; what it offers still follows its Info.plist.
    static func keepSearchFromCrashing() {
        guard ProcessInfo.processInfo.isiOSAppOnMac else { return }
        if #available(iOS 27.3, *) { return }
        guard let getter = class_getInstanceMethod(UIApplication.self, #selector(getter: UIApplication.supportsMultipleScenes)) else { return }
        let several: @convention(block) (UIApplication) -> Bool = { _ in true }
        method_setImplementation(getter, imp_implementationWithBlock(several))
    }

    /// Picture in Picture could close the app: AVKit tells the view it puts around a player layer that the mode is on, and
    /// on a Mac that view has no such method (still so in macOS 27.3). The layer itself has it, so it is told instead.
    static func keepPictureInPictureFromCrashing() {
        guard ProcessInfo.processInfo.isiOSAppOnMac else { return }
        addPictureInPictureMode()
    }
    static func addPictureInPictureMode() {
        let set = NSSelectorFromString("setPIPModeEnabled:"), held = NSSelectorFromString("playerLayer")
        guard let view = NSClassFromString("AVPictureInPicturePlayerLayerView"), !class_respondsToSelector(view, set) else { return }
        let pass: @convention(block) (NSObject, Bool) -> Void = { view, on in
            guard view.responds(to: held), let layer = view.perform(held)?.takeUnretainedValue() as? NSObject, layer.responds(to: set) else { return }
            typealias Setter = @convention(c) (NSObject, Selector, Bool) -> Void
            unsafeBitCast(layer.method(for: set), to: Setter.self)(layer, set, on)
        }
        class_addMethod(view, set, imp_implementationWithBlock(pass), "v@:B")
    }
}
#endif
