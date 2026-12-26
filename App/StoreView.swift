import SwiftUI
import TVCore
#if os(iOS)
import UIKit
#elseif os(macOS)
import WebKit
#elseif os(tvOS)
import AVFoundation
#endif

// MARK: The store
// Pro, the T-shirt, and both together, hanging on a line. On iPhone and iPad it is a 3D stage (website/src/store, drawn
// by ThreeRT; on the Mac a web view draws the same stage): the cloth can be pulled, turned round and looked at up close.
// Apple TV plays a film of that stage, and a build without ThreeRT has pictures of the same things (Scripts/store-stills.mjs). Pro is sold on
// ifdian; the others can't be bought yet, only wished for (StoreWishes).

enum StoreItem: Int, CaseIterable, Identifiable {
    // The order they hang in (KINDS in website/src/store/shop.ts).
    case pro, shirt, bundle
    var id: Int { rawValue }

    var name: String {
        switch self {
        case .pro: "Pro"
        case .shirt: L10n.text("T-Shirt")
        case .bundle: L10n.text("T-Shirt + Pro")
        }
    }
    /// Yuan for who reads Chinese, dollars for everyone else.
    private static var inYuan: Bool { L10n.resolvedLanguage().hasPrefix("zh") }
    /// Shipping is in it, wherever it goes.
    var price: String {
        switch self {
        case .pro: Self.inYuan ? "¥88" : "$13.80"
        case .shirt: Self.inYuan ? "¥58" : "$10"
        case .bundle: Self.inYuan ? "¥108" : "$18"
        }
    }
    var note: String {
        switch self {
        case .pro: L10n.text("Every Pro feature, for life. After paying on ifdian, enter the order number in Settings › Account.")
        case .shirt: L10n.text("On Sale Soon") + " · " + L10n.text("Worldwide shipping included")
        case .bundle: L10n.text("On Sale Soon") + " · " + L10n.text("Save %@, worldwide shipping included", Self.inYuan ? "¥38" : "$5.80")
        }
    }
    /// Where it is sold; nil for what can't be bought yet. The website's own link to Pro (IFDIAN_PRO in
    /// website/src/components/controls.tsx).
    var shop: URL? { self == .pro ? URL(string: "https://ifdian.net/item/77839384ebd111f1b36552540025c377") : nil }
    var picture: String { "store-\(self)" }

    // The room's own colours (ROOMS in website/src/store/shop.ts).
    var ink: Color { self == .shirt ? Color(red: 0.07, green: 0.09, blue: 0.13) : .white }
    var wall: Color {
        switch self {
        case .pro: Color(red: 0.03, green: 0.03, blue: 0.035)
        case .shirt: Color(red: 0.79, green: 0.85, blue: 0.91)
        case .bundle: Color(red: 1, green: 0.29, blue: 0.11)
        }
    }
    var floor: Color {
        switch self {
        case .pro: Color(red: 0.2, green: 0.15, blue: 0.06)
        case .shirt: Color(red: 0.91, green: 0.93, blue: 0.95)
        case .bundle: Color(red: 1, green: 0.48, blue: 0.27)
        }
    }
    var line: Color {
        switch self {
        case .pro: Color(red: 0.85, green: 0.66, blue: 0.31)
        case .shirt: Color(red: 1, green: 0.29, blue: 0.11)
        case .bundle: Color(red: 0.1, green: 0.06, blue: 0.04)
        }
    }
}

struct StoreView: View {
    /// Closes it where it covers the screen; nil on a page with a way back of its own.
    var close: (() -> Void)?
    @State private var item = StoreItem.pro
    @State private var accounts = AccountStore.shared
    @State private var turned = false
    @State private var closer = false
    @State private var ready = false
    @State private var broken = false
    /// The shirt turns round by itself until someone turns it.
    @State private var turnsItself = true
    @State private var turns = 0
    @State private var held = false
    @Environment(\.scenePhase) private var phase
    @AppStorage("storeHintSeen") private var hintSeen = false
    /// What the viewer wants, and what of it the server has.
    @AppStorage("storeWishes") private var wishes = ""
    @AppStorage("storeWishesSent") private var wishesSent = ""
    @Environment(\.accessibilityReduceMotion) private var still
    #if os(macOS)
    /// How far this page sits under the window toolbar, and past the content layout at the foot (#10255).
    @State private var chromeTop: CGFloat = 0
    @State private var chromeBottom: CGFloat = 0
    #endif

