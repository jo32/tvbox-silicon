#if !os(tvOS)
// Not in the Apple TV device SDK, and Apple TV has no Face ID or device passcode to ask for.
import LocalAuthentication
#endif
import SwiftUI
import TVCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// App Lock and Profile Lock (#2978, #3000): when the lock screen shows, the passcode screens the app asks for, and Face
/// ID / Touch ID. The lock only covers the UI: what plays in Picture in Picture or as music keeps playing.
@MainActor @Observable final class AppLock {
    static let shared = AppLock()
    let settings = AppLockSettings.shared
    private(set) var session: AppLockSession
    /// Cloud Files' own lock (#2442): closed as the app opens, and again after the same delay away.
    private var cloudFiles = AppLockSession(locked: true)
    /// Inactive or in the app switcher: a cover hides what was on screen, so no snapshot shows it.
    private(set) var covered = false
    /// A passcode the app asked for: a new one, or the owner's say-so to change a lock or open a locked profile.
    private(set) var request: Request?
    /// Counts the times the lock screen came up, so each starts afresh (and offers Face ID once).
    private(set) var episode = 0
    @ObservationIgnored private(set) weak var store: Store?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// In front: Face ID and Touch ID are only offered then, as the system asks.
    private(set) var isActive = true

    struct Request: Identifiable {
        enum Kind: Equatable {
            /// Set a passcode: typed twice.
            case create
            /// The passcode (or Face ID / Touch ID) before something guarded, named by the title.
            case confirm(String)
        }
        let id = UUID()
        let kind: Kind
        let done: CheckedContinuation<Bool, Never>
    }

    private init() {
        #if DEBUG
        Self.applyQA(settings)
        #endif
        // Decided before the first frame: a locked profile's library must never show before it's unlocked.
        session = AppLockSession(locked: settings.guards(Profiles.shared.current))
        #if DEBUG
        // `-qaAppLockUnlocked 1`: starts unlocked, for screenshots of the settings behind the lock.
        if UserDefaults.standard.bool(forKey: "qaAppLockUnlocked") { session.unlock() }
        #endif
    }

    /// What the app's own window must hide.
    var hidesContent: Bool { session.isLocked || covered || request != nil }
    /// Whether coming back asks first, with the profile that is open now.
    var guardsCurrent: Bool { settings.guards(store?.profile ?? Profiles.shared.current) }
    /// When only the open profile is locked, its name, for the lock screen's title.
    var lockedProfileTitle: String? {
        guard !settings.isAppLockOn, let profile = store?.profile ?? Optional(Profiles.shared.current), settings.isLocked(profile) else { return nil }
        return profile.title
    }
    /// Leaving a locked profile at launch for the main one, when that one isn't locked.
    var canLeaveForMainProfile: Bool {
        guard let store, lockedProfileTitle != nil, !store.profile.isMain, store.switchesProfiles else { return false }
        return !settings.isLocked(.main)
    }

