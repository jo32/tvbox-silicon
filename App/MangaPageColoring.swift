import QuartzCore
import SwiftUI
import TVCore
#if canImport(UIKit)
import UIKit
#endif

/// What colours pages: a network on this device, downloaded the first time, or the image model behind the viewer's own API key.
enum MangaColoringEngine: String, CaseIterable, Identifiable {
    case device, service
    static let key = "manga.coloringEngine"
    var id: String { rawValue }
    var title: String { self == .device ? L10n.text("On This Device") : L10n.text("With My API Key") }
    static var current: MangaColoringEngine {
        return UserDefaults.standard.string(forKey: key).flatMap(MangaColoringEngine.init(rawValue:)) ?? .device
    }
}

/// The reader menu's choice between them. Changing it colours the page being read again.
struct MangaColoringEnginePicker: View {
    let coloring: MangaPageColoring
    @StoredSetting(MangaColoringEngine.key) private var engine = MangaColoringEngine.device
    var body: some View {
        Picker(L10n.text("AI Coloring"), selection: Binding(get: { engine }, set: { engine = $0; coloring.engineChanged() })) {
            ForEach(MangaColoringEngine.allCases) { Text($0.title).tag($0) }
        }
    }
}

/// AI Coloring in the reader: the page being read, and the one after it, in colour. Off each time a comic opens. On the
/// device nothing is sent anywhere; an API key's service is asked about once, since pages go to it and it charges the key.
@MainActor @Observable final class MangaPageColoring {
    enum Look { case working, colored(CGImage), plain }
    private(set) var on = false
    /// Shown under the page for a moment: why a page stayed black and white.
    private(set) var message: String?
    /// The question before the first page is sent, and what to do without a service.
    var asks = false
    var needsKey = false
    private(set) var looks: [String: Look] = [:]
    /// Pages known to be on disk or to need nothing, and pages that couldn't be fetched or coloured: not tried ahead again.
    @ObservationIgnored private var stored: Set<String> = []
    @ObservationIgnored private var skipped: Set<String> = []
    /// Pictures of pages that came on screen while they were being fetched to colour ahead, should that fetch fail.
    @ObservationIgnored private var arrived: [String: CGImage] = [:]
    /// Until when nothing is coloured ahead: memory ran short.
    @ObservationIgnored private var tight = Date.distantPast
    #if os(macOS)
    /// The Mac's word that memory is short; the other devices send the app a warning, which the reader passes on.
    @ObservationIgnored private var pressure: DispatchSourceMemoryPressure?
    #endif
    /// The page each kept look and each task is for.
    @ObservationIgnored private var places: [String: (chapter: Int, page: Int)] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored weak var reader: MangaReaderModel?
    private static let agreedKey = "manga.coloringAgreed"

