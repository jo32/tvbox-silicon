import CoreText
import SwiftUI
import TVCore

// MARK: Who watched a title, on screen
// Discover's covers stack the latest three people who watched a title, with a "+N" circle behind them when more did;
// the title's page opens its Audience page, everyone newest first (Sources/TVCore/Audience.swift, App/WatchAudience.swift).

/// A person's picture in an audience: their photo, or their initial on a colour of their own.
struct AudienceAvatar: View {
    let person: Audience.Person
    let size: CGFloat

    var body: some View {
        AccountAvatar(name: person.shownName, url: person.avatar, size: size,
                      initialFont: .system(size: size * 0.42, weight: .semibold, design: .rounded),
                      foreground: .white, background: Self.gradient(person.shownName))
    }

    /// Gold for Pro, violet for Core (the member card's colours); nil for everyone else.
    static func tierStyle(_ person: Audience.Person) -> AnyShapeStyle? {
        person.isPro ? AnyShapeStyle(MemberCard.gold) : person.isCore ? AnyShapeStyle(MemberCard.violet) : nil
    }

    /// The same two colours for the same name on every launch (`hashValue` changes between launches).
    static func gradient(_ name: String) -> LinearGradient {
        LinearGradient(colors: gradientColors(name), startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static func gradientColors(_ name: String) -> [Color] {
        let seed = name.unicodeScalars.reduce(UInt32(7)) { $0 &* 31 &+ $1.value }
        let hue = Double(seed % 360) / 360
        return [Color(hue: hue, saturation: 0.5, brightness: 0.95),
                Color(hue: (hue + 0.08).truncatingRemainder(dividingBy: 1), saturation: 0.75, brightness: 0.62)]
    }
}

/// Three pictures, overlapping, the newest in front; a "+N" pill tucked behind when more people watched. When the
/// summary has more than three people, the stack keeps turning: every few seconds the next one comes in at the front
/// and the one at the back goes, round and round (the newest three first, then the rest).
///
/// Core Animation draws it (`AudienceFacesView`), not SwiftUI: a page of covers turns a stack several times a second,
/// and SwiftUI laid out and drew the window again on every frame of each, 47% of a core on a Mac with nothing touched.
/// The system animates layers outside the app; the app only starts each turn.
struct AudienceStack: View {
    let summary: Audience.Summary
    var size: CGFloat = 22
    /// The thin ring that keeps overlapping pictures apart.
    var ring: Color = .white
    /// The soft shadow that lifts the stack off a cover.
    var shadow = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        let look = AudienceFacesView.Look(summary: summary, size: size, ring: ring, shadow: shadow, still: reduceMotion,
                                          scale: max(1, displayScale), mirrored: layoutDirection == .rightToLeft)
        AudienceFacesLayers(look: look)
            .frame(width: look.width, height: look.face)
            .allowsHitTesting(false)
            // The layers take no clicks: a button labelled with only the stack still needs something to press.
            .overlay { Color.clear.contentShape(Capsule()) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.text("People who watched: %lld", summary.count))
    }

    static func moreText(_ count: Int) -> String {
        count < 1000 ? "+\(count)" : "+" + count.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)).locale(L10n.locale))
    }
}

#if os(macOS)
private typealias PlatformFacesView = NSView
private typealias PlatformFacesColor = NSColor
private typealias PlatformFacesFont = NSFont

private struct AudienceFacesLayers: NSViewRepresentable {
    let look: AudienceFacesView.Look
    func makeNSView(context: Context) -> AudienceFacesView { AudienceFacesView() }
    func updateNSView(_ view: AudienceFacesView, context: Context) { view.show(look) }
}
#else
private typealias PlatformFacesView = UIView
private typealias PlatformFacesColor = UIColor
private typealias PlatformFacesFont = UIFont

private struct AudienceFacesLayers: UIViewRepresentable {
    let look: AudienceFacesView.Look
    func makeUIView(context: Context) -> AudienceFacesView { AudienceFacesView() }
    func updateUIView(_ view: AudienceFacesView, context: Context) { view.show(look) }
}
#endif