    private var in3D: Bool {
        #if os(iOS)
        RecapFilmView.isAvailable && !broken
        #elseif os(macOS)
        StoreStage.page != nil && !broken
        #else
        false
        #endif
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [item.wall, item.floor], startPoint: .top, endPoint: .bottom).ignoresSafeArea(edges: Self.canvasBleeds)
            #if !os(tvOS)
            if in3D {
                StoreStage(item: $item, turned: $turned, closer: $closer, still: still, ready: { ready = true }, failed: { broken = true }, touched: { held = $0; if $0 { hintSeen = true } })
                    .opacity(ready ? 1 : 0).animation(.easeOut(duration: 0.35), value: ready)
                    // On the Mac beside the sidebar and under the bar, so that its middle is the middle of what shows.
                    .ignoresSafeArea(edges: Self.bleeds)
                    .accessibilityElement()
                    .accessibilityLabel(item.name)
                    .accessibilityAddTraits(.isImage)
                    .accessibilityAdjustableAction { go($0 == .increment ? 1 : -1) }
            } else {
                StorePictures(item: item)
            }
            #else
            if let film = FilmedStage.film, !broken {
                FilmedStage(film: film, item: item, turned: turned, still: still, ready: { ready = true }, failed: { broken = true })
                    .opacity(ready ? 1 : 0).animation(.easeOut(duration: 0.35), value: ready)
                    .ignoresSafeArea().accessibilityHidden(true)
            } else {
                StorePictures(item: item)
            }
            #endif
            words
        }
        .animation(still ? nil : .easeInOut(duration: 0.45), value: item)
        .environment(\.colorScheme, item == .shirt ? .light : .dark)
        // Anything that happens starts the wait again; held or seen up close, it stays as it is.
        .task(id: Pose(item: item, turned: turned, waits: waits)) {
            guard waits else { return }
            guard (try? await Task.sleep(for: .seconds(5))) != nil else { return }
            turned.toggle()
        }
        .task(id: wishes) { await sendWishes() }
        #if DEBUG
        // QA: `-qaStoreItem <n>` starts at that one, `-qaStoreWish 1` wishes for it, `-qaStoreTour 1` goes to the last and back.
        .task {
            if let start = UserDefaults.standard.string(forKey: "qaStoreItem").flatMap(Int.init).flatMap(StoreItem.init(rawValue:)) { item = start }
            if UserDefaults.standard.bool(forKey: "qaStoreTour") { for by in [1, 1, -1, -1] where (try? await Task.sleep(for: .seconds(by == -1 ? 4 : 8))) != nil { go(by) } }
            guard UserDefaults.standard.bool(forKey: "qaStoreWish"), (try? await Task.sleep(for: .seconds(3))) != nil, !wanted else { return }
            wish()
        }
        #endif
        #if os(iOS)
        .sensoryFeedback(.selection, trigger: item)
        .sensoryFeedback(.success, trigger: wishes)
        .sensoryFeedback(.impact(weight: .light), trigger: turns)
        #endif
        #if os(tvOS)
        .focusable()
        .onMoveCommand { if $0 == .left { go(-1) } else if $0 == .right { go(1) } }
        .onTapGesture { if item.shop == nil { wish() } }
        #else
        .focusable().focusEffectDisabled()
        .onKeyPress(.leftArrow) { go(-1); return .handled }
        .onKeyPress(.rightArrow) { go(1); return .handled }
        #endif
        #if os(macOS)
        .background {
            StoreMacChromeReader { top, bottom in
                if chromeTop != top { chromeTop = top }
                if chromeBottom != bottom { chromeBottom = bottom }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        #endif
    }

    private var waits: Bool { turnsItself && turnable && item != .pro && !held && !closer && !still && shows }
    private var turnable: Bool {
        #if os(tvOS)
        ready && !broken
        #else
        in3D && ready
        #endif
    }
    /// A Mac window behind another one can still be seen.
    private var shows: Bool {
        #if os(macOS)
        phase != .background
        #else
        phase == .active
        #endif
    }
    private struct Pose: Equatable { let item: StoreItem, turned: Bool, waits: Bool }

    private func go(_ by: Int) {
        guard let next = StoreItem(rawValue: item.rawValue + by) else { return }
        turned = false; closer = false; item = next
    }

    #if os(macOS)
    /// Under the toolbar, not under the sidebar: ignoring the leading edge stretched the page under
    /// the category list, which then could not scroll (#10255).
    private static let bleeds: Edge.Set = [.top, .bottom]
    private static let canvasBleeds: Edge.Set = [.top, .bottom]
    #elseif os(iOS)
    private static let bleeds = Edge.Set.all
    private static let canvasBleeds = Edge.Set.all
    #else
    private static let canvasBleeds = Edge.Set.all
    #endif

    // MARK: Wishes

    private var wanted: Bool { StoreWishes.names(wishes).contains("\(item)") }
    private func wish() { withAnimation(still ? nil : .snappy(duration: 0.3)) { wishes = StoreWishes.list(StoreWishes.names(wishes).symmetricDifference(["\(item)"])) } }
    /// A moment later, so that a change of mind is one message or none. What doesn't get through goes the next time.
    private func sendWishes() async {
        guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
        var address = StoreWishes.endpoint
        #if DEBUG
        // QA: `-qaWishes <url>` counts them somewhere else.
        if let other = UserDefaults.standard.string(forKey: "qaWishes").flatMap(URL.init(string:)) { address = other }
        #endif
        for change in StoreWishes.unsent(wanted: wishes, sent: wishesSent) where await StoreWishes.send(change.item, wanted: change.wanted, to: address) {
            var sent = StoreWishes.names(wishesSent)
            if change.wanted { sent.insert(change.item) } else { sent.remove(change.item) }
            wishesSent = StoreWishes.list(sent)
        }
    }

    // MARK: Words and buttons

    #if os(tvOS)
    private static let title: CGFloat = 76, price: CGFloat = 44, small: CGFloat = 28, edge: CGFloat = 90
    #else
    private static let title: CGFloat = 46, price: CGFloat = 24, small: CGFloat = 15, edge: CGFloat = 24
    #endif

    private var words: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.system(size: Self.title, weight: .black)).tracking(-1.5).lineLimit(1).minimumScaleFactor(0.6)
                    Text(item.price).font(.system(size: Self.price, weight: .semibold)).monospacedDigit()
                }
                .contentTransition(.opacity)
                .accessibilityElement(children: .combine)
                Spacer(minLength: 12)
                if let close { button("xmark", L10n.text("Close"), action: close).accessibilityIdentifier("store.close") }
            }
            .opacity(closer ? 0 : 1).overlay(alignment: .topTrailing) {
                if closer, let close { button("xmark", L10n.text("Close"), action: close) }
            }
            Spacer(minLength: 0)
            if in3D, ready, !hintSeen {
                Text(L10n.text("Pull it, or swipe to see the next one")).font(.system(size: Self.small, weight: .medium)).multilineTextAlignment(.center)
                    .opacity(0.7).padding(.bottom, 14).transition(.opacity)
            }
            #if os(tvOS)
            // The code to scan is taller than a button: beside the card, not over it.
            VStack(spacing: 0) { note; offer }
                .frame(maxWidth: .infinity, alignment: scans ? .trailing : .center)
                .id(scans).transition(.opacity)
            #else
            note
            controls.padding(.bottom, 18)
            offer
            #endif
        }
        .foregroundStyle(item.ink)
        .padding(.horizontal, Self.edge).padding(.top, 12).padding(.bottom, 16)
        #if os(macOS)
        // The windowed toolbar's back button sits on the title and price; Buy and the switch
        // controls sit below the window until the words clear that chrome (#10255).
        .padding(.top, chromeTop).padding(.bottom, chromeBottom)
        #endif
        .animation(.easeOut(duration: 0.25), value: closer)
        .animation(.easeOut(duration: 0.4), value: hintSeen)
    }
    #if os(tvOS)
    private var scans: Bool { item.shop != nil && accounts.proAvailable && !(item == .pro && accounts.isLifetime) }
    #endif

    /// Over the buttons, so that a longer one grows upwards and they stay where they are.
    private var note: some View {
        Text(item.note).font(.system(size: Self.small, weight: .medium)).multilineTextAlignment(.center).contentTransition(.opacity).opacity(closer ? 0 : 0.8)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 420).padding(.bottom, 18)
    }

    /// Buys it, or wishes for it while it can't be bought.
    @ViewBuilder private var offer: some View {
        if item == .pro, accounts.isLifetime {
            plate(L10n.text("You Have Pro")).opacity(0.6).accessibilityIdentifier("store.owned")
        } else if let shop = item.shop, accounts.proAvailable {
            #if os(tvOS)
            // Nothing opens a page on Apple TV: a phone does.
            LANQRCode(address: shop, side: 220).accessibilityHidden(false).accessibilityLabel(L10n.text("Buy Now"))
            #else
            Link(destination: shop) { plate(L10n.text("Buy Now")).contentShape(Capsule()) }.buttonStyle(.plain).accessibilityIdentifier("store.buy")
            #endif
        } else {
            if item.shop != nil {
                // A word, not a button.
                plate(L10n.text("On Sale Soon")).opacity(0.6).accessibilityIdentifier("store.soon")
            } else {
                #if os(tvOS)
                // The page has the focus: pressing the remote anywhere wishes.
                wishPlate.accessibilityAddTraits(.isButton).accessibilityAction { wish() }
                #else
                Button(action: wish) { wishPlate.contentShape(Capsule()) }.buttonStyle(.plain).keyboardShortcut(.defaultAction).accessibilityIdentifier("store.wish")
                #endif
            }
        }
    }
    private var wishPlate: some View {
        plate(L10n.text(wanted ? "You Want This" : "I Want One"), symbol: wanted ? "heart.fill" : "heart")
            .accessibilityElement(children: .combine).accessibilityAddTraits(wanted ? .isSelected : [])
    }
    private func plate(_ text: String, symbol: String? = nil) -> some View {
        HStack(spacing: Self.small * 0.6) {
            if let symbol { Image(systemName: symbol).contentTransition(.symbolEffect(.replace)).symbolEffect(.bounce, value: wanted && !still) }
            Text(text).contentTransition(.opacity)
        }
            .font(.system(size: Self.small + 3, weight: .bold))
            .foregroundStyle(item == .shirt ? .white : .black)
            .frame(maxWidth: .infinity).frame(height: Self.small * 3.6)
            .background(item.ink, in: Capsule())
            .frame(maxWidth: 420)
    }

    private var controls: some View {
        HStack(spacing: 10) {
            button("chevron.left", L10n.text("Previous")) { go(-1) }.disabled(item == StoreItem.allCases.first).opacity(item == StoreItem.allCases.first ? 0.35 : 1)
            Spacer(minLength: 0)
            if in3D {
                button("arrow.triangle.2.circlepath", L10n.text(turned ? "Show Front" : "Show Back")) { turnsItself = false; turns += 1; turned.toggle() }.accessibilityIdentifier("store.turn")
                button(closer ? "minus.magnifyingglass" : "plus.magnifyingglass", L10n.text(closer ? "Step Back" : "Look Closer")) { closer.toggle() }.accessibilityIdentifier("store.closer")
            } else {
                dots
            }
            Spacer(minLength: 0)
            button("chevron.right", L10n.text("Next")) { go(1) }.disabled(item == StoreItem.allCases.last).opacity(item == StoreItem.allCases.last ? 0.35 : 1).accessibilityIdentifier("store.next")
        }
        .frame(maxWidth: 420)
    }
    private var dots: some View {
        HStack(spacing: 8) { ForEach(StoreItem.allCases) { Capsule().fill(item.ink.opacity($0 == item ? 1 : 0.3)).frame(width: $0 == item ? 22 : 8, height: 8) } }.accessibilityHidden(true)
    }
    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).contentTransition(.symbolEffect(.replace))
                .frame(width: 48, height: 48).background(item.ink.opacity(0.1), in: Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

// MARK: As pictures

/// The same line with pictures on it, moving along as the choice does.
private struct StorePictures: View {
    let item: StoreItem
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var sway = 0.0

    var body: some View {
        GeometryReader { room in
            // The hook is just under the pictures' top.
            let side = min(room.size.width * 0.96, room.size.height * 0.58), top = (room.size.height - side) * 0.45, height = top + side * 0.032
            ZStack {
                Path { path in
                    path.move(to: CGPoint(x: -20, y: height + room.size.width * 0.13))
                    path.addQuadCurve(to: CGPoint(x: room.size.width / 2, y: height), control: CGPoint(x: room.size.width * 0.25, y: height + room.size.width * 0.075))
                    path.addQuadCurve(to: CGPoint(x: room.size.width + 20, y: height - room.size.width * 0.17), control: CGPoint(x: room.size.width * 0.75, y: height - room.size.width * 0.07))
                }
                .stroke(item.line, style: StrokeStyle(lineWidth: max(2, side * 0.005), lineCap: .round))
                ForEach(StoreItem.allCases) { each in
                    let far = Double(each.rawValue - item.rawValue)
                    Image(each.picture).resizable().scaledToFit().frame(width: side, height: side)
                        .rotationEffect(.degrees(each == item ? sway : 0), anchor: UnitPoint(x: 0.5, y: 0.032))
                        .rotation3DEffect(.degrees(far * 55), axis: (0, 1, 0), perspective: 0.4)
                        .position(x: room.size.width / 2 + far * max(side, room.size.width * 0.62), y: top + side / 2)
                        .opacity(far == 0 ? 1 : 0)
                }
            }
        }
        .ignoresSafeArea(edges: Self.pictureBleeds)
        .accessibilityHidden(true)
        .onAppear(perform: swing)
        .onChange(of: item) { swing() }
    }
    private func swing() {
        guard !still else { return }
        withAnimation(.linear(duration: 0.01)) { sway = 7 } completion: { withAnimation(.interpolatingSpring(stiffness: 38, damping: 2.6)) { sway = 0 } }
    }
    #if os(macOS)
    private static let pictureBleeds: Edge.Set = [.top, .bottom]
    #else
    private static let pictureBleeds = Edge.Set.all
    #endif
}

// MARK: The 3D stage

#if os(tvOS)
/// The stage as a film (website/src/store/still.ts): every move there is, one after another. The one that is asked for plays
/// and stands still at its end. Each starts in a second player over the last one and fades in, so that a press in the middle
/// of a move doesn't jump; from a thing at rest the two pictures are the same.
private struct FilmedStage: UIViewRepresentable {
    static let film = Bundle.main.url(forResource: "StoreStage", withExtension: "mov")
    let film: URL
    let item: StoreItem
    let turned: Bool
    let still: Bool
    let ready: @MainActor @Sendable () -> Void
    let failed: @MainActor @Sendable () -> Void

    func makeUIView(context: Context) -> Stage { Stage(film, ready: ready, failed: failed) }
    func updateUIView(_ view: Stage, context: Context) { view.show(item, turned: turned, still: still) }
    static func dismantleUIView(_ view: Stage, coordinator: ()) { view.close() }

    /// In pictures, 60 a second.
    enum Move {
        static let toShirt = 0..<150, bundleFromShirt = 390..<540, shirtFromBundle = 780..<930, toPro = 930..<1080
        static func turn(_ item: StoreItem, back: Bool) -> Range<Int>? {
            switch item {
            case .pro: nil
            case .shirt: back ? 150..<270 : 270..<390
            case .bundle: back ? 540..<660 : 660..<780
            }
        }
        static func go(from: StoreItem, to: StoreItem) -> Range<Int> {
            switch to {
            case .pro: toPro
            case .shirt: from == .bundle ? shirtFromBundle : toShirt
            case .bundle: bundleFromShirt
            }
        }
    }

    final class Screen: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        let player = AVPlayer()
        init(_ film: URL) {
            super.init(frame: .zero)
            player.isMuted = true
            player.preventsDisplaySleepDuringVideoPlayback = false
            player.actionAtItemEnd = .pause
            player.replaceCurrentItem(with: AVPlayerItem(url: film))
            (layer as! AVPlayerLayer).player = player
            (layer as! AVPlayerLayer).videoGravity = .resizeAspectFill
            autoresizingMask = [.flexibleWidth, .flexibleHeight]
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    }

    final class Stage: UIView {
        private let screens: [Screen]
        private var front = 0, shown: (item: StoreItem, turned: Bool) = (.pro, false), asked = 0, watches: [NSKeyValueObservation] = []

        init(_ film: URL, ready: @escaping @MainActor @Sendable () -> Void, failed: @escaping @MainActor @Sendable () -> Void) {
            screens = [Screen(film), Screen(film)]
            super.init(frame: .zero)
            for screen in screens { addSubview(screen) }
            screens[1].alpha = 0
            watches = [
                (screens[0].layer as! AVPlayerLayer).observe(\.isReadyForDisplay) { layer, _ in if layer.isReadyForDisplay { Task { @MainActor in ready() } } },
                screens[0].player.currentItem!.observe(\.status) { item, _ in if item.status == .failed { Task { @MainActor in failed() } } },
            ]
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
        func close() { watches = []; for screen in screens { screen.player.replaceCurrentItem(with: nil) } }

        func show(_ item: StoreItem, turned: Bool, still: Bool) {
            let before = shown
            guard before.item != item || before.turned != turned else { return }
            shown = (item, turned)
            guard let move = before.item != item ? Move.go(from: before.item, to: item) : Move.turn(item, back: turned) else { return }
            asked += 1
            let mine = asked, next = screens[1 - front], last = screens[front]
            let start = CMTime(value: CMTimeValue(still ? move.upperBound - 1 : move.lowerBound), timescale: 60)
            next.player.pause()
            next.player.currentItem?.forwardPlaybackEndTime = CMTime(value: CMTimeValue(move.upperBound - 1), timescale: 60)
            next.player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.asked == mine else { return }
                    self.front = 1 - self.front
                    self.bringSubviewToFront(next)
                    if !still { next.player.play() }
                    next.alpha = 0
                    UIView.animate(withDuration: 0.2, delay: 0, options: .curveLinear) { next.alpha = 1 } completion: { _ in if self.asked == mine { last.player.pause() } }
                }
            }
        }
    }
}
#endif

