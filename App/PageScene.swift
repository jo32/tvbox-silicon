#if os(iOS)
import CoreMotion
import SwiftUI
import TVCore

/// A page drawn in 3D by a layout project's script (website/src/pages/native.ts runs it, ScriptAssets/layouts/guide.md explains
/// it). The script gets `source`'s data and asks it for more; a tap comes back as the id of something in that data.
struct PageScene: UIViewRepresentable {
    let project: LayoutProject
    let entry: String
    let source: PageData
    let dark: Bool
    /// What the bars cover.
    let safe: EdgeInsets
    /// It has to be made anew: another scene was in its place.
    let freed: @MainActor () -> Void
    /// Whether the page painted itself dark or light; nil when it leaves the app's own background.
    let night: @MainActor (Bool?) -> Void
    let ready: @MainActor () -> Void
    let failed: @MainActor (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var still

    func makeUIView(context: Context) -> SceneView { SceneView(project: project, entry: entry, source: source, freed: freed, night: night, ready: ready, failed: failed) }
    func updateUIView(_ view: SceneView, context: Context) { view.show(data: source.value, dark: dark, still: still, safe: safe) }
    static func dismantleUIView(_ view: SceneView, coordinator: ()) { view.close() }

    final class SceneView: UIView {
        private let film: RecapFilmView, project: LayoutProject, entry: String, source: PageData
        private let failed: @MainActor (String) -> Void, night: @MainActor (Bool?) -> Void
        private var data: JSONValue?, look: Look?, opened = false, over = false
        private var asking: [Int: Task<Void, Never>] = [:]
        private var followed: [Int: JSONValue?] = [:]
        /// When someone last touched it or pressed one of its buttons. Only then, or soon after, when what was thrown comes to rest, can it open,
        /// play or change something: a script can't take the viewer elsewhere, or play, by itself. Over the video it isn't touched at all.
        private var touched = -Double.infinity
        private static let moment = 5.0
        private var mayAct: Bool { source.page == .player || CACurrentMediaTime() - touched < Self.moment }
        private var place: CGRect?, moment: [Double]?
        /// How the device is tilted (`page.tilt`, #11738): gravity on the screen, x right and y down, each
        /// -1...1, smoothed here so a script can lean things by it without jitter. Told only when it moves
        /// enough to see, and the sensors run only while the scene is on screen and not resting.
        private var sensors: CMMotionManager?
        private var tilt = CGPoint(x: 0, y: 1), toldTilt: CGPoint?, resting = false
        private struct Look: Equatable { var dark: Bool, still: Bool, safe: EdgeInsets }

        /// `clear`: what is under it is seen where nothing is drawn.
        init(project: LayoutProject, entry: String, source: PageData, clear: Bool = false, freed: @escaping @MainActor () -> Void = {}, night: @escaping @MainActor (Bool?) -> Void = { _ in }, ready: @escaping @MainActor () -> Void, failed: @escaping @MainActor (String) -> Void) {
            self.project = project; self.entry = entry; self.source = source; self.failed = failed; self.night = night
            film = clear ? ClearFilmView() : RecapFilmView()
            // A page of its own is mostly words. One behind a page of views says when it has some (`words`).
            film.sharp = !clear
            super.init(frame: .zero)
            isMultipleTouchEnabled = false
            film.isUserInteractionEnabled = false
            film.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            film.ready = { ready() }
            film.freed = { freed() }
            film.failed = { [weak self] in self?.fail($0) }
            film.said = { [weak self] in self?.hear($0) }
            let assets = project.assets, named = source.named
            film.pictures = { url in
                guard url.host() == "layout.local" else { return nil }
                let path = String(url.path(percentEncoded: false).dropFirst())
                // The project's own pictures, by the kind LayoutProject admitted them under, whatever case the
                // file name spells it in ("shelf.PNG" is a PNG, not a JPEG).
                if let data = assets[path] { let kind = path.lowercased(); return (data, kind.hasSuffix(".png") ? "image/png" : kind.hasSuffix(".webp") ? "image/webp" : "image/jpeg") }
                // Only what the app put in the data: a script can't send anything anywhere by asking for a picture.
                guard let picture = named.find(url) else { return nil }
                if let load = picture.load { return await load().map { ($0, "image/jpeg") } }
                do {
                    let file = try await PosterFile.load(picture.url, headers: picture.headers)
                    guard file.data.count < 20 << 20 else { return nil }
                    file.keep()
                    return (file.data, "image/jpeg")
                } catch {
                    #if DEBUG
                    NSLog("PageScene: no cover from %@: %@", picture.url.host() ?? "", "\(error)")
                    #endif
                    return nil
                }
            }
            addSubview(film)
            addGestureRecognizer(sideways)
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        private func fail(_ reason: String) { guard !over else { return }; over = true; close(); failed(reason) }
        /// No frames for now, whatever the script asks for.
        func rest(_ on: Bool) { resting = on; film.rest(on); followTilt() }
        func close() { sensors?.stopDeviceMotionUpdates(); film.close(); over = true; asking.values.forEach { $0.cancel() }; asking = [:]; followed = [:] }

        /// The tilt sensors follow the scene: on while it is in a window and not resting, off otherwise,
        /// so a covered or closed page costs no battery for a value nobody sees.
        private func followTilt() {
            guard window != nil, opened, !resting, !over else { sensors?.stopDeviceMotionUpdates(); return }
            if sensors == nil { sensors = CMMotionManager() }
            guard let sensors, sensors.isDeviceMotionAvailable, !sensors.isDeviceMotionActive else { return }
            sensors.deviceMotionUpdateInterval = 1.0 / 30
            sensors.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
                guard let motion else { return }
                let gravity = (motion.gravity.x, motion.gravity.y)
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let down = Self.onScreen(gravity.0, gravity.1,
                                             orientation: window?.windowScene?.effectiveGeometry.interfaceOrientation ?? .portrait)
                    tilt.x += (down.x - tilt.x) * 0.35
                    tilt.y += (down.y - tilt.y) * 0.35
                    // A resting hand still trembles a little; only a move worth drawing is told.
                    if let toldTilt, abs(tilt.x - toldTilt.x) < 0.01, abs(tilt.y - toldTilt.y) < 0.01 { return }
                    toldTilt = tilt
                    send(["tilt": .array([.number(Double(tilt.x)), .number(Double(tilt.y))])])
                }
            }
        }

        /// A device-axes vector (x right, y up the portrait screen) on the screen as it's turned, y down,
        /// as the festival card reads it (`FestivalAtmosphere`).
        private static func onScreen(_ x: Double, _ y: Double, orientation: UIInterfaceOrientation) -> CGPoint {
            switch orientation {
            case .landscapeLeft: CGPoint(x: y, y: x)
            case .landscapeRight: CGPoint(x: -y, y: -x)
            case .portraitUpsideDown: CGPoint(x: -x, y: y)
            default: CGPoint(x: x, y: -y)
            }
        }

        // MARK: To the script

        private static func json(_ value: JSONValue) -> String { (try? JSONEncoder().encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "null" }
        private func send(_ fields: [String: JSONValue]) { film.send(Self.json(.object(fields.merging(["type": .string("film")]) { $1 }))) }
        private static func fields(_ look: Look) -> [String: JSONValue] {
            ["dark": .bool(look.dark), "still": .bool(look.still), "safe": .object(["top": .number(look.safe.top), "bottom": .number(look.safe.bottom), "left": .number(look.safe.leading), "right": .number(look.safe.trailing)])]
        }

        private var asked: (data: JSONValue, look: Look)?
        func show(data: JSONValue, dark: Bool, still: Bool, safe: EdgeInsets) { asked = (data, Look(dark: dark, still: still, safe: safe)); update() }
        override func didMoveToWindow() { super.didMoveToWindow(); if window == nil { followTilt() } else { update() } }
        private func update() {
            guard let asked, window != nil, !over else { return }
            let now = asked.look
            guard opened else {
                opened = true; data = asked.data; look = now
                var fields = Self.fields(now)
                fields["files"] = .object(project.files.mapValues(JSONValue.string)); fields["entry"] = .string(entry); fields["data"] = asked.data
                fields["dots"] = .number(traitCollection.displayScale)
                if let kept = source.kept { fields["kept"] = kept }
                if let place { fields["place"] = Self.place(place) }
                if let moment { fields["moment"] = .array(moment.map(JSONValue.number)) }
                film.open(Self.json(.object(fields)), from: URL(string: "https://layout.local/")!, scene: "pages")
                followTilt()
                return
            }
            if now != look { look = now; send(["look": .object(Self.fields(now))]) }
            if asked.data != data { data = asked.data; send(["data": asked.data]) }
            followTilt()
        }

        /// Behind a page of views: the room they leave for it, and where the song is.
        func show(place now: CGRect) { guard now != place else { return }; place = now; if opened { send(["place": Self.place(now)]) } }
        func show(moment now: [Double]) { guard now != moment else { return }; moment = now; if opened { send(["moment": .array(now.map(JSONValue.number))]) } }
        private static func place(_ rect: CGRect) -> JSONValue { .array([rect.minX, rect.minY, rect.width, rect.height].map { .number(Double($0)) }) }
        /// A finger in that room: `down`, `move`, `up` or `cancel`.
        func touch(_ name: String, _ point: CGPoint) {
            touched = CACurrentMediaTime()
            let time = JSONValue.number(CACurrentMediaTime() * 1000)
            send(name == "up" || name == "cancel" ? [name: .bool(true), "time": time] : [name: .array([.number(point.x), .number(point.y)]), "time": time])
        }

        // MARK: From the script

        private func hear(_ text: String) {
            guard let said = (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)))?.object else { return }
            if let id = said["unfollow"]?.int { followed[id] = nil }
            if let id = said["ask"]?.int, said["follow"] == .bool(true) { followed[id] = .some(nil); follow(id, said["name"]?.string ?? "", said["options"]?.object ?? [:]) }
            else if let id = said["ask"]?.int {
                asking[id] = Task { [weak self, source] in
                    let answer: [String: JSONValue]
                    do {
                        let name = said["name"]?.string ?? "", options = said["options"]?.object ?? [:]
                        if let here = try source.follow(name, options, changed: {}) { answer = ["value": here] } else { answer = ["value": try await source.answer(name, options)] }
                    }
                    catch { answer = ["error": .string(error.localizedDescription)] }
                    guard let self, !Task.isCancelled else { return }
                    self.asking[id] = nil
                    self.send(["answer": .object(answer.merging(["id": .number(Double(id))]) { $1 })])
                }
            }
            if let id = said["open"]?.string, mayAct { source.open(id) }
            if let name = said["run"]?.string, mayAct { source.run(.init(name: name, value: said["value"]?.number, text: said["text"]?.string)) }
            if said["haptic"] != nil { UISelectionFeedbackGenerator().selectionChanged() }
            if let list = said["targets"]?.array { describe(list) }
            if let kept = said["kept"] { source.kept = kept }
            if said["words"] != nil { film.sharp = true }
            if let dark = said["night"] { night(dark == .bool(true) ? true : dark == .bool(false) ? false : nil) }
            #if DEBUG
            if let words = said["log"]?.string { NSLog("PageScene: %@", words) }
            #endif
        }

