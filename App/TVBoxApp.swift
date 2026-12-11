import SwiftUI
import TVCore
#if os(iOS)
import UIKit
#endif

@main struct TVBoxApp: App {
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @State private var store = Store.shared
    #else
    @State private var store = Store()
    #endif
    @State private var updates = Updates()
    @State private var announcements = Announcements()
    /// The assistant (App/Agent), shown on Watch Now and Discover once turned on in Settings.
    @State private var assistant = AssistantController()
    #if os(iOS)
    /// An Apple TV's Douyin code, scanned with the Camera.
    @State private var douyinHandoff: DouyinHandoff.Link?
    @State private var clipboardChangeCount: Int?
    @State private var handledClipboardLinks: Set<String> = []
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif
    #if os(iOS) || os(macOS)
    /// A link or an opened file that asks to add a subscription, waiting for the viewer to agree (#167, #983).
    /// Apple TV opens no links or files.
    @State private var subscriptionRequest: SubscriptionImportRequest?
    /// A live plugin source link (`yingxia://install-source`), opened in Live Plugins.
    @State private var pluginSourceLink: LivePluginSourceLink?
    #endif
    init() {
        #if os(macOS)
        // Use thin overlay scrollers app-wide. With "Show scroll bars: Always" or a mouse attached,
        // AppKit otherwise draws wide legacy scrollers that crowd poster grids and the episode rail.
        // The app's own defaults domain takes precedence over the global setting.
        UserDefaults.standard.set("WhenScrolling", forKey: "AppleShowScrollBars")
        #endif
        #if os(iOS)
        _ = MusicRemoteControl.shared
        // A widget's music button can start the app in the background: its intent needs the store before any scene.
        WidgetBridge.connect(Store.shared)
        DownloadsLifecycle.install()
        // The follow-update check's background leg registers before launch ends, as the scheduler requires.
        FollowNotifications.registerBackgroundTask()
        #endif
        SubtitleTranslationSetup.install()
        // Sign-ins an older build saved in plain text go into the Keychain now, not only when next used (#3782).
        Task.detached(priority: .utility) { SecretMigration.run() }
        // The badge pack in Settings, fetched and saved for the player (BadgePacks).
        BadgePacks.refreshAtLaunch()
    }
    var body: some Scene {
        WindowGroup {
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
                .onAppear { [store] in PlaybackHistoryLifecycle.saveOnTermination { store.playbackHistory } }
                // The main window comes back the size and place it was left at (#1060).
                .background { MacWindowFrameAutosave() }
                #endif
                .task { await ErrorReports.shared.start() }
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
                #if os(tvOS) || os(macOS)
                .task { BilibiliCastController.shared.start(store) }
                .onChange(of: store.extrasUnlocked) { _, unlocked in if unlocked { BilibiliCastController.shared.start(store) } }
                #endif
                #if os(tvOS) || os(macOS)
                .task { PlayOnController.shared.start(store) }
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
                    if MusicImportLink.handle(url, store: store) { return }
                    // A video or song from the share sheet or Open In plays (#2755); a .json, .m3u, .txt, .py or .js file
                    // adds a subscription (the document types in project.yml).
                    if Store.playsOpenedFile(url) { store.playLocalFile(url) }
                    else if let file = OpenedSubscriptionFile(url) { subscriptionRequest = .file(file) }
                    else if let link = DouyinHandoff.Link(url) { douyinHandoff = link }
                    else if let link = SubscriptionImportLink(url) { subscriptionRequest = .link(link) }
                    else if let link = LivePluginSourceLink(url), store.extrasUnlocked { pluginSourceLink = link }
                }
                .sheet(item: $pluginSourceLink) { link in LivePluginSourceSheet(link: link).environment(store) }
                .sheet(item: $douyinHandoff) { DouyinHandoffView(link: $0) }
                .sheet(item: $subscriptionRequest) { SubscriptionImportView(request: $0) }
                #elseif os(macOS)
                .onOpenURL { url in
                    if WidgetBridge.handle(url, store: store) { return }
                    if MusicImportLink.handle(url, store: store) { return }
                    // A file opened with Yingxia from Finder (the document types in project.yml): a video or song plays (#2755).
                    if Store.playsOpenedFile(url) { store.playLocalFile(url) }
                    else if let file = OpenedSubscriptionFile(url) { subscriptionRequest = .file(file) }
                    else if let link = SubscriptionImportLink(url) { subscriptionRequest = .link(link) }
                    else if let link = LivePluginSourceLink(url), store.extrasUnlocked { pluginSourceLink = link }
                }
                .sheet(item: $pluginSourceLink) { link in LivePluginSourceSheet(link: link).environment(store) }
                .sheet(item: $subscriptionRequest) { SubscriptionImportView(request: $0) }
                // Without this, every link opened a second main window, and the sheet showed in both.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                #endif
                // A launch that ends while active, without passing through here, crashed or was ended.
                .onChange(of: scenePhase, initial: true) { _, phase in ErrorReports.shared.onScreen(phase == .active) }
                // A day of use earns a point while signed in (Settings › Account).
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active { Task { await AccountStore.shared.markActiveDay() } }
                }
                // A followed series may have aired new episodes since the last look (#1186).
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active { Task { await FollowNotifications.checkNow(store: store) } }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background {
                        #if os(iOS) || os(macOS)
                        WidgetPublisher.shared.flush()
                        #endif
                        #if os(iOS) || os(tvOS)
                        PlaybackHistoryLifecycle.enterBackground(history: store.playbackHistory)
                        #else
                        Task { await store.playbackHistory.flushPersistence() }
                        #endif
                        Task { _ = await Diagnostics.shared.snapshot(); ErrorReports.shared.save() }
                        store.cloudSync?.flushPending()
                        BackupCenter.shared.backUpIfDue(store)
                    }
                    if phase == .active {
                        Task { await ErrorReports.shared.sendIfDue() }
                        // Another viewer may have taken over the Apple TV: ask iCloud for what changed (#584).
                        store.cloudSync?.refresh()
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
                    #endif
                    #if os(iOS)
                    // Ask for the follow-update check's next background look as the app leaves.
                    if phase == .background { FollowNotifications.scheduleBackgroundTask() }
                    #endif
                    // Apple TV and Mac sessions run for days; look again when the app comes back.
                    if phase == .active { Task { await updates.check(); await announcements.check() } }
                }
                #if os(iOS)
                        .onChange(of: scenePhase, initial: true) { _, phase in if phase == .active { checkClipboardSubscription() } }
                        .onChange(of: store.playing == nil) { _, idle in if idle { checkClipboardSubscription() } }
                        .onChange(of: subscriptionRequest == nil) { _, idle in if idle { checkClipboardSubscription() } }
                        .onChange(of: pluginSourceLink == nil) { _, idle in if idle { checkClipboardSubscription() } }
                        #endif
            #if os(tvOS)
                .preferredColorScheme(.dark)
                #endif
                #if os(macOS)
                .frame(minWidth: 920, minHeight: 640)
                #endif
                // Outside every modifier above, so the import and Douyin sheets get them too: on RootView alone, a
                // yingxia://import link stopped the app ("No Observable object of type Store found", TestFlight 49-51).
                .environment(store).environment(updates).environment(announcements).environment(assistant)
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
                MusicFloatingLyricsMenuItems()
                Divider()
            }
        }
        #endif
        #if os(macOS)
        // The music mini player, floating over other apps at the bottom right; also in the Window menu.
        Window(L10n.text("Mini Player"), id: MusicMacMiniPlayer.windowID) {
            MusicMacMiniPlayer().environment(store).modifier(ThemeTint())
        }
        .windowStyle(.plain)
        .windowLevel(.floating)
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .defaultWindowPlacement { content, context in
            let size = content.sizeThatFits(.unspecified)
            let screen = context.defaultDisplay.visibleRect
            return WindowPlacement(CGPoint(x: screen.maxX - size.width - 20, y: screen.maxY - size.height - 20), size: size)
        }
        .keyboardShortcut("m", modifiers: [.command, .shift])
        #endif
    }
    #if os(iOS)
        private func checkClipboardSubscription() {
            guard scenePhase == .active, subscriptionRequest == nil, pluginSourceLink == nil, store.playing == nil, !store.importing else { return }
            let pasteboard = UIPasteboard.general
            let changeCount = pasteboard.changeCount
            guard changeCount != clipboardChangeCount else { return }
            clipboardChangeCount = changeCount
            guard pasteboard.hasStrings, let text = pasteboard.string,
            let link = text.split(whereSeparator: { $0.isWhitespace }).first(where: { $0.hasPrefix("http://") || $0.hasPrefix("https://") }).map(String.init),
            !handledClipboardLinks.contains(link) else { return }
            handledClipboardLinks.insert(link)
            Task {
                store.importError = nil
                await store.importSubscription(address: link, name: nil)
                store.importError = nil
        
            }
        }
    #endif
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

/// A file handed to the app by the share sheet, Open In or Finder (#983). It is copied at once: the permission to
/// read it may not outlast this call, and Open In's own copy in Documents/Inbox shouldn't stay behind.
struct OpenedSubscriptionFile: Identifiable {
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
        Task {
            switch request {
            case .link(let link): await store.importSubscription(address: link.address.absoluteString, name: link.name)
            case .file(let file): if let copy = file.copy { await store.importSubscriptionFile(copy) }
            }
            adding = false
            // Settings shows these too; here they say what did or did not arrive.
            if let error = store.importError { failure = error } else { added = store.notice ?? L10n.text("Done") }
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