    static var service: MangaColoring.Service? {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "qaMangaColor") { return MangaColoring.service(for: .apiKey(.openAI)) }
        #endif
        return MangaColoring.service(for: AgentSettings.connection)
    }

    func toggle() {
        if on { stop(); return }
        if MangaColoringEngine.current == .device { start(); return }
        guard let service = Self.service else { needsKey = true; return }
        if UserDefaults.standard.string(forKey: Self.agreedKey) == service.name { start() } else { asks = true }
    }
    func agree() {
        guard let service = Self.service else { return }
        UserDefaults.standard.set(service.name, forKey: Self.agreedKey)
        start()
    }
    func engineChanged() {
        let was = on
        stop(); looks = [:]; places = [:]; stored = []
        if was { toggle() }
    }
    private func start() {
        // The switch is a wish for the model too, also after a download that failed.
        if MangaColoringEngine.current == .device { Task { try? await AIUpscaleModels.shared.prepare(MangaColorModel.modelID, retry: true) } }
        skipped = []
        message = nil; looks = looks.filter { if case .colored = $0.value { true } else { false } }; on = true
        #if os(macOS)
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.memoryLow() } }
        source.resume()
        pressure?.cancel(); pressure = source
        #endif
        // After the pages on screen, which ask for themselves as this change reaches them.
        Task { try? await Task.sleep(for: .milliseconds(300)); ahead() }
    }
    func stop() {
        on = false
        #if os(macOS)
        pressure?.cancel(); pressure = nil
        #endif
        tasks.values.forEach { $0.cancel() }
        tasks = [:]
        Task { await MangaColorModel.shared.close() }
    }
    func dismissMessage() { message = nil }

    static func key(_ url: String, part: MangaPiece.Part, trim: Bool) -> String { "\(part.rawValue)|\(trim)|\(url)" }

    /// How far past the page being read a picture is kept in memory: the pages on screen and the ones the next turn shows.
    /// With an API key only the next page, which is what the viewer agreed to send.
    var reach: Int {
        guard MangaColoringEngine.current == .device, let reader else { return 1 }
        return reader.mode.singlePage ? (reader.showsTwo ? 3 : 1) : 2
    }
    /// Scrolled, the page before the one being read is often still partly on screen.
    var behind: Int { MangaColoringEngine.current == .device && reader?.mode.singlePage == false ? -1 : 0 }
    /// Coloured beyond that, onto disk only.
    private static let furthest = 4

    /// A page is on show: colours it unless it was, or is in colour already. Pages a list builds further ahead cost nothing.
    func show(_ image: CGImage, url: String, part: MangaPiece.Part, trim: Bool, chapter: Int, page: Int) {
        guard on, let reader, chapter == reader.position.chapter, (behind...reach).contains(page - reader.position.page) else { return }
        let key = Self.key(url, part: part, trim: trim)
        if tasks[key] != nil { arrived[key] = image }
        color(image, url: url, part: part, trim: trim, chapter: chapter, page: page)
    }

    /// Colours the next pages before they are turned to, in every reading mode: two facing pages are both on screen, and
    /// colouring only "the next page" left every turn waiting. One at a time and only while nothing else is being coloured,
    /// so the page on screen never queues behind these. With an API key no further than `reach`: a service charges for each.
    func ahead() {
        guard on, let reader else { return }
        let at = reader.position, device = MangaColoringEngine.current == .device, furthest = device ? Self.furthest : reach
        // Turned past before it was done.
        for (key, task) in tasks { if let place = places[key], place.chapter != at.chapter || !(behind...furthest).contains(place.page - at.page) { task.cancel() } }
        guard tasks.isEmpty, reader.pictureWidth > 0 else { return }
        let trim = MangaStore.shared.trimsMargins, reach = reach, roomy = MangaColorModel.free > 600 << 20
        // Short of memory, only what is on screen.
        for piece in reader.piecesAhead(tight.timeIntervalSinceNow > 0 ? onScreen.upperBound : furthest) {
            let key = Self.key(piece.url, part: piece.part, trim: trim), near = piece.page - at.page <= reach
            if looks[key] != nil || skipped.contains(key) || !near && (!roomy || stored.contains(key)) { continue }
            color(nil, url: piece.url, part: piece.part, trim: trim, chapter: at.chapter, page: piece.page)
            return
        }
    }

    /// Pages on screen, counted from the one being read.
    private var onScreen: ClosedRange<Int> { behind...(reader.map { $0.mode.singlePage && !$0.showsTwo } == true ? 0 : 1) }

    /// The system is short of memory: only the pages on screen stay, and nothing is coloured ahead for a minute.
    func memoryLow() {
        guard on, let at = reader?.position else { return }
        tight = Date(timeIntervalSinceNow: 60)
        let held = looks.count
        defer { Diagnostics.shared.record(.info, "manga", "memory short: \(held - looks.count) of \(held) colored pages let go") }
        for (key, place) in places where place.chapter != at.chapter || !onScreen.contains(place.page - at.page) {
            if let task = tasks[key] { task.cancel() } else { looks[key] = nil; places[key] = nil }
        }
        if tasks.isEmpty { Task { await MangaColorModel.shared.close() } }
    }

    /// `image` nil: a page ahead, taken from the reader once it is known not to be on disk.
    private func color(_ image: CGImage?, url: String, part: MangaPiece.Part, trim: Bool, chapter: Int, page: Int) {
        guard let reader else { return }
        let key = Self.key(url, part: part, trim: trim)
        guard looks[key] == nil, tasks[key] == nil else { return }
        let engine = MangaColoringEngine.current, service = engine == .service ? Self.service : nil
        guard engine == .device || service != nil else { return }
        looks[key] = .working
        places[key] = (chapter, page)
        let kept = (engine == .device ? MangaColorModel.modelID : "") + reader.renderKey(url) + "|" + Self.key("", part: part, trim: trim)
        let disk = engine == .device ? MangaColoredPages.device : .shared
        tasks[key] = Task {
            defer { tasks[key] = nil; arrived[key] = nil; ahead() }
            // Far ahead there is nothing to show yet: that it is on disk is enough.
            if !isNear(key), await Task.detached(priority: .utility, operation: { disk.has(kept) }).value { stored.insert(key); keep(nil, key); return }
            let saved = await Task.detached(priority: .userInitiated) { disk.image(kept) }.value
            if let saved { stored.insert(key); keep(.colored(saved), key); return }
            var page = image
            if page == nil { page = await reader.picture(url, part: part, chapter: chapter) ?? arrived[key] }
            guard let page else { if !Task.isCancelled { skipped.insert(key) }; keep(nil, key); return }
            guard await !Task.detached(priority: .userInitiated, operation: { MangaColoring.isColored(page) }).value else { stored.insert(key); keep(.plain, key); return }
            do {
                #if DEBUG
                if service != nil, UserDefaults.standard.bool(forKey: "qaMangaColor") {
                    // `-qaMangaColor 1`: a made-up colouring after 3 s, to see the sparkle and the reveal without a key.
                    try await Task.sleep(for: .seconds(3))
                    if let fake = MangaColoring.sample(page) { keep(.colored(fake), key) }
                    return
                }
                #endif
                let colored: CGImage
                if let service { colored = try await MangaColoring.color(page, with: service) } else {
                    let model = try await AIUpscaleModels.shared.prepare(MangaColorModel.modelID)
                    try Task.checkCancellation()
                    colored = try await MangaColorModel.shared.color(page, model: model)
                }
                // Shown first, unless it is far ahead: then the file is all there is of it.
                if !Task.isCancelled, isNear(key) { keep(.colored(colored), key) }
                await Task.detached(priority: .utility) { disk.keep(colored, kept) }.value
                stored.insert(key)
                if case .working = looks[key] { keep(isNear(key) && !Task.isCancelled ? .colored(colored) : nil, key) }
            } catch {
                looks[key] = nil
                // The model didn't arrive: its banner says why, with Try Again.
                if error is AIUpscaleError || error is URLError { stop(); return }
                guard let failure = error as? AgentFailure, failure.kind != .cancelled, !Task.isCancelled else { return }
                // One page that can't be coloured stays as it is; anything else would fail for every page after it too.
                if failure.kind == .unsupported, failure.status == nil {
                    skipped.insert(key)
                    // Said about the page being read, not one still to come.
                    if places[key]?.page == self.reader?.position.page { message = failure.message }
                    keep(.plain, key)
                } else { message = failure.message; stop() }
            }
        }
    }

    /// Held in memory: on screen, one turn on, or just left.
    private func isNear(_ key: String) -> Bool {
        guard let place = places[key], let at = reader?.position else { return false }
        return place.chapter == at.chapter && (-1...reach).contains(place.page - at.page)
    }

    private func keep(_ look: Look?, _ key: String) {
        looks[key] = look
        for old in looks.keys where (tasks[old] == nil || old == key) && !isNear(old) { looks[old] = nil; places[old] = nil }
    }
}

