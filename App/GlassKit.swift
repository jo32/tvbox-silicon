import SwiftUI
import ImageIO
import TVCore
#if os(macOS)
import AppKit
#endif

#if os(tvOS)
/// The system search field for text a page keeps in `@State`. Bound to that directly, tvOS put the text back into the
/// field at every letter, which ends the input method's composition: pinyin stayed letters and no Chinese could be typed
/// (#11541). Bound to an observable object it composes, as in Global Search.
private struct TVSearchField: ViewModifier {
    @Binding var text: String
    var placement = SearchFieldPlacement.automatic
    let prompt: String
    @Observable final class Typed { var text = "" }
    @State private var typed = Typed()

    func body(content: Content) -> some View {
        @Bindable var typed = typed
        content
            .searchable(text: $typed.text, placement: placement, prompt: Text(prompt))
            .onChange(of: text, initial: true) { _, new in if typed.text != new { typed.text = new } }
            .onChange(of: typed.text) { _, new in if text != new { text = new } }
    }
}

/// Keep the page mounted while editing. Only the cover owns a system search field, so moving
/// focus across the magnifier cannot start a keyboard session on a paired phone.
private struct TVBrowseSearch: ViewModifier {
    @Binding var text: String
    let prompt: String
    let submit: () -> Void
    private enum Target { case content, search }
    @FocusState private var focus: Target?
    @State private var editing = false
    @State private var draft = ""

    func body(content: Content) -> some View {
        VStack(spacing: 16) {
            // At the trailing end: the tab's own name floats over the leading corner and covered the button (#11541).
            HStack {
                Spacer()
                Button {
                    draft = text
                    editing = true
                } label: {
                    Label(text, systemImage: "magnifyingglass").lineLimit(1)
                }
                .controlButton()
                .focused($focus, equals: .search)
                .accessibilityLabel(prompt)
                .accessibilityValue(text)
                .accessibilityIdentifier("browse.search")
                if !text.isEmpty {
                    Button { focus = .search; text = "" } label: { Image(systemName: "xmark") }
                        .controlButton().accessibilityLabel(L10n.text("Clear search"))
                }
            }
            .padding(.horizontal, Layout.gutter)
            .focusSection()
            content.focusSection().focused($focus, equals: .content)
        }
        .background { Backdrop() }
        .defaultFocus($focus, .content, priority: .userInitiated)
        .fullScreenCover(isPresented: $editing, onDismiss: { focus = .search }) {
            NavigationStack {
                Button(L10n.text("Done"), action: apply)
                    .controlButton()
                    .accessibilityIdentifier("browse.search.done")
                    .modifier(TVSearchField(text: $draft, prompt: prompt))
                    .onSearchSubmit(apply)
                    // Submitted once, by `apply`: not by the page's own `onSearchSubmit` as well.
                    .submitScope()
            }
            // The cover has no ground of its own: the keyboard lay over the page's titles and covers (#11261).
            .background { Backdrop() }
        }
    }

    private func apply() {
        text = draft
        editing = false
        submit()
    }
}
#endif

extension View {
    /// `searchable` for a page's own text, which on Apple TV takes Chinese too (`TVSearchField`).
    @ViewBuilder func textSearchable(_ text: Binding<String>, placement: SearchFieldPlacement = .automatic, prompt: String) -> some View {
        #if os(tvOS)
        modifier(TVSearchField(text: text, placement: placement, prompt: prompt))
        #else
        searchable(text: text, placement: placement, prompt: Text(prompt))
        #endif
    }

    /// Dedicated search destinations still open directly into catalogSearchable. `onSubmit` runs for the keyboard's Search
    /// and, on Apple TV, for Done, which only filled in the words and searched nothing (#11261).
    @ViewBuilder func browseSearchable(text: Binding<String>, prompt: String, endsWhenIdle: Bool = false,
                                       onSubmit submit: @escaping () -> Void = {}) -> some View {
        #if os(tvOS)
        modifier(TVBrowseSearch(text: text, prompt: prompt, submit: submit))
        #else
        catalogSearchable(text: text, prompt: prompt, endsWhenIdle: endsWhenIdle).onSearchSubmit(submit)
        #endif
    }

    /// `endsWhenIdle`: on iPhone and iPad, search mode ends when the page is scrolled or the keyboard goes away with nothing
    /// typed, as after Cancel. For a pushed page: in search mode the bar has no title or back button and swiping back is off.
    @ViewBuilder func catalogSearchable(text: Binding<String>, prompt: String, endsWhenIdle: Bool = false) -> some View {
        #if os(tvOS)
        // The system search, as in the TV app and Global Search: a large search line over the keyboard row.
        // A text field of our own sat in a corner the remote could not reach from the content below.
        textSearchable(text, prompt: prompt)
        #elseif os(iOS)
        if endsWhenIdle {
            modifier(IdleEndingSearch(text: text, prompt: prompt))
        } else {
            searchable(text: text, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(prompt))
        }
        #else
        pageSearchable(text: text, prompt: prompt)
        #endif
    }
}

#if os(iOS)
/// The system search field, whose search mode ends when the page is scrolled or the keyboard hides with the field empty.
/// Left alone, tapping the field and then scrolling kept the page in search mode until Cancel: no title, no back button,
/// no swipe back, and a page that dropped frames while scrolling (#699). Applied to the page's scroll view.
private struct IdleEndingSearch: ViewModifier {
    @Binding var text: String
    let prompt: String
    @State private var presented = false
    /// The end that waits for a tap to finish once the keyboard starts to hide.
    @State private var pendingEnd: Task<Void, Never>?
    func body(content: Content) -> some View {
        content
            .searchable(text: $text, isPresented: $presented, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(prompt))
            .onScrollByHand { endIfIdle() }
            // On iPad the keyboard starts to hide as soon as a finger lands on the page, before the tap has ended. Ending
            // search mode there took Recent Searches away from under the finger, so tapping a past search did nothing
            // (#6812). The end waits until a tap has had time to land: a past search tapped fills the field, and the
            // search stays.
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                pendingEnd?.cancel()
                pendingEnd = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(600))
                    if !Task.isCancelled { endIfIdle() }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in pendingEnd?.cancel() }
            .onDisappear { pendingEnd?.cancel() }
    }
    private func endIfIdle() {
        if presented && text.isEmpty { presented = false }
    }
}
#endif

/// A Liquid Glass recipe. On macOS 26, iOS 26 and tvOS 26 it is real glass; on macOS 15, iOS 17–18 and tvOS 17–18,
/// which have no glass, `glassSurface` draws a material with the same tint instead.
struct GlassStyle {
    var tint: Color?
    var isInteractive = false
    var isVisible = true
    static let regular = GlassStyle()
    static let identity = GlassStyle(isVisible: false)
    func tint(_ color: Color) -> GlassStyle { var style = self; style.tint = color; return style }
    func interactive() -> GlassStyle { var style = self; style.isInteractive = true; return style }
    @available(macOS 26, iOS 26, tvOS 26, *)
    var glass: Glass {
        guard isVisible else { return .identity }
        var glass = Glass.regular
        if let tint { glass = glass.tint(tint) }
        return isInteractive ? glass.interactive() : glass
    }
}

/// `GlassEffectContainer` where it exists, so nearby glass shapes blend; a plain group before OS 26.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat?
    @ViewBuilder var content: Content
    var body: some View {
        if #available(macOS 26, iOS 26, tvOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

#if !os(tvOS)
private struct ChromeGroupedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Inside a player's button group (`chromeGroup`): the group draws the glass, so `chromeButton()` draws none.
    var chromeGrouped: Bool {
        get { self[ChromeGroupedKey.self] }
        set { self[ChromeGroupedKey.self] = newValue }
    }
}

extension View {
    /// A row of player buttons in one glass capsule, as a toolbar groups its items. A glass circle for each button
    /// read as a string of loose bubbles.
    func chromeGroup(inset: CGFloat = 0) -> some View {
        padding(inset).modifier(ChromeGroupSurface()).environment(\.chromeGrouped, true)
    }
}

/// The group's capsule. On iPhone and iPad the glass is drawn behind the buttons rather than around them: a menu
/// opened from a button inside the glass grew out of the whole capsule and shrank back into it, which showed for a
/// moment as a long white bar over the picture with the buttons gone (#4883, #5829). Behind them, each menu opens
/// from and closes into its own button. Classic controls keep their shadow on the symbols themselves.
private struct ChromeGroupSurface: ViewModifier {
    @Environment(\.classicPlayerControls) private var classic
    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS)
        if classic {
            content.playerSurface(.regular, in: Capsule())
        } else {
            content.background { Capsule().fill(.clear).playerSurface(.regular, in: Capsule()) }
        }
        #else
        content.playerSurface(.regular, in: Capsule())
        #endif
    }
}
#endif

/// Settings › Playback › New Player Controls (iPhone and iPad): the controls drawn in UIKit. On unless turned off (owner,
/// 12-23); the previous ones are kept for whoever turns them off. In 1.8.62, before the switch, they crashed on iOS 18.
enum NewPlayerControls {
    static let key = "player.newControls"
    static let standard = true
    /// Before iOS 26 the new controls take the picture's touches themselves (`ControlsRootView`).
    static var ownsPicture: Bool { if #available(iOS 26, *) { false } else { true } }
}

/// Settings › Playback › Controls Style: the player's buttons and labels on Liquid Glass, or Classic, with no glass at
/// all: bare white symbols and text over the controls' dark shading, as players drew them before glass (#3453).
/// Liquid Glass unless chosen. iPhone, iPad and Mac; Apple TV's controls are AVKit's own.
enum PlayerControlsStyle: String, CaseIterable, Identifiable {
    case glass, classic
    static let key = "player.controlsStyle"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .glass: L10n.text("Liquid Glass")
        case .classic: L10n.text("Classic")
        }
    }
}

extension EnvironmentValues {
    /// Classic player controls (`PlayerControlsStyle`): set by the player for everything in it.
    @Entry var classicPlayerControls = false
}

extension View {
    /// The glass behind a player's button or label, or none with Classic controls. `backed`: a label shown over the
    /// picture on its own (the volume, a skip, a failure), which in Classic keeps a dark plate so it reads over a
    /// bright picture; the controls themselves have the controls' shading behind them and only cast a soft shadow.
    /// `plate`: how dark that plate is.
    func playerSurface(_ style: GlassStyle = .regular, in shape: some Shape, backed: Bool = false, plate: Double = 0.55) -> some View {
        modifier(PlayerSurface(style: style, shape: shape, backed: backed, plate: plate))
    }

    /// Passes the chosen `PlayerControlsStyle` down to the player's controls.
    func playerControlsStyle() -> some View { modifier(PlayerControlsStyleReader()) }
}

private struct PlayerSurface<S: Shape>: ViewModifier {
    let style: GlassStyle
    let shape: S
    let backed: Bool
    let plate: Double
    @Environment(\.classicPlayerControls) private var classic

    @ViewBuilder func body(content: Content) -> some View {
        if !classic {
            content.glassSurface(style, in: shape)
        } else if !style.isVisible {
            // Inside a group, whose own surface casts the shadow.
            content
        } else if backed {
            content.background(.black.opacity(plate), in: shape)
        } else {
            content.shadow(color: .black.opacity(0.55), radius: 3, y: 1)
        }
    }
}

private struct PlayerControlsStyleReader: ViewModifier {
    @StoredSetting(PlayerControlsStyle.key) private var style = PlayerControlsStyle.glass.rawValue
    @Environment(\.glassControls) private var glassControls
    func body(content: Content) -> some View {
        let classic = style == PlayerControlsStyle.classic.rawValue
        // The player's own buttons (Try Again, Switch Line) flat too; its sheets set their own.
        content.environment(\.classicPlayerControls, classic).environment(\.glassControls, classic ? false : glassControls)
    }
}

#if os(macOS)
/// `chromeButton()` on the Mac: the bordered glass circle alone, or a plain button in a group's capsule.
private struct MacChromeButton: ViewModifier {
    @Environment(\.chromeGrouped) private var grouped
    @Environment(\.classicPlayerControls) private var classic
    @ViewBuilder func body(content: Content) -> some View {
        if grouped {
            content.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .fixedSize()
                .frame(width: 34, height: 34)
                .playerBarButton()
        } else if classic {
            // Classic controls (`PlayerControlsStyle`): the bare symbol, with the hover circle a grouped one has.
            content.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .fixedSize()
                .frame(width: 34, height: 34)
                .playerBarButton()
                .shadow(color: .black.opacity(0.55), radius: 3, y: 1)
        } else {
            content.controlButton().buttonBorderShape(.circle).appControlSize(.large)
        }
    }
}
#endif

#if os(macOS)
/// A button in the Mac player's top bar. The bar draws one glass capsule around all of them, so a button has no glass
/// of its own; a soft circle shows which one is under the pointer.
private struct PlayerBarButton: ViewModifier {
    @State private var hovering = false
    func body(content: Content) -> some View {
        content
            .background { Circle().fill(.white.opacity(hovering ? 0.16 : 0)) }
            .contentShape(Circle())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

extension View {
    func playerBarButton() -> some View { modifier(PlayerBarButton()) }
}
#endif

#if !os(tvOS)
/// Reads the page's color scheme and hands it to the bar content explicitly (#8051).
fileprivate struct TopBarModifier<Bar: View>: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let hardEdge: Bool
    let bar: Bar
    func body(content: Content) -> some View {
        let themedBar = bar.environment(\.colorScheme, colorScheme)
        if #available(macOS 26, iOS 26, *) {
            content.scrollEdgeEffectStyle(hardEdge ? .hard : .soft, for: .top).safeAreaBar(edge: .top, spacing: 0) { themedBar }
        } else {
            content.safeAreaInset(edge: .top, spacing: 0) { themedBar.background(.bar) }
        }
    }
}
#endif

extension View {
    /// Apple TVs without Liquid Glass on tvOS 26 take the material path too: there the glass dropped its tint, so a
    /// focused chip's white plate never showed and its black label sat on a dark capsule (#214).
    @ViewBuilder func glassSurface(_ style: GlassStyle = .regular, in shape: some Shape) -> some View {
        #if os(tvOS)
        modifier(CoverGlass(style: style, shape: shape))
        #else
        liveGlassSurface(style, in: shape)
        #endif
    }

    /// The frosted material `glassSurface` draws before OS 26, on every OS: for a surface drawn in pieces, such as the
    /// rows of a Settings card, where real glass would light the edge of every piece (#4506).
    func frostedSurface(in shape: some Shape) -> some View {
        background { shape.fill(.ultraThinMaterial) }
    }