#if os(macOS)
/// The stage in a web view (website/src/store/page.ts, Config/macOS/StoreStage.html), which has the pointer, the trackpad and,
/// once clicked, the arrow keys.
private struct StoreStage: NSViewRepresentable {
    static let page = Bundle.main.url(forResource: "StoreStage", withExtension: "html")
    @Binding var item: StoreItem
    @Binding var turned: Bool
    @Binding var closer: Bool
    let still: Bool
    let ready: () -> Void
    let failed: () -> Void
    let touched: (Bool) -> Void

    func makeCoordinator() -> Stage { Stage() }
    func makeNSView(context: Context) -> StoreStageHost {
        let set = WKWebViewConfiguration()
        set.websiteDataStore = .nonPersistent()
        Self.runsAtFullRate(set.preferences)
        set.userContentController.add(context.coordinator, name: "store")
        let view = WKWebView(frame: .zero, configuration: set)
        view.setValue(false, forKey: "drawsBackground")
        view.allowsMagnification = false
        view.navigationDelegate = context.coordinator
        context.coordinator.view = view
        if let page = Self.page { view.loadFileURL(page, allowingReadAccessTo: page) }
        return StoreStageHost(web: view)
    }
    /// WebKit draws at about 60 frames a second unless told otherwise, half of what a ProMotion or gaming display shows. Its
    /// switch has no public name; where it is gone, 60 it is.
    private static func runsAtFullRate(_ preferences: WKPreferences) {
        let all = NSSelectorFromString("_features"), set = NSSelectorFromString("_setEnabled:forFeature:")
        guard WKPreferences.responds(to: all), preferences.responds(to: set),
              let features = WKPreferences.perform(all)?.takeUnretainedValue() as? [NSObject],
              let limit = features.first(where: { $0.responds(to: NSSelectorFromString("key")) && $0.value(forKey: "key") as? String == "PreferPageRenderingUpdatesNear60FPSEnabled" }) else { return }
        typealias Set = @convention(c) (NSObject, Selector, Bool, NSObject) -> Void
        unsafeBitCast(preferences.method(for: set), to: Set.self)(preferences, set, false, limit)
    }
    func updateNSView(_ host: StoreStageHost, context: Context) {
        let stage = context.coordinator
        stage.ready = ready; stage.failed = failed; stage.touched = touched
        stage.heard = { index, back, close in
            if let now = StoreItem(rawValue: index), now != item { item = now }
            if turned != back { turned = back }
            if closer != close { closer = close }
        }
        stage.show(item.rawValue, turned: turned, closer: closer, still: still)
    }
    static func dismantleNSView(_ host: StoreStageHost, coordinator: Stage) {
        host.web.configuration.userContentController.removeScriptMessageHandler(forName: "store")
        host.web.stopLoading()
    }

