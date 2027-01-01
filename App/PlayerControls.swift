#if os(iOS)
import SwiftUI
import TVCore
import UIKit

// The iPhone and iPad player's controls in UIKit: the top row, play and skip in the middle, the seek bar and the buttons
// by it, the lock and Save Frame. `MobilePlayerView` says what they show (`PlayerControlsState`) and what they do
// (`PlayerControlsActions`); a change touches the views it concerns, and hiding or showing them is one fade of a layer.

struct PlayerControlsState: Equatable {
    struct Pip: Equatable { var active: Bool, canStart: Bool }
    struct Favorite: Equatable { var on: Bool, channel: String }
    struct Next: Equatable { var title: String, busy: Bool }
    struct Speed: Equatable { var chosen: Float, playing: Float, boosted: Bool, limit: Float? }
    struct Frame: Equatable { var enabled: Bool, dodges: Bool }
    /// What stands along the bottom: nothing, a live channel's badge, the seek bar, a replay's bar, or the seek bar's
    /// empty place while the stream connects, so the buttons don't move when it arrives (#5364).
    enum Bottom: Equatable { case none, live, timeline, replay(Double), connecting }

    var shown = false, locked = false, lockFlash = false, docked = false
    /// Inline in an iPad's page: the first button stops the video, instead of going back.
    var stops = false
    var inline = false, upright = false, landscapePhone = false, classic = false, lockOnRight = false
    /// The seek bar is held: what stands around the frame above it makes way.
    var scrubbing = false
    var video = Channel.ID?.none
    var title = PlayerTitleText()
    /// For a layout that shows it.
    var poster: PlaybackArtwork?
    var showsStatus = false
    /// Devices to play on were found: their menu stands where AirPlay's button does.
    var devices = false, airPlay = true
    var fill: VideoFill?, aspect: PictureAspect?
    var favorite: Favorite?
    var pip: Pip?
    var settingsFilled = false
    var source = false, skipSettings = false, audio = false
    /// Play and skip show.
    var transport = false
    var paused = false
    /// Nil without skip buttons.
    var skipStep: Double?
    /// A live channel with others to switch to: Previous and Next Channel stand beside Play, where a video's skip buttons
    /// are (#9916, #9266). While a channel loads too, so one that doesn't start is passed over.
    var channelSteps = false
    var showsTags = false
    var bottom = Bottom.none
    var seek = SeekBarView.State()
    /// The time stands at the seek bar's ends (`TimeBesideBar`), also while there is no timeline yet, so nothing jumps.
    var timeBeside = false
    /// The episode before and after, at the two ends of the lists capsule, as on the Mac (#11216, #1113).
    var previous: Next?, next: Next?
    var episodes = false, channels = false, guide = false, backToLive = false, live = false
    var danmaku: Bool?, subtitles: Bool?
    /// The video is muted (Start Muted, or the keyboard): its button stands with the choices until tapped (#8716, #7062).
    var muted = false
    var speed: Speed?
    /// Turned sideways now; nil where the player doesn't turn.
    var rotated: Bool?
    /// Filling the screen now; nil where there is no Full Screen.
    var fullScreen: Bool?
    var saveFrame: Frame?

    // Upright, the buttons have a row of their own under the bar — except on a live broadcast, whose LIVE badge
    // keeps them company. `bottom == .live` is that broadcast (`MobilePlayerView` sets it from `session.isBroadcast`);
    // `live` alone is also true while a live channel connects or replays, where the old controls still gave the
    // buttons their own row instead of squeezing them into the bar's row.
    var ownRow: Bool { upright && !inline && bottom != .live }
    var visible: Bool { shown && !locked && !docked }
}

@MainActor struct PlayerControlsActions {
    var close = {}, keep = {}, settings = {}, favorite = {}, pip = {}, playPause = {}, previous = {}, next = {}, episodes = {}, channels = {}
    var guide = {}, backToLive = {}, subtitles = {}, rotate = {}, fullScreen = {}, lock = {}, saveFrame = {}, sought = {}, unmute = {}
    var source = {}, skipSettings = {}, audio = {}
    var pickAspect: (PictureAspect) -> Void = { _ in }
    var pickFill: (VideoFill) -> Void = { _ in }
    var skip: (Double) -> Void = { _ in }
    var hold: (Bool) -> Void = { _ in }
    /// A system picker (AirPlay) is presenting (true) or done (false): hold the controls as a sheet does.
    var holdChrome: (Bool) -> Void = { _ in }
    var speedMenu: () -> [UIMenuElement] = { [] }
    var danmakuMenu: () -> [UIMenuElement] = { [] }
    /// The top row's height, and where it ends on the screen.
    var topRow: (CGFloat, CGFloat) -> Void = { _, _ in }
}

// MARK: Pieces

/// A capsule of the player's glass, sized by its frame. Its shape is set once: set again with each new second, the glass
/// on iOS 26 started over.
@MainActor func playerGlass(clear: Bool = false, tint: UIColor? = nil) -> UIView {
    let effect: UIVisualEffect
    var painted = false
    if #available(iOS 26, *), LiquidGlassSupport.current {
        let glass = UIGlassEffect(style: clear ? .clear : .regular)
        if let tint { glass.tintColor = tint; painted = true }
        effect = glass
    } else { effect = UIBlurEffect(style: .systemUltraThinMaterialDark) }
    let view = UIVisualEffectView(effect: effect)
    if let tint, !painted { view.contentView.backgroundColor = tint }
    if #available(iOS 26, *) { view.cornerConfiguration = .capsule() } else { view.clipsToBounds = true }
    return view
}

/// The glass behind a button or a group, a dark plate for a label over the bare picture, or nothing (Classic).
final class PlayerSurfaceView: UIView {
    /// Nil is a capsule.
    var radius: CGFloat? { didSet { if radius != oldValue { setNeedsLayout() } } }
    private var glass: UIView?
    private var kind: (classic: Bool, backed: Bool, clear: Bool)?, tint: UIColor?
    init() { super.init(frame: .zero); isUserInteractionEnabled = false; overrideUserInterfaceStyle = .dark }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func set(classic: Bool, backed: Bool = false, clear: Bool = false, tint: UIColor? = nil) {
        guard kind == nil || kind! != (classic, backed, clear) || tint != self.tint else { return }
        kind = (classic, backed, clear); self.tint = tint
        glass?.removeFromSuperview(); glass = nil
        backgroundColor = classic && backed ? .black.withAlphaComponent(0.55) : .clear
        guard !classic else { return }
        let view = playerGlass(clear: clear, tint: tint)
        view.frame = bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(view)
        glass = view
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let round = min(radius ?? .greatestFiniteMagnitude, bounds.height / 2)
        layer.cornerRadius = round
        if #available(iOS 26, *) { if let radius { glass?.cornerConfiguration = .corners(radius: .fixed(radius)) } else { glass?.cornerConfiguration = .capsule() } }
        else { glass?.layer.cornerRadius = round }
    }
}

final class PlayerButton: UIButton {
    enum Look: Equatable {
        /// A 44-point button of the top row; `reach`: points around it that take its taps too.
        case bar(reach: CGFloat)
        /// A round button `size` across.
        case round(CGFloat)
        /// A symbol and its name, or a name alone.
        case label(minimum: CGFloat, inset: CGFloat)
    }
    private let look: Look
    private let grouped: Bool
    /// What gives and dims under the finger; the button's own alpha and transform are the controls'.
    private let face = UIView()
    private let glyph = UIImageView(), words = UILabel(), pressed = UIView()
    private let surface: PlayerSurfaceView?
    private var symbol: String?
    private var classic = false
    private(set) var size: CGSize
    var tapped: () -> Void = {}
    /// A single system tap for actions that don't already provide their own feedback.
    private let feedbackOnActivation: Bool
    private lazy var feedback = UIImpactFeedbackGenerator(style: .light)