/// Over a page: sparkles while it is being coloured, then its colour spreading across it.
struct MangaColorLayer: View {
    let model: MangaReaderModel
    let image: CGImage
    let url: String
    let part: MangaPiece.Part
    let chapter: Int
    let index: Int
    @State private var spread: CGFloat = 0
    /// Seen in black and white: a page coloured before it was turned to is in colour from its first frame.
    @State private var waited = false
    @State private var store = MangaStore.shared

    var body: some View {
        let coloring = model.coloring, trim = store.trimsMargins
        let look = coloring.on ? coloring.looks[MangaPageColoring.key(url, part: part, trim: trim)] : nil
        let near = coloring.on && chapter == model.position.chapter && (coloring.behind...coloring.reach).contains(index - model.position.page)
        Color.clear
            .overlay {
                switch look {
                case .working:
                    MangaSparkle().transition(.opacity.animation(.easeOut(duration: 0.4))).onAppear { waited = true }
                case .colored(let picture):
                    Image(decorative: picture, scale: 1).resizable().interpolation(.high)
                        .modifier(MangaPageTint())
                        .mask { MangaColorEdge(spread: waited ? spread : 1) }
                        .onAppear {
                            guard waited, spread == 0 else { return }
                            if ContinuousMotion.reduced { withAnimation(.easeInOut(duration: 0.3)) { spread = 1 } }
                            else { withAnimation(.timingCurve(0.4, 0, 0.3, 1, duration: 1.5)) { spread = 1 } }
                        }
                        .onDisappear { spread = 0 }
                case .plain, nil: EmptyView()
                }
            }
            // A right-to-left reader mirrors its pages' layout; the sweep and its words aren't part of that.
            .environment(\.layoutDirection, .leftToRight)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: near) { if near { coloring.show(image, url: url, part: part, trim: trim, chapter: chapter, page: index) } }
    }
}