    @ViewBuilder fileprivate func liveGlassSurface(_ style: GlassStyle, in shape: some Shape) -> some View {
        if #available(macOS 26, iOS 26, tvOS 26, *), LiquidGlassSupport.current {
            glassEffect(style.glass, in: shape)
        } else if style.isVisible {
            background {
                shape.fill(.ultraThinMaterial).overlay { if let tint = style.tint { shape.fill(tint) } }
            }
        } else {
            self
        }
    }

    #if !os(tvOS)
    /// A bar pinned to the top that content scrolls under: a soft scroll edge on OS 26, a bar material before.
    /// `hardEdge` for a tall bar, which content must not show through.
    @ViewBuilder func topBar<Bar: View>(hardEdge: Bool = false, @ViewBuilder _ bar: () -> Bar) -> some View {
        // On OS 26 the safe-area bar can miss the page's color scheme and draw .primary text dark on a
        // dark page (#8051), so the modifier reads the scheme at page level and re-applies it to the bar.
        modifier(TopBarModifier(hardEdge: hardEdge, bar: bar()))
    }
    #endif

    #if os(macOS)
    /// A page whose artwork runs under the window toolbar: the toolbar draws no backing and, on macOS 26, the scroll
    /// edge is soft, so the art fades under the toolbar instead of stopping at a solid band. `scheme` keeps the detail
    /// toolbar's controls (back button, actions and title) legible over the artwork when the page's appearance differs
    /// from the window's (e.g. a dark video page in Light Mode, #2292). `titled`: the toolbar shows the page's title
    /// now, so the edge is hard and what scrolls under it doesn't show through the title (#8738).
    @ViewBuilder func artUnderToolbar(_ scheme: ColorScheme = .dark, titled: Bool = false) -> some View {
        let base = background { DetailToolbarAppearance(scheme: scheme) }
        if #available(macOS 26, *) {
            base.toolbarBackgroundVisibility(.hidden, for: .windowToolbar).scrollEdgeEffectStyle(titled ? .hard : .soft, for: .top)
        } else {
            base.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
    }

    /// A circular, high-contrast Back button for dark detail pages whose artwork runs under the toolbar (#11095).
    /// On macOS 15 the system NavigationStack chevron has no glass platter, and `DetailToolbarAppearance` can miss
    /// it when the sidebar is collapsed or the push settles late: a near-black `<` over dark artwork. This button
    /// carries its own dark disc and white glyph, so it stays legible whatever the toolbar's appearance is.
    func macCircularBackButton() -> some View { modifier(MacCircularBackButton()) }

    /// A page painted dark whatever the window's appearance, with its title in the toolbar: on macOS 26 the title stands
    /// straight on the page, and in Light Mode it was black on black (#9904). The toolbar and its scroll edge stay as they
    /// are; macOS 15 draws its band behind the title.
    @ViewBuilder func darkToolbarTitle() -> some View {
        if #available(macOS 26, *) { background { DetailToolbarAppearance(scheme: .dark) } } else { self }
    }

    /// A page with no toolbar band, as Discover: the toolbar's buttons float over the page, which fades under them.
    func bandlessToolbar() -> some View { heroUnderToolbar(false) }

    /// Scroll views in it keep what scrolls under the window toolbar's items from showing through them: a hard edge on
    /// macOS 26, where the pages draw no toolbar band (`bandlessToolbar`). macOS 15's toolbar keeps its band.
    @ViewBuilder func hardToolbarEdge() -> some View {
        if #available(macOS 26, *) { scrollEdgeEffectStyle(.hard, for: .top) } else { self }
    }

    /// A page whose hero runs up to the window's top edge, as in the TV app: while the hero is under the toolbar the
    /// toolbar draws nothing over it, neither a backing nor the scroll edge's blur. Once the page scrolls past the hero
    /// the soft edge comes back, so rows don't run sharp under the toolbar's buttons.
    @ViewBuilder func heroUnderToolbar(_ underHero: Bool, scheme: ColorScheme? = nil) -> some View {
        let base = background { DetailToolbarAppearance(scheme: underHero ? scheme : nil) }
        if #available(macOS 26, *) {
            base.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                .scrollEdgeEffectStyle(.soft, for: .top)
                .scrollEdgeEffectHidden(underHero, for: .top)
        } else {
            base.toolbarBackgroundVisibility(underHero ? .hidden : .automatic, for: .windowToolbar)
        }
    }
    #endif

    #if os(iOS)
    /// Keep the canvas from `blendingTabBar` visible at the scroll edge so posters don't show through
    /// the tab bar (#2254, #8378). The floating bar on iOS 26 has its own material.
    @ViewBuilder func opaqueTabBar() -> some View {
        if #available(iOS 26, *) { self } else if FloatingTabBar.inUse { self } else { toolbarBackground(.visible, for: .tabBar) }
    }

    /// iOS 26: the tab bar shrinks to the current tab while scrolling down, unless switched off in Settings.
    @ViewBuilder func minimizesTabBarOnScroll(_ enabled: Bool) -> some View {
        if #available(iOS 26, *) { tabBarMinimizeBehavior(enabled ? .onScrollDown : .never) } else { self }
    }
    #endif

    /// Before iOS 26 the tab bar is a band of the system's grey chrome material, which clashed with the theme's canvas
    /// under it (#3863); iOS 26's glass floats over the page instead. Here it takes the canvas's own colour on an iPad; on an
    /// iPhone it has no band at all, and `FloatingTabBar` draws a floating capsule of glass behind the tabs.
    /// The tab bar reads this from the page on top of a tab's stack, so every stack's root and pushed pages get it.
    @ViewBuilder func blendingTabBar() -> some View {
        #if os(iOS)
        if #available(iOS 26, *) { self } else if FloatingTabBar.inUse { toolbarBackground(.hidden, for: .tabBar) } else { toolbarBackground(Backdrop.foot, for: .tabBar) }
        #else
        self
        #endif
    }

    #if !os(macOS)
    /// Light or dark ink for the bars over a page that paints itself: the navigation bar, and the floating tab bar, whose
    /// glass turns with it. The glass of iOS 26 sees for itself what lies under it; the mini player in it is told.
    @ViewBuilder func barsColorScheme(_ scheme: ColorScheme?) -> some View {
        #if os(iOS)
        toolbarColorScheme(scheme, for: .navigationBar).background { FloatingBarInk(scheme: scheme) }
        #else
        toolbarColorScheme(scheme, for: .navigationBar)
        #endif
    }
    #endif

    // iOS 17 and tvOS 17 stand-ins for iOS 18 and tvOS 18 APIs. macOS 15 always takes the first branch.

    /// Calls `action` when someone starts scrolling by hand. Before iOS 18 there is no scroll phase,
    /// so a drag on the scroll view stands in.
    @ViewBuilder func onScrollByHand(_ action: @escaping () -> Void) -> some View {
        if #available(iOS 18, tvOS 18, *) {
            onScrollPhaseChange { _, phase in if phase == .interacting { action() } }
        } else {
            #if os(tvOS)
            self
            #else
            simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { _ in action() })
            #endif
        }
    }

    /// `onScrollVisibilityChange`; before iOS 18 and tvOS 18 the visible share comes from the view's bounds
    /// against its scroll view's.
    @ViewBuilder func onScrolledIntoView(threshold: Double, _ action: @escaping (Bool) -> Void) -> some View {
        if #available(iOS 18, tvOS 18, *) {
            onScrollVisibilityChange(threshold: threshold, action)
        } else {
            onGeometryChange(for: Bool.self) { geometry in
                let own = CGRect(origin: .zero, size: geometry.size)
                guard own.width * own.height > 0, let viewport = geometry.bounds(of: .scrollView) else { return false }
                let shown = own.intersection(viewport)
                return !shown.isNull && shown.width * shown.height >= own.width * own.height * threshold
            } action: { action($0) }
        }
    }

    #if !os(tvOS)
    /// `searchFocused`; before iOS 18 a search field can't be focused from code, so it keeps the viewer's focus.
    @ViewBuilder func searchFieldFocused(_ focused: FocusState<Bool>.Binding) -> some View {
        #if os(macOS)
        searchFocused(focused)
        #else
        if #available(iOS 18, *) { searchFocused(focused) } else { self }
        #endif
    }
    #endif

    /// `controlSize(_:)`, which tvOS 17 can load. SwiftUI's is `@inlinable`: a Release build inlines its key path to
    /// `EnvironmentValues.controlSize`, and the tvOS 26 and later SDKs name that property as moved to SwiftUICore
    /// (its `@_originallyDefinedIn` leaves out tvOS), a symbol only tvOS 18 and later export. dyld then stopped the
    /// app at launch on every tvOS 17 Apple TV (#634). Left unoptimized, this calls SwiftUI's exported function.
    #if os(tvOS)
    @inline(never) @_optimize(none)
    func appControlSize(_ size: ControlSize) -> some View { controlSize(size) }
    #else
    func appControlSize(_ size: ControlSize) -> some View { controlSize(size) }
    #endif

    /// The breathing symbol effect; iOS 17 and tvOS 17 have no breathe, so the symbol pulses instead.
    @ViewBuilder func breathingSymbol() -> some View {
        if #available(iOS 18, tvOS 18, *) {
            symbolEffect(.breathe, options: .repeat(.periodic(delay: 2.5)))
        } else {
            symbolEffect(.pulse, options: .repeating.speed(0.4))
        }
    }
}

#if os(macOS)
/// Matches the detail column's window-toolbar controls to a page whose artwork runs under the toolbar (#2292).
/// On macOS 15, toolbar buttons (the NavigationStack back chevron and action icons) have no glass platter behind them:
/// over a dark detail hero in Light Mode, Aqua drew a near-black `<` directly on black. Setting the appearance on
/// detail-column toolbar items and the title view keeps them legible without turning the light sidebar's toggle button
/// white. On macOS 26+, Liquid Glass buttons keep their own platters (overriding only the icon made white-on-white),
/// while the bare title text still follows the page's scheme.
private struct DetailToolbarAppearance: NSViewRepresentable {
    let scheme: ColorScheme?
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        // Mixed themes paint their own opaque band under the toolbar in the window's appearance (ThemedTitleBand).
        let effective = ColorThemes.shared.current.palette.regions?.titleBar == nil ? scheme : nil
        view.setScheme(effective)
    }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.detach() }

    final class Anchor: NSView {
        private var scheme: ColorScheme?
        /// Held, not looked up again when the view goes: a window being closed takes its views apart while it is itself
        /// going away, and forming a weak reference to it then ends the app (#10340).
        private var controller: ToolbarAppearanceController?
        private var lastDetailRange: ClosedRange<CGFloat>?

        func setScheme(_ newScheme: ColorScheme?) {
            let changed = scheme != newScheme
            scheme = newScheme
            guard let window else { return }
            let controller = ToolbarAppearanceController.forWindow(window)
            self.controller = controller
            controller.update(token: ObjectIdentifier(self), anchor: self, scheme: newScheme)
            if changed || newScheme != nil { controller.scheduleSync() }
            if changed { controller.settle() }
        }

        func detach() {
            controller?.remove(token: ObjectIdentifier(self))
            controller = nil
            lastDetailRange = nil
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { detach() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            lastDetailRange = nil
            let controller = ToolbarAppearanceController.forWindow(window)
            self.controller = controller
            controller.update(token: ObjectIdentifier(self), anchor: self, scheme: scheme)
            controller.scheduleSync()
            controller.settle()
        }

        override func layout() {
            super.layout()
            guard let window, scheme != nil, bounds.width > 0 else { return }
            let controller = ToolbarAppearanceController.forWindow(window)
            guard let toolbarView = controller.toolbarView(in: window) else { return }
            let rect = convert(bounds, to: toolbarView)
            if let last = lastDetailRange, abs(last.lowerBound - rect.minX) <= 0.5, abs(last.upperBound - rect.maxX) <= 0.5 {
                return
            }
            lastDetailRange = rect.minX...rect.maxX
            controller.sync()
            controller.scheduleSync()
        }
    }
}

/// A visible, circular Back button for macOS detail pages over dark artwork (#11095). The system chevron has no
/// platter before macOS 26, so a theme or a late toolbar push could leave a black `<` on black. Hiding the automatic
/// button and drawing a disc with a white glyph keeps the way back obvious in every theme and window layout.
private struct MacCircularBackButton: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26, *) { content } else { disc(content) }
    }
    private func disc(_ content: Content) -> some View {
        content
            .navigationBarBackButtonHidden(true)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(.black.opacity(0.62), in: Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.28), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.text("Back"))
                    .accessibilityLabel(L10n.text("Back"))
                    .accessibilityIdentifier("discover.detail.back")
                }
            }
    }
}

@MainActor private final class ToolbarAppearanceController {
    private struct Entry {
        let token: ObjectIdentifier
        weak var anchor: NSView?
        var scheme: ColorScheme?
    }
    private struct WeakView {
        weak var view: NSView?
    }

    private static let table = NSMapTable<NSWindow, ToolbarAppearanceController>.weakToStrongObjects()
    private weak var window: NSWindow?
    private var entries: [Entry] = []
    private var styled: [WeakView] = []
    private var pendingSync = false
    private var settling: Task<Void, Never>?

    private init(window: NSWindow) { self.window = window }

    /// Before macOS 26 SwiftUI can put the pushed page's Back button in the toolbar after the page itself has appeared,
    /// and it stayed black over dark art (#10094): the toolbar is gone over again as the push settles.
    func settle() {
        guard #unavailable(macOS 26) else { return }
        settling?.cancel()
        settling = Task { [weak self] in
            for wait in [0.15, 0.35, 0.7] {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                self?.sync()
            }
        }
    }

    static func forWindow(_ window: NSWindow) -> ToolbarAppearanceController {
        if let existing = table.object(forKey: window) { return existing }
        let controller = ToolbarAppearanceController(window: window)
        table.setObject(controller, forKey: window)
        return controller
    }

    func update(token: ObjectIdentifier, anchor: NSView, scheme: ColorScheme?) {
        entries.removeAll { $0.anchor == nil }
        if let index = entries.firstIndex(where: { $0.token == token }) {
            entries[index].anchor = anchor
            entries[index].scheme = scheme
        } else {
            entries.append(Entry(token: token, anchor: anchor, scheme: scheme))
        }
        sync()
    }

    func remove(token: ObjectIdentifier) {
        entries.removeAll { $0.token == token || $0.anchor == nil }
        sync()
    }

    func scheduleSync() {
        guard !pendingSync else { return }
        pendingSync = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingSync = false
            self.sync()
        }
    }

    func toolbarView(in window: NSWindow) -> NSView? {
        window.contentView?.superview.flatMap(Self.findToolbarView)
    }

    func sync() {
        entries.removeAll { $0.anchor == nil }
        guard let window, let active = entries.last, let scheme = active.scheme, let anchor = active.anchor,
              let toolbarView = toolbarView(in: window) else {
            resetStyled()
            return
        }
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let detailRect = anchor.bounds.width > 0 ? anchor.convert(anchor.bounds, to: toolbarView) : nil
        var targets: [NSView] = []

        func inDetail(_ view: NSView) -> Bool {
            guard let detailRect else { return false }
            let rect = view.convert(view.bounds, to: toolbarView)
            return rect.width > 0 && rect.midX >= detailRect.minX - 8 && rect.midX <= detailRect.maxX + 8
        }

        // Title text sits directly over the page on every macOS version (no glass platter behind it).
        Self.walk(toolbarView.superview ?? toolbarView) { view in
            if NSStringFromClass(type(of: view)) == "NSToolbarTitleView" {
                targets.append(view)
            }
        }

        // Before macOS 26 (no Liquid Glass platters), toolbar buttons draw bare glyphs directly over the artwork.
        if #unavailable(macOS 26) {
            Self.walk(toolbarView) { view in
                if NSStringFromClass(type(of: view)) == "NSToolbarItemViewer", inDetail(view) {
                    targets.append(view)
                }
            }
            if let items = window.toolbar?.items {
                var pastSeparator = false
                for item in items {
                    if item is NSTrackingSeparatorToolbarItem || item.itemIdentifier.rawValue.contains("splitViewSeparator") {
                        pastSeparator = true
                        continue
                    }
                    guard let itemView = item.view else { continue }
                    if pastSeparator || inDetail(itemView) {
                        if let viewer = Self.itemViewer(containing: itemView) { targets.append(viewer) }
                        targets.append(itemView)
                    }
                }
            }
        }

        let targetIDs = Set(targets.map(ObjectIdentifier.init))
        for entry in styled {
            if let view = entry.view, !targetIDs.contains(ObjectIdentifier(view)) {
                view.appearance = nil
            }
        }
        var seen = Set<ObjectIdentifier>()
        styled = []
        for view in targets where seen.insert(ObjectIdentifier(view)).inserted {
            if view.appearance != appearance { view.appearance = appearance }
            styled.append(WeakView(view: view))
        }
    }

    private func resetStyled() {
        for entry in styled { entry.view?.appearance = nil }
        styled = []
    }

    private static func findToolbarView(in view: NSView) -> NSView? {
        if NSStringFromClass(type(of: view)) == "NSToolbarView" { return view }
        for subview in view.subviews { if let found = findToolbarView(in: subview) { return found } }
        return nil
    }

    private static func itemViewer(containing view: NSView) -> NSView? {
        var current = view.superview
        while let candidate = current {
            if NSStringFromClass(type(of: candidate)) == "NSToolbarItemViewer" { return candidate }
            current = candidate.superview
        }
        return nil
    }

    private static func walk(_ view: NSView, visit: (NSView) -> Void) {
        visit(view)
        for subview in view.subviews { walk(subview, visit: visit) }
    }
}
#endif

extension Color {
    /// `mix(with:by:)`; before iOS 18 and tvOS 18 a plain blend in sRGB.
    func blend(with other: Color, by fraction: Double) -> Color {
        if #available(iOS 18, tvOS 18, *) { return mix(with: other, by: fraction) }
        let environment = EnvironmentValues()
        let from = resolve(in: environment), to = other.resolve(in: environment)
        // Resolved components are linear; blending gamma-encoded values looks closer to mix's perceptual default.
        func encoded(_ linear: Float) -> Double { Double(pow(max(0, linear), 1 / 2.2)) }
        func mixed(_ a: Float, _ b: Float) -> Double { encoded(a) + (encoded(b) - encoded(a)) * fraction }
        return Color(.sRGB, red: mixed(from.red, to.red), green: mixed(from.green, to.green), blue: mixed(from.blue, to.blue),
                     opacity: Double(from.opacity + (to.opacity - from.opacity) * Float(fraction)))
    }
}

// Content-first surfaces: neutral backgrounds, quiet controls, and strong selection contrast.

/// The app's colours. Classic, the default theme (App/ColorThemes.swift), has navy canvases with neutral controls: the
/// active state is light on dark (dark on light), never a hue, so it reads the same on Liquid Glass.
enum Brand {
    /// Selection, prominent actions and progress, in the colour theme's highlight. Classic's is a fixed grey rather than
    /// `.primary`: as a tint, `.primary` turned prominent buttons white-on-white. On Apple TV no button is filled with it,
    /// so it never sits beside the white focus.
    static var accent: Color { ColorThemes.shared.current.palette.accent }
    /// Label colour on an accent fill.
    static var onAccent: Color { ColorThemes.shared.current.palette.onAccent }
    /// The icon's cyan, for decoration only (icon tiles, charts, artwork placeholders), not for state. A mixed colour
    /// theme puts its own four icon colours in place of cyan, indigo, teal and amber.
    static var cyan: Color { decor(0) ?? ThemeRegions.standardDecor[0] }
    static var indigo: Color { decor(1) ?? ThemeRegions.standardDecor[1] }
    static var teal: Color { decor(2) ?? ThemeRegions.standardDecor[2] }
    static var amber: Color { decor(3) ?? ThemeRegions.standardDecor[3] }
    private static func decor(_ index: Int) -> Color? { ColorThemes.shared.current.palette.regions?.decor[index] }
    static let rose = Color(red: 0.95, green: 0.38, blue: 0.42)
    /// Yingxia's own credit. Third-party notices keep their authors' copyright lines unchanged.
    static let copyright = "© 2026 getmegaportal.com"
    static let website = URL(string: "https://www.getmegaportal.com")!
}