    init(_ look: Look, grouped: Bool = false, id: String? = nil, feedbackOnActivation: Bool = true) {
        self.feedbackOnActivation = feedbackOnActivation
        self.look = look
        self.grouped = grouped
        surface = grouped ? nil : PlayerSurfaceView()
        switch look {
        case .bar: size = CGSize(width: 44, height: 44)
        case .round(let side): size = CGSize(width: side, height: side)
        case .label: size = CGSize(width: 0, height: 36)
        }
        super.init(frame: .zero)
        face.isUserInteractionEnabled = false
        addSubview(face)
        if let surface { face.addSubview(surface) }
        pressed.backgroundColor = .white.withAlphaComponent(0.2)
        pressed.alpha = 0
        words.textColor = .white
        glyph.tintColor = .white
        glyph.contentMode = .center
        for view in [pressed, glyph, words] as [UIView] { view.isUserInteractionEnabled = false; face.addSubview(view) }
        accessibilityIdentifier = id
        isAccessibilityElement = true
        accessibilityTraits = .button
        addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.activationFeedback()
            self.tapped()
        }, for: .primaryActionTriggered)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Leave native menus to UIKit; cancelled touches and state/layout updates do not activate a button.
    func activationFeedback() {
        guard feedbackOnActivation, isEnabled, window != nil, !showsMenuAsPrimaryAction else { return }
        feedback.impactOccurred()
    }

    func set(classic: Bool, backed: Bool = false) {
        surface?.set(classic: classic, backed: backed)
        // Classic: no plate, a soft shadow under the symbol itself.
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = classic && !backed ? 0.55 : 0
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 1)
        guard classic != self.classic else { return }
        self.classic = classic
        if let symbol { self.symbol = nil; set(symbol: symbol) }
    }

    private var glyphConfiguration: UIImage.SymbolConfiguration {
        switch look {
        case .bar: UIImage.SymbolConfiguration(pointSize: 17 * (side ?? 44) / 44, weight: .medium)
        // Classic, with no circle around it, the symbol itself is the button, a size up.
        case .round(let own):
            UIImage.SymbolConfiguration(pointSize: (side ?? own) * (classic && !grouped && (side ?? own) > 40 ? 0.52 : 0.4), weight: .semibold)
        case .label: UIImage.SymbolConfiguration(pointSize: 14 * (side ?? 36) / 36, weight: .semibold)
        }
    }

    func set(symbol name: String, replacing: Bool = false) {
        guard name != symbol else { return }
        let first = symbol == nil
        symbol = name
        guard let image = PlayerIcon.uiImage(name, withConfiguration: glyphConfiguration) else { return }
        if replacing, !first, window != nil { glyph.setSymbolImage(image, contentTransition: .replace) } else { glyph.image = image }
        measure()
    }

    /// The glyph's colour: white, or orange while what it stands for is on (#10220).
    func set(tint: UIColor) { self.tint = tint; glyph.tintColor = painted ?? tint }
    private var tint = UIColor.white

    // What a player layout asks of it: another size, no plate of its own, a colour.
    private var side: CGFloat?, painted: UIColor?
    func restyle(side: CGFloat?, plain: Bool, color: UIColor?) {
        surface?.isHidden = plain
        if color != painted { painted = color; glyph.tintColor = color ?? tint; words.textColor = color ?? .white }
        var side = side.map { min(200, max(16, $0)) }
        // The size it has anyway.
        let usual: CGFloat = switch look { case .bar: 44; case .round(let own): own; case .label: 36 }
        if side == usual { side = nil }
        guard side != self.side else { return }
        self.side = side
        if case .label = look { size.height = side ?? 36; showWords() } else { size = CGSize(width: side ?? usual, height: side ?? usual) }
        measure()
        if let symbol { self.symbol = nil; set(symbol: symbol) }
    }
    var resized: Bool { side != nil }
    /// How large it is as `restyle` would make it, with or without its name.
    func size(side: CGFloat?, names: Bool) -> CGSize {
        let named = words.attributedText?.length ?? 0 > 0
        switch look {
        case .label(let minimum, let inset):
            guard named, !names, symbol != nil else { return size }
            let scale = (self.side ?? 36) / 36
            return CGSize(width: max(minimum * scale, ceil(glyph.intrinsicContentSize.width)) + inset * scale * 2, height: size.height)
        case .bar where named: return size
        case .bar: return CGSize(width: side ?? 44, height: side ?? 44)
        case .round(let own): return CGSize(width: side ?? own, height: side ?? own)
        }
    }

    func set(words text: NSAttributedString?) {
        guard text != given else { return }
        given = text
        showWords()
        measure()
    }
    /// The words as they were given; a player layout can show them larger.
    private var given: NSAttributedString?
    private func showWords() {
        if case .label = look, let given, let side {
            let text = NSMutableAttributedString(attributedString: given)
            given.enumerateAttribute(.font, in: NSRange(location: 0, length: given.length)) { font, range, _ in
                if let font = font as? UIFont { text.addAttribute(.font, value: font.withSize(font.pointSize * side / 36), range: range) }
            }
            words.attributedText = text
        } else { words.attributedText = given }
        if let painted { words.textColor = painted }
    }

    private func measure() {
        defer { setNeedsLayout() }
        let text = words.attributedText?.length ?? 0 > 0 ? ceil(words.intrinsicContentSize.width) : 0
        switch look {
        case .label(let minimum, let inset):
            let mark = symbol == nil ? 0 : ceil(glyph.intrinsicContentSize.width), scale = (side ?? 36) / 36
            size.width = max(minimum * scale, mark + (mark > 0 && text > 0 ? 6 : 0) + text) + inset * scale * 2
        case .bar: size.width = text > 0 ? 24 + 8 + text + 28 : side ?? 44
        case .round: break
        }
    }

    /// The round shape declared for a menu button, once (`layoutSubviews`).
    private var menuShaped = false

    override func layoutSubviews() {
        super.layoutSubviews()
        // A menu grows out of its button and shrinks back into it. A grouped button is a transparent
        // square inside the group's capsule, so the danmaku menu's glass collapsed to a square outline
        // over the picture (#11236); declaring the round shape it sits in lets it collapse into the
        // button itself, as the subtitles button beside it (a panel, no menu) never showed a box.
        if showsMenuAsPrimaryAction {
            layer.cornerRadius = bounds.height / 2
            if !menuShaped {
                menuShaped = true
                if #available(iOS 26, *) { cornerConfiguration = .capsule() }
            }
        }
        face.bounds = CGRect(origin: .zero, size: bounds.size)
        face.center = CGPoint(x: bounds.midX, y: bounds.midY)
        surface?.frame = bounds
        let round = min(bounds.width, bounds.height)
        pressed.frame = CGRect(x: (bounds.width - round) / 2, y: (bounds.height - round) / 2, width: round, height: round)
        pressed.layer.cornerRadius = round / 2
        let hasWords = words.attributedText?.length ?? 0 > 0
        words.isHidden = !hasWords
        guard hasWords else {
            glyph.frame = bounds
            return
        }
        let text = words.intrinsicContentSize
        let mark: CGFloat, gap: CGFloat
        if case .bar = look { mark = 24; gap = 8 } else { mark = symbol == nil ? 0 : ceil(glyph.intrinsicContentSize.width); gap = mark > 0 ? 6 : 0 }
        let left = (bounds.width - mark - gap - ceil(text.width)) / 2
        glyph.frame = CGRect(x: left, y: 0, width: mark, height: bounds.height)
        words.frame = CGRect(x: left + mark + gap, y: (bounds.height - text.height) / 2, width: ceil(text.width), height: text.height)
    }

    override var isHighlighted: Bool { didSet { if isHighlighted != oldValue { press() } } }
    override var isEnabled: Bool { didSet { if isEnabled != oldValue { press() } } }
    private func press() {
        let down = isHighlighted
        var bar = false
        if case .bar = look { bar = true }
        UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.65, initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.face.alpha = self.isEnabled ? (down ? 0.72 : 1) : 0.38
            self.pressed.alpha = down && bar && self.grouped ? 1 : 0
            // Gives under the finger, so a tap shows before the player answers.
            self.face.transform = down && !(bar && self.grouped) ? CGAffineTransform(scaleX: 0.9, y: 0.9) : .identity
        }
    }

    var reach: CGFloat { if case .bar(let reach) = look { reach } else { 0 } }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { bounds.insetBy(dx: -reach, dy: -reach).contains(point) }
}

/// Buttons in one capsule. The glass lies behind them, not around: a menu opens from its own button (#4883, #5829).
private final class PlayerButtonGroup: UIView {
    private let surface = PlayerSurfaceView()
    private var items: [UIView] = []
    /// Asked each time: a hosted view's own size changes (the battery, a badge arriving).
    var size: CGSize {
        let sizes = items.map(Self.size)
        return CGSize(width: sizes.reduce(0) { $0 + $1.width }, height: sizes.map(\.height).max() ?? 0)
    }
    init() { super.init(frame: .zero); addSubview(surface) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    var isEmpty: Bool { items.isEmpty }
    /// A tap in the capsule between its buttons: the buttons take their own, this takes the gaps, so the tap
    /// keeps the controls up instead of falling on the glass and doing nothing.
    var tapped: () -> Void = {}

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        tapped()
    }

    func set(_ next: [UIView], classic: Bool) {
        surface.set(classic: classic)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = classic ? 0.55 : 0
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 1)
        if next.map(ObjectIdentifier.init) != items.map(ObjectIdentifier.init) {
            for old in items where !next.contains(where: { $0 === old }) { old.removeFromSuperview() }
            items = next
            for item in next where item.superview !== self { addSubview(item) }
        }
        setNeedsLayout()
    }

    static func size(of view: UIView) -> CGSize {
        switch view {
        case let button as PlayerButton: button.size
        case is AirPlayMarkView: CGSize(width: 44, height: 44)
        // A hosted SwiftUI view, sized to what it shows (`sizingOptions`).
        default: view.intrinsicContentSize
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        surface.frame = bounds
        var x: CGFloat = 0
        for item in items {
            let size = Self.size(of: item)
            item.bounds = CGRect(origin: .zero, size: size)
            item.center = CGPoint(x: x + size.width / 2, y: bounds.height / 2)
            x += size.width
        }
    }
}

/// Lets a touch that isn't on a control through to the picture.
private final class PassthroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// The root of the controls. A touch that isn't on a control goes through to the picture. Before iOS 26 SwiftUI's own host
/// of a UIKit view keeps every such touch, so there the controls hold a view of their own for the picture's gestures
/// (`picture`). It used to be handed to the view under the host instead, found with a second hit test from inside this one:
/// on iOS 18 the app ran out of stack at the first touch (1.8.62).
private final class ControlsRootView: UIView {
    var picture: UIView? {
        didSet {
            oldValue?.removeFromSuperview()
            guard let picture else { return }
            picture.frame = bounds
            picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            insertSubview(picture, at: 0)
        }
    }
    /// Draws the glass of everything in it in one pass. Each button's glass on its own read the moving picture for itself,
    /// which took the system over three times the work.
    private var shared: UIVisualEffectView?
    /// Where the controls go.
    var content: UIView { shared?.contentView ?? self }