        /// Tells it the answer now and whenever it changes; what isn't about this device is told once.
        private func follow(_ id: Int, _ name: String, _ options: [String: JSONValue]) {
            Task { [weak self, source] in
                let answer: [String: JSONValue]
                do {
                    let here = try source.follow(name, options, changed: { [weak self] in
                        Task { try? await Task.sleep(for: .milliseconds(250)); if let self, self.followed[id] != nil { self.follow(id, name, options) } }
                    })
                    if let here { answer = ["value": here] } else { answer = ["value": try await source.answer(name, options)] }
                } catch { answer = ["error": .string(error.localizedDescription)] }
                guard let self, let last = self.followed[id], last == nil || last != answer["value"] else { return }
                self.followed[id] = .some(answer["value"])
                self.send(["answer": .object(answer.merging(["id": .number(Double(id))]) { $1 })])
            }
        }

        /// The labelled things of the scene, as buttons for VoiceOver.
        private func describe(_ list: [JSONValue]) {
            accessibilityElements = list.compactMap { item in
                guard let item = item.object, let id = item["id"]?.int, let label = item["label"]?.string, let frame = item["frame"]?.array?.compactMap(\.number), frame.count == 4 else { return nil }
                let element = SceneButton(accessibilityContainer: self)
                element.accessibilityLabel = label; element.accessibilityTraits = .button
                element.accessibilityFrameInContainerSpace = CGRect(x: frame[0], y: frame[1], width: frame[2], height: frame[3])
                element.action = { [weak self] in self?.touched = CACurrentMediaTime(); self?.send(["press": .number(Double(id))]) }
                return element
            }
        }
        override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
            let turn: (Double, Double)
            switch direction {
            case .up: turn = (0, -1)
            case .down, .next: turn = (0, 1)
            case .previous: turn = (0, -1)
            case .left: turn = (1, 0)
            case .right: turn = (-1, 0)
            @unknown default: return false
            }
            send(["turn": .array([.number(turn.0), .number(turn.1)])])
            return true
        }
        private final class SceneButton: UIAccessibilityElement {
            var action: (() -> Void)?
            override func accessibilityActivate() -> Bool { action?(); return true }
        }

        // MARK: Fingers

        /// A finger that moves sideways turns what the script drew. iOS 26 also goes back when it moves right anywhere on a page,
        /// so swiping through books left the page; from the left edge it still goes back.
        private lazy var sideways: Sideways = {
            let pan = Sideways(target: nil, action: nil)
            pan.cancelsTouchesInView = false; pan.delegate = pan
            return pan
        }()
        private final class Sideways: UIPanGestureRecognizer, UIGestureRecognizerDelegate {
            private static let edge: CGFloat = 24
            override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
                super.touchesBegan(touches, with: event)
                if let window = view?.window, let place = touches.first?.location(in: window) {
                    let fromBack = view?.effectiveUserInterfaceLayoutDirection == .rightToLeft ? window.bounds.width - place.x : place.x
                    if fromBack < Self.edge { state = .failed }
                }
            }
            func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
                let speed = velocity(in: view)
                return abs(speed.x) > abs(speed.y)
            }
            func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
                guard #available(iOS 26.0, *) else { return false }
                return sequence(first: view as UIResponder?, next: { $0?.next }).contains { responder in
                    ((responder as? UIViewController)?.navigationController ?? responder as? UINavigationController)?.interactiveContentPopGestureRecognizer === other
                }
            }
        }
        private func send(_ name: String, _ touches: Set<UITouch>) {
            touched = CACurrentMediaTime()
            guard let place = touches.first?.location(in: self) else { return }
            send([name: .array([.number(place.x), .number(place.y)]), "time": .number((touches.first?.timestamp ?? 0) * 1000)])
        }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { send("down", touches) }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { send("move", touches) }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { touched = CACurrentMediaTime(); send(["up": .bool(true), "time": .number((touches.first?.timestamp ?? 0) * 1000)]) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { send(["cancel": .bool(true), "time": .number((touches.first?.timestamp ?? 0) * 1000)]) }
    }
}