/// `AudienceStack`'s layers: a small bitmap for each face and the "+N" pill, moved by Core Animation.
private final class AudienceFacesView: PlatformFacesView {
    struct Look: Equatable {
        let summary: Audience.Summary
        let size: CGFloat
        let ring: Color
        let shadow: Bool
        /// Reduce Motion: the newest three stay.
        let still: Bool
        let scale: CGFloat
        let mirrored: Bool

        var ringWidth: CGFloat { max(1.2, size * 0.07) }
        /// A face with its ring.
        var face: CGFloat { size + ringWidth * 2 }
        /// From one face to the next.
        var step: CGFloat { face - size * 0.34 }
        var faces: Int { min(3, summary.people.count) }
        var more: Int { max(0, summary.count - faces) }
        var pill: CGFloat { more > 0 ? max(size, FaceDrawing.width(AudienceStack.moreText(more), size: size) + size * 0.4) + ringWidth * 2 : 0 }
        var width: CGFloat {
            let faces = faces
            if more > 0 { return CGFloat(faces) * step + pill }
            return faces > 0 ? CGFloat(faces - 1) * step + face : 0
        }
    }

    private static let interval = 2.8
    private var look: Look?
    private var turn = 0
    /// Front to back.
    private var faces: [CALayer] = []
    /// Holds the layers and their shadow; the view's own layer belongs to the system.
    private let stage = CALayer()
    private var clock: Timer?