    init() {
        super.init(frame: .zero)
        guard #available(iOS 26, *), LiquidGlassSupport.current else { return }
        let effect = UIGlassContainerEffect()
        // Neighbours stay apart, as they were.
        effect.spacing = 0
        let view = UIVisualEffectView(effect: effect)
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(view)
        shared = view
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard hit === self || hit === shared || hit === shared?.contentView else { return hit }
        return picture
    }
}

private final class PlayerScrim: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    init(top: Bool) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        let dark = UIColor.black.withAlphaComponent(0.55).cgColor, clear = UIColor.black.withAlphaComponent(0).cgColor
        (layer as? CAGradientLayer)?.colors = top ? [dark, clear] : [clear, dark]
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

// MARK: The controls

final class PlayerControlsController: UIViewController {
    /// Views the player still draws in SwiftUI, placed among the controls: they only change now and then.
    struct Leaves {
        var status: AnyView, titleStatus: AnyView, playOn: AnyView, logo: AnyView, tags: AnyView, replay: AnyView
    }

    private var state = PlayerControlsState()
    private var applied = false
    var actions = PlayerControlsActions()
    private let clock: PlayerClock

    /// Everything that fades with the controls; the lock and Save Frame fade on their own.
    private let chrome = PassthroughView()
    private let topScrim = PlayerScrim(top: true), bottomScrim = PlayerScrim(top: false)
    private let back = PlayerButton(.bar(reach: 10), id: "player.close")
    private let titleView = PlayerTitleView()
    private let toolbar = PlayerButtonGroup(), audioOverflow = PlayerButtonGroup()
    private var barButtons: [UIView] = []
    private let airPlay = AirPlayMarkView()
    private let fill = PlayerButton(.bar(reach: 0), grouped: true, id: "player.videoFillButton")
    private let aspect = PlayerButton(.bar(reach: 0), grouped: true, id: "player.pictureAspectButton")
    private let favorite = PlayerButton(.bar(reach: 0), grouped: true, id: "player.favorite")
    private let pip = PlayerButton(.bar(reach: 0), grouped: true, id: "player.pip")
    private let settings = PlayerButton(.bar(reach: 0), grouped: true, id: "player.options")
    private let source = PlayerButton(.bar(reach: 0), grouped: true, id: "player.sourceButton")
    private let skipSettings = PlayerButton(.bar(reach: 0), grouped: true, id: "player.skipButton")
    private let audio = PlayerButton(.bar(reach: 0), grouped: true, id: "player.audio")
    private var play = PlayerButton(.round(68), id: "player.playPause")
    private var backward = PlayerButton(.round(52)), forward = PlayerButton(.round(52))
    private let lists = PlayerButtonGroup(), choices = PlayerButtonGroup()
    private let previousButton = PlayerButton(.round(36), grouped: true, id: "player.previous")
    private let nextButton = PlayerButton(.round(36), grouped: true, id: "player.next")
    private let episodes = PlayerButton(.label(minimum: 0, inset: 12), grouped: true, id: "player.episodes")
    private let channels = PlayerButton(.label(minimum: 0, inset: 12), grouped: true, id: "player.channels")
    private let guide = PlayerButton(.label(minimum: 0, inset: 12), grouped: true, id: "player.guide")
    private let backToLive = PlayerButton(.label(minimum: 0, inset: 12), grouped: true, id: "player.backToLive")
    private let mute = PlayerButton(.round(36), grouped: true, id: "player.unmute")
    private let danmaku = PlayerButton(.round(36), grouped: true, id: "player.danmaku")
    private let subtitles = PlayerButton(.round(36), grouped: true, id: "player.subtitlesMenu")
    private let speed = PlayerButton(.label(minimum: 36, inset: 6), grouped: true, id: "player.speed")
    private let rotate = PlayerButton(.round(36), grouped: true, id: "player.rotate")
    private let fullScreen = PlayerButton(.round(36), id: "player.fullScreen")
    private let liveBadge = UILabel()
    private let seekBar: SeekBarView
    // MobilePlayer already gives feedback when the lock changes, and the frame saver reports success/failure.
    private let lock = PlayerButton(.bar(reach: 12), id: "player.lock", feedbackOnActivation: false)
    private let saveFrame = PlayerButton(.bar(reach: 0), id: "player.saveFrameButton", feedbackOnActivation: false)
    private var hosts: [String: UIHostingController<AnyView>] = [:]
    private var reported: (CGFloat, CGFloat) = (0, 0)
    /// The list buttons' words are dropped for want of room (`fitWords`), and the row's width with them.
    private var wordsDropped = false
    private var fullRowWidth: CGFloat = 0
    /// The viewer's own arrangement (Sources › Layouts), in charge once its script answered.
    private var stage: PlayerLayoutStage?
    private var layoutScene: LayoutPlayerScene?
    /// The layout that failed, not to be tried again while this player is open.
    private var failedLayout: Int?
    private var leaves: Leaves?
    private var scripted: Bool { stage?.ready == true }
    /// A finger is on the seek bar.
    private var dragging = false