/// The colour's leading edge, soft and slanted, going from the top left to the bottom right.
private struct MangaColorEdge: View, @MainActor Animatable {
    var spread: CGFloat
    var animatableData: CGFloat { get { spread } set { spread = newValue } }
    var body: some View {
        if spread >= 1 { Color.black } else {
            let at = spread * 1.35
            LinearGradient(stops: [.init(color: .black, location: max(0, min(1, at - 0.35))), .init(color: .clear, location: max(0.0001, min(1, at)))],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .opacity(spread > 0 ? 1 : 0)
        }
    }
}

/// Glints drifting over a page while it is coloured, thrown by the render server, with a band of light going across. Under
/// Reduce Motion the page only says it is being coloured.
private struct MangaSparkle: View {
    var body: some View {
        ZStack {
            if ContinuousMotion.reduced { Color.black.opacity(0.12) } else { MangaSparkleLayers() }
            Label(L10n.text("Coloring…"), systemImage: "sparkles").font(.footnote.weight(.semibold)).foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 8).background(.black.opacity(0.6), in: Capsule())
        }
    }
}

#if os(macOS)
private struct MangaSparkleLayers: NSViewRepresentable {
    func makeNSView(context: Context) -> MangaSparkleView { MangaSparkleView() }
    func updateNSView(_ view: MangaSparkleView, context: Context) {}
}
#else
private struct MangaSparkleLayers: UIViewRepresentable {
    func makeUIView(context: Context) -> MangaSparkleView { MangaSparkleView() }
    func updateUIView(_ view: MangaSparkleView, context: Context) {}
}
#endif