    init() {
        super.init(frame: .zero)
        #if os(macOS)
        wantsLayer = true
        layer?.addSublayer(stage)
        #else
        isUserInteractionEnabled = false
        layer.addSublayer(stage)
        #endif
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); run() }
    override func layout() { super.layout(); place() }
    #else
    override func didMoveToWindow() { super.didMoveToWindow(); run() }
    override func layoutSubviews() { super.layoutSubviews(); place() }
    #endif

    private func place() {
        Self.still { stage.frame = bounds }
    }

    /// Changes without the animations layers make by themselves.
    private static func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    func show(_ look: Look) {
        guard look != self.look else { return }
        self.look = look
        Self.still {
            stage.sublayers?.forEach { $0.removeFromSuperlayer() }
            faces = Audience.Summary.shown(of: look.summary.people.count, turn: turn).enumerated().map { slot, index in
                let layer = face(look.summary.people[index], look)
                put(layer, in: slot, look)
                stage.addSublayer(layer)
                return layer
            }
            let path = CGMutablePath()
            for slot in 0..<look.faces { path.addEllipse(in: frame(slot, width: look.face, look)) }
            if look.more > 0 {
                let pill = CALayer()
                pill.contentsScale = look.scale
                pill.contents = FaceDrawing.pill(AudienceStack.moreText(look.more), look: look)
                pill.frame = frame(look.faces, width: look.pill, look)
                stage.addSublayer(pill)
                path.addRoundedRect(in: pill.frame, cornerWidth: look.face / 2, cornerHeight: look.face / 2)
            }
            // The faces keep to their places, so the shadow has one shape: with the path the system needn't find it.
            stage.shadowPath = look.shadow ? path : nil
            stage.shadowColor = CGColor(gray: 0, alpha: 1)
            stage.shadowOpacity = look.shadow ? 0.35 : 0
            stage.shadowRadius = 3
            #if os(macOS)
            stage.shadowOffset = CGSize(width: 0, height: -1)
            #else
            stage.shadowOffset = CGSize(width: 0, height: 1)
            #endif
        }
        run()
    }

    private func frame(_ slot: Int, width: CGFloat, _ look: Look) -> CGRect {
        let x = CGFloat(slot) * look.step
        return CGRect(x: look.mirrored ? look.width - x - width : x, y: 0, width: width, height: look.face)
    }

    private func put(_ layer: CALayer, in slot: Int, _ look: Look) {
        layer.frame = frame(slot, width: look.face, look)
        layer.zPosition = CGFloat(look.faces - slot)
    }

    /// A person's layer: their picture, or their initial until it loads.
    private func face(_ person: Audience.Person, _ look: Look) -> CALayer {
        let layer = CALayer()
        layer.contentsScale = look.scale
        if let drawn = FaceDrawing.kept(person, look: look) {
            layer.contents = drawn
            return layer
        }
        layer.contents = FaceDrawing.face(person, picture: nil, look: look)
        if let url = person.avatar {
            Task { [weak layer] in
                guard let picture = await PosterPalette.image(url, pixels: FaceDrawing.pixels(look)), let layer else { return }
                let drawn = FaceDrawing.face(person, picture: picture, look: look)
                Self.still { layer.contents = drawn }
            }
        }
        return layer
    }

    // MARK: Turning

    /// Turns while it is in a window and there is anyone to turn to.
    private func run() {
        guard window != nil, let look, look.summary.people.count > 3, !look.still else {
            clock?.invalidate(); clock = nil
            return
        }
        guard clock == nil else { return }
        // Each stack starts at a moment of its own, so a row of covers doesn't turn in step. In the default mode it waits
        // while a finger scrolls.
        let clock = Timer(fire: Date(timeIntervalSinceNow: Self.interval * Double.random(in: 0.6...1.6)), interval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        clock.tolerance = 0.25
        RunLoop.main.add(clock, forMode: .default)
        self.clock = clock
    }

    /// In sight: a page keeps the stacks of shelves scrolled away, and those must not draw.
    private var inSight: Bool {
        guard let window else { return false }
        #if os(macOS)
        return window.occlusionState.contains(.visible) && !isHiddenOrHasHiddenAncestor && !visibleRect.isEmpty
        #else
        return window.windowScene?.activationState == .foregroundActive && convert(bounds, to: nil).intersects(window.bounds)
        #endif
    }

    private func tick() {
        guard inSight, let look, let last = faces.last else { return }
        turn += 1
        let shown = Audience.Summary.shown(of: look.summary.people.count, turn: turn)
        let next = face(look.summary.people[shown[0]], look)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { last.removeFromSuperlayer() }
        for (slot, layer) in faces.dropLast().enumerated() {
            let from = (layer.presentation() ?? layer).position.x
            put(layer, in: slot + 1, look)
            layer.add(Self.spring("position.x", from: from, to: layer.position.x), forKey: "turn")
        }
        put(next, in: 0, look)
        next.add(Self.spring("transform.scale", from: 0.4, to: 1), forKey: "grow")
        next.add(Self.spring("opacity", from: 0, to: 1), forKey: "fade")
        stage.addSublayer(next)
        last.zPosition = 0.5
        last.opacity = 0
        last.add(Self.spring("transform.scale", from: 1, to: 0.4), forKey: "grow")
        last.add(Self.spring("opacity", from: 1, to: 0), forKey: "fade")
        CATransaction.commit()
        faces = [next] + faces.dropLast()
    }

    private static func spring(_ key: String, from: CGFloat, to: CGFloat) -> CASpringAnimation {
        let spring = CASpringAnimation(perceptualDuration: 0.55, bounce: 0.25)
        spring.keyPath = key
        spring.fromValue = from
        spring.toValue = to
        spring.duration = spring.settlingDuration
        return spring
    }
}