    init(clock: PlayerClock) {
        self.clock = clock
        seekBar = SeekBarView(clock: clock)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var pictureGestures: PictureGestures.Coordinator?
    /// The picture's gestures, where the controls take them (`ControlsRootView`).
    func apply(picture: PictureGestures?) {
        guard let picture else { return }
        if pictureGestures == nil, let root = view as? ControlsRootView {
            let coordinator = PictureGestures.Coordinator(), touches = UIView()
            PictureGestures.attach(coordinator, to: touches)
            pictureGestures = coordinator
            root.picture = touches
        }
        pictureGestures?.parent = picture
    }

    override func loadView() {
        let root = ControlsRootView()
        view = root
        view.backgroundColor = .clear
        view.overrideUserInterfaceStyle = .dark
        chrome.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        // The shading lies under the glass, not in its layer.
        for scrim in [topScrim, bottomScrim] { view.insertSubview(scrim, at: 0) }
        root.content.addSubview(chrome)
        titleView.isAccessibilityElement = true
        titleView.accessibilityTraits = .staticText
        titleView.layer.shadowColor = UIColor.black.cgColor
        liveBadge.text = L10n.text("LIVE")
        liveBadge.textColor = .white
        liveBadge.textAlignment = .center
        liveBadge.backgroundColor = .systemRed
        liveBadge.clipsToBounds = true
        liveBadge.font = Self.liveFont(12)
        for view in [back, titleView, toolbar, audioOverflow, liveBadge, seekBar, lists, choices, fullScreen, backward, play, forward] as [UIView] {
            chrome.addSubview(view)
        }
        audioOverflow.isHidden = true
        root.content.addSubview(lock)
        root.content.addSubview(saveFrame)
        wire()
    }

    /// A control used keeps the controls up a while longer.
    private func on(_ button: PlayerButton, _ act: @escaping (PlayerControlsActions) -> Void) {
        button.tapped = { [weak self] in
            guard let self else { return }
            act(self.actions)
            self.actions.keep()
        }
    }

    private func wire() {
        back.tapped = { [weak self] in self?.actions.close() }
        lock.tapped = { [weak self] in self?.actions.lock() }
        on(favorite) { $0.favorite() }
        on(pip) { $0.pip() }
        on(source) { $0.source() }
        on(skipSettings) { $0.skipSettings() }
        on(audio) { $0.audio() }
        on(settings) { $0.settings() }
        on(previousButton) { $0.previous() }
        on(nextButton) { $0.next() }
        on(episodes) { $0.episodes() }
        on(channels) { $0.channels() }
        on(guide) { $0.guide() }
        on(backToLive) { $0.backToLive() }
        on(mute) { $0.unmute() }
        on(subtitles) { $0.subtitles() }
        on(rotate) { $0.rotate() }
        on(fullScreen) { $0.fullScreen() }
        on(saveFrame) { $0.saveFrame() }
        for group in [toolbar, lists, choices] {
            group.tapped = { [weak self] in self?.actions.keep() }
        }
        airPlay.presenting = { [weak self] in self?.actions.holdChrome($0) }
        wireMiddle()
        speed.showsMenuAsPrimaryAction = true
        speed.menu = menu { [weak self] in self?.actions.speedMenu() ?? [] }
        aspect.showsMenuAsPrimaryAction = true
        aspect.preferredMenuElementOrder = .fixed
        aspect.menu = menu { [weak self] in
            PictureAspect.allCases.map { choice in
                UIAction(title: choice.title, state: choice == self?.state.aspect ? .on : .off) { _ in self?.actions.pickAspect(choice) }
            }
        }
        // A list of the sizes, as the ratios have: a tap went to the next one, and past the one wanted (#9155).
        fill.showsMenuAsPrimaryAction = true
        fill.preferredMenuElementOrder = .fixed
        fill.menu = menu { [weak self] in
            VideoFill.allCases.map { choice in
                UIAction(title: choice.title, state: choice == self?.state.fill ? .on : .off) { _ in self?.actions.pickFill(choice) }
            }
        }
        for button in [speed, aspect, fill, danmaku] {
            button.addAction(UIAction { [weak self] _ in self?.actions.keep() }, for: .menuActionTriggered)
        }
        // A tap opens the menu (owner, 12-29): showing or hiding the comments, sending one, finding others, the list and
        // their settings.
        danmaku.showsMenuAsPrimaryAction = true
        danmaku.preferredMenuElementOrder = .fixed
        danmaku.menu = menu { [weak self] in self?.actions.danmakuMenu() ?? [] }
        fill.accessibilityLabel = L10n.text("Picture Size")
        aspect.set(symbol: "aspectratio"); aspect.accessibilityLabel = L10n.text("Picture Aspect Ratio")
        pip.accessibilityLabel = L10n.text("Picture in Picture")
        settings.accessibilityLabel = L10n.text("Settings")
        source.set(symbol: "arrow.triangle.branch"); source.accessibilityLabel = L10n.text("Change Source")
        skipSettings.set(symbol: "arrow.right.to.line"); skipSettings.accessibilityLabel = L10n.text("Skip intro / outro")
        audio.set(symbol: "speaker.wave.2"); audio.accessibilityLabel = L10n.text("Audio")
        previousButton.set(symbol: "backward.end.fill")
        nextButton.set(symbol: "forward.end.fill")
        episodes.accessibilityLabel = L10n.text("Episodes")
        channels.accessibilityLabel = L10n.text("Channel List")
        guide.accessibilityLabel = L10n.text("Program Guide")
        backToLive.accessibilityLabel = L10n.text("Back to Live")
        mute.set(symbol: "speaker.slash.fill"); mute.accessibilityLabel = L10n.text("Unmute")
        danmaku.accessibilityLabel = L10n.text("Danmaku")
        subtitles.accessibilityLabel = L10n.text("Subtitles")
        speed.accessibilityLabel = L10n.text("Playback Speed")
        saveFrame.set(symbol: "camera"); saveFrame.accessibilityLabel = L10n.text("Save Frame")
        seekBar.hold = { [weak self] held in
            self?.dragging = held
            self?.actions.hold(held)
            self?.fadeForScrub()
        }
        seekBar.sought = { [weak self] in self?.actions.sought() }
    }

    private func wireMiddle() {
        on(play) { $0.playPause() }
        on(backward) { [weak self] in if self?.state.channelSteps == true { $0.previous() } else { $0.skip(-(self?.state.skipStep ?? 0)) } }
        on(forward) { [weak self] in if self?.state.channelSteps == true { $0.next() } else { $0.skip(self?.state.skipStep ?? 0) } }
    }

    /// Built as it opens, so it says what is true then.
    private func menu(_ elements: @escaping () -> [UIMenuElement]) -> UIMenu {
        UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
            self?.actions.keep()
            done(elements())
        }])
    }

    // MARK: State

    func apply(_ next: PlayerControlsState, leaves: Leaves) {
        loadViewIfNeeded()
        let old = state, first = !applied
        // The hosted views read what they show themselves; they are handed over again only with a change.
        guard first || next != old else { return }
        state = next
        applied = true
        self.leaves = leaves
        syncLayout()
        if first || next.inline != old.inline { rebuildMiddle() }
        configure(leaves)
        view.setNeedsLayout()
        // Buttons that come, go or move do so at once; only the controls as a whole fade.
        UIView.performWithoutAnimation { view.layoutIfNeeded() }
        let shows = { [self] in
            showChrome()
            let edge = next.shown && next.transport && !next.scrubbing && !next.docked && !next.inline
            lock.alpha = next.inline || next.docked ? 0 : next.locked ? (next.lockFlash ? 1 : 0) : edge ? 1 : 0
            saveFrame.alpha = edge && !next.locked && next.saveFrame != nil ? (next.saveFrame?.enabled == true ? 1 : 0.38) : 0
            saveFrame.transform = next.saveFrame?.dodges == true ? CGAffineTransform(translationX: 0, y: -72) : .identity
        }
        if first || view.window == nil { shows() } else {
            UIView.animate(withDuration: next.visible == old.visible ? 0.2 : 0.3, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut], animations: shows)
        }
        fadeForScrub(animated: !first)
    }

    /// Not while a layout is starting (some hundredths of a second): the standard one flashed before it.
    private func showChrome() {
        for view in [chrome, topScrim, bottomScrim] as [UIView] { view.alpha = state.visible && (stage == nil || scripted) ? 1 : 0 }
    }

    /// A watch page's middle buttons are smaller: a round button's size is its own for good.
    private func rebuildMiddle() {
        let sizes: (CGFloat, CGFloat) = state.inline ? (50, 40) : (68, 52)
        guard play.size.width != sizes.0 else { return }
        for button in [play, backward, forward] { button.removeFromSuperview() }
        play = PlayerButton(.round(sizes.0), id: "player.playPause")
        backward = PlayerButton(.round(sizes.1))
        forward = PlayerButton(.round(sizes.1))
        for button in [backward, play, forward] { chrome.addSubview(button) }
        wireMiddle()
    }

    private func configure(_ leaves: Leaves) {
        let s = state
        for button in [back, play, backward, forward, fullScreen, saveFrame] { button.set(classic: s.classic) }
        lock.set(classic: s.classic, backed: s.locked)

        titleView.apply(title: s.title, shown: s.visible, still: UIAccessibility.isReduceMotionEnabled,
                        rightToLeft: view.effectiveUserInterfaceLayoutDirection == .rightToLeft)
        titleView.accessibilityLabel = s.title.whole
        back.set(symbol: s.stops ? "xmark" : "chevron.backward"); back.accessibilityLabel = L10n.text(s.stops ? "Stop" : "Back")
        titleView.isHidden = s.inline

        var bar: [UIView] = []
        if s.showsStatus, !s.inline, !s.upright { bar.append(host("status", leaves.status)) } else { drop("status") }
        if s.showsStatus, !s.inline, s.upright { place(host("titleStatus", leaves.titleStatus)) } else { drop("titleStatus") }
        if s.devices { bar.append(host("playOn", playOn(leaves))) } else { drop("playOn"); if s.airPlay { bar.append(airPlay) } }
        if let value = s.fill { fill.set(symbol: value.symbol); fill.accessibilityValue = value.title; bar.append(fill) }
        if let value = s.aspect { aspect.accessibilityValue = value.title; bar.append(aspect) }
        if let value = s.favorite {
            favorite.set(symbol: value.on ? "heart.fill" : "heart")
            favorite.accessibilityLabel = L10n.text(value.on ? "Remove %@ from favorites" : "Add %@ to favorites", value.channel)
            favorite.isSelected = value.on
            bar.append(favorite)
        }
        if let value = s.pip { pip.set(symbol: value.active ? "pip.exit" : "pip.enter"); pip.isEnabled = value.canStart; bar.append(pip) }
        settings.set(symbol: s.settingsFilled ? "gearshape.fill" : "gearshape")
        if s.source { bar.append(source) }
        if s.skipSettings { bar.append(skipSettings) }
        if s.audio { bar.append(audio) }
        bar.append(settings)
        barButtons = scripted ? [] : bar
        arrangeToolbar(overflow: needsAudioOverflow(width: view.bounds.width - (s.inline ? 16 : 32)))

        play.set(symbol: s.paused ? "play.fill" : "pause.fill", replacing: true)
        play.accessibilityLabel = L10n.text(s.paused ? "Play" : "Pause")
        play.isHidden = !s.transport
        backward.isHidden = !s.channelSteps && (!s.transport || s.skipStep == nil)
        forward.isHidden = backward.isHidden
        backward.accessibilityIdentifier = s.channelSteps ? "player.previousChannel" : nil
        forward.accessibilityIdentifier = s.channelSteps ? "player.nextChannel" : nil
        if s.channelSteps {
            backward.set(symbol: "backward.end.fill")
            forward.set(symbol: "forward.end.fill")
            backward.accessibilityLabel = L10n.text("Previous Channel")
            forward.accessibilityLabel = L10n.text("Next Channel")
        } else if let step = s.skipStep {
            backward.set(symbol: SkipInterval.symbol(forward: false, seconds: step))
            forward.set(symbol: SkipInterval.symbol(forward: true, seconds: step))
            backward.accessibilityLabel = L10n.text("Back %@ seconds", String(Int(step)))
            forward.accessibilityLabel = L10n.text("Forward %@ seconds", String(Int(step)))
        }

        let row = s.transport && !s.inline
        if row { place(host("logo", leaves.logo)) } else { drop("logo") }
        if row, s.showsTags { place(host("tags", tags(leaves))) } else { drop("tags") }
        if case .replay = s.bottom { place(host("replay", leaves.replay)) } else { drop("replay") }
        liveBadge.isHidden = s.bottom != .live
        seekBar.isHidden = s.bottom != .timeline
        var seek = s.seek
        seek.visible = seek.visible && s.bottom == .timeline
        if s.bottom == .timeline { seekBar.apply(seek) } else { seekBar.stop() }

        // Upright, a live channel's or a replay's list buttons keep only their symbols, or the row ran past the screen (#4170).
        let tight = s.upright && (s.live || s.backToLive)
        var list: [UIView] = [], choice: [UIView] = []
        // Previous and Next at the capsule's two ends, the lists between them, as on the Mac: beside each other, a
        // tap meant for one changed the episode the other way (#11216, #1113).
        if let value = s.previous { previousButton.accessibilityLabel = value.title; previousButton.isEnabled = !value.busy; list.append(previousButton) }
        if s.episodes { name(episodes, PlayerEpisodesSheet.symbol, L10n.text("Episodes")); list.append(episodes) }
        if s.channels { name(channels, PlayerChannelsSheet.symbol, tight ? nil : L10n.text("Channel List")); list.append(channels) }
        if s.guide { name(guide, PlayerGuideSheet.symbol, tight ? nil : L10n.text("Program Guide")); list.append(guide) }
        if s.backToLive { name(backToLive, "dot.radiowaves.left.and.right", L10n.text("Back to Live")); list.append(backToLive) }
        if let value = s.next { nextButton.accessibilityLabel = value.title; nextButton.isEnabled = !value.busy; list.append(nextButton) }
        if s.muted { choice.append(mute) }
        if let on = s.danmaku { danmaku.set(symbol: DanmakuPreference.symbol(shown: on)); danmaku.accessibilityValue = L10n.text(on ? "On" : "Off"); choice.append(danmaku) }
        if let on = s.subtitles {
            subtitles.set(symbol: on ? "captions.bubble.fill" : "captions.bubble")
            subtitles.set(tint: on ? .systemOrange : .white)
            subtitles.accessibilityValue = L10n.text(on ? "On" : "Off")
            choice.append(subtitles)
        }
        if let value = s.speed { setSpeed(value); choice.append(speed) }
        if let turned = s.rotated {
            rotate.set(symbol: turned ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate")
            rotate.accessibilityLabel = L10n.text(turned ? "Rotate to Portrait" : "Rotate to Landscape")
            choice.append(rotate)
        }
        offered = Set((bar + list + choice).map(ObjectIdentifier.init))
        if scripted {
            // Loose in the layout, each has the shadow its group gave it.
            for case let button as PlayerButton in bar + list + choice { button.set(classic: s.classic) }
            list = []; choice = []
        }
        lists.set(list, classic: s.classic)
        choices.set(choice, classic: s.classic)
        let buttons = s.bottom != .none
        lists.isHidden = list.isEmpty || !buttons
        choices.isHidden = choice.isEmpty || !buttons
        fullScreen.isHidden = s.fullScreen == nil || !buttons
        if let full = s.fullScreen {
            fullScreen.set(symbol: full ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            fullScreen.accessibilityLabel = L10n.text(full ? "Exit Full Screen" : "Full Screen")
        }

        wordsDropped = false
        fullRowWidth = bottomRowWidth()

        lock.isHidden = s.inline
        lock.set(symbol: s.locked ? "lock.fill" : "lock.open.fill", replacing: true)
        // Locked, the button says what it undoes: a bare padlock left people stuck in a player that seemed frozen (#729).
        lock.set(words: s.locked ? NSAttributedString(string: L10n.text("Unlock Controls"), attributes: [.font: Self.lockFont, .foregroundColor: UIColor.white]) : nil)
        lock.accessibilityLabel = L10n.text(s.locked ? "Unlock Controls" : "Lock Controls")
        saveFrame.isHidden = s.saveFrame == nil || s.inline
        saveFrame.isUserInteractionEnabled = s.saveFrame?.enabled == true
    }
    private static var lockFont: UIFont { UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .semibold)) }
    private static let wordFont = UIFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold)

    private func name(_ button: PlayerButton, _ symbol: String, _ words: String?) {
        button.set(symbol: symbol)
        button.set(words: words.map { NSAttributedString(string: $0, attributes: [.font: Self.wordFont, .foregroundColor: UIColor.white]) })
    }

    /// At normal speed it says "Speed": a bare "1×" didn't read as a button (#3939).
    private func setSpeed(_ value: PlayerControlsState.Speed) {
        let font: [NSAttributedString.Key: Any] = [.font: Self.wordFont, .foregroundColor: UIColor.white]
        let text = NSMutableAttributedString(string: value.playing == 1 && value.chosen == 1 ? L10n.text("Speed") : PlayerSpeedPicker.label(value.playing), attributes: font)
        // Slower than chosen: the video can't play that fast.
        if !value.boosted, value.playing < value.chosen {
            text.append(NSAttributedString(string: " " + PlayerSpeedPicker.label(value.chosen), attributes: [
                .font: Self.wordFont, .foregroundColor: UIColor.white.withAlphaComponent(0.55), .strikethroughStyle: NSUnderlineStyle.single.rawValue,
            ]))
        }
        speed.set(words: text)
        speed.accessibilityValue = PlayerSpeedPicker.label(value.playing)
    }

    // MARK: Player layouts

    private var offered: Set<ObjectIdentifier> = []
    /// Off for the standard arrangement alone (`PlayerLayoutComparison`).
    var usesLayouts = true
    /// A script to try out of sight (`PlayerLayoutTrial`) instead of the chosen layout, and how it failed.
    var trying: LayoutProject?
    private(set) var tryFailure: Error?
    /// They fade on their own.
    private static let apart: Set<String> = ["Lock", "SaveFrame"]

    /// Starts, changes or drops the layout as Sources › Layouts says.
    private func syncLayout() {
        let library = PlayerLayoutLibrary.shared
        guard stage?.revision != library.revision, failedLayout != library.revision else { return }
        dropLayout()
        guard usesLayouts, let source = trying ?? library.playing else { return }
        stage = PlayerLayoutStage(source: source, revision: library.revision, named: covers, chrome: chrome, shades: (topScrim, bottomScrim), clock: clock, hooks: .init(
            part: { [weak self] in self?.part($0) },
            measure: { [weak self] in self?.measure($0, $1, $2, $3, $4) ?? .zero },
            style: { [weak self] in self?.style($0, $1) },
            run: { [weak self] in self?.run($0) },
            keep: { [weak self] in self?.actions.keep() },
            scrub: { [weak self] in self?.seekBar.drag($0, across: $1) },
            changed: { [weak self] in self?.layoutAnswered() },
            failed: { [weak self] in self?.layoutFailed($0) }))
        // Out of sight (a trial) nothing is drawn in 3D.
        if trying == nil { layoutScene = LayoutPlayerScene(source, chrome: chrome, clock: clock, named: covers) { [weak self] in self?.run($0) } }
    }

    private func layoutAnswered() {
        guard let leaves else { return }
        // The first answer takes the buttons out of their groups.
        if !toolbar.isEmpty || chrome.alpha == 0 { configure(leaves) }
        view.setNeedsLayout()
        UIView.performWithoutAnimation { view.layoutIfNeeded() }
        if chrome.alpha == 0, state.visible { UIView.animate(withDuration: 0.2) { self.showChrome() } }
    }

    private func layoutFailed(_ error: Error) {
        failedLayout = PlayerLayoutLibrary.shared.revision
        if trying == nil { PlayerLayoutLibrary.shared.failed(error) } else { tryFailure = error }
        dropLayout()
        showChrome()
    }

    /// Back to the standard arrangement.
    private func dropLayout() {
        guard let stage else { return }
        stage.stop()
        self.stage = nil
        layoutScene?.stop(); layoutScene = nil
        for (_, part) in allParts {
            style(part, [:])
            part.isHidden = false
            if part !== lock, part !== saveFrame { part.alpha = 1; part.transform = .identity }
        }
        for shade in [topScrim, bottomScrim] { shade.isHidden = false }
        guard applied, let leaves else { return }
        configure(leaves)
        view.setNeedsLayout()
    }

    private let covers = PageData.Covers()
    private var layoutContext: PlayerLayoutContext {
        let s = state
        var context = PlayerLayoutContext()
        context.width = view.bounds.width; context.height = view.bounds.height
        context.landscape = view.bounds.width > view.bounds.height; context.upright = s.upright
        context.pad = traitCollection.userInterfaceIdiom == .pad; context.inline = s.inline
        context.classic = s.classic; context.lockOnRight = s.lockOnRight; context.timeBeside = s.timeBeside
        context.paused = s.paused; context.live = s.live; context.muted = s.muted; context.locked = s.locked
        context.scrubbing = s.scrubbing; context.fullScreen = s.fullScreen == true
        context.transport = s.transport; context.channelSteps = s.channelSteps
        context.speed = Double(s.speed?.playing ?? 1)
        context.title = s.title.name; context.episode = s.title.detail; context.nextEpisode = s.next?.title
        context.poster = s.poster.flatMap { covers.name($0.poster, $0.headers).string }
        context.bottom = switch s.bottom { case .none: .none; case .live: .live; case .timeline: .timeline; case .replay: .replay; case .connecting: .connecting }
        return context
    }

    private func layoutScripted() {
        guard let stage else { return }
        let whole = whole
        for group in [toolbar, audioOverflow, lists, choices] { group.isHidden = true }
        partViews = Dictionary(allParts.map { ($0.name, $0.view) }, uniquingKeysWith: { a, _ in a })
        stage.visible = state.visible
        layoutScene?.show(layoutContext, room: view.bounds, whole: whole, visible: state.visible, plays: state.bottom != .none)
        stage.place(in: view.bounds, whole: whole, classic: state.classic, scrubbing: state.scrubbing || dragging, parts: allParts, apart: Self.apart)
        // Its place stays empty while the stream connects (#5364).
        if state.bottom == .connecting { seekBar.isHidden = true }
        // Locked with no lock of its own, the layout can't be got out of: the standard one shows.
        if state.locked, lock.isHidden, !state.inline {
            lock.isHidden = false
            style(lock, [:])
            put(lock, lock.size, x: state.lockOnRight ? view.bounds.maxX - 16 - lock.size.width : 16, middle: view.bounds.midY)
        }
        // In a page nothing drops from the top.
        if !state.inline { report(top: stage.topBar ?? 16, from: 16) }
    }

    private var allParts: [(name: String, view: UIView)] {
        var parts: [(String, UIView)] = [
            ("Back", back), ("Title", titleView), ("PictureSize", fill), ("PictureAspect", aspect), ("Favorite", favorite), ("PictureInPicture", pip),
            ("ChangeSource", source), ("SkipIntro", skipSettings), ("Audio", audio), ("Settings", settings), ("PlayPause", play), ("SkipBack", backward),
            ("SkipForward", forward), ("Previous", previousButton), ("Next", nextButton), ("Episodes", episodes), ("Channels", channels), ("Guide", guide), ("BackToLive", backToLive),
            ("Unmute", mute), ("Danmaku", danmaku), ("Subtitles", subtitles), ("Speed", speed), ("Rotate", rotate), ("FullScreen", fullScreen),
            ("Lock", lock), ("SaveFrame", saveFrame), ("SeekBar", seekBar), ("LiveBadge", liveBadge), ("AirPlay", hosts["playOn"]?.view ?? airPlay)]
        for (name, key) in [("Status", "status"), ("TitleStatus", "titleStatus"), ("Logo", "logo"), ("Tags", "tags"), ("ReplayBar", "replay")] {
            if let view = hosts[key]?.view { parts.append((name, view)) }
        }
        return parts
    }

    /// `allParts` by name, as of the last layout.
    private var partViews: [String: UIView] = [:]
    private func part(_ name: String) -> (view: UIView, offered: Bool)? {
        guard let view = partViews[name] else { return nil }
        let s = state
        let there = switch name {
        case "Back": true
        case "Title", "Lock": !s.inline
        case "SaveFrame": s.saveFrame != nil && !s.inline
        case "PlayPause": s.transport
        case "SkipBack", "SkipForward": s.channelSteps || s.transport && s.skipStep != nil
        // While the stream connects the bar's place stays empty (#5364).
        case "SeekBar": s.bottom == .timeline || s.bottom == .connecting
        case "LiveBadge": s.bottom == .live
        case "FullScreen": s.fullScreen != nil && s.bottom != .none
        case "Previous", "Next", "Episodes", "Channels", "Guide", "BackToLive", "Unmute", "Danmaku", "Subtitles", "Speed", "Rotate":
            offered.contains(ObjectIdentifier(view)) && s.bottom != .none
        case "Logo", "Tags", "ReplayBar", "TitleStatus": true
        default: offered.contains(ObjectIdentifier(view))
        }
        return (view, there)
    }

    private func measure(_ name: String, _ view: UIView, _ node: PlayerLayoutNode, _ width: CGFloat?, _ height: CGFloat?) -> CGSize {
        if let button = view as? PlayerButton {
            // A named button's size follows its type.
            if node.options["size"] != nil || button.resized { style(button, node.options) }
            return button.size(side: node.options["size"]?.number.map { CGFloat($0) }, names: node.options["names"] != .bool(false))
        }
        if ["Title", "LiveBadge", "Tags", "AirPlay"].contains(name) { style(view, node.options) }
        switch name {
        case "Title": return CGSize(width: min(titleView.whole.width, width ?? .infinity), height: titleView.whole.height)
        case "SeekBar": return CGSize(width: width ?? 200, height: node.options["timeRow"] == .bool(false) ? SeekBarView.barRow : SeekBar<EmptyView>.height)
        case "ReplayBar":
            let room = width.map { $0.isFinite && $0 > 0 ? $0 : 1000 } ?? 1000
            return CGSize(width: width ?? 200, height: hosts["replay"]?.sizeThatFits(in: CGSize(width: room, height: 1000)).height ?? 0)
        case "LiveBadge":
            let text = liveBadge.intrinsicContentSize, scale = Self.liveScale(node.options)
            return CGSize(width: ceil(text.width) + 20 * scale, height: ceil(text.height) + 10 * scale)
        case "AirPlay" where view is AirPlayMarkView:
            let side = AirPlayMarkView.side(node.options["size"]?.number.map { CGFloat($0) })
            return CGSize(width: side, height: side)
        default: return PlayerButtonGroup.size(of: view)
        }
    }

    private func style(_ view: UIView, _ options: [String: JSONValue]) {
        let color = UIColor(layout: options["color"]?.string)
        switch view {
        case let button as PlayerButton:
            button.restyle(side: options["size"]?.number.map { CGFloat($0) }, plain: options["plain"] == .bool(true), color: color)
        case seekBar:
            seekBar.restyle(tint: color, rail: UIColor(layout: options["track"]?.string), thickness: options["thickness"]?.number.map { CGFloat($0) },
                            knob: options["knob"]?.number.map { CGFloat($0) }, font: Self.type(options), plain: options["plain"] == .bool(true))
        case let mark as AirPlayMarkView: mark.restyle(side: options["size"]?.number.map { CGFloat($0) }, color: color)
        case titleView: titleView.restyle(font: Self.type(options), color: color)
        case liveBadge:
            let scale = Self.liveScale(options), plain = options["plain"] == .bool(true)
            liveBadge.font = Self.liveFont(12 * scale)
            liveBadge.backgroundColor = plain ? .clear : color ?? .systemRed
            liveBadge.textColor = plain ? color ?? .white : .white
            liveBadge.layer.cornerRadius = (ceil(liveBadge.intrinsicContentSize.height) + 10 * scale) / 2
        case hosts["playOn"]?.view:
            let side = options["size"]?.number.map { AirPlayMarkView.side(CGFloat($0)) } ?? 44
            guard side != playOnLook.side || color != playOnLook.color, let leaves else { return }
            playOnLook = (side, color)
            _ = host("playOn", playOn(leaves))
        case hosts["tags"]?.view:
            let change = PlaybackTagStyle.Change(options)
            guard change != tagChange, let leaves else { return }
            tagChange = change
            _ = host("tags", tags(leaves))
        default: break
        }
    }
    /// The devices' menu in AirPlay's place, as a player layout wants it.
    private var playOnLook: (side: CGFloat, color: UIColor?) = (44, nil)
    private func playOn(_ leaves: Leaves) -> AnyView {
        let (side, color) = playOnLook
        guard side != 44 || color != nil else { return leaves.playOn }
        // Its symbol is white, which takes the colour as it is.
        return AnyView(leaves.playOn.colorMultiply(color.map(Color.init(uiColor:)) ?? .white).scaleEffect(side / 44).frame(width: side, height: side))
    }
    private var tagChange: PlaybackTagStyle.Change?
    private func tags(_ leaves: Leaves) -> AnyView { AnyView(leaves.tags.environment(\.playbackTagChange, tagChange)) }
    private static func liveFont(_ size: CGFloat) -> UIFont { UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: size, weight: .bold)) }
    private static func liveScale(_ options: [String: JSONValue]) -> CGFloat { CGFloat(min(40, max(8, options["size"]?.number ?? 12))) / 12 }
    /// The type `.font(size, weight)` gave a part of the player.
    private static func type(_ options: [String: JSONValue]) -> (size: CGFloat, weight: UIFont.Weight)? {
        guard let font = options["font"]?.object, let size = font["size"]?.number else { return nil }
        return (CGFloat(min(60, max(8, size))), UIFont.Weight(layout: font["weight"]?.string))
    }

    /// What a layout's own button asks for: only what the player's buttons do.
    private func run(_ command: PlayerLayoutScript.Command) {
        let s = state
        switch command.name {
        case "playPause": actions.playPause()
        case "next": if s.next != nil || s.channelSteps { actions.next() }
        case "previous": actions.previous()
        case "skip": if s.bottom == .timeline, let seconds = command.value { actions.skip(min(3600, max(-3600, seconds))) }
        case "settings": actions.settings()
        case "episodes": if s.episodes { actions.episodes() }
        case "channels": if s.channels { actions.channels() }
        case "guide": if s.guide { actions.guide() }
        case "subtitles": actions.subtitles()
        case "audio": actions.audio()
        case "source": if s.source { actions.source() }
        case "favorite": if s.favorite != nil { actions.favorite() }
        case "pictureInPicture": if s.pip?.canStart == true { actions.pip() }
        case "rotate": if s.rotated != nil { actions.rotate() }
        case "fullScreen": if s.fullScreen != nil { actions.fullScreen() }
        case "lock": if !s.inline { actions.lock() }
        case "saveFrame": if s.saveFrame?.enabled == true { actions.saveFrame() }
        case "unmute": actions.unmute()
        case "backToLive": if s.backToLive { actions.backToLive() }
        case "close": actions.close()
        default: break
        }
    }

    /// Where every part that shows is, to try a layout (`PlayerLayoutTrial`) and to compare the template with the standard
    /// arrangement (`PlayerLayoutComparison`).
    var places: [String: CGRect] {
        view.layoutIfNeeded()
        for group in [toolbar, audioOverflow, lists, choices] { group.layoutIfNeeded() }
        var out: [String: CGRect] = [:]
        for (name, part) in allParts where part.superview != nil {
            var above: UIView? = part, hidden = false
            while let next = above, next !== view { hidden = hidden || next.isHidden; above = next.superview }
            if !hidden, above === view { out[name] = part.convert(part.bounds, to: view) }
        }
        for (name, shade) in [("topShade", topScrim), ("bottomShade", bottomScrim)] where !shade.isHidden { out[name] = shade.frame }
        out["reported"] = CGRect(x: 0, y: reported.0, width: 0, height: 0)
        return out
    }
    var layoutReady: Bool { scripted }

    // MARK: Hosted views

    private func host(_ key: String, _ content: AnyView) -> UIView {
        if let kept = hosts[key] { kept.rootView = content; return kept.view }
        let controller = UIHostingController(rootView: content)
        controller.sizingOptions = [.intrinsicContentSize, .preferredContentSize]
        controller.safeAreaRegions = []
        controller.view.backgroundColor = .clear
        addChild(controller)
        hosts[key] = controller
        chrome.addSubview(controller.view)
        controller.didMove(toParent: self)
        return controller.view
    }

    private func place(_ view: UIView) { if view.superview !== chrome { chrome.addSubview(view) } }

    private func drop(_ key: String) {
        guard let controller = hosts.removeValue(forKey: key) else { return }
        controller.willMove(toParent: nil)
        controller.view.removeFromSuperview()
        controller.removeFromParent()
    }

    override func preferredContentSizeDidChange(forChildContentContainer container: UIContentContainer) {
        super.preferredContentSizeDidChange(forChildContentContainer: container)
        toolbar.setNeedsLayout()
        view.setNeedsLayout()
    }

    // MARK: Layout

    /// The middle, the row over the seek bar and the buttons make way for the frame above the handle.
    private func fadeForScrub(animated: Bool = true) {
        if scripted, let stage {
            let held = state.scrubbing || dragging, change = { stage.fade(scrubbing: held, apart: Self.apart) }
            if animated { UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction], animations: change) } else { change() }
            return
        }
        let s = state, alpha: CGFloat = s.scrubbing || dragging ? 0 : 1
        let views = [backward, play, forward, lists, choices, fullScreen] as [UIView] + ["logo", "tags"].compactMap { hosts[$0]?.view }
        guard views.contains(where: { $0.alpha != alpha }) else { return }
        let change = { views.forEach { $0.alpha = alpha } }
        if animated { UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction], animations: change) } else { change() }
    }

    fileprivate func stopLayout() { stage?.stop(); stage = nil; layoutScene?.stop(); layoutScene = nil }

    private func put(_ view: UIView, _ size: CGSize, x: CGFloat, middle: CGFloat) {
        // Bounds and centre: a pressed button is scaled.
        view.bounds = CGRect(origin: .zero, size: size)
        view.center = CGPoint(x: x + size.width / 2, y: middle)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard applied, view.bounds.width > 0 else { return }
        chrome.frame = view.bounds
        stage?.update(layoutContext)
        if scripted { return layoutScripted() }
        let s = state, area = view.bounds.insetBy(dx: s.inline ? 8 : 16, dy: s.inline ? 8 : 16)
        layoutScrims()
        layoutTop(area)
        layoutBottom(area)
        // The middle.
        // Wider while a channel loads, for the dots and the speed in Play's place.
        let gap: CGFloat = s.channelSteps ? (s.transport ? 28 : 60) : 20
        put(play, play.size, x: view.bounds.midX - play.size.width / 2, middle: view.bounds.midY)
        put(backward, backward.size, x: play.center.x - play.size.width / 2 - gap - backward.size.width, middle: view.bounds.midY)
        put(forward, forward.size, x: play.center.x + play.size.width / 2 + gap, middle: view.bounds.midY)
        // The lock on its edge, Save Frame across from it.
        let far = view.bounds.maxX - 16
        put(lock, lock.size, x: s.lockOnRight ? far - lock.size.width : 16, middle: view.bounds.midY)
        put(saveFrame, saveFrame.size, x: s.lockOnRight ? 16 : far - saveFrame.size.width, middle: view.bounds.midY)
    }

    /// Out to the screen's edges, past the safe area the controls keep to.
    private var whole: CGRect {
        let whole = state.inline ? view.bounds : view.window.map { view.convert($0.bounds, from: $0) } ?? view.bounds
        // A picture of a sideways player, taken in an upright window.
        return whole.width < view.bounds.width ? view.bounds.insetBy(dx: -60, dy: -22) : whole
    }
    private func layoutScrims() {
        let whole = whole
        topScrim.frame = CGRect(x: whole.minX, y: whole.minY, width: whole.width, height: state.inline ? 70 : 150)
        let height: CGFloat = state.inline ? 80 : 150
        bottomScrim.frame = CGRect(x: whole.minX, y: whole.maxY - height, width: whole.width, height: height)
    }

    /// If the extra Audio button does not fit beside the existing controls, it gets a capsule just below
    /// the top row, on the right. The actual width includes changes in Split View.
    private func needsAudioOverflow(width: CGFloat) -> Bool {
        state.audio && width > 0 && barButtons.map { PlayerButtonGroup.size(of: $0).width }.reduce(0, +) > width
    }

    private func arrangeToolbar(overflow: Bool) {
        if overflow {
            toolbar.set(barButtons.filter { $0 !== audio }, classic: state.classic)
            audioOverflow.set([audio], classic: state.classic)
        } else {
            audioOverflow.set([], classic: state.classic)
            toolbar.set(barButtons, classic: state.classic)
        }
        audioOverflow.isHidden = !overflow
    }

    /// One row when it fits. On a phone held upright Back and the buttons share the first row and the title has the next
    /// one to itself; on a screen too narrow for that, the buttons take the first row alone and Back goes beside the title.
    private func layoutTop(_ area: CGRect) {
        let s = state, spacing: CGFloat = 12, rowSpacing: CGFloat = 10, minimum: CGFloat = 160
        // A rotation or a window resize can change whether Audio fits. Only move it when the arrangement changes.
        let overflow = needsAudioOverflow(width: area.width)
        if overflow == audioOverflow.isHidden { arrangeToolbar(overflow: overflow) }
        let back = self.back.size, buttons = toolbar.size
        let right = area.maxX - buttons.width
        guard !s.inline else {
            let middle = area.minY + max(back.height, buttons.height) / 2
            put(self.back, back, x: area.minX, middle: middle)
            put(toolbar, buttons, x: right, middle: middle)
            return
        }
        let status = hosts["titleStatus"]?.view
        let badge = status.map(PlayerButtonGroup.size) ?? .zero
        let titleHeight = max(titleView.whole.height, badge.height)
        func title(x: CGFloat, middle: CGFloat, room: CGFloat) {
            let width = min(titleView.whole.width, max(0, room - (badge.width > 0 ? badge.width + spacing : 0)))
            put(titleView, CGSize(width: width, height: titleView.whole.height), x: x, middle: middle)
            if let status { put(status, badge, x: x + room - badge.width, middle: middle) }
        }
        var bottom: CGFloat
        if back.width + spacing + minimum + spacing + buttons.width <= area.width {
            let row = max(back.height, buttons.height, titleHeight), middle = area.minY + row / 2
            put(self.back, back, x: area.minX, middle: middle)
            title(x: area.minX + back.width + spacing, middle: middle, room: area.width - back.width - buttons.width - 2 * spacing)
            put(toolbar, buttons, x: right, middle: middle)
            bottom = area.minY + row
        } else if back.width + spacing + buttons.width <= area.width {
            let row = max(back.height, buttons.height)
            put(self.back, back, x: area.minX, middle: area.minY + row / 2)
            put(toolbar, buttons, x: right, middle: area.minY + row / 2)
            title(x: area.minX, middle: area.minY + row + rowSpacing + titleHeight / 2, room: area.width)
            bottom = area.minY + row + rowSpacing + titleHeight
        } else {
            put(toolbar, buttons, x: right, middle: area.minY + buttons.height / 2)
            let row = max(back.height, titleHeight), middle = area.minY + buttons.height + rowSpacing + row / 2
            put(self.back, back, x: area.minX, middle: middle)
            title(x: area.minX + back.width + spacing, middle: middle, room: area.width - back.width - spacing)
            bottom = area.minY + buttons.height + rowSpacing + row
        }
        if overflow {
            let size = audioOverflow.size
            put(audioOverflow, size, x: area.maxX - size.width, middle: bottom + rowSpacing + size.height / 2)
            bottom += rowSpacing + size.height
        }
        report(top: bottom, from: area.minY)
    }

    private func report(top bottom: CGFloat, from start: CGFloat) {
        let place = (bottom - start, view.convert(CGPoint(x: 0, y: bottom), to: nil).y)
        guard abs(place.0 - reported.0) > 0.5 || abs(place.1 - reported.1) > 0.5 else { return }
        reported = place
        // Not from inside the layout pass: the player's own view reads it.
        DispatchQueue.main.async { [weak self] in self?.actions.topRow(place.0, place.1) }
    }

    /// The bottom row's buttons at their current widths, the gaps between their groups, and a live badge beside them.
    private func bottomRowWidth() -> CGFloat {
        let widths = [lists, choices].filter { !$0.isHidden }.map(\.size.width)
            + (fullScreen.isHidden ? [] : [fullScreen.size.width])
        let badge = state.bottom == .live ? ceil(liveBadge.intrinsicContentSize.width) + 28 : 0
        return widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * 8 + badge
    }

    /// The lists are pinned to the row's start and the choices to its end, with nothing checking the two against each
    /// other: a full row (next, episodes, danmaku, subtitles, speed, rotate, full screen) is wider than a phone held
    /// upright, so the capsules overlapped and covered the episodes button, and a live row ran over the LIVE badge.
    /// Too narrow for the words, the list buttons keep only their symbols (their labels stay for VoiceOver), as a live
    /// channel's already did; the words come back when the row fits again.
    private func fitWords(room: CGFloat) {
        let s = state
        guard s.bottom != .none, room > 0 else { return }
        if !wordsDropped {
            guard bottomRowWidth() > room else { return }
            wordsDropped = true
            if s.episodes { name(episodes, PlayerEpisodesSheet.symbol, nil) }
            if s.channels { name(channels, PlayerChannelsSheet.symbol, nil) }
            if s.guide { name(guide, PlayerGuideSheet.symbol, nil) }
            if s.backToLive { name(backToLive, "dot.radiowaves.left.and.right", nil) }
        } else {
            guard fullRowWidth > 0, fullRowWidth <= room else { return }
            wordsDropped = false
            let tight = s.upright && (s.live || s.backToLive)
            if s.episodes { name(episodes, PlayerEpisodesSheet.symbol, L10n.text("Episodes")) }
            if s.channels { name(channels, PlayerChannelsSheet.symbol, tight ? nil : L10n.text("Channel List")) }
            if s.guide { name(guide, PlayerGuideSheet.symbol, tight ? nil : L10n.text("Program Guide")) }
            if s.backToLive { name(backToLive, "dot.radiowaves.left.and.right", L10n.text("Back to Live")) }
        }
        lists.setNeedsLayout()
    }

    private func layoutBottom(_ area: CGRect) {
        let s = state, gap: CGFloat = 8, row: CGFloat = 36
        // The time's row goes where the buttons don't use it either.
        let bar = s.timeBeside && s.ownRow ? SeekBarView.barRow : SeekBar<EmptyView>.height
        fitWords(room: area.width)
        var top = area.maxY
        func buttons(middle: CGFloat, from left: CGFloat) {
            var x = area.maxX
            for view in [fullScreen, choices, lists] as [UIView] where !view.isHidden {
                let size = (view as? PlayerButton)?.size ?? (view as? PlayerButtonGroup)?.size ?? .zero
                x -= size.width
                // On a row of their own: the lists at its start, the rest at its end.
                put(view, size, x: view === lists && s.ownRow ? left : x, middle: middle)
                x -= gap
            }
        }
        switch s.bottom {
        case .none: break
        case .live:
            top = area.maxY - row
            let text = liveBadge.intrinsicContentSize
            put(liveBadge, CGSize(width: ceil(text.width) + 20, height: ceil(text.height) + 10), x: area.minX, middle: top + row / 2)
            liveBadge.layer.cornerRadius = liveBadge.bounds.height / 2
            buttons(middle: top + row / 2, from: area.minX)
        case .timeline, .connecting:
            if s.ownRow { buttons(middle: area.maxY - row / 2, from: area.minX); top = area.maxY - row - gap }
            top -= bar
            seekBar.frame = CGRect(x: area.minX, y: top, width: area.width, height: bar)
            if !s.ownRow { buttons(middle: top + SeekBar<EmptyView>.timeRow / 2, from: area.minX) }
        case .replay:
            guard let replay = hosts["replay"]?.view else { break }
            var width = area.width
            if !s.ownRow {
                buttons(middle: area.maxY - row / 2, from: area.minX)
                let left = ([fullScreen, choices, lists] as [UIView]).filter { !$0.isHidden }.map(\.frame.minX).min() ?? area.maxX + gap
                width = max(0, left - gap - area.minX)
            }
            let height = hosts["replay"]?.sizeThatFits(in: CGSize(width: width, height: 1000)).height ?? 0
            if s.ownRow { buttons(middle: area.maxY - row / 2, from: area.minX); top = area.maxY - row - gap }
            top -= height
            replay.frame = CGRect(x: area.minX, y: top, width: width, height: height)
        }
        // Over the seek bar: the title's logo on the left and the video's tags on the right (#520).
        for key in ["logo", "tags"] {
            guard let view = hosts[key]?.view else { continue }
            let size = PlayerButtonGroup.size(of: view)
            put(view, size, x: key == "logo" ? area.minX : area.maxX - size.width, middle: top - 2 - size.height / 2)
        }
    }
}