    @MainActor final class Stage: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var view: WKWebView?
        var ready: (() -> Void)?, failed: (() -> Void)?, touched: ((Bool) -> Void)?
        var heard: ((Int, Bool, Bool) -> Void)?
        private var shown = (index: 0, turned: false, closer: false), still = false, open = false

        func show(_ index: Int, turned: Bool, closer: Bool, still: Bool) {
            let before = shown
            shown = (index, turned, closer); self.still = still
            guard open else { return }
            // The next thing first: going to it turns the last one back.
            if before.index != index { send("go:\(index)") }
            if before.index != index || before.turned != turned { send("turn:\(turned)") }
            if before.index != index || before.closer != closer { send("close:\(closer)") }
        }
        private func send(_ command: String) { view?.evaluateJavaScript("store.send({\(command)})") { _, _ in } }

        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) { view.evaluateJavaScript("store.open(\(shown.index),\(still))") { [weak self] _, problem in if problem != nil { self?.failed?() } } }
        func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { failed?() }
        func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { failed?() }
        func webViewWebContentProcessDidTerminate(_ view: WKWebView) { failed?() }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let said = message.body as? [String: Any] else { return }
            switch said["type"] as? String {
            case "ready":
                open = true
                // What was chosen while it was opening.
                send("go:\(shown.index),turn:\(shown.turned),close:\(shown.closer)")
                ready?()
            case "held": touched?(said["on"] as? Bool ?? false)
            case "error": NSLog("Store: %@", said["message"] as? String ?? ""); failed?()
            case "store":
                guard let index = said["index"] as? Int, let turned = said["turned"] as? Bool, let close = said["close"] as? Bool else { return }
                shown = (index, turned, close)
                heard?(index, turned, close)
            default: break
            }
        }
    }
}