    func attach(_ store: Store) {
        guard self.store == nil else { return }
        self.store = store
        #if os(macOS)
        // A Mac app stays on screen behind others: leaving is another app coming to the front, or the screen sleeping.
        let center = NotificationCenter.default, workspace = NSWorkspace.shared.notificationCenter
        observers = [
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { AppLock.shared.left() }
            },
            workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { AppLock.shared.left() }
            },
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { AppLock.shared.returned() }
            },
            workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { if NSApp.isActive { AppLock.shared.returned() } }
            },
        ]
        #endif
    }

    #if !os(macOS)
    /// iPhone, iPad and Apple TV: the scene's phase says when the app leaves and comes back.
    func phaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active: returned()
        case .background: left()
        default: if guardsCurrent { covered = true }; isActive = false
        }
    }
    #endif

    private func left() {
        isActive = false
        session.left(at: .now)
        cloudFiles.left(at: .now)
        #if !os(macOS)
        if guardsCurrent { covered = true }
        #endif
    }

    private func returned() {
        isActive = true
        let wasLocked = session.isLocked
        session.returned(at: .now, delay: settings.delay, guarded: guardsCurrent)
        cloudFiles.returned(at: .now, delay: settings.delay, guarded: settings.isCloudFilesLocked)
        if session.isLocked, !wasLocked { episode += 1 }
        covered = false
    }

    // MARK: Asking for the passcode

    /// Sets a new passcode, typed twice. False when cancelled.
    func createPasscode() async -> Bool { await ask(.create) }

    /// The passcode, Face ID or Touch ID before what `title` names. True at once when there's no passcode to ask for.
    func confirmOwner(_ title: String) async -> Bool {
        guard settings.hasPasscode else { return true }
        return await ask(.confirm(title))
    }

    private func ask(_ kind: Request.Kind) async -> Bool {
        // One at a time: a second ask while one is up is refused.
        guard request == nil else { return false }
        return await withCheckedContinuation { continuation in
            request = Request(kind: kind, done: continuation)
        }
    }

    /// Ends the passcode screen the app asked for.
    func finish(_ request: Request, _ result: Bool) {
        guard self.request?.id == request.id else { return }
        self.request = nil
        request.done.resume(returning: result)
    }

    /// The right passcode, Face ID or Touch ID on the lock screen.
    func unlock() {
        session.unlock()
        covered = false
    }

    // MARK: Cloud Files (#2442)

    /// Whether the drives' pages ask for the passcode now. Never without a passcode to give.
    var hidesCloudFiles: Bool { settings.isCloudFilesLocked && settings.hasPasscode && cloudFiles.isLocked }

    func unlockCloudFiles() async {
        if await confirmOwner(L10n.text("Open Cloud Files")) { cloudFiles.unlock() }
    }

    /// On: a passcode first, if there's none yet. Off: the passcode, Face ID or Touch ID first.
    func setCloudFilesLock(_ on: Bool) async {
        if on {
            if !settings.hasPasscode {
                guard await createPasscode() else { return }
            }
            settings.setCloudFilesLocked(true)
            cloudFiles.unlock()
        } else {
            guard await confirmOwner(L10n.text("Turn Off Cloud Files Passcode")) else { return }
            settings.setCloudFilesLocked(false)
        }
    }

    /// Opens a profile from the profile list: a locked one asks first, and cancelling stays on the one open.
    func open(_ profile: Profile, in store: Store) async {
        guard profile.id != store.profile.id else { return }
        if settings.isLocked(profile) {
            guard await confirmOwner(L10n.text("Open “%@”", profile.title)) else { return }
        }
        store.openProfile(profile)
    }

    /// The lock screen's way out of a locked profile at launch: the main profile, when that one isn't locked.
    func leaveForMainProfile() {
        guard canLeaveForMainProfile, let store else { return }
        store.openProfile(.main)
        if store.profile.isMain, !settings.guards(.main) { unlock() }
    }

    // MARK: Face ID, Touch ID, Optic ID

    enum Biometry {
        case faceID, touchID, opticID
        var title: String {
            switch self {
            case .faceID: L10n.text("Face ID")
            case .touchID: L10n.text("Touch ID")
            case .opticID: L10n.text("Optic ID")
            }
        }
        var symbol: String {
            switch self {
            case .faceID: "faceid"
            case .touchID: "touchid"
            case .opticID: "opticid"
            }
        }
    }

    /// What this device unlocks with besides the passcode: nil on Apple TV, and where none is set up.
    func biometry() -> Biometry? {
        #if os(tvOS)
        return nil
        #else
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return nil }
        switch context.biometryType {
        case .faceID: return .faceID
        case .touchID: return .touchID
        case .opticID: return .opticID
        default: return nil
        }
        #endif
    }

    /// Face ID or Touch ID. On success it's the owner, and wrong passcodes before it no longer count.
    func authenticateWithBiometrics(reason: String) async -> Bool {
        #if os(tvOS)
        return false
        #else
        let ok = await evaluate(.deviceOwnerAuthenticationWithBiometrics, reason: reason) == .success
        if ok { settings.ownerAuthenticated() }
        return ok
        #endif
    }

    enum OwnerCheck { case success, failed, unavailable }

    #if !os(tvOS)
    /// Forgot Passcode: the device's own passcode, Face ID or Touch ID (on the Mac, the login password) proves it's the
    /// owner, who may then set a new app passcode.
    func authenticateDeviceOwner() async -> OwnerCheck {
        let result = await evaluate(.deviceOwnerAuthentication, reason: L10n.text("Reset the Yingxia passcode"))
        if result == .success { settings.ownerAuthenticated() }
        return result
    }

    private func evaluate(_ policy: LAPolicy, reason: String) async -> OwnerCheck {
        let context = LAContext()
        context.localizedFallbackTitle = policy == .deviceOwnerAuthenticationWithBiometrics ? L10n.text("Enter Passcode") : nil
        guard context.canEvaluatePolicy(policy, error: nil) else { return .unavailable }
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(policy, localizedReason: reason) { ok, _ in continuation.resume(returning: ok ? .success : .failed) }
        }
    }
    #endif

    #if DEBUG
    /// `-qaAppLock <digits>` sets that passcode and turns App Lock on; `-qaLockProfile <name>` locks that profile (added if
    /// missing; passcode 1234 unless one is set); `-qaAppLockOff 1` turns App Lock off. For throwaway simulators.
    private static func applyQA(_ settings: AppLockSettings) {
        let defaults = UserDefaults.standard
        if let code = defaults.string(forKey: "qaAppLock"), let passcode = AppPasscode(code: code) {
            settings.setPasscode(passcode)
            settings.setAppLock(true)
        }
        if let name = defaults.string(forKey: "qaLockProfile") {
            if !settings.hasPasscode, let passcode = AppPasscode(code: "1234") { settings.setPasscode(passcode) }
            let profile = name == "main" ? Profile.main : Profiles.shared.all.first { $0.name == name } ?? Profiles.shared.add(named: name)
            settings.setLocked(true, profile: profile)
        }
        if defaults.bool(forKey: "qaAppLockOff") { settings.setAppLock(false) }
    }

    /// `-qaAppLockAsk create|confirm|profile:<name>`: that passcode screen, once the app is up.
    func startQA(_ store: Store) {
        guard let ask = UserDefaults.standard.string(forKey: "qaAppLockAsk") else { return }
        Task {
            switch ask {
            case "create": _ = await createPasscode()
            case "confirm": _ = await confirmOwner(L10n.text("Turn Off App Lock"))
            default:
                let name = String(ask.dropFirst("profile:".count))
                if let profile = Profiles.shared.all.first(where: { $0.name == name }) { await open(profile, in: store) }
            }
        }
    }
    #endif
}