enum Layout {
    #if os(tvOS)
    static let gutter: CGFloat = 64, posterMin: CGFloat = 240, cardMin: CGFloat = 480, tileMin: CGFloat = 340
    static let heroTitle: CGFloat = 68, detailPoster: CGFloat = 300, episodeMin: CGFloat = 200
    #elseif os(macOS)
    static let gutter: CGFloat = 24, posterMin: CGFloat = 174, cardMin: CGFloat = 280, tileMin: CGFloat = 220
    static let heroTitle: CGFloat = 48, detailPoster: CGFloat = 210, episodeMin: CGFloat = 120
    #else
    static let gutter: CGFloat = 16, posterMin: CGFloat = 104, cardMin: CGFloat = 280, tileMin: CGFloat = 160
    static let heroTitle: CGFloat = 34, detailPoster: CGFloat = 130, episodeMin: CGFloat = 90
    #endif
    /// Poster grid gaps: three columns on a phone need tighter spacing than a TV wall.
    #if os(tvOS)
    static let gridSpacing: CGFloat = 40, gridRowSpacing: CGFloat = 48
    #elseif os(macOS)
    static let gridSpacing: CGFloat = 18, gridRowSpacing: CGFloat = 22
    #else
    static let gridSpacing: CGFloat = 10, gridRowSpacing: CGFloat = 18
    #endif
    /// Space between a page's sections, between a section header and its content, and between cards.
    /// The TV needs room for the focus lift, so a focused card never touches its neighbours.
    #if os(tvOS)
    static let sectionSpacing: CGFloat = 72, headerSpacing: CGFloat = 24, cardSpacing: CGFloat = 40
    #elseif os(macOS)
    static let sectionSpacing: CGFloat = 40, headerSpacing: CGFloat = 14, cardSpacing: CGFloat = 16
    #else
    static let sectionSpacing: CGFloat = 32, headerSpacing: CGFloat = 12, cardSpacing: CGFloat = 12
    #endif
    static var cardColumns: [GridItem] {
        [GridItem(.adaptive(minimum: cardMin), spacing: cardSpacing)]
    }
    static var posterColumns: [GridItem] {
        [GridItem(.adaptive(minimum: posterMin), spacing: gridSpacing, alignment: .top)]
    }
    /// A grid of covers of this shape (width over height): posters, or for wide covers fewer, wider cards (#3622).
    static func coverColumns(_ ratio: Double) -> [GridItem] {
        ratio > 1 ? [GridItem(.adaptive(minimum: tileMin), spacing: gridSpacing, alignment: .top)] : posterColumns
    }
    /// The same grid with the covers drawn larger or smaller (#1889).
    static func coverColumns(_ ratio: Double, size: CatalogPosterSize) -> [GridItem] {
        guard size != .medium else { return coverColumns(ratio) }
        let width = CGFloat(size.minimumWidth(standard: Double(ratio > 1 ? tileMin : posterMin)))
        return [GridItem(.adaptive(minimum: width), spacing: gridSpacing, alignment: .top)]
    }
    #if os(tvOS)
    static let maxWidth: CGFloat = 1800
    static let settingsWidth: CGFloat = 1200
    #else
    static let maxWidth: CGFloat = 1240
    static let settingsWidth: CGFloat = 760
    #endif
}

/// Shared opaque surfaces keep content and controls legible in both appearances.
struct Backdrop: View {
    @Environment(\.colorScheme) private var scheme
    /// The canvas along the foot of the screen, where the tab bar sits: a one-colour theme's canvas, the end of a mixed
    /// theme's gradient.
    static var foot: Color {
        let palette = ColorThemes.shared.current.palette
        guard let regions = palette.regions, let light = regions.canvasLight.last, let dark = regions.canvasDark.last else { return palette.canvas }
        return Color(light: light, dark: dark)
    }
    var body: some View {
        // Flat canvas in the colour theme (Classic: navy / cool white); artwork supplies the rest of the colour. A
        // holiday theme scatters its ornaments over it.
        let theme = ColorThemes.shared.current
        ThemeCanvas(palette: theme.palette, dark: scheme == .dark)
            .overlay {
                if let festival = theme.festival, Festivals.shared.drawsOrnaments(theme) {
                    FestivalOrnaments(style: festival, dark: scheme == .dark)
                }
            }
            .ignoresSafeArea()
    }
}

struct Surface: View {
    @Environment(\.colorScheme) private var scheme
    /// The same surface as a colour, for a list row's background: as a view it leaves the cell's own
    /// background white or black, which shows at the rounded corners of a section's first and last
    /// rows while one is dragged into place (#11616).
    static var color: Color {
        let palette = ColorThemes.shared.current.palette
        return Color(light: palette.surfaceLight, dark: palette.surfaceDark)
    }
    var body: some View {
        let palette = ColorThemes.shared.current.palette
        scheme == .dark ? palette.surfaceDark : palette.surfaceLight
    }
}

extension View {
    /// Fills the screen first: applied to a bare `ContentUnavailableView` the backdrop would
    /// otherwise shrink to that view and show as a box.
    func screenBackdrop() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity).background { Backdrop() }
    }

    @ViewBuilder func screenTitle(_ title: String, width: CGFloat = Layout.maxWidth) -> some View {
        #if os(tvOS)
        navigationTitle("")
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                Text(title).font(.system(size: 38, weight: .bold))
                    .lineLimit(1)
                    .frame(maxWidth: width, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, Layout.gutter).padding(.top, 16).padding(.bottom, 12)
                    .background { TVTitleGround() }
            }
        #else
        navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        #endif
    }

    /// A tab's root page: titled on iPhone, iPad and Mac, untitled on tvOS, where the tab bar already
    /// names the page and a second title under it only repeats it.
    @ViewBuilder func tabTitle(_ title: String) -> some View {
        #if os(tvOS)
        toolbar(.hidden, for: .navigationBar)
        #else
        screenTitle(title)
        #endif
    }

    @ViewBuilder func tvFocusSection() -> some View {
        #if os(tvOS)
        focusSection()
        #else
        self
        #endif
    }

    @ViewBuilder func pageContainer() -> some View {
        #if os(tvOS)
        padding(.horizontal, Layout.gutter).padding(.vertical, 28)
            .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
        #else
        padding(Layout.gutter).frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
        #endif
    }

    func glassPanel(cornerRadius: CGFloat = 16, tint: Color? = nil) -> some View {
        contentPanel(cornerRadius: min(cornerRadius, 16))
    }

    func contentPanel(cornerRadius: CGFloat = 12) -> some View {
        glassSurface(.regular, in: RoundedRectangle(cornerRadius: max(cornerRadius, 14), style: .continuous))
    }

    /// A cover with captions under it. On Apple TV it takes Discover's focus: the cover itself lifts with the
    /// system's Liquid Glass rim and parallax (the first image in the label, rounded by `shape`) while the captions
    /// stay; there is no plate around the card. Covers inside use `posterClip`, as a clip would cut the rim off.
    @ViewBuilder func cardButton(_ shape: ButtonBorderShape = .roundedRectangle(radius: 12)) -> some View {
        #if os(tvOS)
        modifier(TVCardButton(shape: shape))
        #else
        buttonStyle(LiftButtonStyle())
        #endif
    }

    /// A row of a small picture beside text: on Apple TV the whole row lifts on Liquid Glass with a light rim.
    @ViewBuilder func rowCardButton() -> some View {
        #if os(tvOS)
        buttonStyle(TVPanelStyle(cornerRadius: 16, plate: true))
        #else
        buttonStyle(LiftButtonStyle())
        #endif
    }

    /// A card made of several pictures, or with its own surface: on Apple TV the whole card lifts with a light
    /// glass rim, as Rex's large cards do, since there is no single cover for the system's lift.
    @ViewBuilder func panelCardButton(cornerRadius: CGFloat) -> some View {
        #if os(tvOS)
        buttonStyle(TVPanelStyle(cornerRadius: cornerRadius))
        #else
        buttonStyle(.plain)
        #endif
    }

    /// Rounds a cover, except inside a card button on Apple TV, whose border shape rounds it instead.
    func posterClip<S: Shape>(_ shape: S) -> some View { modifier(PosterClip(shape: shape)) }

    /// Captions under the cover of a `cardButton`: on Apple TV they move down as the cover lifts, as on Discover.
    /// `drop` is how far, as a share of the cover's height: the system grows a cover by about 40 pt along its longer
    /// side (220x330 to 246x370, 220x220 to 260x260), so a poster's bottom moves 6% of its height and a square's 9%.
    func cardCaption(drop: CGFloat = 0.06) -> some View { modifier(CardCaption(drop: drop)) }

    /// An overlay on a cover, such as a progress bar or a badge, on the view that holds its `PosterImage`. On Apple TV
    /// the image paints it into its own bitmap, so the focus lift grows, moves and tilts it with the artwork, as Rex's
    /// overlayContentView does: SwiftUI lifts only the image, never views over it, not even overlays attached to it.
    /// `animated` content (a spinner) can't be painted; it is scaled with the lift instead, which matches until the
    /// remote's touch tilts the cover.
    @ViewBuilder func coverOverlay<V: View>(alignment: Alignment = .center, animated: Bool = false,
                                            @ViewBuilder _ content: () -> V) -> some View {
        #if os(tvOS)
        if animated {
            overlay { content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment).modifier(CoverLift()) }
        } else {
            let layer = CoverOverlay(alignment: alignment, view: AnyView(content()))
            // The outer modifier runs first; inserting at the front keeps the order the overlays were written in.
            transformEnvironment(\.coverOverlays) { $0.insert(layer, at: 0) }
        }
        #else
        overlay(alignment: alignment, content: content)
        #endif
    }

    /// For cards that paint their own focus state (source cards).
    @ViewBuilder func tileButton() -> some View {
        #if os(tvOS)
        buttonStyle(TVTileStyle())
        #else
        buttonStyle(LiftButtonStyle())
        #endif
    }
}

private struct InCardButtonKey: EnvironmentKey { static let defaultValue = false }
private struct IconActiveKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Inside a button that's pressed or under the pointer, for icons that move then (`GlyphTile`'s Kubai artwork).
    var iconActive: Bool {
        get { self[IconActiveKey.self] }
        set { self[IconActiveKey.self] = newValue }
    }
}
extension EnvironmentValues {
    /// Inside a `cardButton` on Apple TV.
    var inCardButton: Bool {
        get { self[InCardButtonKey.self] }
        set { self[InCardButtonKey.self] = newValue }
    }
}

#if os(tvOS)
/// The height of the cover in a card button, which sets how far its captions move.
struct CardCoverHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct CardCoverHeightEnvironmentKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }
extension EnvironmentValues {
    var cardCoverHeight: CGFloat {
        get { self[CardCoverHeightEnvironmentKey.self] }
        set { self[CardCoverHeightEnvironmentKey.self] = newValue }
    }
}

private struct TVCardButton: ViewModifier {
    let shape: ButtonBorderShape
    @State private var cover: CGFloat = 0
    func body(content: Content) -> some View {
        content.buttonStyle(.borderless).buttonBorderShape(shape)
            .environment(\.inCardButton, true).environment(\.cardCoverHeight, cover)
            .onPreferenceChange(CardCoverHeightKey.self) { cover = $0 }
    }
}
#endif

private struct TileCoverSizeKey: EnvironmentKey { static let defaultValue: CGSize? = nil }
extension EnvironmentValues {
    /// The size of the cover in a tile of a set width (`TMDBEpisodeTile`), for what is drawn on it to use instead of reading
    /// it back from the layout. In the Apple TV player's Episodes row, whose panel is measured by its content, that read
    /// asked for the tile's place while the row was still working it out, and SwiftUI stopped the app (#9456, #8815).
    var tileCoverSize: CGSize? {
        get { self[TileCoverSizeKey.self] }
        set { self[TileCoverSizeKey.self] = newValue }
    }
}

/// An overlay that `coverOverlay` hands down to the cover's `PosterImage`.
struct CoverOverlay {
    let alignment: Alignment
    let view: AnyView
}

private struct CoverOverlaysKey: EnvironmentKey { static var defaultValue: [CoverOverlay] { [] } }
private struct BakingCoverKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var coverOverlays: [CoverOverlay] {
        get { self[CoverOverlaysKey.self] }
        set { self[CoverOverlaysKey.self] = newValue }
    }
    /// Painting a cover's overlays into its bitmap, where glass doesn't render.
    var bakingCover: Bool {
        get { self[BakingCoverKey.self] }
        set { self[BakingCoverKey.self] = newValue }
    }
}

/// The `coverOverlay`s of a cover that isn't a `PosterImage`, which has no bitmap to paint them into: they grow with
/// the lift instead.
struct CoverOverlayStack: View {
    @Environment(\.coverOverlays) private var overlays
    var body: some View { CoverOverlayLayers(overlays: overlays).modifier(CoverLift()) }
}

fileprivate struct CoverOverlayLayers: View {
    let overlays: [CoverOverlay]
    var body: some View {
        ZStack {
            ForEach(overlays.indices, id: \.self) { index in
                overlays[index].view.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: overlays[index].alignment)
            }
        }
    }
}

#if os(tvOS)
/// Glass can't be painted into a bitmap, so a badge baked into a cover gets its tint as a plain fill.
private struct CoverGlass<S: Shape>: ViewModifier {
    let style: GlassStyle
    let shape: S
    @Environment(\.bakingCover) private var baking
    @ViewBuilder func body(content: Content) -> some View {
        if baking {
            content.background { if style.isVisible { shape.fill(style.tint ?? .black.opacity(0.3)) } }
        } else {
            content.liveGlassSurface(style, in: shape)
        }
    }
}
#endif

private struct CoverLift: ViewModifier {
    #if os(tvOS)
    @Environment(\.isFocused) private var focused
    @Environment(\.inCardButton) private var inCardButton
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        // The system grows a focused cover by 12% about its centre (measured on the TV, as in Rex).
        content.scaleEffect(inCardButton && focused ? 1.12 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: focused)
    }
    #else
    func body(content: Content) -> some View { content }
    #endif
}

private struct CardCaption: ViewModifier {
    let drop: CGFloat
    #if os(tvOS)
    @Environment(\.isFocused) private var focused
    @Environment(\.cardCoverHeight) private var cover
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        // A share of the cover's height: 6% for posters, as Rex's captions and DiscoverTVNativeShelf.Cell's move.
        content.offset(y: focused ? cover * drop : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: focused)
    }
    #else
    func body(content: Content) -> some View { content }
    #endif
}

private struct PosterClip<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.inCardButton) private var inCardButton
    @ViewBuilder func body(content: Content) -> some View {
        if inCardButton { content } else { content.clipShape(shape) }
    }
}

/// Pointer-aware press and hover feedback for content cards.
struct LiftButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { LiftBody(configuration: configuration) }
    struct LiftBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        var body: some View {
            configuration.label
                // The whole card takes the tap: a glass panel over a clear colour takes none, so a row answered only on
                // its words and its chevron (#8673).
                .contentShape(Rectangle())
                .environment(\.iconActive, configuration.isPressed || hovering)
                .opacity(configuration.isPressed ? 0.72 : (hovering ? 0.88 : 1))
                .animation(.smooth(duration: 0.22), value: hovering)
                .animation(.smooth(duration: 0.15), value: configuration.isPressed)
                #if !os(tvOS)
                .onHover { hovering = $0 }
                #endif
                #if os(macOS)
                .pointerStyle(.link)
                #endif
        }
    }
}

struct IconTile: View {
    let symbol: String
    var tint: Color = Brand.cyan
    var size: CGFloat = 44
    var body: some View {
        #if os(tvOS)
        let size = max(size, 56)
        #endif
        Image(systemName: symbol)
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
    }
}

struct Pill: View {
    let text: String
    var symbol: String?
    var tint: Color = .secondary
    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol) }
            Text(text).lineLimit(1)
        }
        .font(.caption.weight(.semibold)).foregroundStyle(tint)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .glassSurface(.regular.tint(tint.opacity(0.15)), in: Capsule())
    }
}