/// Holds the store web view to the page's bounds, so it cannot draw or take clicks over the sidebar (#10255).
/// `MacSwipeBack` also leaves sideways swipes to this host, so the store can change items.
final class StoreStageHost: NSView {
    let web: WKWebView
    init(web: WKWebView) {
        self.web = web
        super.init(frame: .zero)
        clipsToBounds = true
        web.autoresizingMask = [.width, .height]
        addSubview(web)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }
    override func layout() {
        super.layout()
        web.frame = bounds
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        // `point` is in the superview's coordinates.
        let local = superview.map { convert(point, from: $0) } ?? point
        return bounds.contains(local) ? super.hitTest(point) : nil
    }
}

/// Reads how far the store page sits under the window toolbar (#10255).
private struct StoreMacChromeReader: NSViewRepresentable {
    var changed: (CGFloat, CGFloat) -> Void
    func makeNSView(context: Context) -> Reader {
        let view = Reader()
        view.changed = changed
        return view
    }
    func updateNSView(_ view: Reader, context: Context) {
        view.changed = changed
        view.report()
    }

    final class Reader: NSView {
        var changed: ((CGFloat, CGFloat) -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            report()
        }
        override func layout() {
            super.layout()
            report()
        }
        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            report()
        }
        func report() {
            guard let window else { return }
            let view = convert(bounds, to: nil)
            let layout = window.contentLayoutRect
            let overlap = StoreMacChrome.overlap(viewMinY: view.minY, viewMaxY: view.maxY, layoutMinY: layout.minY, layoutMaxY: layout.maxY)
            changed?(overlap.top, overlap.bottom)
        }
    }
}
#endif

