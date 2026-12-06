#if os(iOS) || os(tvOS)
import UIKit

extension UIApplication {
    /// The app's own window scene, on the device's screen. A connected display can add a second scene
    /// (`ExternalDisplay`), so `connectedScenes.first` may be that one: code that rotates, reads the screen or
    /// shows a window the user must tap uses this instead.
    var appWindowScene: UIWindowScene? {
        let scenes = connectedScenes.compactMap { $0 as? UIWindowScene }.filter { $0.session.role == .windowApplication }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }
}
#endif

#if os(iOS)
import AVFoundation
import SwiftUI
import TVCore
import UIKit

/// Shows the playing video on a connected display (HDMI, USB-C or AirPlay).
///
/// The extra display gets one more `AVPlayerLayer` for the player the device is already using: no second
/// stream is fetched, and the sound still comes from that one player only. The app draws subtitles itself and
/// turns AVPlayer's own drawing off (`SubtitleCues`), on every layer, so the display gets the same overlay (#1730). From iOS 27 the system offers the
/// external-display scene only to apps that register a scene accessory (`ExternalDisplaySceneRegistrar`);
/// earlier systems offer it from the role this app declares in its `Info.plist` scene manifest.
@MainActor final class ExternalDisplay {
    static let shared = ExternalDisplay()

    private weak var player: AVPlayer?
    private weak var subtitles: SubtitleCues?
    /// Apply the player's picture size and aspect ratio to the connected display's own bounds.
    var presentation = PicturePresentation() {
        didSet { picture?.presentation = presentation }
    }
    private var window: UIWindow?
    private var picture: ExternalDisplayViewController?
    private var sceneNotifications: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        for name in [UIScene.didActivateNotification, UIScene.didDisconnectNotification] {
            sceneNotifications.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in ExternalDisplay.shared.refresh() }
            })
        }
    }

    /// The player screen appeared: put its picture on the display, if one is connected.
    func attach(_ player: AVPlayer, subtitles: SubtitleCues? = nil) {
        self.player = player
        self.subtitles = subtitles
        refresh()
    }

    /// The player screen closed: the external window goes away. From iOS 27 the accessory is unregistered too
    /// (`ExternalDisplayAccessoryController`), so the system takes the display back; on earlier systems the
    /// app keeps the display's scene and it shows black until the next video.
    func detach(_ player: AVPlayer) {
        guard self.player === player else { return }
        self.player = nil
        subtitles = nil
        picture?.player = nil
        picture?.subtitles = nil
        window?.isHidden = true
        window = nil
        picture = nil
    }

    /// Re-reads the connected scenes: a display may have been plugged in or out during playback.
    func refresh() {
        guard let scene = externalScene, let player else {
            window?.isHidden = true
            return
        }
        if window?.windowScene !== scene {
            window?.isHidden = true
            let controller = ExternalDisplayViewController()
            let window = UIWindow(windowScene: scene)
            window.rootViewController = controller
            window.backgroundColor = .black
            self.window = window
            picture = controller
            window.makeKeyAndVisible()
            Diagnostics.shared.record(.info, "player", "external display connected \(Int(scene.screen.bounds.width))×\(Int(scene.screen.bounds.height))")
        }
        picture?.player = player
        picture?.presentation = presentation
        picture?.subtitles = subtitles
        window?.isHidden = false
    }

    private var externalScene: UIWindowScene? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.session.role == .windowExternalDisplayNonInteractive }
    }
}

/// What the external display shows: the player's picture, with no controls of its own.
private final class ExternalDisplayViewController: UIViewController {
    private let display = PlayerLayerUIView()

    var player: AVPlayer? {
        get { display.playerLayer.player }
        set { display.playerLayer.player = newValue }
    }

    var presentation = PicturePresentation() {
        didSet {
            guard presentation != oldValue else { return }
            display.playerLayer.videoGravity = presentation.gravity
            if isViewLoaded { view.setNeedsLayout() }
            showSubtitles()
        }
    }

    /// The player's subtitles, drawn over the picture as on the device's screen. Picture in Picture hands the drawing
    /// back to AVPlayer (`SubtitleCues.native`), and the overlay then draws nothing.
    var subtitles: SubtitleCues? {
        didSet { if subtitles !== oldValue { showSubtitles() } }
    }
    private var overlay: UIHostingController<AnyView>?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.clipsToBounds = true
        view.addSubview(display)
        showSubtitles()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        display.frame = presentation.frame(in: view.bounds)
    }

    private func showSubtitles() {
        guard isViewLoaded else { return }
        guard let subtitles else {
            overlay?.willMove(toParent: nil)
            overlay?.view.removeFromSuperview()
            overlay?.removeFromParent()
            overlay = nil
            return
        }
        let root = AnyView(SubtitleOverlay(cues: subtitles, fills: presentation.fill == .fill,
                                             stretches: presentation.stretchesToScreen,
                                             keepsFitSize: presentation.aspect != .original,
                                             aspectRatio: presentation.aspect.ratio).ignoresSafeArea())
        if let overlay {
            overlay.rootView = root
            return
        }
        let host = UIHostingController(rootView: root)
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)
        overlay = host
    }
}

/// A view in the player screen that registers the external-display accessory (iOS 27). The registration lives
/// only while the player is on screen, so the system takes the display back once playback closes.
struct ExternalDisplaySceneRegistrar: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController {
        if #available(iOS 27.0, *) { return ExternalDisplayAccessoryController() }
        return UIViewController()
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {}
}

@available(iOS 27.0, *)
private final class ExternalDisplayAccessoryController: UIViewController {
    private var registration: UISceneAccessoryRegistration?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard registration == nil else { return }
        let configuration = UISceneConfiguration()
        configuration.delegateClass = ExternalDisplaySceneDelegate.self
        registration = registerSceneAccessory(UISceneAccessory.externalNonInteractive(sceneConfiguration: configuration))
    }

    /// Gives the display back as soon as the player leaves the screen, not whenever this controller is freed.
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard let registration else { return }
        unregisterSceneAccessory(registration)
        self.registration = nil
    }
}

/// The external-display scene's delegate. Its window is made by `ExternalDisplay`, when a video is playing.
@objc(ExternalDisplaySceneDelegate)
final class ExternalDisplaySceneDelegate: UIResponder, UIWindowSceneDelegate {
    // Scene callbacks run on the main thread, which this class isn't isolated to under every SDK.
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        MainActor.assumeIsolated { ExternalDisplay.shared.refresh() }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        MainActor.assumeIsolated { ExternalDisplay.shared.refresh() }
    }
}
#endif