/// Multi-line notices are separate from short metadata badges.
struct StatusNotice: View {
    let text: String
    var symbol: String = "exclamationmark.triangle.fill"
    var tint: Color = Brand.amber
    /// A chevron at the end, for a notice that opens the details.
    var disclosure = false
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
            if disclosure {
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassSurface(.regular.tint(tint.opacity(0.12)), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

#if !os(tvOS)
struct FilterChipStyle: ButtonStyle {
    let selected: Bool
    /// Its row draws the selection's glass (`ChipHighlight`).
    var highlighted = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            // In a row, the words turn as the highlight comes under them, not before: white on no glass can't be read.
            .animation(highlighted ? ContinuousMotion.highlightedText(arriving: selected) : nil) {
                $0.foregroundStyle(selected ? Brand.onAccent : .primary)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(minHeight: 44)
            .glassSurface(selected ? highlighted ? .identity : Self.selection : .regular.interactive(), in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
    static var selection: GlassStyle { .regular.tint(Brand.accent).interactive() }
}

/// The selected chips of a `ChipRow`, told to the row.
private struct SelectedChips: PreferenceKey {
    struct Item { let title: String, bounds: Anchor<CGRect> }
    static let defaultValue: [Item] = []
    static func reduce(value: inout [Item], nextValue: () -> [Item]) { value += nextValue() }
}

/// The selection's glass, drawn once by the row under its chips: it slides from the chip left to the one chosen. A row
/// with several chips on has one under each, which stay where they are.
private struct ChipHighlight: View {
    let chips: [SelectedChips.Item]
    var body: some View {
        GeometryReader { proxy in
            if chips.count == 1, let chip = chips.first {
                ZStack {
                    if ContinuousMotion.reduced { glass(proxy[chip.bounds]).id(chip.title).transition(.opacity) } else { glass(proxy[chip.bounds]) }
                }
                .animation(ContinuousMotion.highlight, value: chip.title)
            } else {
                ForEach(Array(chips.enumerated()), id: \.offset) { _, chip in glass(proxy[chip.bounds]) }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    private func glass(_ frame: CGRect) -> some View {
        Color.clear.frame(width: frame.width, height: frame.height)
            .glassSurface(FilterChipStyle.selection, in: Capsule())
            .position(x: frame.midX, y: frame.midY)
    }
}
#endif

#if os(tvOS)
/// Liquid Glass filter chip: clear glass at rest, a lighter glass for the selection, and a bright
/// white glass lift on focus, as in the TV app.
private struct TVChipStyle: ButtonStyle {
    let selected: Bool
    var lift: CGFloat = 1.06
    func makeBody(configuration: Configuration) -> some View { Plate(configuration: configuration, selected: selected, lift: lift) }
    private struct Plate: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        let lift: CGFloat
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(focused ? Color.black : Color.white)
                .padding(.horizontal, 22).padding(.vertical, 13)
                .frame(minHeight: 58)
                .glassSurface(glass, in: Capsule())
                .opacity(enabled ? 1 : 0.4)
                .scaleEffect(configuration.isPressed ? 0.97 : focused ? lift : 1)
                .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 16, y: 10)
                .animation(.easeOut(duration: 0.18), value: focused)
                .animation(.smooth(duration: 0.2), value: selected)
        }
        private var glass: GlassStyle {
            if focused { return .regular.tint(.white.opacity(0.9)).interactive() }
            if selected { return .regular.tint(.white.opacity(0.28)).interactive() }
            return .regular.interactive()
        }
    }
}

extension View {
    /// A Liquid Glass capsule that turns white on focus, like the chips.
    /// `lift` is how much it grows on focus; 1 keeps a wide pill (the search field) its own size. `selected` gives it the
    /// chosen chip's lighter glass, for a button that stays on (倒序).
    func glassPill(lift: CGFloat = 1.06, selected: Bool = false) -> some View { buttonStyle(TVChipStyle(selected: selected, lift: lift)) }
}

/// The query as a glass pill after a magnifying glass, as in the TV app's search. The remote's
/// keyboard has no return key, so this is what runs a typed search.
struct SearchQueryButton: View {
    let query: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Label(query, systemImage: "magnifyingglass").lineLimit(1) }
            .glassPill()
            .accessibilityLabel(L10n.text("Search %@", query))
    }
}
#endif

/// Neutral filters reserve high contrast for the current selection.
/// Set by `ScrollStrip` while the user drags it, so the chip under the pointer ignores the mouse-up.
@MainActor final class StripDrag { var active = false }
extension EnvironmentValues { @Entry var stripDrag: StripDrag? = nil }
/// Draws `controlButton()` and the source chips as Liquid Glass where the system has it. On by default; a page turns it
/// off for controls that sit on a surface of their own, where a flat fill reads better than glass on glass.
extension EnvironmentValues { @Entry var glassControls = true }
#if !os(tvOS)
/// Set by `ChipRow` for its chips: the row draws the selected one's glass.
private extension EnvironmentValues { @Entry var chipRowHighlights = false }
#endif

/// A horizontal chip row: a `ScrollStrip` (drag and arrows on Mac), or a plain focus-driven
/// scroll view on tvOS.
struct ChipRow<Content: View>: View {
    /// The chip the strip keeps in view, such as the selection or a freshly pinned one.
    var scrollTo: String? = nil
    var followsSelectionOnMac = false
    @ViewBuilder let content: Content
    var body: some View {
        #if os(tvOS)
        // Unclipped so a focused chip's lift and glow aren't cut at the row's ends.
        ScrollView(.horizontal, showsIndicators: false) { content.padding(.vertical, 8) }.scrollClipDisabled()
        #else
        // Room inside the strip's clip for the glass chips' edges and hover growth, given back
        // outside so the first chip still lines up with the page.
        ScrollStrip(scrollTo: scrollTo, followsSelectionOnMac: followsSelectionOnMac) {
            content.environment(\.chipRowHighlights, true)
                .padding(.horizontal, 6)
                .backgroundPreferenceValue(SelectedChips.self) { ChipHighlight(chips: $0) }
        }
        .padding(.horizontal, -6)
        #endif
    }
}

/// The Pin/Unpin action of a category chip's long-press menu, shared by `pinTabMenu` and the plain strips' `actions`.
struct PinTabButton: View {
    let pinned: Bool
    let toggle: () -> Void
    var body: some View {
        Button(action: toggle) {
            Label(L10n.text(pinned ? "Unpin" : "Pin to Top"), systemImage: pinned ? "pin.slash" : "pin")
        }
    }
}

extension View {
    /// A category chip's long-press menu (right-click on the Mac): pin the tab at its row's front, so one far
    /// to the right stops needing the scroll every time the page opens. Pinned chips lead with `pin.fill`.
    func pinTabMenu(pinned: Bool, toggle: @escaping () -> Void) -> some View {
        contextMenu { PinTabButton(pinned: pinned, toggle: toggle) }
    }

    /// A source category chip's long-press menu (#4157): pin it, move it one place either way, put it
    /// on Watch Now as a row of its own (#7226), or hide it. A move past either end is left out rather
    /// than shown dead.
    func tabLayoutMenu(pinned: Bool, canMoveLeft: Bool, canMoveRight: Bool, onWatchNow: Bool, onDiscover: Bool = false,
                       pin: @escaping () -> Void, move: @escaping (Int) -> Void,
                       watchNow: @escaping () -> Void, discover: @escaping () -> Void = {}, hide: @escaping () -> Void) -> some View {
        contextMenu {
            PinTabButton(pinned: pinned, toggle: pin)
            Button(action: watchNow) {
                Label(L10n.text(onWatchNow ? "Remove from Watch Now" : "Add to Watch Now"),
                      menuIcon: onWatchNow ? "minus.circle" : "text.badge.plus")
            }
            Button(action: discover) {
                Label(L10n.text(onDiscover ? "Remove from Discover" : "Show on Discover"),
                      menuIcon: onDiscover ? "rectangle.stack.badge.minus" : "safari.fill")
            }
            if canMoveLeft {
                Button { move(-1) } label: { Label(L10n.text("Move Left"), menuIcon: "arrow.left") }
            }
            if canMoveRight {
                Button { move(1) } label: { Label(L10n.text("Move Right"), menuIcon: "arrow.right") }
            }
            Button(role: .destructive, action: hide) {
                Label(L10n.text("Hide"), menuIcon: "eye.slash")
            }
        }
    }
}

/// How far the episode watched last got, on its tile in an episode picker (#7263, #4391): a thin line in the tile's text
/// colour over a faint track, or white over the picture of a tile with one, like Continue Watching's bar.
struct EpisodeProgressLine: View {
    let progress: Double
    var onPicture = false
    var body: some View {
        ZStack {
            Capsule().fill(onPicture ? AnyShapeStyle(Color.white.opacity(0.3)) : AnyShapeStyle(.tertiary))
            Done(share: min(1, max(0, progress))).fill(onPicture ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }

    /// The played part, a shape rather than a width read back from the layout (`tileCoverSize`).
    private struct Done: Shape {
        let share: Double
        func path(in rect: CGRect) -> Path {
            Capsule().path(in: CGRect(x: rect.minX, y: rect.minY, width: max(3, rect.width * share), height: rect.height))
        }
    }
}

/// The checkmark before a watched episode's name (#7263), as a read comic chapter has.
struct WatchedCheck: View {
    var font: Font = .caption.weight(.bold)
    var body: some View {
        Image(systemName: "checkmark").font(font).accessibilityLabel(L10n.text("Watched"))
    }
}

struct Chip: View {
    let title: String
    var selected = false
    var fill = false
    /// Leads with the Bilibili mark.
    var mark = false
    /// Leads with this SF Symbol, such as a filter's kind.
    var symbol: String? = nil
    /// A status dot after the title, such as a source's health.
    var dot: Color? = nil
    /// A small line under the title: an episode's file (4K · 5.2G, or its media badges).
    var subtitle: EpisodeFileInfo.Detail? = nil
    /// Finished, such as a comic chapter read to the end: a small checkmark, and a dimmed title unless selected.
    var read = false
    /// Started and stopped partway, such as the episode watched last (#7263): a thin line under the title.
    var progress: Double? = nil
    /// How many lines a long name may take, and whether it starts at the leading edge (wide chips in columns).
    var lines = 1
    var leading = false
    let action: () -> Void
    @Environment(\.stripDrag) private var drag
    #if os(tvOS)
    private static let progressDrop: CGFloat = 8
    #else
    private static let progressDrop: CGFloat = 5
    @Environment(\.chipRowHighlights) private var highlighted
    #endif
    var body: some View {
        let button = Button { if drag?.active != true { action() } } label: {
            HStack(spacing: 5) {
                if mark { BilibiliGlyph(size: 22).foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(BilibiliMark.blue)) }
                if read { Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold)) }
                if let symbol { Image(systemName: symbol).imageScale(.medium) }
                if let subtitle {
                    VStack(spacing: 0) { Text(title).lineLimit(1); EpisodeFileDetail(detail: subtitle) }
                } else {
                    Text(title).lineLimit(lines).multilineTextAlignment(leading ? .leading : .center).opacity(read && !selected ? 0.6 : 1)
                }
                if let dot { Image(systemName: "circle.fill").font(.system(size: 12)).foregroundStyle(dot) }
            }.padding(.horizontal, 4).frame(maxWidth: fill ? .infinity : nil, alignment: leading ? .leading : .center)
            // In the chip's bottom padding, in its text colour (the accent's text on the selection, black on focus).
            .overlay(alignment: .bottom) { if let progress { EpisodeProgressLine(progress: progress).offset(y: Self.progressDrop) } }
        }.accessibilityAddTraits(selected ? [.isSelected] : [])
        #if os(tvOS)
        // A wide chip grows less, or it would run over the one beside it.
        button.buttonStyle(TVChipStyle(selected: selected, lift: leading ? 1.025 : 1.06))
        #else
        button.buttonStyle(FilterChipStyle(selected: selected, highlighted: highlighted))
            .anchorPreference(key: SelectedChips.self, value: .bounds) {
                selected && highlighted ? [SelectedChips.Item(title: title, bounds: $0)] : []
            }
        #endif
    }
}

/// A button's label that keeps the width of its widest wording, so turning Favorite into Saved never moves the buttons
/// beside it.
struct SteadyLabel: View {
    let title: String
    let symbol: String
    /// Every wording and symbol the button can show.
    let options: [(title: String, symbol: String)]
    var body: some View {
        ZStack {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                Label(option.title, systemImage: option.symbol).hidden()
            }
            Label(title, systemImage: symbol)
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }
}

/// A page's past searches (`SearchHistory`), one tap each, under "Recent Searches" with Clear: Music's (#1362), a
/// source's page (#3854) and Live TV (#3864). Nothing shows without any.
struct RecentSearches: View {
    let history: [String]
    let clear: () -> Void
    /// Forgetting one of them from its long-press menu, when the place has an answer for it (#5526).
    var remove: ((String) -> Void)? = nil
    let pick: (String) -> Void
    var body: some View {
        if !history.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(L10n.text("Recent Searches")).font(.headline)
                    Spacer()
                    Button(L10n.text("Clear"), action: clear)
                        .buttonStyle(.plain).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                }
                ChipRow {
                    GlassGroup(spacing: 8) {
                        HStack(spacing: 8) {
                            ForEach(history.prefix(8), id: \.self) { item in chip(item) }
                        }
                    }.padding(.vertical, 4)
                }
            }
            .tvFocusSection()
            .padding(.bottom, 8)
        }
    }

    /// One past search: a tap runs it again; a long press offers to forget just that one.
    @ViewBuilder private func chip(_ item: String) -> some View {
        if let remove {
            Chip(title: item) { pick(item) }
                .contextMenu {
                    Button(role: .destructive) { remove(item) } label: { Label(L10n.text("Delete"), menuIcon: "trash") }
                }
        } else {
            Chip(title: item) { pick(item) }
        }
    }
}

/// The height of the tallest poster title in each row of a grid, by the row's top edge in the grid's own space.
struct PosterTitleRows: PreferenceKey {
    static let space = "posterTitleRows"
    static let defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue()) { max($0, $1) }
    }
}

private struct PosterTitleRowsEnvironmentKey: EnvironmentKey {
    static let defaultValue: [Int: CGFloat]? = nil
}
private struct FullPosterTitlesKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Only a scrollable grid opts into the full-title layout; fixed-height shelves and Apple TV stay compact.
    var fullPosterTitles: Bool {
        get { self[FullPosterTitlesKey.self] }
        set { self[FullPosterTitlesKey.self] = newValue }
    }
    /// Nil outside a grid that levels its poster titles.
    var posterTitleRows: [Int: CGFloat]? {
        get { self[PosterTitleRowsEnvironmentKey.self] }
        set { self[PosterTitleRowsEnvironmentKey.self] = newValue }
    }
}

private struct LevelsPosterTitles: ViewModifier {
    let allowsFullTitles: Bool
    @State private var rows: [Int: CGFloat] = [:]
    #if !os(tvOS)
    @StoredSetting(PosterTitlePreference.key) private var showsFullTitles = PosterTitlePreference.standard
    #endif
    private var fullTitles: Bool {
        #if os(tvOS)
        false
        #else
        allowsFullTitles && showsFullTitles
        #endif
    }
    func body(content: Content) -> some View {
        content
            .coordinateSpace(name: PosterTitleRows.space)
            // A lazy row that scrolled off keeps its height. Forgotten, a row with a two-line title shrank as it left, which
            // brought it back on screen, where it grew and left again: the page shook in place (#11584, #10443).
            .onPreferenceChange(PosterTitleRows.self) { new in
                let known = rows.merging(new) { $1 }
                if known != rows { rows = known }
            }
            // In the full-title layout, let the row's tallest card set its height naturally. Feeding measurements
            // of potentially very tall titles back into the row's position can otherwise move all the later rows.
            .environment(\.posterTitleRows, fullTitles ? nil : rows)
            .environment(\.fullPosterTitles, fullTitles)
    }
}

extension View {
    /// On a grid of `PosterCard`s: the cards of one row give their titles the same height, the tallest title's, so a
    /// title that wraps to two lines doesn't leave its neighbours' captions a line higher. A row whose titles all fit
    /// one line stays one line tall.
    func levelsPosterTitles(allowsFullTitles: Bool = false) -> some View {
        modifier(LevelsPosterTitles(allowsFullTitles: allowsFullTitles))
    }
}

/// Two-line card title that always takes two lines of height (so cards in a grid row match)
/// but centres a one-line title instead of leaving a gap under it.
struct CardTitle: View {
    let text: String
    var body: some View {
        Text(text).lineLimit(2, reservesSpace: true).hidden()
            .overlay(alignment: .leading) {
                Text(text).lineLimit(2).foregroundStyle(.primary)
            }
            .font(.headline).multilineTextAlignment(.leading)
            .accessibilityElement(children: .ignore).accessibilityLabel(text)
    }
}

struct SectionHeader: View {
    private var sectionFont: Font {
        #if os(tvOS)
        .system(size: 30, weight: .semibold)
        #else
        .title2.weight(.bold)
        #endif
    }
    let title: String
    var action: (() -> Void)?
    var body: some View {
        if let action {
            Button(action: action) {
                HStack(spacing: 6) {
                    Text(title).font(sectionFont)
                    Image(systemName: "chevron.right").font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
                    #if !os(tvOS)
                    Spacer(minLength: 0)
                    #endif
                }.contentShape(Rectangle()).foregroundStyle(.primary)
            }.buttonStyle(.plain)
            #if os(tvOS)
            // The focus highlight hugs the title instead of spanning the screen.
            .frame(maxWidth: .infinity, alignment: .leading)
            #endif
        } else {
            Text(title).font(sectionFont)
        }
    }
}