/// The stack's bitmaps, drawn once for each person and size.
@MainActor private enum FaceDrawing {
    private static let drawn: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 300
        return cache
    }()

    /// How large to decode a picture: a step of 16, so nearly equal stacks share one.
    static func pixels(_ look: AudienceFacesView.Look) -> Int { Int((look.size * look.scale / 16).rounded(.up)) * 16 }

    private static func key(_ person: Audience.Person, _ look: AudienceFacesView.Look) -> NSString {
        "\(person.shownName)|\(person.avatar?.absoluteString ?? "")|\(person.tier ?? "")|\(look.size)|\(look.scale)|\(look.ring)" as NSString
    }

    /// The finished face: with its picture, when the person has one.
    static func kept(_ person: Audience.Person, look: AudienceFacesView.Look) -> CGImage? { drawn.object(forKey: key(person, look)) }

    static func face(_ person: Audience.Person, picture: CGImage?, look: AudienceFacesView.Look) -> CGImage? {
        guard let context = context(width: look.face, look: look) else { return nil }
        let box = CGRect(x: 0, y: 0, width: look.face, height: look.face)
        // Pro and Core people are ringed in their colour instead of the plain ring.
        context.saveGState()
        context.addEllipse(in: box)
        context.clip()
        if let tier = person.isPro ? MemberCard.goldColors : person.isCore ? MemberCard.violetColors : nil {
            fill(context, tier, in: box)
        } else {
            context.setFillColor(PlatformFacesColor(look.ring).cgColor)
            context.fill(box)
        }
        context.restoreGState()
        let inner = box.insetBy(dx: look.ringWidth, dy: look.ringWidth)
        context.addEllipse(in: inner)
        context.clip()
        fill(context, AudienceAvatar.gradientColors(person.shownName), in: inner)
        if let picture {
            let scale = max(inner.width / CGFloat(picture.width), inner.height / CGFloat(picture.height))
            let size = CGSize(width: CGFloat(picture.width) * scale, height: CGFloat(picture.height) * scale)
            context.draw(picture, in: CGRect(x: inner.midX - size.width / 2, y: inner.midY - size.height / 2, width: size.width, height: size.height))
        } else {
            let initial = person.shownName.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "•"
            draw(line(initial, size: look.size * 0.42, weight: .semibold), centredIn: inner, context)
        }
        let image = context.makeImage()
        if let image, picture != nil || person.avatar == nil { drawn.setObject(image, forKey: key(person, look)) }
        return image
    }

    /// A circle for "+8", a pill that grows for "+35" or "+1.2K".
    static func pill(_ text: String, look: AudienceFacesView.Look) -> CGImage? {
        guard let context = context(width: look.pill, look: look) else { return nil }
        func capsule(_ rect: CGRect, _ color: Color) {
            context.addPath(CGPath(roundedRect: rect, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2, transform: nil))
            context.setFillColor(PlatformFacesColor(color).cgColor)
            context.fillPath()
        }
        let box = CGRect(x: 0, y: 0, width: look.pill, height: look.face)
        let inner = box.insetBy(dx: look.ringWidth, dy: look.ringWidth)
        capsule(box, look.ring)
        capsule(inner, Color(white: 0.13).opacity(0.92))
        draw(line(text, size: look.size * 0.38, weight: .bold), centredIn: inner, context)
        return context.makeImage()
    }

    nonisolated static func width(_ text: String, size: CGFloat) -> CGFloat {
        CTLineGetTypographicBounds(line(text, size: size * 0.38, weight: .bold), nil, nil, nil).rounded(.up)
    }

    private static func context(width: CGFloat, look: AudienceFacesView.Look) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int((width * look.scale).rounded(.up)), height: Int((look.face * look.scale).rounded(.up)),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        // Whole pixels, so the layer's box is filled to its edge.
        context.scaleBy(x: CGFloat(context.width) / width, y: CGFloat(context.height) / look.face)
        return context
    }

    private static func fill(_ context: CGContext, _ colors: [Color], in box: CGRect) {
        guard let gradient = CGGradient(colorsSpace: context.colorSpace, colors: colors.map { PlatformFacesColor($0).cgColor } as CFArray, locations: nil) else { return }
        context.drawLinearGradient(gradient, start: CGPoint(x: box.minX, y: box.maxY), end: CGPoint(x: box.maxX, y: box.minY), options: [])
    }

    private nonisolated static func line(_ text: String, size: CGFloat, weight: PlatformFacesFont.Weight) -> CTLine {
        let plain = PlatformFacesFont.systemFont(ofSize: size, weight: weight)
        #if os(macOS)
        let font = plain.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? plain
        #else
        let font = plain.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? plain
        #endif
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ]))
    }

    private static func draw(_ line: CTLine, centredIn box: CGRect, _ context: CGContext) {
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        context.textPosition = CGPoint(x: box.midX - width / 2, y: box.midY - (ascent - descent) / 2)
        CTLineDraw(line, context)
    }
}