struct PlayerControlsView: UIViewControllerRepresentable {
    let clock: PlayerClock
    let state: PlayerControlsState
    let actions: PlayerControlsActions
    let leaves: PlayerControlsController.Leaves
    let picture: PictureGestures?

    func makeUIViewController(context: Context) -> PlayerControlsController { PlayerControlsController(clock: clock) }
    func updateUIViewController(_ controller: PlayerControlsController, context: Context) {
        controller.actions = actions
        controller.apply(state, leaves: leaves)
        controller.apply(picture: picture)
    }
    static func dismantleUIViewController(_ controller: PlayerControlsController, coordinator: ()) { controller.stop() }
}

extension PlayerControlsController {
    func stop() { seekBar.stop(); stopLayout() }
}

/// The video's name in the full-screen top row (#4859). The row has one line for it between Back and the buttons, so a
/// long name, often a file name with the episode at its end, was cut at the end while watching. While the controls show,
/// a name longer than its line moves sideways through that line and back (`TitleScroll`): the start held, the move, the
/// end held, the way back. It moves inside the line's own frame and is clipped to it, so it never runs under the
/// buttons' capsule or the time and battery. The cut one-line name stays in the layout, hidden, so the row is measured
/// and arranged as before, and VoiceOver reads the whole name from it.
///
/// The controls hide 3 s after the last touch, sooner than most rounds take, so the time a round has run is kept while
/// they hide and goes on when they show again: each tap shows more of the name instead of its start again. A new name,
/// or a line of another width (the phone turned, the status moving into the row), starts from the beginning. With
/// Reduce Motion the name stays still, cut at its end as before. Core Animation moves it: nothing is drawn per frame.
final class PlayerTitleView: UIView {
    private let label = UILabel()
    private var title = PlayerTitleText()
    private var shown = false, still = false, rightToLeft = false
    private var scroll: TitleScroll?
    /// Seconds of rounds run while the controls showed before, and when the present showing started.
    private var played = 0.0
    private var since: CFTimeInterval?
    private(set) var whole = CGSize.zero

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        clipsToBounds = true
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: PlayerTitleView, _) in view.style(); view.measure() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func apply(title: PlayerTitleText, shown: Bool, still: Bool, rightToLeft: Bool) {
        self.shown = shown; self.still = still; self.rightToLeft = rightToLeft
        if title != self.title {
            self.title = title
            style()
            restart()
            measure()
        }
        update()
    }

    private var own: (size: CGFloat, weight: UIFont.Weight)?, color: UIColor?
    /// As a player layout wants it; nil is as it always is.
    func restyle(font: (size: CGFloat, weight: UIFont.Weight)?, color: UIColor?) {
        guard font?.size != own?.size || font?.weight != own?.weight || color != self.color else { return }
        own = font; self.color = color
        style()
        restart()
        measure()
    }

    /// The episode or file name after the video's name, smaller and gray, so the video's name leads (#9446, #9621).
    private func style() {
        // A player layout's own type; the second part keeps its proportion to the first.
        func type(_ style: UIFont.TextStyle, _ share: CGFloat, _ weight: UIFont.Weight) -> UIFont {
            guard let own else { return .preferredFont(forTextStyle: style, compatibleWith: traitCollection) }
            return UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: own.size * share, weight: weight), compatibleWith: traitCollection)
        }
        let color = color ?? .white
        let text = NSMutableAttributedString(string: title.name, attributes: [
            .font: type(.headline, 1, own?.weight ?? .semibold), .foregroundColor: color])
        text.append(NSAttributedString(string: title.tail, attributes: [
            .font: type(.subheadline, 15 / 17, .regular), .foregroundColor: color.withAlphaComponent(0.65)]))
        label.attributedText = text
        label.lineBreakMode = .byTruncatingTail
    }

    private func measure() {
        let size = label.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        whole = CGSize(width: ceil(size.width), height: ceil(size.height))
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    override func layoutSubviews() { super.layoutSubviews(); update() }
    override func didMoveToWindow() { super.didMoveToWindow(); update() }

    private func update() {
        let next = still ? nil : TitleScroll(titleWidth: whole.width, shownWidth: bounds.width)
        if next != scroll { restart(); scroll = next }
        // Its whole length while it moves through the line, else cut to the line.
        let width = scroll == nil ? bounds.width : whole.width
        label.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
        label.center = CGPoint(x: rightToLeft ? bounds.width - width / 2 : width / 2, y: bounds.height / 2)
        guard let scroll, shown, window != nil else { return pause() }
        guard since == nil else { return }
        let start = CACurrentMediaTime()
        since = start
        let direction: Double = rightToLeft ? 1 : -1, period = scroll.period
        let move = CAKeyframeAnimation(keyPath: "transform.translation.x")
        move.values = [0, 0, scroll.distance * direction, scroll.distance * direction, 0]
        move.keyTimes = [0, TitleScroll.leadIn, TitleScroll.leadIn + scroll.duration, TitleScroll.leadIn + scroll.duration + TitleScroll.hold, period]
            .map { NSNumber(value: $0 / period) }
        move.timingFunctions = [.init(name: .linear), .init(name: .linear), .init(name: .linear), .init(name: .easeInEaseOut)]
        move.duration = period
        move.repeatCount = .infinity
        move.beginTime = label.layer.convertTime(start, from: nil) - played
        // Kept while the app is in the background.
        move.isRemovedOnCompletion = false
        label.transform = .identity
        label.layer.add(move, forKey: "rounds")
    }

    /// Stops where it is, and goes on from there when the controls show again.
    private func pause() {
        if let since { played += CACurrentMediaTime() - since }
        since = nil
        label.layer.removeAnimation(forKey: "rounds")
        let moved = scroll?.offset(at: played) ?? 0
        label.transform = CGAffineTransform(translationX: rightToLeft ? moved : -moved, y: 0)
    }

    private func restart() {
        since = nil
        played = 0
        label.layer.removeAnimation(forKey: "rounds")
        label.transform = .identity
    }
}
#endif
