#if os(macOS)
import AppKit
import SwiftUI
import TVCore

/// The mini player, as Spotify and Music have it on the Mac: the song and its transport in a small
/// window that floats over other apps. Minimizing the last library window lends it the controls
/// until a window returns. Opening it explicitly keeps it up until closed or expanded.
private struct MusicMacMiniPlayer: View {
    @Environment(Store.self) private var store
    @State private var hovering = false
    @State private var showsSpeed = false

    var body: some View {
        let music = store.music
        HStack(spacing: 12) {
            cover(music)
            VStack(alignment: .leading, spacing: 2) {
                Text(music.track?.title ?? L10n.text("Not Playing")).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Group {
                    if let failure = music.failure {
                        Text(failure).foregroundStyle(Brand.amber)
                    } else if let notice = music.notice {
                        // A tap's confirmation while the song plays on (#10479), as the Mac's player bar shows it.
                        Text(notice).foregroundStyle(Brand.amber)
                    } else if music.phase == .resolving {
                        Text(L10n.text("Finding the best channel…"))
                    } else {
                        Text(MusicMacNowPlaying.byline(music.track))
                    }
                }
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                MusicMacProgressLine().padding(.top, 7)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // A listening chapter's speed, as in the bar's menu (#9382): the mini player is where
            // a book plays while the main window is away, so the speed belongs here too.
            if music.offersSpeed {
                Menu {
                    MusicSpeedChoices(music: music) { showsSpeed = true }
                } label: {
                    Text(MusicListeningSpeed.label(music.audiobookSpeed))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .fixedSize()
                .help(L10n.text("Playback Speed"))
                .accessibilityLabel(L10n.text("Playback Speed"))
                .popover(isPresented: $showsSpeed) { MusicListeningSpeedControls(music: music).frame(width: 300) }
            }
            HStack(spacing: 0) {
                MusicMacButton(symbol: "backward.fill", label: "Previous", size: 13, prominent: true) { music.previous() }
                MusicMacPlayButton(size: 17, frame: 34)
                MusicMacButton(symbol: "forward.fill", label: "Next", size: 13, prominent: true) { music.next() }.disabled(!music.canAdvance)
            }
            .disabled(music.track == nil)
        }
        .padding(10).padding(.trailing, 2)
        .frame(width: 340, height: 76)
        .contentShape(.rect)
        .gesture(WindowDragGesture())
        .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(alignment: .topLeading) { if hovering { close } }
        .onHoverOrTouch($hovering)
    }

    /// The cover; a click brings the main window back on Now Playing.
    private func cover(_ music: MusicPlaybackSession) -> some View {
        Button {
            music.windows.showPlayer(store)
        } label: {
            MusicArtwork(url: music.track?.artwork, size: 56)
                .overlay {
                    if hovering {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.black.opacity(0.35))
                        Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(L10n.text("Now Playing"))
        .accessibilityLabel(L10n.text("Now Playing"))
        .accessibilityAction(named: L10n.text("Close")) { music.windows.closeMini() }
    }

    private var close: some View {
        Button { store.music.windows.closeMini() } label: {
            Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(.black.opacity(0.55), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(5)
        .help(L10n.text("Close"))
        .accessibilityLabel(L10n.text("Close"))
    }
}

/// The floating window and Now Playing share one presentation per playback session. A
/// minimized window lends its controls to the mini player without ending a skin trial.
@MainActor @Observable final class MusicMacWindows: NSObject, NSWindowDelegate {
    private enum Presentation: Equatable {
        case bar, player, mini, minimized(restorePlayer: Bool)

        var usesPlayer: Bool { self == .player || self == .minimized(restorePlayer: true) }
    }

    private var presentation = Presentation.bar {
        didSet {
            guard presentation.usesPlayer != oldValue.usesPlayer else { return }
            if presentation.usesPlayer { MusicSkinAccess.shared.opened() } else { MusicSkinAccess.shared.closed() }
        }
    }
    private weak var main: NSWindow?
    @ObservationIgnored private var mini: NSWindow?
    @ObservationIgnored private var lastFrame: NSRect?
    @ObservationIgnored private var openWindow: OpenWindowAction?
    @ObservationIgnored private var opening: ContinuousClock.Instant?
    @ObservationIgnored private(set) var cover: CoverZoom?

    var showsMini: Bool { presentation != .bar && presentation != .player }
    var presentsPlayer: Bool {
        get { presentation == .player }
        set {
            if newValue { display(.player) }
            else if presentsPlayer { display(.bar) }
        }
    }

    func showsPlayer(in id: ObjectIdentifier?) -> Bool {
        presentsPlayer && (main == nil || main.map(ObjectIdentifier.init) == id)
    }

    private func display(_ next: Presentation) {
        opening = nil
        presentation = next
        if !showsMini { mini?.close() }
    }

    func closeMini() { mini?.close() }

    func stop() {
        display(.bar)
        cover = nil
    }

    /// Window ▸ Mini Player while minimized makes the existing window a manual one.
    func showMini(_ store: Store, minimizing window: NSWindow? = nil) {
        guard store.music.track != nil else { return }
        if let mini {
            guard window == nil else { return }
            display(.mini)
            mini.makeKeyAndOrderFront(nil)
            return
        }
        let target = window ?? libraryWindow(store)
        let player = MiniPlayerWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        player.identifier = NSUserInterfaceItemIdentifier("music-mini")
        player.title = L10n.text("Mini Player")
        player.isReleasedWhenClosed = false
        player.isRestorable = false
        player.isExcludedFromWindowsMenu = true
        player.level = .floating
        player.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        player.isOpaque = false
        player.backgroundColor = .clear
        let host = NSHostingView(rootView: MusicMacMiniPlayer().environment(store).modifier(ThemeTint()).modifier(AppLocale()))
        player.contentView = host
        player.setContentSize(host.fittingSize)
        // Use desktop coordinates, including displays to the left of the primary one (#11159).
        if let visible = (target?.screen ?? NSScreen.main)?.visibleFrame {
            if let lastFrame, visible.contains(lastFrame) {
                player.setFrameOrigin(lastFrame.origin)
            } else {
                player.setFrameOrigin(NSPoint(x: visible.maxX - player.frame.width - 20, y: visible.minY + 20))
            }
        }
        player.delegate = self
        if window == nil { player.makeKeyAndOrderFront(nil) } else { player.orderFront(nil) }
        guard player.isVisible else { player.close(); return }
        main = target
        mini = player
        cover = nil
        display(window == nil ? .mini : .minimized(restorePlayer: presentsPlayer))
    }

    /// A user close always returns to the bar. A switch has already selected its destination.
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === mini else { return }
        lastFrame = window.frame
        mini = nil
        if showsMini { display(.bar) }
    }

    private func libraryWindow(_ store: Store, excluding closed: NSWindow? = nil) -> NSWindow? {
        let windows = store.windowNavigation.libraryWindows.filter { $0 !== closed }
        if (showsMini || presentsPlayer), let main, windows.contains(main) { return main }
        if let key = NSApp.keyWindow, windows.contains(key) { return key }
        if let active = NSApp.mainWindow, windows.contains(active) { return active }
        return NSApp.orderedWindows.first(where: windows.contains) ?? windows.first
    }

    /// Keep the mini player usable until the library window has actually opened.
    func showPlayer(_ store: Store, from source: CoverZoom? = nil) {
        guard store.music.track != nil else { return }
        if NSApp.isHidden { NSApp.unhide(nil) }
        NSApp.activate()
        if let window = libraryWindow(store) {
            main = window
            if !presentsPlayer { cover = source }
            display(.player)
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else if let openWindow {
            // SwiftUI has no failure callback. Coalesce a double click but allow a later retry.
            if let opening, opening.duration(to: .now) < .seconds(NSEvent.doubleClickInterval) { return }
            opening = .now
            openWindow(id: "main")
        }
    }

    func observe(_ window: NSWindow, _ event: Notification.Name?, store: Store, open: OpenWindowAction) {
        openWindow = open
        switch event {
        case NSWindow.willCloseNotification:
            if main === window {
                main = libraryWindow(store, excluding: window)
                cover = nil
            }
        case NSWindow.didMiniaturizeNotification:
            guard !store.windowNavigation.libraryWindows.contains(where: { $0 !== window && !$0.isMiniaturized }) else { return }
            showMini(store, minimizing: window)
        default:
            if opening != nil && store.music.track != nil {
                main = window
                cover = nil
                display(.player)
            } else if case .minimized(let restore) = presentation, !window.isMiniaturized {
                main = window
                display(restore ? .player : .bar)
            } else if main == nil || presentation == .bar {
                main = window
            }
        }
    }
}

private final class MiniPlayerWindow: NSWindow {
    override var canBecomeKey: Bool { true }

    // Borderless windows have no standard close button for File › Close and ⌘W to press.
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(performClose(_:)) { return isVisible }
        return super.validateUserInterfaceItem(item)
    }

    override func performClose(_ sender: Any?) { close() }
}

/// Behind each library window, independent of which page it shows.
struct MusicMiniPlayerTrigger: View {
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Binding var windowID: ObjectIdentifier?
    #if DEBUG
    @State private var qaWindow: NSWindow?
    #endif

    var body: some View {
        MainWindowObserver { window, event in
            windowID = ObjectIdentifier(window)
            #if DEBUG
            qaWindow = window
            #endif
            store.music.windows.observe(window, event, store: store, open: openWindow)
        }
        #if DEBUG
        // `-qaMiniPlayer open|minimize` (with `-qaMusicPlay 1`) opens the mini player, or minimizes
        // the main window, once a song is loaded, for screenshots.
        .task(id: store.music.track != nil && qaWindow != nil) {
            guard store.music.track != nil, let window = qaWindow else { return }
            switch UserDefaults.standard.string(forKey: "qaMiniPlayer") {
            case "open": store.music.windows.showMini(store)
            case "minimize":
                // A window restored minimized from the last run has to come back first.
                if window.isMiniaturized { window.deminiaturize(nil) }
                try? await Task.sleep(for: .seconds(1.5))
                window.miniaturize(nil)
            default: break
            }
        }
        #endif
    }
}

/// Register the library window after attachment, then follow its real AppKit events.
private struct MainWindowObserver: NSViewRepresentable {
    let changed: @MainActor (NSWindow, Notification.Name?) -> Void
    func makeNSView(context: Context) -> ObservingView { ObservingView() }
    func updateNSView(_ view: ObservingView, context: Context) { view.changed = changed }

    final class ObservingView: NSView {
        var changed: (@MainActor (NSWindow, Notification.Name?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard let window else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window === window else { return }
                self.changed?(window, nil)
            }
            for name in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                         NSWindow.didBecomeMainNotification, NSWindow.willCloseNotification] {
                center.addObserver(self, selector: #selector(report), name: name, object: window)
            }
        }

        @objc private func report(_ notification: Notification) {
            guard let window, notification.object as? NSWindow === window else { return }
            changed?(window, notification.name)
        }
    }
}
#endif