/// Settings › Account › Audience › Show Who Watched (#5976): on by default. Off, Discover's covers and
/// lists, search, browse, person and Upcoming pages and the cover's toolbar faces show no line-up and ask
/// for none; a title's own page still has its Audience row (its own switch: `titlePageKey`). Separate from the sharing switch, which is
/// about what this person shares. Read in a view's body, it redraws when the switch moves (StoredSetting's signal).
enum AudienceFaces {
    static let key = "audience.showFaces"
    /// Settings › Account › Audience › Show Who Watched on Title Pages (#6311, #6312): on by default, so a title's
    /// own page keeps its Audience row until someone turns this off. Off, that row isn't shown or asked for.
    /// Apart from Show Who Watched, which stays about covers and lists.
    static let titlePageKey = "audience.showOnTitlePages"
}

@MainActor var audienceLineupsVisible: Bool {
    let store = UserDefaults.standard
    StoredSettingSignal.signal(for: AudienceFaces.key, in: store).track()
    return store.object(forKey: AudienceFaces.key) == nil ? true : store.bool(forKey: AudienceFaces.key)
}

/// Whether a title's own page shows its Audience row (`AudienceFaces.titlePageKey`, on unless turned off).
@MainActor var audienceTitlePageVisible: Bool {
    let store = UserDefaults.standard
    StoredSettingSignal.signal(for: AudienceFaces.titlePageKey, in: store).track()
    return store.object(forKey: AudienceFaces.titlePageKey) == nil ? true : store.bool(forKey: AudienceFaces.titlePageKey)
}

/// A cover's line-up, asked for when the cover appears and faded in when it comes; nothing when nobody watched.
struct AudienceCoverBadge: View {
    let work: String
    var size: CGFloat = 22
    @State private var entry: AudienceStore.Entry

    init(work: String, size: CGFloat = 22) {
        self.work = work
        self.size = size
        _entry = State(initialValue: AudienceStore.shared.entry(work))
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if audienceLineupsVisible, let summary = entry.summary, !summary.people.isEmpty {
                AudienceStack(summary: summary, size: size, ring: .white.opacity(0.92), shadow: true)
                    .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .bottomLeading)))
            }
        }
        .animation(.spring(duration: 0.4, bounce: 0.25), value: entry.summary)
        .onAppear { if audienceLineupsVisible { AudienceStore.shared.want(work) } }
        .onChange(of: audienceLineupsVisible) { _, visible in if visible { AudienceStore.shared.want(work) } }
        .allowsHitTesting(false)
    }
}

/// Asks for a title's line-up and hands it to a view that can't observe it itself (Discover's toolbar).
struct AudienceReader: View {
    let work: String
    let changed: (Audience.Summary?) -> Void
    @State private var entry: AudienceStore.Entry

    init(work: String, changed: @escaping (Audience.Summary?) -> Void) {
        self.work = work
        self.changed = changed
        _entry = State(initialValue: AudienceStore.shared.entry(work))
    }

    var body: some View {
        Color.clear
            .onAppear { AudienceStore.shared.want(work) }
            .onChange(of: entry.summary, initial: true) { _, summary in changed(summary) }
            .accessibilityHidden(true)
    }
}

/// On a title's page: the line-up and who watched, opening the Audience page.
struct AudienceRow: View {
    let item: TMDBCatalog.Item
    @State private var entry: AudienceStore.Entry

    init(item: TMDBCatalog.Item) {
        self.item = item
        _entry = State(initialValue: AudienceStore.shared.entry(item.key))
    }

