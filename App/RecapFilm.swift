#if os(iOS)
import QuartzCore
import UIKit

/// Draws a recap film's 3D scenes with ThreeRT (three.js on Metal, no browser), under the recap's own page, which sends
/// where everything is, frame by frame. The scenes are the website's (website/src/recap/native.ts). The store's stage is
/// another such scene (App/StoreView.swift, website/src/store/native.ts).
@MainActor class RecapFilmView: UIView {
    /// Whether this build has it.
    static let isAvailable = ThreeRTLibrary.folder.map { FileManager.default.fileExists(atPath: $0.appending(path: "ThreeRT").path) } ?? false
    override class var layerClass: AnyClass { CAMetalLayer.self }
    /// It can't draw: the page is to be shown as in a browser.
    var failed: ((String) -> Void)?
    var ready: (() -> Void)?
    /// Another scene had taken ThreeRT over and is gone again: this one can be opened anew.
    var freed: (() -> Void)?
    /// Frames a second and the time each takes, once a second (QA).
    var measured: ((String) -> Void)?
    /// What a scene of its own says, as JSON.
    var said: ((String) -> Void)?
    /// Where a scene's pictures come from, instead of its own site: nil for one it may not have.
    typealias Pictures = @Sendable (URL) async -> (data: Data, type: String)?
    var pictures: Pictures?
    private var engine: RecapFilmEngine?
    private var scene = "film"
    private var drawable = CGSize.zero
    /// Drawn with every dot of the screen, for a scene with words in it: stretched from fewer they look out of focus beside
    /// the system's (#11959). It costs about twice as much, so a scene of objects alone goes without.
    var sharp = false { didSet { if sharp != oldValue { setNeedsLayout() } } }
    private var waiting: String?
    /// What was sent before the film had a size, and so a runtime, to hear it.
    private var early: [String] = []
    private var origin: URL?
    private var observers: [NSObjectProtocol] = []

    /// `film` is the page's own data, as JSON; `scene` the script that draws it.
    func open(_ film: String, from page: URL, scene: String = "film") {
        guard engine == nil else { return }
        self.scene = scene
        waiting = #"{"type":"film","open":"# + film + "}"
        origin = page
        setNeedsLayout()
    }
    func draw(_ shot: String) { engine?.draw(#"{"type":"film","draw":"# + shot + "}") }
    func send(_ event: String) { if let engine { engine.draw(event) } else if waiting != nil { early.append(event) } }
    func rest(_ on: Bool) { resting = on; engine?.visible(!on) }
    private var resting = false
    func close() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        engine?.close()
        engine = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // As sharp as the page's own film: two pixels a point on a phone, one and a half on an iPad.
        let scale: CGFloat = sharp ? min(3, max(1, traitCollection.displayScale)) : min(bounds.width, bounds.height) < 600 ? 2 : 1.5
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        guard size.width > 16, size.height > 16, let layer = layer as? CAMetalLayer else { return }
        if let engine {
            if size != drawable { drawable = size; engine.resize(size, scale: scale) }
        } else if let film = waiting, let origin {
            waiting = nil
            drawable = size
            layer.drawableSize = size
            layer.isOpaque = true
            start(film, origin: origin, layer: layer, size: size, scale: scale)
            early.forEach { engine?.draw($0) }
            early = []
        }
    }

    private func start(_ film: String, origin: URL, layer: CAMetalLayer, size: CGSize, scale: CGFloat) {
        let engine = RecapFilmEngine(layer: layer, origin: origin, scene: scene, pictures: pictures) { [weak self] event in
            Task { @MainActor in
                guard let self else { return }
                switch event {
                case .ready: self.ready?()
                case .failed(let reason): self.close(); self.failed?(reason)
                case .freed: self.close(); self.freed?()
                case .measured(let text): self.measured?(text)
                case .said(let text): self.said?(text)
                }
            }
        }
        self.engine = engine
        engine.start(film, size: size, scale: scale)
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak engine] _ in engine?.visible(false) },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self, weak engine] _ in MainActor.assumeIsolated { if self?.resting != true { engine?.visible(true) } } },
        ]
    }
}

