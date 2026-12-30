#if os(iOS)
import SwiftUI
import TVCore
import UIKit

/// Lays the player's real controls out by a script, behind the app's own page, in the kinds of place a layout has to work
/// in, and says where each part went and what looks wrong. So the assistant can change a layout without seeing it.
@MainActor enum PlayerLayoutTrial {
    struct Scene { let name: String, size: CGSize, state: PlayerControlsState }

    static var film: PlayerControlsState {
        var film = PlayerControlsState()
        film.shown = true; film.transport = true; film.bottom = .timeline; film.skipStep = 10; film.showsTags = true
        film.title = PlayerTitleText(name: "A Film With a Fairly Long Name")
        film.seek = .init(visible: true); film.speed = .init(chosen: 1, playing: 1, boosted: false, limit: nil)
        film.danmaku = true; film.subtitles = true; film.rotated = false; film.pip = .init(active: false, canStart: true)
        return film
    }

    static let leaves = PlayerControlsController.Leaves(
        status: AnyView(Text("12:34").padding(.horizontal, 10).frame(height: 44)), titleStatus: AnyView(Text("12:34").padding(6)),
        playOn: AnyView(Color.clear.frame(width: 44, height: 44)), logo: AnyView(Text("Logo").font(.title)), tags: AnyView(Text("4K HDR")),
        replay: AnyView(Color.clear.frame(height: 50)))

    static var scenes: [Scene] {
        func scene(_ name: String, _ size: CGSize, _ change: (inout PlayerControlsState) -> Void = { _ in }) -> Scene {
            var state = film
            state.upright = size.height > size.width; state.landscapePhone = !state.upright
            change(&state)
            return Scene(name: name, size: size, state: state)
        }
        func series(_ state: inout PlayerControlsState) { state.next = .init(title: "Next", busy: false); state.episodes = true; state.fullScreen = false }
        let sideways = CGSize(width: 750, height: 381), upright = CGSize(width: 402, height: 778)
        return [
            scene("sideways", sideways, series), scene("upright", upright, series), scene("small_upright", CGSize(width: 320, height: 548), series),
            scene("in_page", CGSize(width: 402, height: 226)) {
                // What the player never offers in a page (`MobilePlayerView.controlsState`).
                $0.upright = true; $0.landscapePhone = false; $0.inline = true; $0.danmaku = nil; $0.subtitles = nil; $0.fullScreen = false
            },
            scene("live_sideways", sideways) {
                $0.live = true; $0.bottom = .live; $0.channelSteps = true; $0.channels = true; $0.guide = true; $0.speed = nil; $0.skipStep = nil
                $0.favorite = .init(on: false, channel: "One")
            },
            scene("loading", sideways) { $0.transport = false; $0.bottom = .none },
            scene("pad", CGSize(width: 1180, height: 780), series),
        ]
    }

    /// `only`: that scene, with every part's place; otherwise all of them and only what looks wrong.
    static func report(_ source: LayoutProject, only: String? = nil) async throws -> [String: JSONValue?] {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else {
            return ["not_tested": .str("Yingxia has no window now, so where things go wasn't tested; the script itself runs.")]
        }
        var problems: [String] = [], hidden: [String: JSONValue] = [:], places: JSONValue?
        if let failed = try await PlayerLayoutScript.failingTouch(source, page: .player) { problems.append("A button or gesture fails when it is touched: \(failed.localizedDescription)") }
        for scene in scenes where only == nil || scene.name == only {
            let found = try await parts(scene, source, in: window), usual = try await parts(scene, nil, in: window)
            let bounds = CGRect(origin: .zero, size: scene.size), usually = overlaps(usual)
            for (name, frame) in found.sorted(by: { $0.key < $1.key }) where !bounds.insetBy(dx: -1, dy: -1).contains(frame) { problems.append("\(scene.name): \(name) is partly outside the screen") }
            problems += overlaps(found).subtracting(usually).sorted().map { "\(scene.name): \($0) overlap" }
            let left = Set(usual.keys).subtracting(found.keys).sorted()
            if !left.isEmpty { hidden[scene.name] = .list(left.map(JSONValue.str)) }
            if only != nil {
                places = .obj(["width": .num(Double(scene.size.width)), "height": .num(Double(scene.size.height)), "parts": .object(found.mapValues { frame in
                    .list([frame.minX, frame.minY, frame.width, frame.height].map { .num(Int($0.rounded())) })
                })])
            }
        }
        return ["problems": .list(problems.prefix(25).map(JSONValue.str)), "more_problems": problems.count > 25 ? .num(problems.count - 25) : nil,
                "not_shown": hidden.isEmpty ? nil : .object(hidden), "places": places]
    }

    /// Pairs of parts that lie on each other.
    private static func overlaps(_ parts: [String: CGRect]) -> Set<String> {
        let all = parts.sorted { $0.key < $1.key }
        var pairs: Set<String> = []
        for (index, one) in all.enumerated() {
            for other in all[(index + 1)...] {
                let shared = one.value.intersection(other.value)
                if !shared.isNull, shared.width > 3, shared.height > 3 { pairs.insert("\(one.key) and \(other.key)") }
            }
        }
        return pairs
    }

    /// Where a script, or with nil the standard arrangement, puts the parts of a scene.
    private static func parts(_ scene: Scene, _ source: LayoutProject?, in window: UIWindow) async throws -> [String: CGRect] {
        let controller = PlayerControlsController(clock: PlayerClock())
        controller.usesLayouts = source != nil
        controller.trying = source
        controller.view.frame = CGRect(origin: .zero, size: scene.size)
        controller.view.isUserInteractionEnabled = false
        controller.view.accessibilityElementsHidden = true
        // Behind everything: only its measures count.
        window.insertSubview(controller.view, at: 0)
        defer { controller.stop(); controller.view.removeFromSuperview() }
        controller.apply(scene.state, leaves: leaves)
        var waited = 0
        while source != nil, !controller.layoutReady, controller.tryFailure == nil, waited < 200 { try await Task.sleep(for: .milliseconds(10)); waited += 1 }
        if let failure = controller.tryFailure { throw failure }
        guard source == nil || controller.layoutReady else { throw PlayerLayoutError.slow }
        // The hosted views measure themselves on a later turn.
        try await Task.sleep(for: .milliseconds(20))
        controller.view.setNeedsLayout()
        return controller.places.filter { !["reported", "topShade", "bottomShade"].contains($0.key) && $0.value.width > 0 && $0.value.height > 0 }
    }
}
#endif