/// A cover's average colour, for backdrops tinted by the artwork, as the music player has. It
/// shares the posters' cache, so a cover already on screen costs no download.
enum PosterPalette {
    static func average(_ url: URL, headers: [String: String] = [:]) async -> Color? {
        guard let bitmap = try? await PosterLoader.shared.load(PosterResource(url: url, headers: headers)) else { return nil }
        // Drawn on the CPU with Core Graphics, never a Metal CIContext: MusicNowPlayingScreen runs this
        // when the song changes in the background, where Metal GPU work terminates an iOS app (#2531).
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(bitmap.image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        var red = 0, green = 0, blue = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            red += Int(pixels[index]); green += Int(pixels[index + 1]); blue += Int(pixels[index + 2])
        }
        let scale = Double(side * side * 255)
        return Color(red: Double(red) / scale, green: Double(green) / scale, blue: Double(blue) / scale)
    }

    /// A few of the cover's most colourful patches, distinct from one another, for backdrops that drift between
    /// them (the detail page's aurora). Empty when the cover can't be read.
    static func colors(_ url: URL, headers: [String: String] = [:], count: Int = 4) async -> [Color] {
        guard let bitmap = try? await PosterLoader.shared.load(PosterResource(url: url, headers: headers)) else { return [] }
        // A 6×6 thumbnail: each pixel is a patch of the cover, averaged.
        let side = 6
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(bitmap.image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return [] }
        let chroma = { (rgb: SIMD3<Double>) in rgb.max() - rgb.min() }
        let patches = stride(from: 0, to: pixels.count, by: 4)
            .map { SIMD3(Double(pixels[$0]), Double(pixels[$0 + 1]), Double(pixels[$0 + 2])) / 255 }
            .sorted { chroma($0) > chroma($1) }
        var picked: [SIMD3<Double>] = []
        for patch in patches where picked.count < count && picked.allSatisfy({ (($0 - patch) * ($0 - patch)).sum() > 0.04 }) {
            picked.append(patch)
        }
        return picked.map { Color(red: $0.x, green: $0.y, blue: $0.z) }
    }

    /// The cover itself, from the same cache, for the Lock Screen and Control Center.
    static func image(_ url: URL, headers: [String: String] = [:]) async -> CGImage? {
        try? await PosterLoader.shared.load(PosterResource(url: url, headers: headers)).image
    }

    /// The cover at most `pixels` on its longer side, from the same cache: the widgets' thumbnails (App/WidgetPublisher.swift).
    static func image(_ url: URL, headers: [String: String] = [:], pixels: Int) async -> CGImage? {
        try? await PosterLoader.shared.load(PosterResource(url: url, headers: headers), pixels: pixels).image
    }

    /// Decodes a cover into memory ahead of showing it, so a `PosterImage` given it draws it in its first frame rather
    /// than going blank while it loads. False when it couldn't be loaded.
    static func preload(_ url: URL, pixels: Int = PosterLoader.standardPixels) async -> Bool {
        (try? await PosterLoader.shared.load(PosterResource(url: url), pixels: pixels)) != nil
    }

    /// The cover if it is already decoded in memory, read at once, so a view made again can draw it in its first frame.
    static func cachedImage(_ url: URL, headers: [String: String] = [:]) -> CGImage? {
        PosterLoader.shared.cached(PosterResource(url: url, headers: headers))?.image
    }
}

private final class PosterBitmap: @unchecked Sendable {
    let image: CGImage
    /// The cover's own width over height: `image`'s, unless that is the cover fitted whole to a frame's shape.
    let aspect: CGFloat
    init(_ image: CGImage, aspect: CGFloat? = nil) {
        self.image = image
        self.aspect = aspect ?? CGFloat(image.width) / CGFloat(max(image.height, 1))
    }
}

/// A cover's file: from the disk cache, else fetched the way its address needs. The posters and the heroes' full-width
/// covers (`DiscoverPainter`) share it: a hero that fetched its own came up blank for seconds on each launch (#8715).
struct PosterFile {
    let data: Data
    /// Puts a fetched file in the disk cache, once it turned out to be a picture.
    let keep: @Sendable () -> Void

    static func load(_ url: URL, headers: [String: String]) async throws -> PosterFile {
        try await load(PosterResource(url: url, headers: headers), pixels: PosterLoader.standardPixels)
    }

    fileprivate static func load(_ resource: PosterResource, pixels: Int) async throws -> PosterFile {
        let disk = MediaCache.shared
        let ticket = disk.ticket()
        // An inline cover (`data:`) is its own data: it stays out of the disk cache, whose index would keep all of it
        // as the entry's scope (#4449).
        let inline = PosterResource.isInline(resource.url)
        let scope = inline ? "" : PosterResource.artworkScope(resource.url)
        let cached = inline ? nil : disk.data(for: resource.cacheKey, kind: .artwork, scope: scope)
        let data: Data
        if let cached { data = cached }
        else if inline { data = try await HTTPClient().get(resource.url).0 }
        // Saved songs keep their covers, for listening with no connection.
        else if let saved = try? Data(contentsOf: MusicDownloadLibrary.artworkFile(for: resource.url)) { data = saved }
        // A cover from the listener's own server (signed in here, never in the address) or from a local file.
        else if MusicOwnArtwork.handles(resource.url) {
            guard let own = await MusicOwnArtwork.data(for: resource.url, side: Int(pixels)) else { throw URLError(.fileDoesNotExist) }
            data = own
        }
        // A JavaScript source's own proxy address (`getProxy()`): its script fetches the picture, and decrypts an
        // encrypted site's, only now that it is shown; cached on disk like any other cover after (SpiderProxy).
        else if let answered = try await SpiderProxy.data(for: resource.url) { data = answered }
        else {
            // An Emby, Jellyfin or Plex poster gets its server's token here, as a header: never in the address.
            let token = await MediaServerArtwork.headers(for: resource.url)
            var headers = resource.headers.merging(token) { own, _ in own }
            // A mobile Safari one (`mobileUserAgent`), unless the resource names its own.
            if !headers.keys.contains(where: { $0.caseInsensitiveCompare("User-Agent") == .orderedSame }) {
                headers["User-Agent"] = PosterLoader.mobileUserAgent
            }
            // TMDB and Douban covers through Yingxia's Worker (MetadataProxy), from their own host when it fails.
            let routed = MetadataProxy.route(resource.url)
            let sent = headers
            if routed != resource.url {
                data = try await MetadataProxy.first(relay: { try await HTTPClient().get(routed, headers: sent).0 },
                                                     host: { try await HTTPClient().get(resource.url, headers: sent).0 })
            } else { data = try await HTTPClient().get(MediaServerArtwork.live(resource.url), headers: sent).0 }
        }
        return PosterFile(data: data) {
            guard cached == nil, !inline else { return }
            disk.store(data, for: resource.cacheKey, kind: .artwork, scope: scope, ttl: 30 * 86400, ticket: ticket)
        }
    }
}

extension PosterImage {
    /// Has the picture at hand before it is shown, for one that is drawn from a single frame.
    nonisolated static func fetch(_ url: URL) async { _ = await has(url) }
    nonisolated static func has(_ url: URL) async -> Bool { (try? await PosterLoader.shared.load(PosterResource(url: url))) != nil }
}