#if !os(macOS)
/// A window of its own above the app's, so the lock also covers sheets and the full-screen player.
@MainActor final class AppLockWindow {
    static let shared = AppLockWindow()
    private var window: UIWindow?

    /// `interactive`: the lock screen or a passcode screen, which take the keyboard and the remote's focus. A cover
    /// alone leaves them where they are.
    func show(_ visible: Bool, interactive: Bool) {
        guard visible else {
            guard let window else { return }
            window.isHidden = true
            self.window = nil
            // The keyboard and the remote's focus go back to the app's own window.
            window.windowScene?.windows.first { $0 !== window && !$0.isHidden && $0.windowLevel == .normal }?.makeKey()
            return
        }
        if window == nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.session.role == .windowApplication }) {
            let window = UIWindow(windowScene: scene)
            window.windowLevel = .alert + 1
            window.backgroundColor = .clear
            let host = UIHostingController(rootView: AppLockOverlay().modifier(AppLockAppearance()))
            host.view.backgroundColor = .clear
            window.rootViewController = host
            window.isHidden = false
            self.window = window
        }
        if interactive, let window, !window.isKeyWindow { window.makeKey() }
    }
}
#endif

/// The app's light or dark choice, as on its own window (`ThemeTint`); Apple TV is always dark.
struct AppLockAppearance: ViewModifier {
    func body(content: Content) -> some View {
        #if os(tvOS)
        content.preferredColorScheme(.dark)
        #else
        content.modifier(ThemeTint())
        #endif
    }
}

extension View {
    /// The lock over the app's window: on iPhone, iPad and Apple TV a cover here, so nothing shows before the lock's own
    /// window is up; on the Mac the lock screen itself.
    func appLock(_ store: Store) -> some View { modifier(AppLockModifier(store: store)) }
}

private struct AppLockModifier: ViewModifier {
    let store: Store
    @Environment(\.scenePhase) private var phase
    @State private var lock = AppLock.shared
    func body(content: Content) -> some View {
        content
            .overlay {
                if lock.hidesContent {
                    #if os(macOS)
                    AppLockOverlay()
                    #else
                    AppLockCover()
                    #endif
                }
            }
            .onAppear { lock.attach(store) }
            #if !os(macOS)
            .onChange(of: phase, initial: true) { _, phase in lock.phaseChanged(phase) }
            .onChange(of: lock.hidesContent, initial: true) { _, _ in update() }
            .onChange(of: lock.session.isLocked || lock.request != nil) { _, _ in update() }
            #endif
    }
    #if !os(macOS)
    private func update() {
        AppLockWindow.shared.show(lock.hidesContent, interactive: lock.session.isLocked || lock.request != nil)
    }
    #endif
}