/// The same over something else, a video: ThreeRT makes its layer opaque whenever its size changes.
final class ClearFilmView: RecapFilmView {
    private final class Layer: CAMetalLayer { override var isOpaque: Bool { get { false } set { super.isOpaque = false } } }
    override class var layerClass: AnyClass { Layer.self }
}

/// ThreeRT's calls (ios/Shell/threert.h), from the framework Scripts/build-apple-threert.sh makes. Loaded when a recap
/// first opens; a build without it, or a system that can't load it, shows the film as the website draws it.
private struct ThreeRTLibrary: @unchecked Sendable {
    typealias Problem = UnsafeMutablePointer<CChar>?
    typealias Sink = @convention(c) (UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void
    let setSink: @convention(c) (Sink, UnsafeMutableRawPointer?) -> Void
    let start: @convention(c) (UnsafeMutableRawPointer, Int32, Int32, Float, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Problem
    let eval: @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Problem
    let event: @convention(c) (UnsafePointer<CChar>, UnsafePointer<UInt8>?, Int) -> Problem
    let frame: @convention(c) (UnsafeMutablePointer<Bool>) -> Problem
    let resize: @convention(c) (Int32, Int32, Float) -> Problem
    let visible: @convention(c) (Bool) -> Problem
    let stop: @convention(c) () -> Void
    let free: @convention(c) (UnsafeMutablePointer<CChar>) -> Void
    let folder: URL

    static let folder = Bundle.main.privateFrameworksURL?.appending(path: "ThreeRT.framework")
    static let shared = ThreeRTLibrary()
    private init?() {
        guard let folder = Self.folder, let handle = dlopen(folder.appending(path: "ThreeRT").path, RTLD_NOW | RTLD_LOCAL) else { return nil }
        func find<T>(_ name: String, _ type: T.Type) -> T? { dlsym(handle, "threert_" + name).map { unsafeBitCast($0, to: type) } }
        guard let setSink = find("set_sink", (@convention(c) (Sink, UnsafeMutableRawPointer?) -> Void).self),
              let start = find("start", (@convention(c) (UnsafeMutableRawPointer, Int32, Int32, Float, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Problem).self),
              let eval = find("eval", (@convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Problem).self),
              let event = find("event", (@convention(c) (UnsafePointer<CChar>, UnsafePointer<UInt8>?, Int) -> Problem).self),
              let frame = find("frame", (@convention(c) (UnsafeMutablePointer<Bool>) -> Problem).self),
              let resize = find("resize", (@convention(c) (Int32, Int32, Float) -> Problem).self),
              let visible = find("visible", (@convention(c) (Bool) -> Problem).self),
              let stop = find("stop", (@convention(c) () -> Void).self),
              let free = find("free", (@convention(c) (UnsafeMutablePointer<CChar>) -> Void).self) else { return nil }
        self.folder = folder
        (self.setSink, self.start, self.eval, self.event, self.frame, self.resize, self.visible, self.stop, self.free) = (setSink, start, eval, event, frame, resize, visible, stop, free)
    }
}

/// The one thread ThreeRT's pages live on; it holds one page at a time.
private final class RecapFilmThread: Thread, @unchecked Sendable {
    static let shared: RecapFilmThread = {
        let thread = RecapFilmThread()
        thread.name = "recap-film"
        thread.qualityOfService = .userInteractive
        thread.stackSize = 8 << 20 // three.js builds its shaders recursively
        thread.start()
        return thread
    }()
    override func main() {
        RunLoop.current.add(Port(), forMode: .default)
        while true { autoreleasepool { _ = RunLoop.current.run(mode: .default, before: .distantFuture) } }
    }
    func post(_ work: @escaping @Sendable () -> Void) { perform(#selector(run(_:)), on: self, with: Box(work), waitUntilDone: false) }
    @objc private func run(_ box: Box) { box.work() }
    private final class Box: NSObject {
        let work: @Sendable () -> Void
        init(_ work: @escaping @Sendable () -> Void) { self.work = work }
    }
}

/// A page of ThreeRT. Everything but `init` happens on `RecapFilmThread`.
private final class RecapFilmEngine: NSObject, @unchecked Sendable {
    enum Event: Sendable { case ready, freed, failed(String), measured(String), said(String) }
    private var layer: CAMetalLayer?
    private let origin: URL
    private let scene: String
    private let pictures: RecapFilmView.Pictures?
    private let tell: @Sendable (Event) -> Void
    private var link: CADisplayLink?
    private var running = false
    private var native: ThreeRTLibrary! // from `start`
    private var broken = false
    private var closed = false
    private var idle = 0
    private var frames = 0, busy: CFTimeInterval = 0, since = CACurrentMediaTime()

    init(layer: CAMetalLayer, origin: URL, scene: String, pictures: RecapFilmView.Pictures?, tell: @escaping @Sendable (Event) -> Void) {
        self.layer = layer; self.origin = origin; self.scene = scene; self.pictures = pictures; self.tell = tell
    }

    /// The page ThreeRT holds: there is one, so the next takes its place, also when that opens before this one closed.
    nonisolated(unsafe) private static weak var current: RecapFilmEngine? // on `RecapFilmThread`
    /// The one whose place it took.
    nonisolated(unsafe) private static weak var before: RecapFilmEngine?

    func start(_ film: String, size: CGSize, scale: CGFloat) {
        RecapFilmThread.shared.post { [self] in
            guard !closed, let layer else { return }
            if let before = Self.current, before !== self { Self.current = nil; before.stop(); Self.before = before }
            Self.current = self
            guard let library = ThreeRTLibrary.shared else { return fail("ThreeRT can't be loaded") }
            native = library
            let scripts = ["runtime", "three", scene].compactMap { try? String(contentsOf: library.folder.appending(path: "\($0).js"), encoding: .utf8) }
            guard scripts.count == 3 else { return fail("The film's scripts are missing") }
            let boot = Self.json(["platform": "ios", "url": origin.absoluteString, "title": "Recap", "tune": "handheld", "resolution": Int(size.height),
                                  "game": ["slug": "recap", "title": "Recap", "input": [String: Any]()], "input": ["capabilities": [String](), "mode": "touch"]])
            library.setSink({ message, context in
                guard let message, let context else { return }
                Unmanaged<RecapFilmEngine>.fromOpaque(context).takeUnretainedValue().message(String(cString: message))
            }, Unmanaged.passUnretained(self).toOpaque())
            running = true
            guard check(native.start(Unmanaged.passUnretained(layer).toOpaque(), Int32(size.width), Int32(size.height), Float(scale), boot, scripts[0])),
                  check(native.eval(scripts[1], "three.js")), check(native.eval(scripts[2], "\(scene).js")), check(native.event(film, nil, 0)) else { return }
            // The link holds the engine until `close`.
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .current, forMode: .default)
            self.link = link
        }
    }
    func draw(_ event: String) {
        RecapFilmThread.shared.post { [self] in
            guard running, !broken else { return }
            idle = 0
            link?.isPaused = false
            check(native.event(event, nil, 0))
        }
    }
    func resize(_ size: CGSize, scale: CGFloat) {
        RecapFilmThread.shared.post { [self] in
            guard running, !broken else { return }
            check(native.resize(Int32(size.width), Int32(size.height), Float(scale)))
        }
    }
    func visible(_ on: Bool) {
        RecapFilmThread.shared.post { [self] in
            guard running, !broken else { return }
            link?.isPaused = !on
            check(native.visible(on))
        }
    }
    func close() { RecapFilmThread.shared.post { [self] in closed = true; stop() } }

    private func stop() {
        link?.invalidate()
        link = nil
        if running { native.stop() }
        running = false
        // The layer's last owner is the main thread.
        if let held = layer { nonisolated(unsafe) let held = held; DispatchQueue.main.async { withExtendedLifetime(held) {} } }
        layer = nil
        guard Self.current === self else { return }
        Self.current = nil
        if let before = Self.before, !before.closed { before.tell(.freed) }
        Self.before = nil
    }

    @objc private func tick() {
        guard running, !broken else { return }
        var presented = false
        let begin = CACurrentMediaTime()
        guard check(native.frame(&presented)) else { return }
        let now = CACurrentMediaTime()
        if presented { frames += 1; busy += now - begin; idle = 0 }
        if now - since > 1 {
            if frames > 0 { tell(.measured(String(format: "%.0f fps, %.1f ms", Double(frames) / (now - since), busy / Double(frames) * 1000))) }
            frames = 0; busy = 0; since = now
        }
        // Nothing asked for in a few seconds (the page below the film is up): no more frames until something is.
        idle += 1
        if idle > 600 { link?.isPaused = true }
    }

    private func message(_ text: String) {
        guard let message = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return }
        switch message["type"] as? String {
        case "film": tell(.ready)
        case "error": tell(.failed(message["message"] as? String ?? "The film stopped"))
        case "store", "page": tell(.said(text))
        case "fetch":
            guard let id = message["id"] as? Int else { return }
            if let pictures {
                guard let url = (message["url"] as? String).flatMap(URL.init(string:)) else { return reply(id, nil, nil) }
                Task { [weak self] in
                    let found = await pictures(url)
                    self?.reply(id, found?.data, found.flatMap { HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": $0.type]) })
                }
                return
            }
            // Only this site's own pictures.
            guard let text = message["url"] as? String, let url = URL(string: text), url.scheme == origin.scheme, url.host() == origin.host(), url.port == origin.port else { return reply(id, nil, nil) }
            // The scene asks for its own pictures: bound the wait and the answer, or one bad
            // address stalls the film and a huge body is handed to the native side whole.
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            URLSession.shared.dataTask(with: request) { [weak self] data, response, _ in
                let limit = 20 * 1024 * 1024
                if let data, data.count > limit { self?.reply(id, nil, nil) }
                else { self?.reply(id, data, response as? HTTPURLResponse) }
            }.resume()
        default: break
        }
    }
    private func reply(_ id: Int, _ data: Data?, _ response: HTTPURLResponse?) {
        RecapFilmThread.shared.post { [self] in
            guard running, !broken else { return }
            idle = 0
            link?.isPaused = false
            guard let data, let response else { check(native.event(Self.json(["type": "net", "id": id, "error": "No answer"]), nil, 0)); return }
            let event = Self.json(["type": "net", "id": id, "status": response.statusCode, "mime": response.mimeType ?? "image/jpeg", "url": response.url?.absoluteString ?? ""])
            // An empty body still needs an address: none means there is no body.
            check((data.isEmpty ? Data([0]) : data).withUnsafeBytes { native.event(event, $0.bindMemory(to: UInt8.self).baseAddress, data.count) })
        }
    }

    @discardableResult private func check(_ problem: UnsafeMutablePointer<CChar>?) -> Bool {
        guard let problem else { return true }
        let text = String(cString: problem)
        native.free(problem)
        broken = true
        // Not in the middle of the call that failed.
        RecapFilmThread.shared.post { [self] in stop() }
        fail(text)
        return false
    }
    private func fail(_ reason: String) { NSLog("RecapFilm: %@", reason); tell(.failed(reason)) }
    private static func json(_ object: [String: Any]) -> String { (try? JSONSerialization.data(withJSONObject: object)).map { String(decoding: $0, as: UTF8.self) } ?? "{}" }
}
#endif