private actor PosterLoader {
    static let shared = PosterLoader()
    /// NSCache is safe to use from any thread, which `cached` does.
    private nonisolated(unsafe) let cache = NSCache<NSString, PosterBitmap>()
    /// The key each cover was last decoded under for a frame, by its key without one (`cachedAnySize`).
    private nonisolated(unsafe) let sized = NSCache<NSString, NSString>()
    private var pending: [String: Task<PosterBitmap, Error>] = [:]
    private var revision = MediaCache.shared.revision
    init() {
        sized.countLimit = 400
        cache.countLimit = 96; cache.totalCostLimit = 48 * 1024 * 1024
        #if DEBUG
        // `-qaPosterCacheLimit <n>`: a small memory cache, so covers leave it while their cards are still on screen (#6213).
        let limit = UserDefaults.standard.integer(forKey: "qaPosterCacheLimit")
        if limit > 0 { cache.countLimit = limit }
        #endif
    }

    /// The longest side posters are decoded at. A view drawn larger asks for more (`PosterImage.pixels`): music's
    /// Now Playing cover is 1000 pixels and more on a phone, and soft at 720 (#3184).
    static let standardPixels = 720

    /// The User-Agent poster fetches send: some image hosts' firewalls answer 403 to the app's short desktop one
    /// (`HTTPClient.userAgent`), and their covers stayed black placeholders.
    static let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    /// A cover already decoded in memory, read at once: a view made again for a cover it showed before draws it in its
    /// first frame, instead of the placeholder until `load` answers.
    nonisolated func cached(_ resource: PosterResource, pixels: Int = standardPixels, shape: CGFloat? = nil,
                            frame: CGSize? = nil, trim: Bool = false) -> PosterBitmap? {
        cache.object(forKey: Self.key(resource, pixels, shape: shape, frame: frame, trim: trim) as NSString)
    }

    /// The same cover decoded whole or for some frame, whichever is in memory: what a view whose own size isn't measured
    /// yet, or isn't decoded yet, draws meanwhile. Without it a card made again showed its placeholder for a frame.
    nonisolated func cachedAnySize(_ resource: PosterResource, pixels: Int, shape: CGFloat?, trim: Bool) -> PosterBitmap? {
        let key = Self.key(resource, pixels, shape: shape, frame: nil, trim: trim) as NSString
        return cache.object(forKey: key) ?? sized.object(forKey: key).flatMap { cache.object(forKey: $0) }
    }

    private func store(_ bitmap: PosterBitmap, _ key: NSString, plain: String, framed: Bool) {
        cache.setObject(bitmap, forKey: key, cost: bitmap.image.bytesPerRow * bitmap.image.height)
        if framed { sized.setObject(key, forKey: plain as NSString) }
    }

    private static func key(_ resource: PosterResource, _ pixels: Int, shape: CGFloat?, frame: CGSize?,
                            trim: Bool = false) -> String {
        let shaped = shape.map { key(resource, pixels, frame: frame) + "\n@\($0)" } ?? key(resource, pixels, frame: frame)
        return trim ? shaped + "\ntrim" : shaped
    }

    /// The cover fitted to a frame of `shape` (width over height): itself when it is about as wide, else
    /// `PosterImage.whole`. Kept beside the plain one, so a card made again draws it in its first frame.
    func load(_ resource: PosterResource, pixels: Int = standardPixels, shape: CGFloat?, frame: CGSize? = nil,
              trim: Bool = false) async throws -> PosterBitmap {
        guard shape != nil || trim else { return try await load(resource, pixels: pixels, frame: frame) }
        let key = Self.key(resource, pixels, shape: shape, frame: frame, trim: trim) as NSString
        if let image = cache.object(forKey: key) { return image }
        let plain = try await load(resource, pixels: pixels, frame: frame)
        // Trimming scans every pixel and fitting blurs a whole frame: off this actor, under the same
        // limit as decoding, so neither waits behind the other covers nor piles up beside them.
        let bitmap = try await Task.detached { () async throws -> PosterBitmap in
            try await Self.shared.acquireDecodeSlot()
            defer { Task { await Self.shared.releaseDecodeSlot() } }
            let fitted = trim ? CoverBorders.trimmed(plain.image) ?? plain.image : plain.image
            guard let shape, let whole = PosterImage.whole(fitted, shape: shape) else {
                // Kept under this key also when there was nothing to trim, so `cached` finds it for a view made again.
                return fitted === plain.image ? plain : PosterBitmap(fitted, aspect: plain.aspect)
            }
            // Its own shape stays the cover's: a list working out its covers' shape (`CoverSampler`, #3622) must still see a
            // wide one as wide, not as the poster frame it was fitted into.
            return PosterBitmap(whole, aspect: plain.aspect)
        }.value
        store(bitmap, key, plain: Self.key(resource, pixels, shape: shape, frame: nil, trim: trim), framed: frame != nil)
        return bitmap
    }

    private static func key(_ resource: PosterResource, _ pixels: Int, frame: CGSize? = nil) -> String {
        let plain = pixels == standardPixels ? resource.cacheKey : resource.cacheKey + "\n#\(pixels)"
        return frame.map { plain + "\n=\(Int($0.width))x\(Int($0.height))" } ?? plain
    }

    /// The longest side to decode a cover at so it just fills `frame` (pixels) as `scaledToFill` draws it, at most
    /// `pixels`; `pixels` without a frame. The Mac's compositor shrinks a picture with a plain bilinear filter, so a
    /// 720-pixel poster drawn four times smaller on a 1x display came out jagged; ImageIO's thumbnail shrinks it cleanly.
    /// On iOS and tvOS the frame is a size tier (`PosterImage.tieredFill`), so a small card also stops holding — and
    /// decoding — a 720-pixel bitmap it draws at half that.
    nonisolated static func side(_ source: CGImageSource, pixels: Int, frame: CGSize?) -> Int {
        guard let frame, frame.width > 0, frame.height > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              var height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, width > 0, height > 0 else { return pixels }
        // EXIF orientations 5 to 8 turn the picture a quarter: its sides swap once the transform is applied.
        if let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue, orientation >= 5 { swap(&width, &height) }
        let scale = max(frame.width / width, frame.height / height)
        return min(pixels, max(1, Int((max(width, height) * scale).rounded(.up))))
    }

    func load(_ resource: PosterResource, pixels: Int = standardPixels, frame: CGSize? = nil) async throws -> PosterBitmap {
        let current = MediaCache.shared.revision
        if revision != current { cache.removeAllObjects(); revision = current }
        let id = Self.key(resource, pixels, frame: frame), key = id as NSString
        if let image = cache.object(forKey: key) { return image }
        if let task = pending[id] { return try await task.value }
        // Detached, not a plain `Task`: that inherits this actor, so reading each cover from disk and
        // decoding it ran one at a time on the actor, however many cards were waiting. The actor keeps
        // only the bookkeeping — `pending`, the cache, the decode limit below.
        let task = Task.detached { try await Self.decode(resource, pixels: pixels, frame: frame) }
        pending[id] = task
        do {
            let bitmap = try await task.value
            if pending[id] == task { pending[id] = nil }
            if current == MediaCache.shared.revision { store(bitmap, key, plain: Self.key(resource, pixels), framed: frame != nil) }
            return bitmap
        } catch {
            if pending[id] == task { pending[id] = nil }
            throw error
        }
    }

    /// How many covers decode (or are trimmed and fitted) at once. Each holds its file and a bitmap of
    /// up to `standardPixels` a side while it does — more for a Now Playing cover — so an unbounded grid
    /// of them is a memory spike; three keeps a page of cards filling without one.
    private var decodeSlots = 3
    private var decodeWaiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    private func acquireDecodeSlot() async throws {
        if decodeSlots > 0 { decodeSlots -= 1; return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                // Cancelled before the waiter was even queued: the handler below found nothing to
                // resume, so this throws here instead of waiting for a slot nobody will give it.
                if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                else { decodeWaiters.append((id, continuation)) }
            }
        } onCancel: {
            Task { await self.cancelDecodeWaiter(id) }
        }
        // The slot was handed over as the task was cancelled: give it back rather than decode a
        // cover nobody is waiting for, and never lose it.
        if Task.isCancelled { releaseDecodeSlot(); throw CancellationError() }
    }

    private func cancelDecodeWaiter(_ id: UUID) {
        guard let index = decodeWaiters.firstIndex(where: { $0.id == id }) else { return }
        decodeWaiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    private func releaseDecodeSlot() {
        if decodeWaiters.isEmpty { decodeSlots += 1 }
        else { decodeWaiters.removeFirst().continuation.resume() }
    }

    /// One cover's file, read or fetched, then decoded under the limit. Fetching stays outside the
    /// limit — a slow host must not hold a decode slot — so what waits for a slot is the file's data,
    /// one per cover already asked for.
    private nonisolated static func decode(_ resource: PosterResource, pixels: Int, frame: CGSize?) async throws -> PosterBitmap {
        let file = try await PosterFile.load(resource, pixels: pixels)
        try await shared.acquireDecodeSlot()
        defer { Task { await shared.releaseDecodeSlot() } }
        guard let source = CGImageSourceCreateWithData(file.data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: side(source, pixels: pixels, frame: frame),
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else {
            throw NSError(domain: "PosterLoader", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid poster image"])
        }
        file.keep()
        return PosterBitmap(image)
    }
}

/// Asks the covers that gave up to load again (#9904): on a refresh, and when Load Pictures and Info Through Yingxia is
/// switched, which changes where they are fetched from.
@MainActor @Observable final class PosterRetry {
    static let shared = PosterRetry()
    /// Only covers that failed read it, so a change evaluates none of the others.
    private(set) var round = 1
    @ObservationIgnored private var setting: NSKeyValueObservation?
    private init() {
        setting = UserDefaults.standard.observe(\.metadataProxy) { _, _ in Task { @MainActor in PosterRetry.shared.ask() } }
    }
    func ask() { round += 1 }
}

private extension UserDefaults {
    /// `MetadataProxy.key`, for key-value observing.
    @objc dynamic var metadataProxy: Bool { MetadataProxy.enabled }
}

struct PosterImage: View {
    let url: URL?
    var headers: [String: String] = [:]
    /// Shown until the image loads, and when there is none. Nil for none: a backdrop blurred over a whole page, where
    /// the symbol came out as a flat grey square in the middle of the screen.
    var symbol: String? = "film"
    /// Receives the loaded cover's own width over height (not the frame's when fitted to `shape`), for a frame that shows
    /// the whole cover and for a list working out its covers' shape.
    var aspect: Binding<CGFloat?>? = nil
    /// The longest side to decode, for an image drawn larger than posters are (`PosterLoader.standardPixels`).
    var pixels = PosterLoader.standardPixels
    /// The frame's width over height, for a cover that may not fit it: one much narrower (a portrait poster on a
    /// landscape card) or much wider (a wide logo on a poster card, #4150) stands whole over a blurred, dimmed fill
    /// of itself instead of being cropped to its middle band.
    var shape: CGFloat? = nil
    /// Plain white bars baked into both sides of the picture itself are cropped away before it fills its
    /// frame, as some music sources serve their covers padded that way (#9293).
    var trimsBorders = false
    /// Called when the cover still couldn't be loaded after its retry, so the view can show another picture instead
    /// (#5042: the History card falls back to the library's cover for the title).
    var onFailure: (@MainActor () -> Void)? = nil
    /// A book's cover: the drawn one stands in when there is no picture, and with `atOnce` while it loads too.
    var drawn: DrawnCover? = nil
    var atOnce = false
    @State private var bitmap: PosterBitmap?
    /// Both tries failed. The cover is asked for again when its card comes back on screen, and with `PosterRetry`: it
    /// stayed a placeholder until the page was left and opened again (#9904).
    @State private var failed = false
    @State private var retries = 0
    /// Data Saver (#5855): smaller TMDB artwork while the network is expensive. The round redraws covers
    /// when the network changes kind, so a move from Wi-Fi to cellular takes effect without reopening a page.
    @StoredSetting(DataSaver.key) private var dataSaver = false
    @State private var networkRound = 0
    #if os(macOS)
    @Environment(\.coverPicture) private var coverPicture
    #endif
    @Environment(\.displayScale) private var displayScale
    #if !os(macOS)
    /// The size this cover was laid out at, told once layout is done (`onGeometryChange`, as `TVCoverImage` measures
    /// itself): a `GeometryReader` around every card asked a lazy grid for its layout again and stopped the app on
    /// Apple TV (#10460, #10913), so the frame is measured after the fact and the decode waits for it (below).
    /// Only the size to decode for is kept, so a cover growing in a zoom isn't drawn again for every step of it.
    @State private var measured: Measured?
    private struct Measured: Equatable { let fill: Fill? }
    #endif
    private var resource: PosterResource? {
        _ = networkRound
        return url.map {
            // Asked only while the switch is on: the first question starts watching the network.
            PosterResource(url: dataSaver ? DataSaver.artwork($0, enabled: true, expensive: MusicNetworkPath.shared.expensive) : $0,
                           headers: headers)
        }
    }
    /// The cover the loader held when the task ran, kept here without drawing the view again. The loader's memory
    /// cache lets covers go (96 at most, and all of them when memory runs low or the app leaves the screen); a card
    /// that only read its cover there showed the placeholder from its next redraw on, since its task doesn't run
    /// again: Recent Plays and Discover rails lost covers after a detail page and back (#6213, #6233).
    @State private var kept = Kept()
    /// The loaded image or, until it arrives, the one the loader already holds for this address (#857). While a Mac
    /// window is resized, the cover decoded for the frame's last size, until the one for its new size is in.
    private func shown(_ request: Request) -> PosterBitmap? {
        bitmap ?? kept.bitmap(for: request)
            ?? resource.flatMap { PosterLoader.shared.cached($0, pixels: pixels, shape: shape, frame: request.fill?.size, trim: request.trim) }
            // The same cover decoded without a frame or for another (preloaded, or shown before): drawn until this
            // frame is measured and its own decode is there, instead of dropping back to the placeholder.
            ?? resource.flatMap { PosterLoader.shared.cachedAnySize($0, pixels: pixels, shape: shape, trim: request.trim) }
            ?? kept.resized(for: request)
    }
    /// The frame in pixels, for a cover decoded to fill it.
    private struct Fill: Hashable {
        let width: Int, height: Int
        var size: CGSize { CGSize(width: width, height: height) }
    }
    /// The loading task's identity: the request, and how often it was asked for again after failing.
    private struct Attempt: Hashable { let request: Request, retries: Int }
    private struct Request: Hashable { let resource: PosterResource?, pixels: Int, shape: CGFloat?, fill: Fill?, trim: Bool, measured: Bool }
    /// A reference the view holds on to; writing it redraws nothing.
    private final class Kept {
        private var request: Request?
        private var bitmap: PosterBitmap?
        func keep(_ bitmap: PosterBitmap, for request: Request) { self.request = request; self.bitmap = bitmap }
        func bitmap(for request: Request) -> PosterBitmap? { self.request == request ? bitmap : nil }
        /// The same cover decoded for another size of frame.
        func resized(for request: Request) -> PosterBitmap? {
            guard let kept = self.request, kept.fill != request.fill, kept.resource == request.resource,
                  kept.pixels == request.pixels, kept.shape == request.shape, kept.trim == request.trim else { return nil }
            return bitmap
        }
    }
    var body: some View {
        #if os(macOS)
        // On the Mac the cover is decoded at the size it is drawn, read here so even its first frame asks the loader for
        // it: the compositor shrinks pictures with a plain bilinear filter, and a 720-pixel poster drawn on a 174-pixel
        // card (a 1x display) came out jagged. Rounded up to 16 pixels, so resizing a window doesn't decode a grid's
        // covers again for every point.
        GeometryReader { proxy in
            let side = { (points: CGFloat) in Int((points * displayScale / 16).rounded(.up)) * 16 }
            cover(Request(resource: resource, pixels: pixels, shape: shape,
                          fill: proxy.size.width >= 1 && proxy.size.height >= 1
                            ? Fill(width: side(proxy.size.width), height: side(proxy.size.height)) : nil,
                          trim: trimsBorders, measured: true))
        }
        #else
        cover(Request(resource: resource, pixels: pixels, shape: shape, fill: measured?.fill,
                      trim: trimsBorders, measured: measured != nil))
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                guard size.width >= 1, size.height >= 1 else { return }
                let now = Measured(fill: tieredFill(size))
                if measured != now { measured = now }
            }
        #endif
    }

    #if !os(macOS)
    /// The frame to decode for, on iOS and tvOS: the drawn size at `displayScale`, grown to the next size tier, so
    /// cards of near enough the same size share one decode and one cache entry instead of each exact size keeping
    /// its own (the Mac rounds to 16 pixels and accepts the entries, its windows being resized by hand). The frame
    /// keeps its shape, so `PosterLoader.side` still decodes enough to fill it whichever way the cover is cropped.
    /// Nil — decode at `pixels`, as before — when the frame already needs that much, or the caller asked for less
    /// than the smallest tier: a full-width backdrop and a Now Playing cover are unchanged, a grid card at
    /// 110x165 pt on a 3x phone decodes 512 instead of 720, and a 44x66 pt row thumbnail 256.
    private func tieredFill(_ size: CGSize) -> Fill? {
        let needed = max(size.width, size.height) * displayScale
        guard let tier = [192, 256, 384, 512, 720, 960].first(where: { needed <= CGFloat($0) }), tier < pixels
        else { return nil }
        let scale = CGFloat(tier) / needed
        let side = { (points: CGFloat) in max(16, Int((points * displayScale * scale / 16).rounded(.up)) * 16) }
        return Fill(width: side(size.width), height: side(size.height))
    }
    #endif

    private var standIn: DrawnCover? { atOnce || failed || url == nil ? drawn : nil }

    private func cover(_ request: Request) -> some View {
        let drawn = shown(request)
        #if os(macOS)
        coverPicture?.picture = drawn?.image
        #endif
        return artwork(drawn)
        .contentShape(.rect)
        .onAppear { if failed { retries += 1 } }
        .onReceive(NotificationCenter.default.publisher(for: MusicNetworkPath.changed).receive(on: DispatchQueue.main)) { _ in
            if dataSaver { networkRound += 1 }
        }
        .onChange(of: failed ? PosterRetry.shared.round : 0) { before, _ in
            // From 0 it only just failed.
            if failed, before > 0 { retries += 1 }
        }
        .task(id: Attempt(request: request, retries: retries)) {
            // Only real changes: each write here evaluates the cover again, and a rail's cards all appear at once.
            if bitmap != nil { bitmap = nil }
            if failed { failed = false }
            guard let resource else { return }
            #if !os(macOS)
            // The frame isn't measured yet: decoding now would decode at `pixels` and again at the tier a moment
            // later. Layout tells the size at once and cancels this task for the tiered one; the wait is only a
            // guard for a cover that is never laid out at a size, which then loads as it always did.
            if !request.measured {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { return }
            }
            #endif
            // The loader already holds it, and `shown` usually drew it in the first frame: nothing to load or to set,
            // only a reference to keep, as the loader may let it go.
            if let cached = PosterLoader.shared.cached(resource, pixels: pixels, shape: shape, frame: request.fill?.size, trim: request.trim) {
                kept.keep(cached, for: request)
                // Drawn as the placeholder, and the cover came in since: a card scrolled off while its cover loaded
                // (this task was cancelled, the loader's wasn't) comes back without being drawn again, so without
                // this it kept the placeholder until it was scrolled far enough away to be made anew.
                // The same for one that came in after another size of it was drawn.
                if drawn !== cached { bitmap = cached }
                if let aspect, aspect.wrappedValue != cached.aspect { aspect.wrappedValue = cached.aspect }
                return
            }
            // A window being resized, a phone turned, a split view dragged: the cover for the frame's last size
            // stays up, and the new size is decoded once the frame stops changing (each new size cancels this
            // task), not for every step of the drag.
            if kept.resized(for: request) != nil {
                try? await Task.sleep(for: .milliseconds(250))
                if Task.isCancelled { return }
            }
            // A cover that failed once usually loads on a second try: the CDN hiccuped, or the card came on
            // screen before its source was ready. Ask again after a moment, once, instead of leaving the
            // placeholder until the viewer scrolls away and back (#1432).
            for attempt in 0...1 {
                if attempt > 0 {
                    try? await Task.sleep(for: .seconds(2))
                    if Task.isCancelled { return }
                }
                guard let image = try? await PosterLoader.shared.load(resource, pixels: pixels, shape: shape, frame: request.fill?.size, trim: request.trim),
                      !Task.isCancelled else { continue }
                bitmap = image
                kept.keep(image, for: request)
                aspect?.wrappedValue = image.aspect
                return
            }
            if Task.isCancelled { return }
            failed = true
            // Both tries failed: let a card with a fallback picture show it (#5042).
            onFailure?()
        }
    }

    /// A cover much narrower than the frame (`shape`, width over height) drawn whole in the middle of a frame-shaped
    /// image, over a blurred and dimmed fill of itself. Nil when the cover is near enough the shape to be cropped.
    /// A cover much wider than the frame (a wide logo on a square canvas, an IPTV channel lockup at ~1.0 in a 2:3
    /// poster frame, #4150) is treated the same way, so its sides survive instead of being cropped to a middle strip.
    nonisolated static func whole(_ image: CGImage, shape: CGFloat) -> CGImage? {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        guard width > 0, height > 0, shape > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        if width / height < shape * 0.8 {
            // The fill: the cover's middle band at the frame's shape, blurred as Discover's backdrops are (no Core Image).
            let band = CGRect(x: 0, y: ((height - width / shape) / 2).rounded(), width: width, height: (width / shape).rounded())
            guard let middle = image.cropping(to: band), let blur = DiscoverPainter.blurred(middle, sigma: 0.06, space: space) else { return nil }
            let outWidth = Int((height * shape).rounded()), outHeight = Int(height)
            guard let output = CGContext(data: nil, width: outWidth, height: outHeight, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            output.interpolationQuality = .high
            let frame = CGRect(x: 0, y: 0, width: outWidth, height: outHeight)
            output.draw(blur, in: frame)
            output.setFillColor(CGColor(gray: 0, alpha: 0.3))
            output.fill(frame)
            output.draw(image, in: CGRect(x: (CGFloat(outWidth) - width) / 2, y: 0, width: width, height: height))
            return output.makeImage()
        }
        // The wide mirror: the fill is the cover's middle band at the frame's shape, blurred the same way, and the
        // whole cover sits centred over it. The 1.25 threshold mirrors the narrow side's 0.8 (1 / 0.8).
        guard width / height > shape * 1.25 else { return nil }
        let band = CGRect(x: ((width - height * shape) / 2).rounded(), y: 0, width: (height * shape).rounded(), height: height)
        guard let middle = image.cropping(to: band), let blur = DiscoverPainter.blurred(middle, sigma: 0.06, space: space) else { return nil }
        let outWidth = Int(width), outHeight = Int((width / shape).rounded())
        guard let output = CGContext(data: nil, width: outWidth, height: outHeight, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        output.interpolationQuality = .high
        let frame = CGRect(x: 0, y: 0, width: outWidth, height: outHeight)
        output.draw(blur, in: frame)
        output.setFillColor(CGColor(gray: 0, alpha: 0.3))
        output.fill(frame)
        output.draw(image, in: CGRect(x: 0, y: (CGFloat(outHeight) - height) / 2, width: width, height: height))
        return output.makeImage()
    }

    #if os(tvOS)
    /// One image, cropped to the frame and never clipped: a borderless button lifts the first image in its label and
    /// draws the glass rim around it, which a clip would cut off, as on Discover's covers.
    private func artwork(_ bitmap: PosterBitmap?) -> some View {
        TVCoverImage(image: bitmap?.image ?? standIn.flatMap { DrawnCover.picture(title: $0.title, author: $0.author, wordless: $0.wordless) }, symbol: symbol)
    }

    static let placeholder: CGImage = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { context in
        UIColor(white: 0.2, alpha: 1).setFill(); context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
    }.cgImage!

    /// The middle of the image at the frame's shape, as a fill would show it.
    static func cover(_ image: CGImage?, _ size: CGSize) -> CGImage {
        guard let image else { return placeholder }
        guard size.width > 0, size.height > 0 else { return image }
        let width = CGFloat(image.width), height = CGFloat(image.height), shape = size.width / size.height
        let rect = width / height > shape
            ? CGRect(x: (width - height * shape) / 2, y: 0, width: height * shape, height: height)
            : CGRect(x: 0, y: (height - width / shape) / 2, width: width, height: width / shape)
        return image.cropping(to: rect.integral) ?? image
    }
    #else
    private func artwork(_ bitmap: PosterBitmap?) -> some View {
        ZStack {
            if bitmap == nil, let standIn { standIn } else {
                Color(white: 0.20)
                if let symbol { Image(systemName: symbol).font(.title2).foregroundStyle(.white.opacity(0.55)) }
            }
            if let bitmap { Color.clear.overlay { Image(decorative: bitmap.image, scale: 1).resizable().scaledToFill() } }
        }
        // A filled cover is wider than its frame; clip its drawing and its hit area, or the overflow
        // lies over the neighbouring cards and takes their clicks.
        .clipped()
    }
    #endif
}

#if os(tvOS)
/// A cover as the card button lifts it on Apple TV: one image cropped to the frame, with its `coverOverlay`s (badges)
/// painted in, so they grow and tilt with it. `PosterImage` draws with it, and so do covers loaded another way.
struct TVCoverImage: View {
    let image: CGImage?
    /// Shown while there is no image.
    var symbol: String? = nil
    @Environment(\.coverOverlays) private var overlays
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.tileCoverSize) private var tileSize
    /// The size it was laid out at, told once the layout is done. A GeometryReader drew the picture, and painted its
    /// overlays, inside the layout: in a grid of episodes turning from chips into pictures that asked for the grid's own
    /// layout again, and SwiftUI stopped the app (#10460; the player's row before it, #9456).
    @State private var measured: CGSize?
    var body: some View {
        // The room is an empty view's, all of what is offered, and the picture only lies over it. In a frame of its own the
        // picture was asked for its size and alignment while a lazy grid was still measuring its rows; the card button
        // was changing what it draws around the picture then, and SwiftUI stopped the app (#10913, builds 108 and 109).
        Color.clear
            .onGeometryChange(for: CGSize.self) { $0.size } action: { if measured != $0 { measured = $0 } }
            .overlay { artwork(tileSize ?? measured ?? .zero) }
    }

    private func artwork(_ size: CGSize) -> some View {
        Image(decorative: baked(PosterImage.cover(image, size), size), scale: 1).resizable()
            .overlay { if image == nil, let symbol { Image(systemName: symbol).font(.title2).foregroundStyle(.white.opacity(0.55)) } }
            .preference(key: CardCoverHeightKey.self, value: size.height)
    }

    /// The cover with its `coverOverlay`s painted in, so the lift moves, grows and tilts them with the artwork.
    private func baked(_ cover: CGImage, _ size: CGSize) -> CGImage {
        guard !overlays.isEmpty, size.width > 0, size.height > 0 else { return cover }
        let renderer = ImageRenderer(content: ZStack {
            Image(decorative: cover, scale: 1).resizable()
            CoverOverlayLayers(overlays: overlays)
        }
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, colorScheme).environment(\.locale, locale)
        .environment(\.layoutDirection, layoutDirection).environment(\.dynamicTypeSize, dynamicTypeSize)
        .environment(\.bakingCover, true))
        renderer.scale = displayScale
        return renderer.cgImage ?? cover
    }
}
#endif

/// A small logo or icon (a channel's, a studio's, a source's), fitted whole in its frame over the
/// caller's stand-in. `AsyncImage` decoded these at full size with no cache of its own — a list of
/// channels re-downloaded and re-decoded every logo on each appearance — where `PosterImage` fills
/// and crops over a grey plate, which a transparent logo can't use. This shares `PosterLoader`'s
/// memory and disk caches at a small pixel cap instead. An SVG, which ImageIO won't decode, falls
/// back to `AsyncImage` (by extension, or when the decode fails for one served without it).
struct LogoImage<Placeholder: View>: View {
    let url: URL?
    /// The longest side to decode, about three times the drawn size.
    var pixels = 256
    /// Draw the alpha only, tinted by the foreground style, as `AsyncImage`'s template rendering did.
    var template = false
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var loaded: (url: URL, image: CGImage)?
    @State private var failed = false

    private var isSVG: Bool { url?.pathExtension.lowercased() == "svg" }

    var body: some View {
        Group {
            if isSVG || failed {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.renderingMode(template ? .template : .original).resizable().scaledToFit()
                    } else { placeholder() }
                }
            } else if let loaded, loaded.url == url {
                Image(decorative: loaded.image, scale: 1).renderingMode(template ? .template : .original)
                    .resizable().scaledToFit()
            } else { placeholder() }
        }
        .task(id: "\(url?.absoluteString ?? "")|\(pixels)") {
            guard let url, !isSVG else { return }
            failed = false
            let resource = PosterResource(url: url)
            if let cached = PosterLoader.shared.cached(resource, pixels: pixels) {
                loaded = (url, cached.image); return
            }
            do {
                let bitmap = try await PosterLoader.shared.load(resource, pixels: pixels)
                guard !Task.isCancelled else { return }
                loaded = (url, bitmap.image)
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

/// How many lines a poster's title takes. iOS 17's lazy grid guesses the height of rows that are off screen, and with rows of
/// one and of two lines it corrected the guess each time the page was scrolled up: the page was pushed back down and never
/// reached its top (#11584, #10443). There the titles of a grid that levels them (`even`) all take two lines' room.
private struct PosterTitleLines: ViewModifier {
    let limit: Int?
    let even: Bool
    func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, tvOS 18, *) {
            content.lineLimit(limit)
        } else if even, let limit {
            content.lineLimit(limit, reservesSpace: true)
        } else {
            content.lineLimit(limit)
        }
    }
}

struct PosterCard: View {
    let name: String
    let poster: URL?
    let headers: [String: String]
    let remarks: String
    /// Shown while there is no cover.
    var symbol = "film"
    /// A drive file's media badges (4K, Dolby Vision): its caption is the title its name gives, without them.
    var badges: [MediaBadge] = []
    /// The cover's shape, width over height: a poster unless the list's covers are another shape (#3622).
    var shape: Double = CoverShape.poster
    /// Told the loaded cover's own shape, for a list that works out its covers' shape from them.
    var measured: ((Double) -> Void)? = nil
    /// On Apple TV, a title longer than its two lines moves up through them while the card has focus, so the whole of
    /// it can be read (#6807). Only Global Search asks for it; everywhere else the card is as it was.
    var scrollsLongTitle = false
    /// A small heart on the cover says the title is a favorite already (#10487). It is a mark, not a button.
    var favorite = false
    /// A local video frame, used only when the actual poster is absent.
    var localThumbnail: CGImage? = nil
    init(name: String, poster: URL?, headers: [String: String] = [:], remarks: String = "", symbol: String = "film",
         badges: [MediaBadge] = [], shape: Double = CoverShape.poster, scrollsLongTitle: Bool = false,
         measured: ((Double) -> Void)? = nil, localThumbnail: CGImage? = nil) {
        self.localThumbnail = localThumbnail
        self.name = name; self.poster = poster; self.headers = headers; self.remarks = remarks; self.symbol = symbol
        self.badges = badges; self.shape = shape; self.scrollsLongTitle = scrollsLongTitle; self.measured = measured
    }
    init(video: Video, shape: Double = CoverShape.poster, measured: ((Double) -> Void)? = nil) {
        name = video.displayName; poster = video.poster; headers = video.posterHeaders; remarks = video.displayRemarks
        self.shape = shape; self.measured = measured
    }
    init(recommendation: Recommendation, shape: Double = CoverShape.poster, measured: ((Double) -> Void)? = nil) {
        name = ContentText.display(recommendation.name); poster = recommendation.poster?.url
        headers = recommendation.poster?.headers ?? [:]; remarks = ContentText.display(recommendation.remarks)
        self.shape = shape; self.measured = measured
    }
    /// The title heights of the grid's rows, when the grid levels them (`levelsPosterTitles`), and this card's row.
    @Environment(\.posterTitleRows) private var titleRows
    @Environment(\.fullPosterTitles) private var fullTitles
    @StoredSetting(CoverShapePreference.key) private var coverShapeChoice = CoverShapePreference.automatic
    @State private var titleRow: Int?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Color.clear.aspectRatio(shape, contentMode: .fit)
                .overlay {
                    if poster == nil, let localThumbnail {
                        // Preserve the whole wide frame instead of cropping most of it into a portrait poster.
                        GeometryReader { proxy in
                            ZStack {
                                Image(decorative: localThumbnail, scale: 1).resizable().scaledToFill()
                                    .frame(width: proxy.size.width, height: proxy.size.height)
                                    .blur(radius: 16).brightness(-0.25).clipped()
                                Image(decorative: localThumbnail, scale: 1).resizable().scaledToFit()
                                    .frame(width: proxy.size.width, height: proxy.size.height)
                            }
                            .clipped()
                        }
                    } else {
                        PosterImage(url: poster, headers: headers, symbol: symbol, aspect: measuredAspect,
                                    shape: coverShapeChoice.letterboxShape(for: shape).map { CGFloat($0) })
                    }
                }
                .posterClip(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .coverOverlay(alignment: .bottomLeading) {
                    if !remarks.isEmpty {
                        // Two lines, not one: the badge usually holds a rating, but some sources put
                        // a longer field here, and one line cut it off with no way to read it (#3384).
                        Text(remarks).font(.caption2.weight(.semibold)).lineLimit(2)
                            .foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 3)
                            .glassSurface(.regular.tint(.black.opacity(0.45)), in: Capsule()).padding(8)
                    }
                }
                // Two at most, the resolution and the range, as posters' quality corners do (Kometa, Emby's overlays).
                .coverOverlay(alignment: .topLeading) {
                    if !badges.isEmpty { MediaBadgeRow(badges: badges, size: MediaBadgeMetrics.poster, onPicture: true, limit: 2).padding(8) }
                }
                .coverOverlay(alignment: .topTrailing) {
                    if favorite {
                        Image(systemName: "heart.fill").font(.footnote.weight(.semibold)).foregroundStyle(Brand.rose)
                            .artworkBadge().padding(6)
                            .accessibilityLabel(L10n.text("Favorite"))
                    }
                }
                .zoomCover(cornerRadius: 10)
            // Up to two lines: a long title wraps instead of being cut on one line (#4233), and a row whose titles all
            // fit one line takes one line, with nothing held open under it. In a grid that levels its titles, every
            // card of a row takes the height of the row's tallest title, so what is under the titles stays level. A
            // title too long for two lines is still cut in the middle, not at the tail: the season number usually sits
            // at the end of the title (#3244). Leading, because a button centres its label's wrapped lines.
            Text(name).font(Self.titleFont).foregroundStyle(.primary)
                .modifier(PosterTitleLines(limit: PosterTitlePreference.lineLimit(fullTitles: fullTitles), even: titleRows != nil))
                .fixedSize(horizontal: false, vertical: fullTitles)
                .truncationMode(.middle).multilineTextAlignment(.leading)
                #if os(tvOS)
                .modifier(FocusedTitleScroll(name: name, font: Self.titleFont, enabled: scrollsLongTitle))
                #endif
                .cardCaption()
                .background {
                    if titleRows != nil {
                        GeometryReader { proxy in
                            // No row while the place is not a number: iOS 17 gives one that is not finite before the
                            // grid is laid out, and `Int` of that stops the app (#5622, #5635).
                            if let row = Int(exactly: proxy.frame(in: .named(PosterTitleRows.space)).minY.rounded()) {
                                Color.clear.preference(key: PosterTitleRows.self, value: [row: proxy.size.height])
                                    .onAppear { titleRow = row }
                                    .onChange(of: row) { _, row in titleRow = row }
                            }
                        }
                    }
                }
                .frame(minHeight: titleRow.flatMap { titleRows?[$0] }, alignment: .top)
        }
    }
    private static let titleFont = Font.subheadline.weight(.semibold)
    private var measuredAspect: Binding<CGFloat?>? {
        measured.map { tell in Binding(get: { nil }, set: { if let aspect = $0 { tell(Double(aspect)) } }) }
    }
}