/// Runs a 3D page behind the app's own, with a few made-up titles, so that a script with a mistake is known before it is used.
@MainActor enum PageSceneTrial {
    enum Outcome { case works, fails(String), untested(String) }
    /// The page on the screen gives way to a trial and waits here until all of them are over.
    static var running = false
    static func over() async { while running { try? await Task.sleep(for: .milliseconds(100)) } }
    static func run(_ project: LayoutProject, _ page: LayoutProject.Page) async -> Outcome {
        guard let entry = project.pages[page], let file = entry.drawnInSpace else { return .untested("It isn't a 3D page.") }
        guard RecapFilmView.isAvailable else { return .untested("This device can't draw 3D pages, so it shows the app's own.") }
        guard UIApplication.shared.applicationState == .active, let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else {
            return .untested("Yingxia isn't on the screen now, so the 3D page wasn't run.")
        }
        let data = PageData(page)
        var outcome: Outcome?
        let view = PageScene.SceneView(project: project, entry: file, source: data, ready: { outcome = outcome ?? .works }, failed: { outcome = .fails($0) })
        view.frame = window.bounds
        view.isUserInteractionEnabled = false; view.accessibilityElementsHidden = true
        window.insertSubview(view, at: 0)
        defer { view.close(); view.removeFromSuperview() }
        // Before anything loaded, as after a launch, then with titles.
        if entry.draw == .views { view.show(place: CGRect(x: 0, y: 116, width: view.bounds.width, height: 360)) }
        view.show(data: data.value, dark: true, still: false, safe: .init(top: 116, leading: 0, bottom: 90, trailing: 0))
        for _ in 0..<1000 where outcome == nil { try? await Task.sleep(for: .milliseconds(10)) }
        guard case .works? = outcome else { return outcome ?? .fails("The page didn't start within 10 seconds.") }
        data.sample()
        view.show(data: data.value, dark: true, still: false, safe: .init(top: 116, leading: 0, bottom: 90, trailing: 0))
        try? await Task.sleep(for: .milliseconds(600))
        return outcome ?? .works
    }
}
#endif