private final class MangaSparkleView: MangaBookBase {
    private let glints = CAEmitterLayer(), band = CAGradientLayer()
    init() {
        super.init(frame: .zero)
        #if os(macOS)
        wantsLayer = true
        let root = layer!
        #else
        isUserInteractionEnabled = false
        let root = layer
        #endif
        root.masksToBounds = true
        band.colors = [CGColor(gray: 1, alpha: 0), CGColor(srgbRed: 0.75, green: 0.6, blue: 1, alpha: 0.35), CGColor(srgbRed: 0.5, green: 0.85, blue: 1, alpha: 0.3), CGColor(gray: 1, alpha: 0)]
        band.startPoint = CGPoint(x: 0, y: 0.3); band.endPoint = CGPoint(x: 1, y: 0.7)
        root.addSublayer(band)
        glints.emitterShape = .rectangle
        glints.emitterMode = .surface
        glints.renderMode = .additive
        glints.emitterCells = [CGColor(srgbRed: 1, green: 0.85, blue: 0.45, alpha: 1), CGColor(srgbRed: 0.7, green: 0.5, blue: 1, alpha: 1), CGColor(srgbRed: 0.4, green: 0.85, blue: 1, alpha: 1)].map { color in
            let cell = CAEmitterCell()
            cell.contents = Self.glint
            cell.birthRate = 16; cell.lifetime = 1.6; cell.lifetimeRange = 0.6
            cell.scale = 0.1; cell.scaleRange = 0.2; cell.scaleSpeed = 0.06
            cell.alphaSpeed = -0.6; cell.spin = 0.6; cell.spinRange = 1.2
            cell.velocity = 6; cell.velocityRange = 12; cell.emissionRange = .pi * 2
            cell.color = color
            return cell
        }
        root.addSublayer(glints)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    #if os(macOS)
    override func layout() { super.layout(); arrange() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    #else
    override func layoutSubviews() { super.layoutSubviews(); arrange() }
    #endif
    private func arrange() {
        guard bounds.width > 0 else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        glints.frame = bounds
        glints.emitterPosition = CGPoint(x: bounds.midX, y: bounds.midY); glints.emitterSize = bounds.size
        band.frame = CGRect(x: 0, y: 0, width: bounds.width * 0.7, height: bounds.height)
        CATransaction.commit()
        let sweep = CABasicAnimation(keyPath: "position.x")
        sweep.fromValue = -bounds.width * 0.4; sweep.toValue = bounds.width * 1.4
        sweep.duration = 2.2; sweep.repeatCount = .infinity; sweep.isRemovedOnCompletion = false
        band.add(sweep, forKey: "sweep")
    }
    /// A four-pointed glint.
    private static let glint: CGImage? = {
        guard let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        let centre = CGPoint(x: 32, y: 32)
        context.move(to: CGPoint(x: 32, y: 64))
        for point in [CGPoint(x: 64, y: 32), CGPoint(x: 32, y: 0), CGPoint(x: 0, y: 32), CGPoint(x: 32, y: 64)] { context.addQuadCurve(to: point, control: centre) }
        context.fillPath()
        return context.makeImage()
    }()
}

/// The reader's questions about AI Coloring, and what went wrong with a page.
struct MangaColoringPrompts: ViewModifier {
    let coloring: MangaPageColoring
    @State private var opensSettings = false
    func body(content: Content) -> some View {
        content
            #if DEBUG
            .task {
                guard UserDefaults.standard.bool(forKey: "qaMangaColor") else { return }
                try? await Task.sleep(for: .seconds(3))
                if !coloring.on { if MangaColoringEngine.current == .device { coloring.toggle() } else { coloring.agree() } }
            }
            #endif
            .alert(L10n.text("Color This Comic?"), isPresented: Binding(get: { coloring.asks }, set: { coloring.asks = $0 })) {
                Button(L10n.text("Color Pages")) { coloring.agree() }
                Button(L10n.text("Cancel"), role: .cancel) {}
            } message: {
                Text(L10n.text("The page you are reading and the next one are sent to %@ with your own API key, and it may charge you for every page. Colored pages are kept, so none is sent twice.",
                               MangaPageColoring.service?.name ?? ""))
            }
            .alert(L10n.text("AI Coloring Needs an API Key"), isPresented: Binding(get: { coloring.needsKey }, set: { coloring.needsKey = $0 })) {
                #if !os(tvOS)
                Button(L10n.text("Open Settings")) { opensSettings = true }
                #endif
                Button(L10n.text("Cancel"), role: .cancel) {}
            } message: {
                Text(L10n.text("Set up Settings › Assistant with an OpenAI or OpenRouter key. Other services there can chat but can't make pictures."))
            }
            #if !os(tvOS)
            .sheet(isPresented: $opensSettings) {
                NavigationStack {
                    AssistantSettingsView()
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { opensSettings = false } } }
                }
                #if os(macOS)
                .frame(minWidth: 520, minHeight: 560)
                #endif
            }
            #endif
    }
}