#if os(iOS)
private struct StoreStage: UIViewRepresentable {
    @Binding var item: StoreItem
    @Binding var turned: Bool
    @Binding var closer: Bool
    let still: Bool
    let ready: () -> Void
    let failed: () -> Void
    let touched: (Bool) -> Void

    func makeUIView(context: Context) -> StageView { StageView() }
    func updateUIView(_ view: StageView, context: Context) {
        view.ready = ready; view.failed = failed; view.touched = touched
        view.heard = { index, back, close in
            if let now = StoreItem(rawValue: index), now != item { item = now }
            if turned != back { turned = back }
            if closer != close { closer = close }
        }
        view.show(item.rawValue, turned: turned, closer: closer, still: still)
    }
    static func dismantleUIView(_ view: StageView, coordinator: ()) { view.close() }

    /// Fingers go to the scene as they are; it decides what they do.
    final class StageView: UIView {
        var ready: (() -> Void)?, failed: (() -> Void)?, touched: ((Bool) -> Void)?
        var heard: ((Int, Bool, Bool) -> Void)?
        private let film = RecapFilmView()
        private var shown: (index: Int, turned: Bool, closer: Bool)?, opened = 0
        private func tell(_ now: (index: Int, turned: Bool, closer: Bool)) {
            film.send(#"{"type":"film","go":\#(now.index)}"#)
            film.send(#"{"type":"film","turn":\#(now.turned)}"#)
            film.send(#"{"type":"film","close":\#(now.closer)}"#)
        }

        init() {
            super.init(frame: .zero)
            isMultipleTouchEnabled = false
            film.isUserInteractionEnabled = false
            film.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            film.ready = { [weak self] in
                guard let self else { return }
                // What was chosen while it was opening, which it didn't hear.
                if let shown, shown.index != opened { tell(shown) }
                ready?()
            }
            film.failed = { [weak self] _ in self?.failed?() }
            film.said = { [weak self] text in self?.hear(text) }
            addSubview(film)
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        func show(_ index: Int, turned: Bool, closer: Bool, still: Bool) {
            guard let before = shown else {
                shown = (index, turned, closer); opened = index
                film.open(#"{"index":\#(index),"still":\#(still)}"#, from: URL(string: "https://store.invalid/")!, scene: "store")
                return
            }
            shown = (index, turned, closer)
            // The next thing first: going to it turns the last one back.
            if before.index != index { film.send(#"{"type":"film","go":\#(index)}"#) }
            if before.index != index || before.turned != turned { film.send(#"{"type":"film","turn":\#(turned)}"#) }
            if before.index != index || before.closer != closer { film.send(#"{"type":"film","close":\#(closer)}"#) }
        }
        func close() { film.close() }
        private func hear(_ text: String) {
            guard let said = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any], said["type"] as? String == "store",
                  let index = said["index"] as? Int, let turned = said["turned"] as? Bool, let close = said["close"] as? Bool else { return }
            shown = (index, turned, close)
            heard?(index, turned, close)
        }

        private func send(_ name: String, _ touches: Set<UITouch>) {
            guard let place = touches.first?.location(in: self), bounds.width > 0, bounds.height > 0 else { return }
            film.send(String(format: "{\"type\":\"film\",\"%@\":[%.4f,%.4f]}", locale: Locale(identifier: "en_US_POSIX"), name, place.x / bounds.width * 2 - 1, 1 - place.y / bounds.height * 2))
        }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { touched?(true); send("down", touches) }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { send("move", touches) }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { touched?(false); film.send(#"{"type":"film","up":true}"#) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { touched?(false); film.send(#"{"type":"film","up":true}"#) }
    }
}

// MARK: In Settings

/// The way in, as a window onto it.
struct StoreBanner: View {
    @State private var opened = false
    var body: some View {
        Button { opened = true } label: {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.text("Store")).font(.system(size: 30, weight: .black)).tracking(-0.8)
                    Text(L10n.text("T-shirts and Pro")).font(.subheadline.weight(.medium)).opacity(0.85)
                }
                .lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 150)
            }
            .foregroundStyle(.white)
            .padding(.leading, 20)
            .frame(maxWidth: .infinity, minHeight: 124, maxHeight: 124)
            .background(alignment: .trailing) {
                Image(StoreItem.bundle.picture).resizable().scaledToFit().frame(width: 156, height: 156).rotationEffect(.degrees(6), anchor: .top).offset(x: -14, y: 14)
            }
            .background(LinearGradient(colors: [StoreItem.bundle.wall, StoreItem.bundle.floor], startPoint: .top, endPoint: .bottom))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(.rect(cornerRadius: 22))
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("settings.store")
        .fullScreenCover(isPresented: $opened) { StoreView { opened = false } }
        #if DEBUG
        // QA: `-qaStore 1` opens it with Settings.
        .task { if UserDefaults.standard.bool(forKey: "qaStore") { opened = true } }
        #endif
    }
}
#endif
