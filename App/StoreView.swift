import SwiftUI
import TVCore
#if os(iOS)
import UIKit
#endif

// MARK: The store
// Pro, the T-shirt, and both together, hanging on a line. On iPhone and iPad it is a 3D stage (website/src/store, drawn
// by ThreeRT): the cloth can be pulled, turned round and looked at up close. Elsewhere, and in a build without ThreeRT,
// it is pictures of the same things (Scripts/store-stills.mjs). Pro is sold on ifdian; the
// others can't be bought yet.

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
        case .shirt: L10n.text("Worldwide shipping included")
        case .bundle: L10n.text("Save %@, worldwide shipping included", Self.inYuan ? "¥38" : "$5.80")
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
    @Environment(\.accessibilityReduceMotion) private var still

    private var in3D: Bool {
        #if os(iOS)
        RecapFilmView.isAvailable && !broken
        #else
        false
        #endif
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [item.wall, item.floor], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            #if os(iOS)
            if in3D {
                StoreStage(item: $item, turned: $turned, closer: $closer, still: still, ready: { ready = true }, failed: { broken = true }, touched: { held = $0; if $0 { hintSeen = true } })
                    .opacity(ready ? 1 : 0).animation(.easeOut(duration: 0.35), value: ready)
                    .ignoresSafeArea()
                    .accessibilityElement()
                    .accessibilityLabel(item.name)
                    .accessibilityAddTraits(.isImage)
                    .accessibilityAdjustableAction { go($0 == .increment ? 1 : -1) }
            } else {
                StorePictures(item: item)
            }
            #else
            StorePictures(item: item)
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
        #if os(iOS)
        .sensoryFeedback(.selection, trigger: item)
        .sensoryFeedback(.impact(weight: .light), trigger: turns)
        #endif
        #if os(tvOS)
        .focusable()
        .onMoveCommand { if $0 == .left { go(-1) } else if $0 == .right { go(1) } }
        #else
        .focusable().focusEffectDisabled()
        .onKeyPress(.leftArrow) { go(-1); return .handled }
        .onKeyPress(.rightArrow) { go(1); return .handled }
        #endif
    }

    private var waits: Bool { turnsItself && in3D && ready && item != .pro && !held && !closer && !still && phase == .active }
    private struct Pose: Equatable { let item: StoreItem, turned: Bool, waits: Bool }

    private func go(_ by: Int) {
        guard let next = StoreItem(rawValue: item.rawValue + by) else { return }
        turned = false; closer = false; item = next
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
            // Over the buttons, so that a longer one grows upwards and they stay where they are.
            Text(item.note).font(.system(size: Self.small, weight: .medium)).multilineTextAlignment(.center).contentTransition(.opacity).opacity(closer ? 0 : 0.8)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 420).padding(.bottom, 18)
            #if !os(tvOS)
            controls.padding(.bottom, 18)
            #endif
            offer
        }
        .foregroundStyle(item.ink)
        .padding(.horizontal, Self.edge).padding(.top, 12).padding(.bottom, 16)
        .animation(.easeOut(duration: 0.25), value: closer)
        .animation(.easeOut(duration: 0.4), value: hintSeen)
    }

    /// Buys it, or says why it can't be bought.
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
            // A word, not a button.
            plate(L10n.text("On Sale Soon")).opacity(0.6).accessibilityIdentifier("store.soon")
        }
    }
    private func plate(_ text: String) -> some View {
        Text(text).font(.system(size: Self.small + 3, weight: .bold))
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
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .onAppear(perform: swing)
        .onChange(of: item) { swing() }
    }
    private func swing() {
        guard !still else { return }
        withAnimation(.linear(duration: 0.01)) { sway = 7 } completion: { withAnimation(.interpolatingSpring(stiffness: 38, damping: 2.6)) { sway = 0 } }
    }
}

// MARK: The 3D stage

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
        private var shown: (index: Int, turned: Bool, closer: Bool)?

        init() {
            super.init(frame: .zero)
            isMultipleTouchEnabled = false
            film.isUserInteractionEnabled = false
            film.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            film.ready = { [weak self] in self?.ready?() }
            film.failed = { [weak self] _ in self?.failed?() }
            film.said = { [weak self] text in self?.hear(text) }
            addSubview(film)
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        func show(_ index: Int, turned: Bool, closer: Bool, still: Bool) {
            guard let before = shown else {
                shown = (index, turned, closer)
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