    var body: some View {
        ZStack {
            if audienceTitlePageVisible, let summary = entry.summary, summary.count > 0 {
                RouteLink { AudienceView(item: item) } label: {
                    HStack(spacing: 10) {
                        AudienceStack(summary: summary, size: Self.size, ring: .white.opacity(0.9))
                        Text(Self.caption(summary)).font(.system(size: Self.font, weight: .medium)).lineLimit(1)
                        Image(systemName: "chevron.forward").font(.system(size: Self.font * 0.85, weight: .semibold)).opacity(0.55)
                    }
                    .padding(.vertical, 5).padding(.leading, 5).padding(.trailing, 14)
                    #if !os(tvOS)
                    .glassSurface(.regular, in: Capsule())
                    .contentShape(Capsule())
                    #endif
                }
                #if os(tvOS)
                .buttonStyle(.bordered).buttonBorderShape(.capsule)
                #else
                .buttonStyle(.plain)
                #endif
                .accessibilityIdentifier("discover.detail.audience")
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.3), value: entry.summary)
        // Off, the row asks for nothing; turned back on while the page is open, it asks then (#6494, Kieux).
        .onAppear { if audienceTitlePageVisible { AudienceStore.shared.want(item.key) } }
        .onChange(of: audienceTitlePageVisible) { _, visible in if visible { AudienceStore.shared.want(item.key) } }
    }

    #if os(tvOS)
    static let size: CGFloat = 40, font: CGFloat = 26
    #else
    static let size: CGFloat = 26, font: CGFloat = 13
    #endif

    /// "Ann watched", "Ann and Bo watched", "Ann and 11 others watched".
    static func caption(_ summary: Audience.Summary) -> String {
        let names = summary.people.map(\.shownName)
        switch (summary.count, names.count) {
        case (_, 0): return L10n.text("People who watched: %lld", summary.count)
        case (1, _): return L10n.text("%@ watched", names[0])
        case (2, 2...): return L10n.text("%@ and %@ watched", names[0], names[1])
        default: return L10n.text("%@ and %lld others watched", names[0], summary.count - 1)
        }
    }
}

/// One person on the Audience page: their picture ringed with how far they got (gold for Pro, a check once finished),
/// their name, the episode or share of the movie, and when. Core is violet with sparkles instead.
struct AudiencePersonCell: View {
    let person: Audience.Person
    let isShow: Bool
    #if os(tvOS)
    private let avatar: CGFloat = 130, ring: CGFloat = 6, name: CGFloat = 24, detail: CGFloat = 20
    #else
    private let avatar: CGFloat = 64, ring: CGFloat = 3.5, name: CGFloat = 14, detail: CGFloat = 11.5
    #endif