#if os(tvOS)
/// A poster title too long for its two lines, while its card has focus on Apple TV (#6807): the whole title, wrapped at
/// the card's width, takes the two lines' place and moves up through them, holds at its end and goes back, for as long
/// as the card keeps focus. The card's own focus look (the cover's lift, the captions moving down with it) is the
/// system's as before; the title moves inside the same two lines, so the grid's rows and the levelled titles under the
/// covers don't change height and the remote's focus doesn't jump. The two-line title stays in the layout, hidden, so
/// the row is measured as before. With Reduce Motion the title stays still, cut in the middle as before.
private struct FocusedTitleScroll: ViewModifier {
    let name: String
    let font: Font
    let enabled: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: CGFloat = 0
    @State private var whole: CGFloat = 0
    @State private var offset: CGFloat = 0
    /// Built only for the card in focus, so a page of results lays out no second title per card.
    private var active: Bool { enabled && focused && !reduceMotion }
    private var scroll: TitleScroll? { active ? TitleScroll(titleHeight: Double(whole), shownHeight: Double(shown)) : nil }
    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content
                .opacity(scroll == nil ? 1 : 0)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0 }
                .overlay {
                    if active {
                        // Takes the two lines' size; the whole title inside is as tall as it wraps, and is clipped to them.
                        Color.clear.overlay(alignment: .topLeading) {
                            Text(name).font(font).foregroundStyle(.primary).multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { whole = $0 }
                                .offset(y: offset)
                        }
                        .clipped()
                        .opacity(scroll == nil ? 0 : 1)
                        // The hidden two-line title already tells VoiceOver the whole name.
                        .accessibilityHidden(true)
                    }
                }
                .task(id: scroll) { await run(scroll) }
                // A short fade between the cut title and the whole one, not a jump.
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: scroll == nil)
        } else {
            content
        }
    }
    /// Rounds of: the start held, the move up, the end held, the way back. Losing focus cancels it and puts the title
    /// back at its start at once.
    @MainActor private func run(_ scroll: TitleScroll?) async {
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { offset = 0 }
        guard let scroll else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(TitleScroll.leadIn))
            if Task.isCancelled { break }
            withAnimation(.linear(duration: scroll.duration)) { offset = -scroll.distance }
            try? await Task.sleep(for: .seconds(scroll.duration + TitleScroll.hold))
            if Task.isCancelled { break }
            withAnimation(.easeInOut(duration: TitleScroll.back)) { offset = 0 }
            try? await Task.sleep(for: .seconds(TitleScroll.back))
        }
    }
}
#endif

extension View {
    /// Text selection where the platform supports it (not tvOS).
    @ViewBuilder func selectable() -> some View {
        #if os(tvOS)
        self
        #else
        textSelection(.enabled)
        #endif
    }
}

// MARK: Skeleton loading

struct Shimmer: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.overlay {
            // The band runs in Core Animation: a loading page has dozens of placeholders, and as SwiftUI timelines each
            // laid itself out again on every frame. It is sized in the placeholder's own layout pass, so it always spans
            // the whole card, and every placeholder sweeps in step.
            if !reduceMotion { ShimmerBand().allowsHitTesting(false) }
        }
    }
}

struct SkeletonBlock: View {
    var cornerRadius: CGFloat = 12
    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.primary.opacity(0.09))
            .modifier(Shimmer())
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

struct PosterSkeletonGrid: View {
    var count = 12
    /// Standing in for 16:9 tiles (`BilibiliVideoTile`) rather than posters.
    var landscape = false
    var size = CatalogPosterSize.medium
    var body: some View {
        LazyVGrid(columns: landscape ? BilibiliVideoTile.columns : Layout.coverColumns(CoverShape.poster, size: size), spacing: Layout.gridRowSpacing) {
            ForEach(0..<count, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 10) {
                    Color.clear.aspectRatio(landscape ? 16.0 / 9.0 : 2.0 / 3.0, contentMode: .fit)
                        .overlay { SkeletonBlock(cornerRadius: landscape ? 12 : 20) }
                    SkeletonBlock(cornerRadius: 6).frame(height: 14)
                    SkeletonBlock(cornerRadius: 6).frame(width: 70, height: 12)
                }
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(L10n.text("Loading…"))
    }
}

struct ChannelSkeletonGrid: View {
    var count = 12
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.cardMin), spacing: 12)], spacing: 12) {
            ForEach(0..<count, id: \.self) { _ in
                HStack(spacing: 14) {
                    SkeletonBlock(cornerRadius: 14).frame(width: 50, height: 50)
                    VStack(alignment: .leading, spacing: 8) {
                        SkeletonBlock(cornerRadius: 6).frame(maxWidth: 170).frame(height: 14)
                        SkeletonBlock(cornerRadius: 6).frame(width: 90, height: 10)
                    }
                    Spacer(minLength: 0)
                }
                .padding(12).contentPanel()
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(L10n.text("Loading channels…"))
    }
}

struct ChipSkeletonRow: View {
    var body: some View {
        // Scrolls like the real ChipRow it stands in for: the placeholder pills are fixed-width and together wider
        // than a phone, and an HStack that could not shrink stretched the page's column past the screen, so the
        // loading card beside it bled off both edges until the categories arrived (#3931).
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach([64, 88, 72, 100, 76, 84], id: \.self) { width in
                    SkeletonBlock(cornerRadius: 18).frame(width: CGFloat(width), height: 36)
                }
            }
        }
        .padding(.vertical, 4).accessibilityHidden(true)
    }
}

extension View {
    /// While a page is still loading it may have no focusable control. tvOS then sends
    /// the Menu/Back press to the system, which leaves the app instead of going back.
    /// `takeFocus` claims focus for pages with nothing else to focus (a video page's header).
    @ViewBuilder func loadingFocus(takeFocus: Bool = false, onExit: @escaping () -> Void) -> some View {
        #if os(tvOS)
        modifier(LoadingFocus(takeFocus: takeFocus, onExit: onExit))
        #else
        self
        #endif
    }
}

#if os(tvOS)
/// tvOS does not move focus onto a plain focusable view in a newly pushed page, so the view takes
/// it once the push settles. Without focus the Back press never reaches `onExitCommand`.
private struct LoadingFocus: ViewModifier {
    let takeFocus: Bool
    let onExit: () -> Void
    @FocusState private var focused: Bool
    func body(content: Content) -> some View {
        content.focusable().focused($focused).onExitCommand(perform: onExit)
            .task {
                guard takeFocus else { return }
                try? await Task.sleep(for: .milliseconds(300))
                focused = true
            }
    }
}
#endif

struct DetailSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 10) {
                SkeletonBlock(cornerRadius: 6).frame(height: 14)
                SkeletonBlock(cornerRadius: 6).frame(height: 14)
                SkeletonBlock(cornerRadius: 6).frame(maxWidth: 260).frame(height: 14)
            }
            VStack(alignment: .leading, spacing: 12) {
                SkeletonBlock(cornerRadius: 6).frame(width: 110, height: 18)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.episodeMin), spacing: 10)], spacing: 10) {
                    ForEach(0..<10, id: \.self) { _ in SkeletonBlock(cornerRadius: 20).frame(height: 40) }
                }
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(L10n.text("Loading details…"))
    }
}

/// What a loading card shows. `reason` explains a slow load and appears after `LoadingCard.patience`.
struct LoadingProgress {
    var title: String
    var detail: String? = nil
    var fraction: Double? = nil
    var reason: String? = nil
    /// The last steps taken, newest last; the card shows the latest two under the detail.
    var steps: [String] = []
}

extension LoadingProgress {
    /// A source request: the plugin's live stage and the server it waits on, or the site's server.
    static func source(_ site: Site, origin: URL, title: String) -> LoadingProgress {
        if site.runtime == .jar {
            guard let state = PluginPreparation.snapshot(site: site, origin: origin) else { return LoadingProgress(title: title) }
            return LoadingProgress(title: state.stage == .loading ? title : state.stage.title,
                                   detail: state.detail, fraction: state.fraction, reason: state.reason)
        }
        return server(URL(string: site.api)?.host(), title: title)
    }

    /// A plain request to one server.
    static func server(_ host: String?, title: String) -> LoadingProgress {
        guard let host, !host.isEmpty else { return LoadingProgress(title: title) }
        return LoadingProgress(title: title, detail: L10n.text("Waiting for %@", host),
                               reason: L10n.text("%@ is responding slowly. The server may be busy or far away; you can keep waiting or try another source.", host))
    }
}

/// Time since this view appeared, for inline waits too small for a `LoadingCard`.
struct ElapsedTime: View {
    @State private var started = Date()
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            Text(Duration.seconds(max(0, Int(timeline.date.timeIntervalSince(started)))).formatted(.time(pattern: .minuteSecond)))
                .monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

/// Every wait starts as a spinner; after `quiet` seconds the card takes its place with what it waits on and how
/// long it has run, and past `patience` seconds why it is still loading. A card across the page column, like the
/// rows around it, re-polled twice a second.
struct LoadingCard: View {
    static let quiet: TimeInterval = 1.5
    static let patience: TimeInterval = 10
    /// The width of a compact card, for one over a video or alone in an empty page.
    static let compact: CGFloat = 620
    /// Hides the card for waits shorter than this, such as the brief stall after every seek.
    var appearAfter: TimeInterval = 0
    var maxWidth: CGFloat = .infinity
    /// The player's card: breathing dots (`BreathingDots`) in place of the spinners.
    var breathing = false
    /// The bare spinner before the card. Off where something on the page already spins for the wait (the Mac video
    /// page's Play button), so nothing shows until the card has something to say.
    var spinsFirst = true
    let progress: () -> LoadingProgress
    @State private var started = Date()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
            let elapsed = max(0, timeline.date.timeIntervalSince(started))
            let speaks = elapsed >= appearAfter + Self.quiet
            Group {
                if speaks {
                    card(progress(), elapsed: Int(elapsed)).transition(.opacity)
                } else if spinsFirst, elapsed >= appearAfter {
                    Group { if breathing && !LoadingStyle.isClassic { BreathingDots(size: 24) } else { ProgressView() } }
                        .frame(maxWidth: maxWidth).padding(.vertical, 14).transition(.opacity)
                }
            }
            .animation(.smooth(duration: 0.3), value: speaks)
        }
    }

    private func card(_ state: LoadingProgress, elapsed: Int) -> some View {
        let explains = Double(elapsed) >= Self.patience && state.reason != nil
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                if breathing && !LoadingStyle.isClassic { BreathingDots(size: 18) } else { ProgressView().appControlSize(.small) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.title).font(.callout.weight(.semibold)).lineLimit(1)
                    if let detail = state.detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    ForEach(Array(state.steps.suffix(2).enumerated()), id: \.offset) { _, step in
                        Text(step).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                Spacer(minLength: 16)
                Text(Duration.seconds(elapsed).formatted(.time(pattern: .minuteSecond)))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let fraction = state.fraction {
                ProgressView(value: fraction).progressViewStyle(.linear).tint(Brand.accent)
            }
            if explains, let reason = state.reason {
                // Not `fixedSize`: asked how small it can be, a text fixed that way answers with its height at no width,
                // hundreds of points, and on the Mac the window's content then grew past the window (the sidebar slid
                // up and the card left the bottom) ten seconds into a slow load.
                Text(reason).font(.caption).foregroundStyle(.secondary).lineLimit(4).multilineTextAlignment(.leading)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .frame(maxWidth: maxWidth, alignment: .leading)
        .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
        .animation(.smooth(duration: 0.25), value: state.title)
        .animation(.smooth(duration: 0.25), value: explains)
    }
}

#if os(tvOS)
/// What stands behind a page's title, over the rows scrolled under it: the piece of the page's own backdrop that is
/// there. In one colour it was a flat band across the top of a page in a mixed or holiday theme.
struct TVTitleGround: View {
    var body: some View {
        GeometryReader { proxy in
            let band = proxy.frame(in: .global), screen = UIScreen.main.bounds.size
            Backdrop()
                .frame(width: screen.width, height: screen.height)
                .mask(alignment: .top) { Rectangle().frame(height: max(0, band.maxY)) }
                .offset(x: -band.minX, y: -band.minY)
        }
        .accessibilityHidden(true)
    }
}

/// Apple TV's surfaces, in the colour theme.
enum TVStyle {
    static var background: Color { ColorThemes.shared.current.palette.backdropDark }
    static var surface: Color { ColorThemes.shared.current.palette.tvSurface }
    static var raised: Color { ColorThemes.shared.current.palette.tvRaised }
}
/// Tiles that draw their own surface and light it up on focus (`\.isFocused` reaches the label),
/// so there is no second plate around them: just the lift.
private struct TVTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Tile(configuration: configuration) }
    private struct Tile: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .environment(\.iconActive, focused || configuration.isPressed)
                .scaleEffect(configuration.isPressed ? 0.98 : focused ? 1.05 : 1)
                .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: 24, y: 14)
                .animation(.easeOut(duration: 0.18), value: focused)
        }
    }
}
/// The whole label lifts under focus with a light glass rim. `plate` lays Liquid Glass under rows that have no surface
/// of their own; it bleeds into the gutter so the layout size stays the same.
private struct TVPanelStyle: ButtonStyle {
    let cornerRadius: CGFloat
    var plate = false
    func makeBody(configuration: Configuration) -> some View { Panel(configuration: configuration, style: self) }
    private struct Panel: View {
        let configuration: ButtonStyleConfiguration
        let style: TVPanelStyle
        @Environment(\.isFocused) private var focused
        var body: some View {
            let inset: CGFloat = style.plate ? 12 : 0
            let shape = RoundedRectangle(cornerRadius: style.cornerRadius + inset, style: .continuous)
            configuration.label
                .padding(inset)
                .background {
                    if style.plate { Color.clear.glassSurface(focused ? .regular.tint(.white.opacity(0.18)).interactive() : .identity, in: shape) }
                }
                .overlay {
                    shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.85), .white.opacity(0.18), .white.opacity(0.45)],
                                                      startPoint: .top, endPoint: .bottom), lineWidth: 2)
                        .opacity(focused ? 1 : 0)
                }
                .padding(-inset)
                .scaleEffect(configuration.isPressed ? 0.98 : focused ? (style.plate ? 1.03 : 1.06) : 1)
                .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 24, y: 14)
                .animation(.easeOut(duration: 0.18), value: focused)
        }
    }
}
#endif

extension View {
    /// A round icon button in the player's top bar. `reach`: on iPhone and iPad, points around the circle that take
    /// its taps too, with the layout unchanged.
    @ViewBuilder func chromeButton(reach: CGFloat = 0) -> some View {
        #if os(iOS)
        buttonStyle(ChromeButtonStyle(reach: reach))
        #elseif os(macOS)
        modifier(MacChromeButton())
        #else
        controlButton().buttonBorderShape(.circle).appControlSize(.large)
        #endif
    }

    /// Solid, high-contrast controls. Glass styles take their fill from the tint, which made
    /// prominent labels vanish against a white fill.
    @ViewBuilder func controlButton(prominent: Bool = false) -> some View {
        #if os(tvOS)
        // On tvOS the only highlight is focus: a coloured primary button beside a white focused one
        // left people unsure which was focused, so every control is the same glass until focused.
        buttonStyle(TVControlStyle())
        #else
        buttonStyle(ContentControlStyle(prominent: prominent))
        #endif
    }
    @ViewBuilder func controlBackdrop() -> some View {
        #if os(tvOS)
        background(Color.clear.glassSurface(.regular, in: .rect))
        #else
        background(.bar)
        #endif
    }
}
#if os(tvOS)
/// Every control on Apple TV is Liquid Glass, as the chips are: clear at rest, white on focus. Solid plates beside
/// glass chips read as two kinds of button, and the white of focus is the only highlight.
private struct TVControlStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { TVChipStyle(selected: false).makeBody(configuration: configuration) }
}
#endif

#if os(tvOS)
/// A list row on tvOS: the focused row floats on a Liquid Glass capsule, never a square plate, padded so
/// its leading content never meets the edge. It grows from the leading edge so rows stay in line;
/// scroll views holding these rows pad their content (`glassRowInsets`) so the lift isn't clipped.
struct GlassRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Plate(configuration: configuration) }
    private struct Plate: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .padding(.horizontal, 28).padding(.vertical, 12)
                .glassSurface(focused ? .regular.tint(.white.opacity(0.22)).interactive() : .identity, in: Capsule())
                .opacity(enabled ? 1 : 0.5)
                .scaleEffect(configuration.isPressed ? 0.99 : focused ? 1.02 : 1, anchor: .leading)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}
#endif

extension View {
    /// List-row buttons: the Liquid Glass row on tvOS, plain elsewhere.
    @ViewBuilder func glassRow() -> some View {
        #if os(tvOS)
        buttonStyle(GlassRowStyle())
        #else
        buttonStyle(.plain)
        #endif
    }
    /// Room around rows using `glassRow()` inside a scroll view, for the focused row's lift.
    @ViewBuilder func glassRowInsets() -> some View {
        #if os(tvOS)
        padding(.horizontal, 40).padding(.vertical, 24)
        #else
        self
        #endif
    }
}

extension View {
    @ViewBuilder func tvDefaultControls() -> some View {
        #if os(tvOS)
        buttonStyle(TVControlStyle())
        #else
        self
        #endif
    }
}

#if !os(tvOS)
#if os(iOS)
/// 44-point glass circles: `ContentControlStyle` ignores the border shape, so its "circles" were
/// capsules too wide for a phone's player bar.
private struct ChromeButtonStyle: ButtonStyle {
    var reach: CGFloat = 0
    @Environment(\.isEnabled) private var enabled
    @Environment(\.chromeGrouped) private var grouped
    @Environment(\.classicPlayerControls) private var classic
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline).foregroundStyle(.white)
            .frame(width: 44, height: 44)
            // In a button group the group's capsule is the glass; a pressed button lights up inside it.
            .background { if grouped || classic { Circle().fill(.white.opacity(configuration.isPressed ? 0.2 : 0)) } }
            .playerSurface(grouped ? .identity : .regular.interactive(), in: Circle())
            .padding(reach)
            .contentShape(reach > 0 ? AnyShape(Rectangle()) : AnyShape(Circle()))
            .padding(-reach)
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.38)
    }
}
#endif

extension View {
    /// `glass` where the system draws Liquid Glass; otherwise, or when `glass` is nil, the flat `fill`. iPhones before
    /// iOS 26 keep the fill they had, with no material blur added.
    @ViewBuilder func glassOrFill(_ glass: GlassStyle?, _ fill: some ShapeStyle, in shape: some Shape) -> some View {
        if #available(macOS 26, iOS 26, *), LiquidGlassSupport.current, let glass {
            glassEffect(glass.glass, in: shape)
        } else {
            background(fill, in: shape)
        }
    }
}

private struct ContentControlStyle: ButtonStyle {
    var prominent: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var size
    @Environment(\.glassControls) private var glass
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(size == .large ? .body.weight(.semibold) : .subheadline.weight(.semibold))
            .foregroundStyle(prominent ? Brand.onAccent : Color.primary)
            .padding(.horizontal, size == .large ? 20 : 14)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            // Secondary fill is relative to the page so it stays visible on light and dark canvases.
            .glassOrFill(glass ? (prominent ? GlassStyle.regular.tint(Brand.accent).interactive() : .regular.interactive()) : nil,
                         prominent ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(Color.primary.opacity(0.08)), in: Capsule())
            .contentShape(Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.38)
    }
}
#endif

extension Color {
    /// A colour that follows the current light/dark appearance.
    init(light: Color, dark: Color) {
        #if os(macOS)
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(dark) : NSColor(light)
        })
        #else
        self.init(uiColor: UIColor { traits in traits.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) })
        #endif
    }
}

extension View {
    /// A page's search field: the system's (`searchable`) on every platform, in the window's toolbar on the Mac.
    /// A field of our own in a `ToolbarItem` hung the Mac: SwiftUI 26 hosts a toolbar item's content in
    /// `AppKitToolbarItem`, and its `updateGlassBehavior` re-enters `NSRunLoop.addObserver` whenever that item — the
    /// one holding the keyboard — is torn down. A Chinese IME is deactivated on the way out
    /// (`IMKInputSession deactivate`), which waits for its reply inside a nested RunLoop; that RunLoop then runs the
    /// observer just added, which calls back in, and the main thread spins there for good. It took one pinyin word and
    /// then Back to wedge the window (#3921, #3927). The system's field is an `NSSearchToolbarItem` AppKit builds and
    /// tears down itself, so none of that code is on the way.
    @ViewBuilder func pageSearchable(text: Binding<String>, isPresented: Binding<Bool>? = nil, placement: SearchFieldPlacement = .automatic,
                                     prompt: String) -> some View {
        #if os(tvOS)
        // tvOS has no `isPresented` form.
        textSearchable(text, placement: placement, prompt: prompt)
        #else
        if let isPresented {
            searchable(text: text, isPresented: isPresented, placement: placement, prompt: Text(prompt))
                .searchFieldWidth()
        } else {
            searchable(text: text, placement: placement, prompt: Text(prompt))
                .searchFieldWidth()
        }
        #endif
    }

    #if os(macOS)
    /// Keeps the window's search field the size of the one we used to draw (`PageSearchField` was 220 × 28), instead of
    /// the width macOS 26 gives it on its own. There the field takes every point the toolbar has left over: a 900 pt
    /// window left it 325 pt wide, which reads as a second title bar rather than a search box. `NSSearchToolbarItem`
    /// says the field's width constraint "could be updated after assigned", so it is a constraint of ours, not a hack
    /// on the glass platter. Height stays as AppKit draws it: the platter is the toolbar's own control height, and
    /// pinning it makes the glass capsule clip the field.
    func searchFieldWidth(_ width: CGFloat = 200) -> some View {
        background(SearchFieldWidthAnchor(width: width))
            .background {
                // ⌘F went to the field this replaced; the system's search field has no shortcut of its own.
                Button("") { SearchFieldWidthAnchor.focusField() }
                    .keyboardShortcut("f", modifiers: .command)
                    .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
            }
    }
    #else
    func searchFieldWidth(_ width: CGFloat = 200) -> some View { self }
    #endif

    #if os(macOS)
    /// A section page showing its search results in place (Live TV, Music, Global Search): there is no page under them for
    /// the window's back button, and only the field's × led back to where the search started (#3690). While `active`, a
    /// Back button in the toolbar's leading place runs `back`, which clears the search.
    func searchBackButton(_ active: Bool, back: @escaping () -> Void) -> some View {
        toolbar {
            if active {
                ToolbarItem(placement: .navigation) {
                    Button(action: back) { Label(L10n.text("Back"), systemImage: "chevron.left") }
                        .help(L10n.text("Back"))
                        .accessibilityIdentifier("search.clear.back")
                }
            }
        }
    }
    #endif

    /// Return in the page's search field: Return or the keyboard's Search key.
    func onSearchSubmit(_ action: @escaping () -> Void) -> some View {
        onSubmit(of: .search, action)
    }
}

#if os(macOS)
/// The constraint `searchFieldWidth` puts on the window's search field, and when to put it there.
private struct SearchFieldWidthAnchor: NSViewRepresentable {
    let width: CGFloat

    func makeNSView(context: Context) -> Anchor { Anchor(width: width) }
    func updateNSView(_ view: Anchor, context: Context) { view.width = width; view.syncSoon() }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.stop() }

    /// Focuses the window's search field, as ⌘F did for the field `searchFieldWidth` replaced.
    static func focusField() {
        guard let window = NSApp.keyWindow,
              let item = window.toolbar?.items.compactMap({ $0 as? NSSearchToolbarItem }).first else { return }
        window.makeFirstResponder(item.searchField)
    }

    final class Anchor: NSView {
        static let constraintID = "yingxia.searchFieldWidth"
        var width: CGFloat
        private var retries: [DispatchWorkItem] = []
        private weak var trackedWindow: NSWindow?

        init(width: CGFloat) {
            self.width = width
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("not from a nib") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            trackedWindow = window
            syncSoon()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { stop() }
            super.viewWillMove(toWindow: newWindow)
        }

        func stop() {
            cancelRetries()
            trackedWindow = nil
        }

        /// The toolbar's search item is made some time after the page's view joins the window, and again whenever a page
        /// replaces this one, so look now and a few run loops later.
        func syncSoon() {
            cancelRetries()
            sync()
            for delay in [0.05, 0.2, 0.6] {
                let work = DispatchWorkItem { [weak self] in self?.sync() }
                retries.append(work)
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
        }

        func sync() {
            guard let window = trackedWindow ?? self.window, let items = window.toolbar?.items else { return }
            for item in items {
                guard let search = item as? NSSearchToolbarItem else { continue }
                if search.preferredWidthForSearchField != width { search.preferredWidthForSearchField = width }
                let field = search.searchField
                if let existing = field.constraints.first(where: { $0.identifier == Self.constraintID }) {
                    if existing.constant != width { existing.constant = width }
                } else {
                    let constraint = field.widthAnchor.constraint(equalToConstant: width)
                    constraint.identifier = Self.constraintID
                    // Under SwiftUI's own constraints: the field still takes the width when its item is focused.
                    constraint.priority = .init(999)
                    constraint.isActive = true
                }
            }
        }

        private func cancelRetries() {
            retries.forEach { $0.cancel() }
            retries = []
        }
    }
}
#endif

#if !os(tvOS)
extension ToolbarContent {
    /// A toolbar item without OS 26's shared glass capsule, e.g. a title among buttons. Before OS 26 items have none.
    @ToolbarContentBuilder func withoutGlassCapsule() -> some ToolbarContent {
        if #available(macOS 26, iOS 26, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}
#endif