    private var progress: Double { min(1, max(0, (person.progress ?? 0) / 100)) }
    private var tint: AnyShapeStyle {
        AudienceAvatar.tierStyle(person)
            ?? AnyShapeStyle(LinearGradient(colors: [Color(red: 0.45, green: 0.7, blue: 1), Color(red: 0.3, green: 0.9, blue: 0.85)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(.white.opacity(0.14), lineWidth: ring)
                Circle().trim(from: 0, to: max(0.02, progress))
                    .stroke(tint, style: StrokeStyle(lineWidth: ring, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                AudienceAvatar(person: person, size: avatar)
            }
            .frame(width: avatar + ring * 3.4, height: avatar + ring * 3.4)
            .overlay(alignment: .bottomTrailing) {
                if person.finished {
                    Image(systemName: "checkmark")
                        .font(.system(size: avatar * 0.15, weight: .black))
                        .foregroundStyle(person.isPro ? MemberCard.ink : person.isCore ? MemberCard.violetInk : .black)
                        .frame(width: avatar * 0.3, height: avatar * 0.3)
                        .background(tint, in: Circle())
                        .overlay { Circle().strokeBorder(.black.opacity(0.35), lineWidth: 1) }
                        .offset(x: -ring * 0.4, y: -ring * 0.4)
                }
            }
            HStack(spacing: 3) {
                if person.isPro {
                    Image(systemName: "crown.fill").font(.system(size: name * 0.7)).foregroundStyle(MemberCard.gold)
                } else if person.isCore {
                    Image(systemName: "sparkles").font(.system(size: name * 0.75, weight: .semibold)).foregroundStyle(MemberCard.violet)
                }
                Text(person.shownName).font(.system(size: name, weight: .semibold)).lineLimit(1)
            }
            VStack(spacing: 1) {
                Text(detailText).font(.system(size: detail, weight: .medium)).foregroundStyle(.white.opacity(0.75))
                if let last = person.last {
                    Text(Date(timeIntervalSince1970: last), format: .relative(presentation: .named))
                        .font(.system(size: detail)).foregroundStyle(.white.opacity(0.45))
                }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        #if os(tvOS)
        .padding(14)
        #endif
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// "S1 · E3" for a show, "Finished" or "45%" for a movie.
    private var detailText: String {
        if isShow, let season = person.season, let episode = person.episode {
            return L10n.text("S%lld · E%lld", season, episode)
        }
        if person.finished { return L10n.text("Finished") }
        return progress.formatted(.percent.precision(.fractionLength(0)))
    }
}

#if os(tvOS)
/// Apple TV focus for a person on the Audience page and a recommendation card on a profile: a light glass plate
/// with a white rim behind the label, lifted. `.cardButton()`'s borderless style only lifts a label's poster, and a
/// person cell has none (its face and ring are drawn), so focus did not show at all. The plate sits `inset` outside
/// the label, so focusing it moves nothing around it.
struct AudienceTVFocusStyle: ButtonStyle {
    var corner: CGFloat = 30
    var inset: CGFloat = 16
    var scale: CGFloat = 1.08
    func makeBody(configuration: Configuration) -> some View { Plate(configuration: configuration, style: self) }
    private struct Plate: View {
        let configuration: ButtonStyleConfiguration
        let style: AudienceTVFocusStyle
        @Environment(\.isFocused) private var focused
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: style.corner, style: .continuous)
            configuration.label
                .background {
                    ZStack {
                        if focused {
                            Color.clear.glassSurface(.regular.tint(.white.opacity(0.22)), in: shape)
                            shape.strokeBorder(.white.opacity(0.6), lineWidth: 2.5)
                        }
                    }
                    .padding(-style.inset)
                }
                .scaleEffect(configuration.isPressed ? 0.97 : focused ? style.scale : 1)
                .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 22, y: 12)
                .animation(.easeOut(duration: 0.18), value: focused)
        }
    }
}

/// The top of an Audience page or profile on the TV: the first thing on the page to take focus, lifting while it has it,
/// so the page opens at its top and Up from the rows below always scrolls back to it.
struct AudienceTopFocus: ViewModifier {
    var scale: CGFloat = 1.04
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focusable()
            .focused($focused)
            .scaleEffect(focused ? scale : 1)
            .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 24, y: 14)
            .animation(.easeOut(duration: 0.18), value: focused)
    }
}
#endif

/// The title's art, blurred and darkened, behind the whole Audience page. The darkening is strongest at the very
/// top, where the navigation bar's white title and back button sit: at the old 0.25 a light avatar washed them
/// out (#10461), so the top band now starts at 0.6 and eases back to the page's usual falloff.
struct AudienceBackdrop: View {
    let url: URL?
    var body: some View {
        ZStack {
            Color.black
            // No placeholder symbol: blurred over the whole page it was a grey square in the middle of the screen, over
            // the profile's points on Apple TV, until the picture came, and for good when there is none.
            PosterImage(url: url, symbol: nil)
                .scaleEffect(1.3)
                .blur(radius: 60, opaque: true)
                .opacity(0.85)
            LinearGradient(stops: [.init(color: .black.opacity(0.6), location: 0),
                                   .init(color: .black.opacity(0.35), location: 0.18),
                                   .init(color: .black.opacity(0.55), location: 0.55),
                                   .init(color: .black.opacity(0.85), location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
