import CoreGraphics
import CoreText
import Foundation
import os
import SceneKit
import simd
import TVCore

/// One record on the shelf: a song in the queue.
struct TurntableRecord: Equatable, Sendable {
    /// Unique in the queue (a song can be in it twice).
    let id: String
    let title: String
    let artist: String
}

/// What the stage shows, set from the main thread; the render loop reads a copy each frame.
struct TurntableInputs: Equatable, Sendable {
    var records: [TurntableRecord] = []
    /// The song playing: the record that belongs on the platter.
    var current: Int?
    var playing = false
    var rotation = TurntableRotation.standard
    /// How far through the song, 0...1: where the stylus is between the lead-in and the run-out.
    var progress: Double = 0
    /// Whether the shelf is pulled out beside the deck.
    var browsing = true
    /// The deck keeps to the right with the shelf away: the lyrics fill the left.
    var aside = false
    /// The view's width over its height, and its height in points.
    var aspect: Double = 16.0 / 10.0
    var height: Double = 800
    /// The share of the view's height the controls cover at the top and at the bottom; the deck and the shelf keep clear of it.
    var top: Double = 0.08
    var bottom: Double = 0.2
}

/// The record player on the stage. Classic: the belt-drive deck under a smoked lid (turntable.glb). Walnut: an open deck
/// in walnut wood with a turned-metal platter (turntable-walnut.glb, built by Design/turntable/walnut.py). Both play
/// the same records from the same shelf; the viewer picks one in the player.
enum TurntableDeck: String, CaseIterable, Sendable {
    case classic, walnut, graphite

    /// The viewer's pick (UserDefaults).
    static let key = "music.turntable.deck"

    /// The deck on the stage until the viewer picks another: the wooden one.
    static let standard = TurntableDeck.walnut

    /// The deck's own model in the app; nil for the one in turntable.glb, which also holds the record and the sleeve.
    var resource: String? {
        switch self {
        case .classic: nil
        case .walnut, .graphite: "turntable-walnut"
        }
    }

    /// Where a deck's moving parts turn, from its build (Design/turntable/motion.py, walnut.py), in metres and degrees.
    struct Shape: Sendable {
        /// The record's place on the platter.
        var discCenter: SIMD3<Float>
        /// The tonearm lifted to cue, and resting in the groove (degrees about X; parked, it's at 0).
        var armRaised: Float
        var armLowered: Float
        /// The arm's swing at the lead-in groove (degrees about Y), and about how much further the run-out is.
        var leadInYaw: Float
        var runOutSwing: Float
        /// How far round the arm's swing is measured (degrees).
        var reach: Int
        /// The deck's box, its lid apart, for the framing.
        var low: SIMD3<Float>
        var high: SIMD3<Float>
        /// How briskly the arm lifts, swings and lowers, against the classic deck's 1.
        var armPace: Float = 1
    }

    var shape: Shape {
        switch self {
        case .classic:
            Shape(discCenter: SIMD3(-0.00831, 0.06398, 0.0074), armRaised: -4.5, armLowered: -0.511, leadInYaw: -10.502, runOutSwing: 16,
                  reach: 40, low: SIMD3(-0.205, 0, -0.2), high: SIMD3(0.205, 0.12, 0.19))
        case .walnut, .graphite:
            // Its pivot stands further from the platter, so the arm swings further round to reach the record: three
            // times as far to the lead-in. With no lid to wait for either, the arm moves that much more briskly, or the
            // needle would be slow to the record.
            Shape(discCenter: SIMD3(-0.05, 0.07913, 0), armRaised: -3.874, armLowered: 0.037, leadInYaw: -30.329, runOutSwing: 20.2,
                  reach: 62, low: SIMD3(-0.23, 0, -0.18), high: SIMD3(0.23, 0.118, 0.18), armPace: 3)
        }
    }
}

/// The Turntable player style's 3D stage: the turntable (Design/turntable/turntable.glb) on the right, the queue as a column of
/// record sleeves on the left. Picking a sleeve sends its record out of the sleeve onto the platter; the lid closes, the arm
/// swings in and the platter spins while the song plays; the arm follows the song from the lead-in to the run-out. When another
/// song starts, the record goes back into its sleeve first.
///
/// Everything moves in `advance(by:)`, called once a frame by SceneKit (or directly, to render stills).
final class TurntableStage: NSObject, SCNSceneRendererDelegate, @unchecked Sendable {
    // The classic deck's lid and stylus guard (Design/turntable/motion.py), in degrees.
    private static let lidClosed: Float = 54
    /// The lid pushed back past where it rests, nearly upright, while a record goes on or comes off: at rest it leans out
    /// over the platter, and a record lifted there would go through it.
    private static let lidWide: Float = -30
    /// A sleeve's thickness, as a share of its side.
    private static let sleeveDepth: Float = 0.06
    /// The light category of the glossy parts that face the camera (the lid, the record in flight): every light but the rim.
    private static let lidCategory = 1 << 4
    /// The shelf's light category: it has lights of its own (buildLights), and the deck's don't reach it.
    private static let shelfCategory = 1 << 5
    private static let guardOpen: Float = -74.716
    /// Sleeves are drawn smaller than the deck, so the column fits beside it; a record grows as it flies to the platter.
    private static let sleeveScale: Float = 0.62
    private static let loadDuration: Float = 2.0
    private static let unloadDuration: Float = 1.6

    let scene = SCNScene()
    let cameraNode = SCNNode()

    /// How much of the stage is moving. Moving: the shelf, the camera, the lid, the arm or a record in flight. Spinning: only
    /// the platter turns (a song plays, everything else at rest), so the shelf's caption stays put. Still: nothing to draw that
    /// isn't on screen already (paused and settled), so the view stops drawing until something changes; any input wakes it.
    enum Pace: Sendable { case moving, spinning, still }
    /// Hears the pace change, on the main thread.
    var onPace: (@MainActor (Pace) -> Void)?
    /// Lighter drawing for a phone or tablet's battery: no ambient-occlusion or bloom passes and a smaller, softer-sampled
    /// shadow map. The deck looks the same at a glance; each frame costs far less.
    private let light: Bool
    /// What the last frame found moving (the render loop's own).
    private var found = Pace.moving
    /// Frames in a row with nothing moving, before the stage calls itself still.
    private static let calmFrames = 12

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private struct State {
        var pace = Pace.moving
        var calm = 0
        var inputs = TurntableInputs()
        var covers: [String: CGImage] = [:]
        var coversVersion = 0
        /// The shelf's position, in records, and where a drag or scroll left it heading.
        var scroll: Double = 0
        var scrollTarget: Double = 0
        var dragging = false
        /// The shelf follows the song playing until the viewer moves it.
        var followsCurrent = true
        /// How far the viewer has turned the deck (degrees about it) and tipped the view (degrees, up is positive).
        var orbitYaw: Float = 0
        var orbitPitch: Float = 0
        /// The front sleeve's foot on screen (MusicTurntableNowPlaying's caption).
        var caption: (x: Double, y: Double, width: Double, alpha: Double) = (0.22, 0.7, 0.25, 0)
        /// The record on the platter and whether the arm is over it, as of the last frame (for `take(from:)`).
        var seated: String?
        var armOut = false
    }

    // The model.
    /// Which deck stands on the stage, and where its parts turn.
    let kind: TurntableDeck
    private let shape: TurntableDeck.Shape
    private let deck: SCNNode
    private let lid: SCNNode?
    private let tonearm: SCNNode?
    private let stylusGuard: SCNNode?
    private let platter: SCNNode?
    private let disc: SCNNode
    private let label: SCNMaterial?
    private let sleeveTemplate: SCNNode
    private let sleeveSize: SIMD3<Float>
    private let shelf = SCNNode()
    private let ground = SCNNode()
    private let key = SCNNode()
    private let glow = SCNNode()
    /// The Walnut deck's turned metal (platter, arm base, buttons): its sheen is a picture that keeps to the light.
    private var turned: [SCNMaterial] = []
    private var sheenTurn: Float = .nan
    /// Where the lights stand with the deck unturned; the viewer's turn takes them round with the camera (layoutCamera).
    private var keyRest = matrix_identity_float4x4
    private var glowRest = matrix_identity_float4x4
    /// Stylus radius on the record (metres from the spindle) for each swing of the arm, to place the arm by the song's progress.
    private var swingTable: [(yaw: Float, radius: Float)] = []

    // Motion, touched only by the render loop.
    private enum Deck: Equatable {
        case empty
        case loading(String, Float)
        case seated(String)
        case unloading(String, Float)
    }
    private var phase = Deck.empty
    /// The stage has yet to show its first record (#10323): the song already playing when the player opens
    /// starts seated on the platter, as `take(from:)` seats it when the deck is swapped, and only a change
    /// of song while the player is in front flies a record from its sleeve.
    private var opening = true
    private var lidAngle: Float = 0
    private var armYaw: Float = 0
    private var armPitch: Float = 0
    private var guardAngle: Float = 0
    private var platterAngle: Float = 0
    private var platterVelocity: Float = 0
    private var cameraPosition: SIMD3<Float>?
    private var cameraLook: simd_quatf?
    /// 0 with the shelf out, 1 with it put away.
    private var shelfSlide: Float = 0
    private var lastAspect: Float = 0
    /// Seconds left in which the framing moves quickly after a new shape of view (the phone turned either way): the deck,
    /// the shelf and its caption slide together to their new places, in step with the screen's own turn. The controls
    /// change with it (the upright stack becomes the sideways bar) and the room they leave comes a moment later, so this
    /// lasts a little longer than the turn.
    private var reshaping: Float = 0
    /// The shelf's place before the camera (across, up, depth) and its side, gliding with the framing.
    private var shelfPlace: SIMD4<Float>?
    /// The shape the renderer is drawing. While the phone turns, SwiftUI reports the new size and the room its new controls
    /// leave a few frames before the scene is drawn that shape: until it is, the stage keeps the old room (`settled`), or
    /// the records under the caption jumped for those frames.
    private var drawnAspect: Double?
    private var settled: (aspect: Double, top: Double, bottom: Double, height: Double)?
    /// A turn of the phone, seen from the renderer: SceneKit presents from its own thread, so its first picture in the new
    /// shape reached the screen a few frames before the main thread's update (still showing the old controls), squeezed
    /// into the old shape. The scene (and its caption) steps out from that first picture and fades back in once the turn
    /// is over, where the stage has meanwhile slid the deck and the shelf.
    private var drawnPortrait: Bool?
    private var turnHold: Float = 0
    private var turnFade: Float = 1
    /// The viewer's turn as shown: it follows `orbit` closely.
    private var shownOrbit = SIMD2<Float>(0, 0)
    /// The raised lid's box in the deck's space, for the framing, and the angle it was measured at.
    private var lidBox: (low: SIMD3<Float>, high: SIMD3<Float>, angle: Float)?
    /// The camera eases towards the same fit while the platter spins. Only the viewport, panels and lid change it.
    private struct Framing: Equatable {
        let aspect, top, bottom, lid: Float
        let beside: Bool
    }
    private var fitted: (framing: Framing, eye: SIMD3<Float>)?
    private var sleeves: [Int: SCNNode] = [:]
    private var sleeveIDs: [Int: String] = [:]
    /// Each sleeve's place in the column as last posed (its distance from the front, its lean, the caption's room).
    private var posed: [Int: SIMD3<Float>] = [:]
    private var appliedCovers = -1
    private var labelFor: String?
    private var labelHasCover = false
    /// The rim light takes the colour of the record on the deck.
    private var rimColor: CGColor? {
        didSet { glow.light?.color = rimColor.map { Self.brightened($0) } ?? CGColor(srgbRed: 1, green: 0.8, blue: 0.6, alpha: 1) }
    }
    private var lastTime: TimeInterval?
    /// A sleeve leans out of the column while its record leaves or comes home.
    private var lean: [String: Float] = [:]

    /// How far the model's sleeve is turned on the table: its spine runs from one corner to the next by (0.1248, -0.2826).
    private static let sleeveTurn = atan2(Float(0.1248), Float(0.2826))

    /// The box around a node's points, in its parent's space.
    private static func extent(of node: SCNNode) -> (SIMD3<Float>, SIMD3<Float>) {
        var low = SIMD3<Float>(repeating: .greatestFiniteMagnitude), high = -low
        let base = node.simdTransform
        node.enumerateHierarchy { item, _ in
            guard let source = item.geometry?.sources(for: .vertex).first, source.bytesPerComponent == 4,
                  source.usesFloatComponents else { return }
            // From the node to its parent: the node's own transform, then every one down to the item.
            var transform = base
            var chain: [SCNNode] = []
            var step: SCNNode? = item
            while let current = step, current !== node { chain.append(current); step = current.parent }
            for link in chain.reversed() { transform = transform * link.simdTransform }
            source.data.withUnsafeBytes { bytes in
                for index in 0..<source.vectorCount {
                    let at = source.dataOffset + index * source.dataStride
                    let point = SIMD3<Float>(bytes.load(fromByteOffset: at, as: Float.self),
                                             bytes.load(fromByteOffset: at + 4, as: Float.self),
                                             bytes.load(fromByteOffset: at + 8, as: Float.self))
                    let moved = transform * SIMD4(point, 1)
                    low = simd_min(low, SIMD3(moved.x, moved.y, moved.z))
                    high = simd_max(high, SIMD3(moved.x, moved.y, moved.z))
                }
            }
        }
        return low.x <= high.x ? (low, high) : (.zero, SIMD3(0.31, 0.003, 0.31))
    }

    /// `model`: turntable.glb, the classic deck with the record and the sleeve. `body`: another deck's own model, to stand
    /// in the classic one's place.
    init(model: GLBModel, deck kind: TurntableDeck = .classic, body: GLBModel? = nil, light: Bool = false) {
        self.light = light
        self.kind = kind
        shape = kind.shape
        let root = model.root
        // The record moves between the shelf and the deck, so it hangs from the scene, not the deck.
        disc = root.childNode(withName: "Record", recursively: true) ?? SCNNode()
        disc.removeFromParentNode()
        let sleeve = root.childNode(withName: "Record sleeve", recursively: true) ?? SCNNode()
        sleeve.removeFromParentNode()
        // Another deck takes the classic one's place: its parts are looked up in its own model.
        let stand: SCNNode
        if let body {
            root.childNode(withName: "Turntable", recursively: true)?.removeFromParentNode()
            root.addChildNode(body.root)
            stand = body.root
        } else {
            stand = root
        }
        func find(_ name: String) -> SCNNode? { stand.childNode(withName: name, recursively: true) }
        deck = find("Turntable") ?? SCNNode()
        lid = find("Dust cover")
        tonearm = find("Tonearm")
        stylusGuard = find("Stylus guard")
        platter = find("Platter")
        var print: SCNMaterial?
        disc.enumerateHierarchy { item, _ in
            if let material = item.geometry?.firstMaterial, material.name == "Record label print" { print = material }
        }
        label = print
        // The sleeve lies flat with its print facing up, modelled at an angle on the table: turned square (spine along the
        // depth, open side right), the template holds it centred on the origin. Its size comes from its points, as a box
        // around the turned sleeve's own box would be too big.
        sleeve.simdOrientation = simd_quatf(angle: Self.sleeveTurn, axis: [0, 1, 0]) * sleeve.simdOrientation
        let (low, high) = Self.extent(of: sleeve)
        sleeveSize = high - low
        sleeve.simdPosition -= (low + high) / 2
        sleeveTemplate = SCNNode()
        sleeveTemplate.addChildNode(sleeve)
        super.init()

        scene.background.contents = nil
        scene.rootNode.addChildNode(root)
        scene.rootNode.addChildNode(disc)
        scene.rootNode.addChildNode(shelf)
        disc.isHidden = true
        // The flying record turns its face to the camera, where the rim light's mirror image made it a white plate.
        disc.enumerateHierarchy { item, _ in item.categoryBitMask = Self.lidCategory }
        for node in [deck, disc] {
            node.enumerateHierarchy { item, _ in item.castsShadow = item.geometry?.firstMaterial?.blendMode != .alpha }
        }
        // The smoked lid: clearer than the model's, so the record shows through it, and glossy.
        lid?.enumerateHierarchy { item, _ in
            item.castsShadow = false
            // Out of the rim light's reach (buildLights): its mirror image on the lid was one blinding spot.
            item.categoryBitMask = Self.lidCategory
            item.renderingOrder = 10
            if let material = item.geometry?.firstMaterial, material.blendMode == .alpha {
                // Its opacity is the colour's alpha.
                material.diffuse.contents = CGColor(gray: 0.025, alpha: 0.38)
                // Not a mirror: at 0.06 the rim light reflected off it as one blinding spot once the deck was turned.
                material.roughness.contents = NSNumber(value: 0.2)
                material.metalness.contents = NSNumber(value: 0)
            }
        }
        sleeveTemplate.enumerateHierarchy { item, _ in item.castsShadow = false }
        if kind != .classic {
            dressWalnut()
            // No smoked lid over the record here: its label, lit directly, is toned down so a pale cover doesn't glare.
            label?.multiply.contents = CGColor(gray: 0.5, alpha: 1)
        }
        buildLights()
        buildCamera()
        measureSwing()
        poseDeck()
    }

    // MARK: Inputs (main thread)

    var inputs: TurntableInputs {
        get { lock.withLock { $0.inputs } }
        set {
            let changed = lock.withLock { state -> Bool in
                let old = state.inputs, followed = state.inputs.current
                state.inputs = newValue
                // A new song brings the shelf back to it, unless the viewer is holding it.
                if newValue.current != followed { state.followsCurrent = true }
                if state.followsCurrent, !state.dragging, let current = newValue.current { state.scrollTarget = Double(current) }
                state.scrollTarget = min(max(state.scrollTarget, 0), Double(max(0, newValue.records.count - 1)))
                return old != newValue
            }
            if changed { wake() }
        }
    }

    func setCover(_ image: CGImage, for id: String) {
        lock.withLock { state in
            state.covers[id] = image
            state.coversVersion += 1
        }
        wake()
    }

    /// Lets a cover go: sleeves far from the front of the shelf and from the song playing don't need theirs.
    func dropCover(_ id: String) {
        lock.withLock { _ = $0.covers.removeValue(forKey: id) }
    }

    /// Something changed: the view draws again (if it had stopped) until everything has settled.
    private func wake() {
        let stopped = lock.withLock { state -> Bool in
            state.calm = 0
            defer { state.pace = .moving }
            return state.pace != .moving
        }
        if stopped { report() }
    }

    /// Tells the view the pace it has now (read again on the main thread, as a wake may have come since).
    private func report() {
        DispatchQueue.main.async { [self] in
            let pace = lock.withLock { $0.pace }
            MainActor.assumeIsolated { onPace?(pace) }
        }
    }

    func hasCover(_ id: String) -> Bool { lock.withLock { $0.covers[id] != nil } }

    /// The record the shelf is showing in front, for the caption under it and the covers to load.
    var focused: Int { lock.withLock { Int($0.scrollTarget.rounded()) } }

    /// Where the caption goes under the sleeve in front, as shares of the view: the middle of the sleeve's foot across and
    /// down, and the sleeve's width across. Measured from the scene each frame.
    func captionPoint() -> (x: Double, y: Double, width: Double, alpha: Double) {
        lock.withLock { $0.caption }
    }

    /// A drag on the shelf by a number of records (positive moves to later songs).
    func drag(by records: Double) {
        lock.withLock { state in
            state.dragging = true
            state.followsCurrent = false
            let last = Double(max(0, state.inputs.records.count - 1))
            // Past either end the shelf gives a little, like a rubber band.
            var next = state.scroll + records
            if next < 0 { next = -sqrt(-next) * 0.35 } else if next > last { next = last + sqrt(next - last) * 0.35 }
            state.scroll = next
            state.scrollTarget = next
        }
        wake()
    }

    /// The drag ended, moving at a number of records a second: the shelf coasts and settles on a record.
    func endDrag(velocity: Double) {
        lock.withLock { state in
            state.dragging = false
            let last = Double(max(0, state.inputs.records.count - 1))
            let coast = state.scroll + max(-12, min(12, velocity * 0.32))
            state.scrollTarget = min(max(coast.rounded(), 0), last)
        }
        wake()
    }

    /// Turns the deck around (degrees; positive turns it to the left, as a hand pushing its right side away would) and tips
    /// the view up or down, within a range that keeps the deck in sight from above.
    func orbit(yaw: Double, pitch: Double) {
        lock.withLock { state in
            state.orbitYaw = (state.orbitYaw + Float(yaw)).truncatingRemainder(dividingBy: 360)
            state.orbitPitch = max(-26, min(30, state.orbitPitch + Float(pitch)))
        }
        wake()
    }

    /// Shows a record in front of the shelf.
    func focus(_ index: Int) {
        lock.withLock { state in
            state.followsCurrent = state.inputs.current == index
            state.scrollTarget = Double(min(max(index, 0), max(0, state.inputs.records.count - 1)))
        }
        wake()
    }

    /// What a node under the pointer belongs to.
    enum Target: Equatable {
        case sleeve(Int)
        case deck
    }

    func target(of node: SCNNode) -> Target? {
        var item: SCNNode? = node
        while let current = item {
            if let name = current.name, name.hasPrefix("sleeve#"), let index = Int(name.dropFirst(7)) { return .sleeve(index) }
            if current === deck || current === disc { return .deck }
            item = current.parent
        }
        return nil
    }

    // MARK: The frame

    func renderer(_ renderer: any SCNSceneRenderer, updateAtTime time: TimeInterval) {
        // After the loop stood still, the first frame moves one frame on, not by the time it stood.
        let step = lastTime.map { time - $0 > 0.25 ? 1.0 / 60 : Float(max(0, time - $0)) } ?? 1.0 / 60
        lastTime = time
        let viewport = renderer.currentViewport
        drawnAspect = viewport.width > 0 && viewport.height > 0 ? Double(viewport.width / viewport.height) : nil
        advance(by: step)
        // Moving again: at once. Calmer: after a dozen frames in a row, so one quiet frame mid-glide doesn't count.
        let found = found
        let changed = lock.withLock { state -> Bool in
            state.calm = found == .moving ? 0 : state.calm + 1
            let next = found == .moving ? .moving : state.calm >= Self.calmFrames ? found : state.pace
            guard next != state.pace else { return false }
            state.pace = next
            return true
        }
        if changed { report() }
    }

    /// Moves everything on by a time step (seconds).
    func advance(by dt: Float) {
        let state = lock.withLock { state -> State in
            // The shelf glides to where it's heading, unless a finger holds it.
            if !state.dragging {
                state.scroll += (state.scrollTarget - state.scroll) * Double(1 - exp(-dt * 9))
                if abs(state.scrollTarget - state.scroll) < 0.0005 { state.scroll = state.scrollTarget }
            }
            return state
        }
        var inputs = state.inputs
        if let drawnAspect {
            if abs(drawnAspect - inputs.aspect) <= inputs.aspect * 0.01 {
                settled = (inputs.aspect, inputs.top, inputs.bottom, inputs.height)
            } else if let settled, abs(drawnAspect - settled.aspect) <= settled.aspect * 0.01 {
                (inputs.top, inputs.bottom, inputs.height) = (settled.top, settled.bottom, settled.height)
            }
            inputs.aspect = drawnAspect
            let portrait = drawnAspect < 1
            if let drawnPortrait, drawnPortrait != portrait { turnHold = 0.32; turnFade = 0 }
            drawnPortrait = portrait
        }
        if turnHold > 0 { turnHold -= dt } else { turnFade = min(1, turnFade + dt / 0.3) }
        scene.rootNode.opacity = CGFloat(turnFade * turnFade * (3 - 2 * turnFade))
        let wanted = inputs.current.flatMap { inputs.records.indices.contains($0) ? inputs.records[$0].id : nil }
        if opening, !inputs.records.isEmpty {
            opening = false
            if phase == .empty, let wanted {
                phase = .seated(wanted)
                armYaw = yaw(for: Float(inputs.progress))
                armPitch = inputs.playing ? shape.armLowered : shape.armRaised
                guardAngle = Self.guardOpen
                if inputs.playing { platterVelocity = inputs.rotation.radiansPerSecond }
            }
        }

        let deckMoves = stepDeck(dt, wanted: wanted, inputs: inputs)
        let armMoves = stepArm(dt, inputs: inputs, wanted: wanted)
        let index = seatedID == wanted ? inputs.current : inputs.records.firstIndex { $0.id == seatedID }
        let viewMoves = layoutCamera(dt, inputs: inputs, orbit: SIMD2(state.orbitYaw, state.orbitPitch))
        let newCovers = appliedCovers != state.coversVersion
        layoutShelf(dt, scroll: Float(state.scroll), inputs: inputs, covers: state.covers, coversVersion: state.coversVersion)
        placeDisc(index: index, inputs: inputs, covers: state.covers)
        poseDeck()
        let caption = measureCaption(aspect: Float(max(0.3, min(3, inputs.aspect))))
        let seated: String? = if case .seated(let id) = phase { id } else { nil }
        let armOut = armYaw < -2
        lock.withLock {
            $0.caption = caption
            $0.seated = seated
            $0.armOut = armOut
        }
        let moving = deckMoves || armMoves || viewMoves || newCovers || state.dragging || state.scroll != state.scrollTarget
            || turnHold > 0 || turnFade < 1
        found = moving ? .moving : platterVelocity != 0 ? .spinning : .still
    }

    private var seatedID: String? {
        switch phase {
        case .empty: nil
        case .loading(let id, _), .seated(let id), .unloading(let id, _): id
        }
    }

    /// Moves the record, the lid and the platter on; whether the record or the lid is moving (the platter's turn is apart).
    private func stepDeck(_ dt: Float, wanted: String?, inputs: TurntableInputs) -> Bool {
        // A record goes on or comes off only with the arm parked and the lid all the way up.
        let lidUp = lid == nil || lidAngle < Self.lidWide + 3, armHome = armYaw > -0.6 && armPitch > -0.6
        switch phase {
        case .empty:
            if let wanted, lidUp, armHome { phase = .loading(wanted, 0) }
        case .loading(let id, let t):
            let next = t + dt / Self.loadDuration
            phase = next >= 1 ? .seated(id) : .loading(id, next)
        case .seated(let id):
            // Another song (or none): the arm comes home and the lid opens before the record goes back.
            if wanted != id, lidUp, armHome {
                phase = inputs.records.contains { $0.id == id } ? .unloading(id, 0) : .unloading(id, 1)
            }
        case .unloading(let id, let t):
            let next = t + dt / Self.unloadDuration
            if next >= 1 {
                phase = .empty
                lean[id] = nil
            } else {
                phase = .unloading(id, next)
            }
        }

        // The lid closes over a record that plays, once the needle is down; it opens for everything else.
        let seated: Bool = if case .seated(let id) = phase { id == wanted } else { false }
        let needleDown = abs(armPitch - shape.armLowered) < 0.25 && armYaw < -2
        let closeLid = seated && inputs.playing && needleDown
        let swapping: Bool = switch phase {
        case .empty: wanted != nil
        case .loading, .unloading: true
        case .seated(let id): id != wanted
        }
        // An open deck has no lid to wait for.
        let lidTarget = lid == nil ? 0 : closeLid ? Self.lidClosed : swapping ? Self.lidWide : 0
        // Eased like a damped hinge: quick to start, settling softly.
        lidAngle += (lidTarget - lidAngle) * (1 - exp(-dt * 5.5))
        if abs(lidTarget - lidAngle) < 0.05 { lidAngle = lidTarget }

        // The platter spins up quickly and runs down slowly.
        let spin = seated && inputs.playing && needleDown
        let target = spin ? inputs.rotation.radiansPerSecond : 0
        platterVelocity += (target - platterVelocity) * (1 - exp(-dt * (spin ? 3.5 : 1.1)))
        // Run down to a standstill: an easing never quite gets there, and the stage would never be still.
        if abs(target - platterVelocity) < 0.002 { platterVelocity = target }
        platterAngle = (platterAngle + platterVelocity * dt).truncatingRemainder(dividingBy: 2 * .pi)
        return swapping || lidAngle != lidTarget
    }

    /// Moves the arm and the stylus guard on; whether either is moving.
    private func stepArm(_ dt: Float, inputs: TurntableInputs, wanted: String?) -> Bool {
        let playingHere: Bool = if case .seated(let id) = phase { id == wanted } else { false }
        let yawTarget = playingHere ? yaw(for: Float(inputs.progress)) : 0
        let atYaw = abs(armYaw - yawTarget) < 0.35
        // Lift, swing, then lower: the arm only swings while raised.
        let pitchTarget: Float = if !atYaw { shape.armRaised } else if playingHere { inputs.playing ? shape.armLowered : shape.armRaised } else { 0 }
        let pace = shape.armPace
        armPitch = approach(armPitch, pitchTarget, rate: 9 * min(pace, 2), dt: dt)
        if abs(armPitch - shape.armRaised) < 0.4 || atYaw {
            // Eased: fast across the record, slow near where it's going.
            let distance = yawTarget - armYaw
            let speed = min(22 * pace, max(1.5 * pace, abs(distance) * 4 * min(pace, 2)))
            armYaw = approach(armYaw, yawTarget, rate: speed, dt: dt)
        }
        let guardTarget = armYaw < -1.5 ? Self.guardOpen : 0
        guardAngle = approach(guardAngle, guardTarget, rate: 240, dt: dt)
        return armPitch != pitchTarget || armYaw != yawTarget || guardAngle != guardTarget
    }

    // MARK: Posing

    private func poseDeck() {
        lid?.simdOrientation = simd_quatf(angle: radians(lidAngle), axis: [1, 0, 0])
        tonearm?.simdOrientation = simd_quatf(angle: radians(armYaw), axis: [0, 1, 0]) * simd_quatf(angle: radians(armPitch), axis: [1, 0, 0])
        stylusGuard?.simdOrientation = simd_quatf(angle: radians(guardAngle), axis: [1, 0, 0])
        if turned.isEmpty {
            platter?.simdOrientation = simd_quatf(angle: platterAngle, axis: [0, 1, 0])
        } else if sheenTurn != shownOrbit.x {
            // The light goes round with the camera (layoutCamera), and so does the sheen it draws on turned metal.
            sheenTurn = shownOrbit.x
            let turn = SCNMatrix4Mult(SCNMatrix4Mult(SCNMatrix4MakeTranslation(-0.5, -0.5, 0), SCNMatrix4MakeRotation(SCNFloat(radians(Self.sheenSign * sheenTurn)), 0, 0, 1)),
                                      SCNMatrix4MakeTranslation(0.5, 0.5, 0))
            for material in turned { material.diffuse.contentsTransform = turn }
        }
    }

    /// The record's place: in its sleeve, on its way, or on the platter turning with it.
    private func placeDisc(index: Int?, inputs: TurntableInputs, covers: [String: CGImage]) {
        guard let id = seatedID else {
            disc.isHidden = true
            return
        }
        disc.isHidden = false
        // The label shows the cover, once it has loaded.
        if labelFor != id || (!labelHasCover && covers[id] != nil) {
            let record = inputs.records.first { $0.id == id }
            label?.diffuse.contents = Self.labelPrint(covers[id] ?? Self.placeholder(record))
            rimColor = (covers[id] ?? Self.placeholder(record)).flatMap(Self.edgeColor)
            labelFor = id
            labelHasCover = covers[id] != nil
        }
        let onPlatter = deck.simdWorldTransform * Self.translation(shape.discCenter)
        let platterPose = Pose(onPlatter * Self.rotationY(platterAngle), scale: 1)
        let home = index.flatMap { sleevePose(index: $0) }

        switch phase {
        case .empty:
            return
        case .seated:
            apply(platterPose)
        case .loading(let id, let t):
            lean[id] = t < 0.5 ? smooth(t / 0.2) : smooth((1 - t) / 0.5)
            guard let home else { return apply(platterPose) }
            apply(flight(from: home, to: platterPose, t: t))
        case .unloading(let id, let t):
            lean[id] = t > 0.5 ? smooth((1 - t) / 0.2) : smooth(t / 0.5)
            // A record whose song left the queue drops out of sight instead.
            let away = home ?? Pose(Self.translation(platterPose.position + SIMD3(-0.9, 0.1, 0.2)), scale: 0.4)
            apply(flight(from: away, to: platterPose, t: 1 - t))
        }
    }

    private struct Pose {
        var position: SIMD3<Float>
        var orientation: simd_quatf
        var scale: Float

        init(_ transform: simd_float4x4) {
            self.init(transform, scale: simd_length(SIMD3(transform.columns.0.x, transform.columns.0.y, transform.columns.0.z)))
        }

        init(_ transform: simd_float4x4, scale: Float) {
            position = SIMD3(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)
            let x = simd_normalize(SIMD3(transform.columns.0.x, transform.columns.0.y, transform.columns.0.z))
            let y = simd_normalize(SIMD3(transform.columns.1.x, transform.columns.1.y, transform.columns.1.z))
            let z = simd_normalize(SIMD3(transform.columns.2.x, transform.columns.2.y, transform.columns.2.z))
            orientation = simd_quatf(simd_float3x3(x, y, z))
            self.scale = scale
        }

        init(position: SIMD3<Float>, orientation: simd_quatf, scale: Float) {
            self.position = position
            self.orientation = orientation
            self.scale = scale
        }
    }

    private func apply(_ pose: Pose) {
        disc.simdPosition = pose.position
        disc.simdOrientation = pose.orientation
        disc.simdScale = SIMD3(repeating: pose.scale)
    }

    /// The record inside its sleeve: the sleeve's place, the record lying in the sleeve's plane.
    private func sleevePose(index: Int) -> Pose? {
        guard let holder = sleeves[index] else { return nil }
        let pack = holder.childNodes.first ?? holder
        return Pose(pack.simdWorldTransform)
    }

    /// From the sleeve to the platter, t from 0 to 1, as a hand would carry it: out of the sleeve's open side, over to the front
    /// of the deck while it turns flat and grows to full size, then in under the raised lid just clear of the spindle, and
    /// down onto it. It comes from the front or a front corner, never from behind or straight from a side, where the lid and
    /// its walls stand.
    private func flight(from home: Pose, to platter: Pose, t: Float) -> Pose {
        let side = home.orientation.act([1, 0, 0])
        let out = home.position + side * (sleeveSize.x * home.scale * 0.92)
        let up = SIMD3<Float>(0, 1, 0)
        let frame = deck.simdWorldTransform
        let front = simd_normalize(SIMD3(frame.columns.2.x, 0, frame.columns.2.z))
        let right = simd_normalize(SIMD3(frame.columns.0.x, 0, frame.columns.0.z))
        var toShelf = out - platter.position
        toShelf.y = 0
        let along = simd_dot(toShelf, front), across = simd_dot(toShelf, right)
        let angle = max(-radians(55), min(radians(55), atan2(across, along)))
        let way = front * cos(angle) + right * sin(angle)
        // With the deck turned away, the record goes up and over it.
        let behind = max(0, min(1, -along / max(0.001, simd_length(toShelf))))
        let hover = platter.position + up * 0.03
        let approach = hover + way * 0.27 + up * 0.03
        let slide: Float = 0.24, arrive: Float = 0.68, inside: Float = 0.9
        if t < slide {
            let u = smooth(t / slide)
            return Pose(position: simd_mix(home.position, out, SIMD3(repeating: u)), orientation: home.orientation, scale: home.scale)
        }
        if t < arrive {
            let u = smooth((t - slide) / (arrive - slide))
            let c1 = out + side * 0.06 + up * (0.1 + 0.45 * behind)
            let c2 = approach + way * 0.14 + up * (0.05 + 0.45 * behind)
            let a = 1 - u
            let position = a * a * a * out + 3 * a * a * u * c1 + 3 * a * u * u * c2 + u * u * u * approach
            // Turning flat and growing as it goes, with a full turn about its spindle for life.
            let turn = smooth(min(1, u * 1.3))
            let flat = simd_slerp(home.orientation, platter.orientation, turn)
            let twirl = simd_quatf(angle: -2 * .pi * u, axis: [0, 1, 0])
            return Pose(position: position, orientation: flat * twirl, scale: home.scale + (platter.scale - home.scale) * turn)
        }
        if t < inside {
            let u = smooth((t - arrive) / (inside - arrive))
            return Pose(position: simd_mix(approach, hover, SIMD3(repeating: u)), orientation: platter.orientation, scale: platter.scale)
        }
        let u = smooth((t - inside) / (1 - inside))
        return Pose(position: simd_mix(hover, platter.position, SIMD3(repeating: u)), orientation: platter.orientation, scale: platter.scale)
    }

    // MARK: The shelf

    /// The sleeves near the front of the shelf, as a column like a record crate seen from the front: the one in front faces you,
    /// the ones before it fold away above and the ones after it below, edge on, so their covers show as thin strips.
    private func layoutShelf(_ dt: Float, scroll: Float, inputs: TurntableInputs, covers: [String: CGImage], coversVersion: Int) {
        let count = inputs.records.count
        let window = 7
        let center = Int(scroll.rounded())
        let visible = count == 0 ? [] : Array(max(0, center - window)...min(count - 1, center + window))
        // Sleeves out of the window go back to the pool; the pool is reused for the ones coming in.
        var spare: [SCNNode] = []
        for (index, node) in sleeves where !visible.contains(index) {
            node.isHidden = true
            spare.append(node)
            sleeves[index] = nil
            sleeveIDs[index] = nil
            posed[index] = nil
        }
        for index in visible {
            let record = inputs.records[index]
            let node: SCNNode
            if let existing = sleeves[index] {
                node = existing
            } else {
                node = spare.popLast() ?? makeSleeve()
                if node.parent == nil { shelf.addChildNode(node) }
                sleeves[index] = node
                node.name = "sleeve#\(index)"
                node.isHidden = false
            }
            if sleeveIDs[index] != record.id || appliedCovers != coversVersion {
                if sleeveIDs[index] != record.id || coverMissing(node) {
                    dress(node, record: record, cover: covers[record.id])
                }
                sleeveIDs[index] = record.id
            }
            let d = Float(index) - scroll
            // Where it was last frame (the shelf at rest, while a song plays): nothing to do.
            let pose = SIMD3(d, lean[record.id] ?? 0, captionGap)
            guard posed[index] != pose else { continue }
            posed[index] = pose
            node.simdTransform = shelfTransform(d, lean: lean[record.id] ?? 0)
            // The cover print is unlit (dress): a little dimmer as it folds away. The card is lit by the shelf's lights.
            let face = CGColor(gray: CGFloat(1 - 0.16 * min(1, abs(d)) - 0.03 * max(0, abs(d) - 1)), alpha: 1)
            node.enumerateHierarchy { item, _ in
                if let material = item.geometry?.firstMaterial, material.name == "Sleeve front print" {
                    material.multiply.contents = face
                }
            }
            // Far sleeves fade into the dark.
            node.opacity = CGFloat(max(0, min(1, 1.4 - abs(d) / Float(window) * 1.5)))
        }
        appliedCovers = coversVersion
    }

    /// A sleeve's place in the column, `d` records from the front: the front one faces the camera; the others fold back like
    /// records in a crate, in thin slices above (earlier songs) and below (later ones).
    /// The caption's room under the front sleeve, as a share of the sleeve's side: at least its three lines' height in points,
    /// so a small sleeve (a phone held upright) doesn't put the next records under the caption.
    private var captionGap: Float = 0.36
    private static let captionPoints: Float = 96

    private func shelfTransform(_ d: Float, lean: Float) -> simd_float4x4 {
        let side = sleeveSize.x * Self.sleeveScale
        let near = max(-1, min(1, d))
        let beyond = d - near
        // Under the front sleeve, room for its caption (MusicTurntableNowPlaying).
        let y = -(near * side * 0.64 + beyond * side * 0.07 + max(0, near) * side * captionGap)
        let z = -abs(near) * side * 0.36 - abs(beyond) * side * 0.05 + lean * side * 0.3
        let x = lean * side * 0.22
        let tilt = near * radians(-74) + max(-1, min(1, beyond)) * radians(-4)
        return Self.translation([x, y, z]) * simd_float4x4(simd_quatf(angle: tilt, axis: [1, 0, 0]))
    }

    private func makeSleeve() -> SCNNode {
        let holder = SCNNode()
        let pack = sleeveTemplate.clone()
        // Standing up and facing the camera: the print's top edge up.
        pack.simdOrientation = simd_quatf(angle: .pi / 2, axis: [1, 0, 0])
        pack.simdScale = SIMD3(repeating: Self.sleeveScale)
        // Each sleeve wears its own cover and spine colour.
        pack.enumerateHierarchy { item, _ in
            guard let geometry = item.geometry, let material = geometry.firstMaterial,
                  ["Sleeve front print", "Sleeve back print", "Blue sleeve spine"].contains(material.name) else { return }
            let own = geometry.copy() as? SCNGeometry ?? geometry
            own.materials = [material.copy() as? SCNMaterial ?? material]
            item.geometry = own
        }
        holder.addChildNode(pack)
        // Lit by the shelf's own lights (buildLights): by the deck's, the card's edges came out grey and murky. The cover print
        // itself is shown unlit (dress).
        pack.enumerateHierarchy { item, _ in item.geometry?.materials.forEach { $0.lightingModel = .lambert } }
        // Behind the print, the sleeve's body: a slab with some thickness, as a record in its sleeve has.
        let width = sleeveSize.x * Self.sleeveScale, height = sleeveSize.z * Self.sleeveScale
        let depth = width * Self.sleeveDepth
        let box = SCNBox(width: CGFloat(width), height: CGFloat(height), length: CGFloat(depth), chamferRadius: CGFloat(depth * 0.18))
        let material = SCNMaterial()
        material.name = "Sleeve body"
        material.lightingModel = .lambert
        material.diffuse.contents = CGColor(gray: 0.45, alpha: 1)
        material.roughness.contents = NSNumber(value: 0.78)
        material.metalness.contents = NSNumber(value: 0)
        // SCNBox faces: front, right, back, left, top, bottom. The top and bottom edges are the ones the stack shows, so
        // they carry the spine print: the song's name, as on a real sleeve's spine.
        func spine(_ name: String) -> SCNMaterial {
            let edge = material.copy() as? SCNMaterial ?? SCNMaterial()
            edge.name = name
            return edge
        }
        box.materials = [material, material, material, material, spine("Sleeve spine top"), spine("Sleeve spine bottom")]
        let body = SCNNode(geometry: box)
        body.name = "sleeve body"
        body.castsShadow = false
        body.simdPosition = [0, 0, -sleeveSize.y * Self.sleeveScale / 2 - depth / 2]
        holder.addChildNode(body)
        holder.enumerateHierarchy { item, _ in item.categoryBitMask = Self.shelfCategory }
        return holder
    }

    private func coverMissing(_ node: SCNNode) -> Bool {
        var missing = false
        node.enumerateHierarchy { item, _ in
            if item.geometry?.firstMaterial?.name == "Sleeve front print", item.geometry?.firstMaterial?.value(forKey: "yingxiaCover") == nil { missing = true }
        }
        return missing
    }

    private func dress(_ node: SCNNode, record: TurntableRecord, cover: CGImage?) {
        let picture = cover ?? Self.placeholder(record)
        let spine = picture.flatMap(Self.edgeColor) ?? CGColor(gray: 0.12, alpha: 1)
        node.enumerateHierarchy { item, _ in
            guard let material = item.geometry?.firstMaterial else { return }
            if material.name == "Sleeve front print" {
                // The cover as it is, not washed out by the lights; folded sleeves are shaded in layoutShelf.
                material.lightingModel = .constant
                material.diffuse.contents = picture
                material.setValue(cover == nil ? nil : 1, forKey: "yingxiaCover")
            } else if material.name == "Sleeve back print" {
                material.diffuse.contents = Self.backPrint(record, color: spine)
            } else if material.name == "Blue sleeve spine" {
                material.diffuse.contents = spine
            }
        }
        // The body's faces each have their own material (makeSleeve).
        let card = Self.mixed(spine, CGColor(gray: 0.5, alpha: 1), 0.55)
        let print = Self.spinePrint(record, color: card)
        node.enumerateHierarchy { item, _ in
            guard item.name == "sleeve body", let materials = item.geometry?.materials else { return }
            for material in materials {
                switch material.name {
                case "Sleeve spine top", "Sleeve spine bottom":
                    material.diffuse.contents = print
                    material.diffuse.wrapS = .clamp
                    material.diffuse.wrapT = .clamp
                default:
                    material.diffuse.contents = card
                }
            }
        }
    }

    // MARK: The Walnut deck's finish

    /// Which way the sheen's picture turns for a turn of the camera.
    private static let sheenSign: Float = 1

    /// What the model's plain colours can't say: the lacquer's low, cool reflection, and the turned metal's sheen.
    private func dressWalnut() {
        let sheen = Self.turnedSheen()
        deck.enumerateHierarchy { item, _ in
            for material in item.geometry?.materials ?? [] {
                switch material.name {
                case "Walnut veneer":
                    // One model, two finishes: oiled dark walnut, or smooth satin graphite metal.
                    if kind == .walnut, let grain = Self.woodGrain() {
                        material.diffuse.contents = grain
                        material.diffuse.wrapS = .repeat
                        material.diffuse.wrapT = .repeat
                        material.diffuse.mipFilter = .linear
                        material.diffuse.maxAnisotropy = 8
                        // Oiled, not lacquered: a soft reflection, and the grain as faint relief (a grey picture is read as heights).
                        material.roughness.contents = NSNumber(value: 0.55)
                        material.normal.contents = grain
                        material.normal.intensity = 0.3
                        material.normal.wrapS = .repeat
                        material.normal.wrapT = .repeat
                        material.normal.mipFilter = .linear
                        // A top this broad and bare mirrors the softbox overhead, which washes it pale. A PBR material has
                        // no dial for how much it reflects, so the whole of it is toned down after the lighting.
                        material.multiply.contents = CGColor(srgbRed: 0.52, green: 0.50, blue: 0.48, alpha: 1)
                    } else if kind == .graphite, let body = Self.graphiteBody() {
                        material.diffuse.contents = body
                        material.diffuse.wrapS = .repeat
                        material.diffuse.wrapT = .repeat
                        material.roughness.contents = NSNumber(value: 0.34)
                        material.metalness.contents = NSNumber(value: 0.9)
                        material.multiply.contents = CGColor(srgbRed: 0.78, green: 0.80, blue: 0.84, alpha: 1)
                    }
                case "Turned platter", "Turned base", "Turned button":
                    guard let sheen else { continue }
                    material.diffuse.contents = sheen
                    material.diffuse.wrapS = .clamp
                    material.diffuse.wrapT = .clamp
                    material.diffuse.mipFilter = .linear
                    material.roughness.contents = NSNumber(value: 0.34)
                    if !turned.contains(where: { $0 === material }) { turned.append(material) }
                default:
                    break
                }
            }
        }
    }

    /// Oiled walnut: brown boards with fine dark grain running along the picture (the model's UVs lay it along each
    /// face), in slow waves the lines share so they stay side by side, and a few broader bands of lighter and darker wood.
    /// It repeats across its width.
    static func woodGrain() -> CGImage? {
        let side = 1024
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // The same wood every time: its own small generator.
        var seed: UInt64 = 0x57A1_7E57
        func random() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((seed >> 33) & 0xFFFF) / 65535
        }
        let s = CGFloat(side)
        context.setFillColor(CGColor(srgbRed: 0.22, green: 0.12, blue: 0.065, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: s, height: s))
        func wave(_ x: CGFloat) -> CGFloat {
            let t = x / s * 2 * .pi
            return 9 * sin(t + 0.7) + 4 * sin(2 * t + 2.1) + 1.5 * sin(5 * t + 4.0)
        }
        func line(at y: CGFloat, width: CGFloat, color: CGColor, sway: CGFloat) {
            let path = CGMutablePath()
            for step in 0...64 {
                let x = s * CGFloat(step) / 64
                let point = CGPoint(x: x, y: y + wave(x) * sway)
                if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            context.addPath(path)
            context.setStrokeColor(color)
            context.setLineWidth(width)
            context.strokePath()
        }
        // Broad bands first, then the grain over them, then the pores.
        for _ in 0..<26 {
            let light = random() > 0.5
            line(at: random() * s, width: 14 + random() * 46,
                 color: light ? CGColor(srgbRed: 0.31, green: 0.18, blue: 0.09, alpha: 0.08 + random() * 0.12)
                              : CGColor(srgbRed: 0.11, green: 0.055, blue: 0.025, alpha: 0.09 + random() * 0.14), sway: 1)
        }
        for _ in 0..<520 {
            let dark = random() > 0.3
            line(at: random() * s, width: 0.6 + random() * 2.2,
                 color: dark ? CGColor(srgbRed: 0.06, green: 0.03, blue: 0.013, alpha: 0.10 + random() * 0.24)
                             : CGColor(srgbRed: 0.36, green: 0.22, blue: 0.12, alpha: 0.05 + random() * 0.13), sway: 0.85 + random() * 0.3)
        }
        context.setFillColor(CGColor(srgbRed: 0.48, green: 0.29, blue: 0.13, alpha: 0.28))
        for _ in 0..<2600 {
            let x = random() * s, y = random() * s
            context.fill(CGRect(x: x, y: y + wave(x), width: 5 + random() * 16, height: 0.8))
        }
        return context.makeImage()
    }

    /// Satin graphite metal, as smooth as the vinyl-deck model's: one soft grey with the faintest drift in tone, so the
    /// reflections carry the shape and nothing reads as a printed pattern.
    static func graphiteBody() -> CGImage? {
        let side = 256
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(srgbRed: 0.50, green: 0.51, blue: 0.53, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return context.makeImage()
    }

    /// Metal turned on a lathe carries fine rings, which spread a light into two bright fans across the middle, with two
    /// fainter ones square to them. SceneKit's materials have no such grain, so the fans are painted: a picture laid over
    /// each turned part from its axis (the model's UVs), turned with the light (poseDeck).
    static func turnedSheen() -> CGImage? {
        let side = 256
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let angle = atan2(Double(y) - Double(side - 1) / 2, Double(x) - Double(side - 1) / 2) - sheenAxis
                let fan = pow(abs(cos(angle)), 7) + 0.22 * pow(abs(sin(angle)), 12)
                let level = UInt8(max(0, min(255, (0.2 + 0.6 * fan) * 255)))
                let at = (y * side + x) * 4
                pixels[at] = level
                pixels[at + 1] = level
                pixels[at + 2] = UInt8(min(255, Double(level) * 1.03))
            }
        }
        return pixels.withUnsafeMutableBytes { bytes in
            CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
        }
    }

    /// The bright fans' line across the picture (radians).
    private static let sheenAxis = 0.6

    /// A deck put on the stage in another's place carries on where that one was, before its first frame: the same
    /// records and covers, the shelf and the view where the viewer left them, the record already on the platter and the
    /// arm where the song is (no second flight from the sleeve). It fades in.
    func take(from old: TurntableStage) {
        let was = old.lock.withLock { $0 }
        lock.withLock { state in
            state.inputs = was.inputs
            state.covers = was.covers
            state.coversVersion = was.coversVersion + 1
            state.scroll = was.scroll
            state.scrollTarget = was.scrollTarget
            state.followsCurrent = was.followsCurrent
            state.orbitYaw = was.orbitYaw
            state.orbitPitch = was.orbitPitch
        }
        if let id = was.seated {
            phase = .seated(id)
            if was.armOut {
                armYaw = yaw(for: Float(was.inputs.progress))
                armPitch = was.inputs.playing ? shape.armLowered : shape.armRaised
                guardAngle = Self.guardOpen
                if was.inputs.playing { platterVelocity = was.inputs.rotation.radiansPerSecond }
            }
        }
        turnFade = 0
    }

    /// The records whose covers the stage holds.
    var coverIDs: Set<String> { lock.withLock { Set($0.covers.keys) } }

    // MARK: Camera and light

    private func buildCamera() {
        let camera = SCNCamera()
        camera.fieldOfView = 30
        camera.zNear = 0.02
        camera.zFar = 12
        camera.wantsHDR = true
        camera.exposureOffset = -0.15
        // A fixed exposure: adapting to a mostly dark view brightened the deck to cream over a few seconds.
        camera.wantsExposureAdaptation = false
        camera.bloomIntensity = 0.1
        camera.bloomThreshold = 1.6
        camera.bloomBlurRadius = 10
        // None: it darkened the shelf's lower sleeves in the corner; the backdrop darkens the edges already.
        camera.vignettingIntensity = 0
        camera.vignettingPower = 0.9
        camera.screenSpaceAmbientOcclusionIntensity = 0.7
        camera.screenSpaceAmbientOcclusionRadius = 0.04
        camera.screenSpaceAmbientOcclusionNormalThreshold = 0.3
        camera.screenSpaceAmbientOcclusionDepthThreshold = 0.05
        if light {
            // Each is a full-screen pass every frame: at a phone's 3x pixels they cost more than the deck itself. The bloom
            // is faint (only the brightest glints pass 1.6) and the shadow already grounds the deck.
            camera.bloomIntensity = 0
            camera.screenSpaceAmbientOcclusionIntensity = 0
        }
        cameraNode.camera = camera
        cameraNode.name = "camera"
        scene.rootNode.addChildNode(cameraNode)
    }

    /// The camera looks down on the deck from front left, far enough that the deck fits the room the controls leave. Browsing,
    /// the deck moves right and the shelf stands in the left of the view, between the camera and the deck, facing the camera;
    /// it's placed from the camera, so it keeps its place on screen while the camera glides.
    /// Places the camera, the lights that turn with it and the shelf; whether any of them moved.
    private func layoutCamera(_ dt: Float, inputs: TurntableInputs, orbit: SIMD2<Float>) -> Bool {
        let before = (cameraNode.simdTransform, shelf.simdTransform, shelf.opacity)
        let aspect = Float(max(0.3, min(3, inputs.aspect)))
        let portrait = aspect < 1
        // Facing left, toward the shelf: the camera stands to the deck's front right, looking down on it.
        let baseYaw: Float = portrait ? 18 : 26, basePitch: Float = portrait ? -54 : -38
        let look = simd_quatf(angle: radians(baseYaw), axis: [0, 1, 0]) * simd_quatf(angle: radians(basePitch), axis: [1, 0, 0])
        let tanV = tan(radians(30) / 2), tanH = tanV * aspect
        let top = Float(inputs.top), bottom = Float(inputs.bottom)
        let room = max(0.3, 1 - top - bottom)
        let browsing = inputs.browsing
        let y = bottom - top
        // The part of the view the deck fills, from -1 to 1 across and up: right of the shelf (or the lyrics), on a tall view
        // as on a wide one, so the shelf and the deck are always side by side.
        let low = -1 + 2 * bottom + 0.06, high = 1 - 2 * top - 0.04
        let beside = browsing || inputs.aside
        let across: (Float, Float) = beside ? (portrait ? (-0.12, 0.97) : (-0.12, 0.94)) : (-0.9, 0.9)
        let up: (Float, Float) = (low, high)
        let position: SIMD3<Float>
        let framing = Framing(aspect: aspect, top: top, bottom: bottom, lid: lidAngle, beside: beside)
        if let fitted, fitted.framing == framing {
            position = fitted.eye
        } else {
            position = fit(look: look, across: across, up: up, tanH: tanH, tanV: tanV)
            fitted = (framing, position)
        }
        let distance = simd_length(position - deck.simdWorldPosition)
        // A new shape of view (a resize, a turn of the phone) frames at once instead of gliding.
        if abs(aspect - lastAspect) > lastAspect * 0.01 { reshaping = 0.7 } else { reshaping = max(0, reshaping - dt) }
        lastAspect = aspect
        // The framing (shelf out or away, the lid, the room the controls leave) glides; quickly while the view reshapes.
        let blend = cameraPosition == nil ? 1 : 1 - exp(-dt * (reshaping > 0 ? 9 : 3.4))
        cameraPosition = simd_mix(cameraPosition ?? position, position, SIMD3(repeating: blend))
        cameraLook = simd_slerp(cameraLook ?? look, look, blend)
        // The viewer's turn, on top: the camera goes round the deck's middle, so the deck turns where it stands, keeping its
        // place and size on screen (and the shelf, placed from the camera, keeps its own). The lights stay put, so the deck
        // catches them differently as it turns.
        shownOrbit += (orbit - shownOrbit) * (1 - exp(-dt * 14))
        let framedEye = cameraPosition ?? position, framedView = cameraLook ?? look
        let pitchTurn = max(-80, min(-10, basePitch - shownOrbit.y)) - basePitch
        let turn = simd_quatf(angle: radians(-shownOrbit.x), axis: [0, 1, 0]) * simd_quatf(angle: radians(pitchTurn), axis: framedView.act([1, 0, 0]))
        let middle = deck.simdWorldPosition + SIMD3<Float>(0, 0.06, 0)
        // Corner on, the deck is wider: the camera backs away along its line to the middle, which stays where it is.
        let corner = 1 + 0.22 * abs(sin(2 * radians(shownOrbit.x)))
        let eye = middle + turn.act(framedEye - middle) * corner, view = turn * framedView
        // The room turns with the camera (its lights, their shadows, what the gloss reflects), so to the viewer the light
        // stays where it is and only the deck turns under it, as a turntable spun on its stand would.
        let pivot = Self.translation(middle) * simd_float4x4(turn) * Self.translation(-middle)
        key.simdTransform = pivot * keyRest
        glow.simdTransform = pivot * glowRest
        scene.lightingEnvironment.contentsTransform = SCNMatrix4(simd_float4x4(turn))
        cameraNode.simdPosition = eye
        cameraNode.simdOrientation = view

        // The shelf, a little nearer than the deck, in the left of the view; slid out to the left when not browsing.
        let viewForward = view.act([0, 0, -1]), viewRight = view.act([1, 0, 0]), viewUp = view.act([0, 1, 0])
        let depth = distance * 0.78
        shelfSlide += ((browsing ? 0 : 1) - shelfSlide) * (1 - exp(-dt * 4))
        // The caption's height at the shelf's depth.
        let caption = Self.captionPoints / Float(max(inputs.height, 1)) * 2 * tanV * depth
        let shelfX: Float, shelfY: Float, side: Float
        // On the left, slid out to the left when put away; upright, in the left half of the narrow view.
        shelfX = (portrait ? -0.52 : -0.56) - shelfSlide * 1.1
        shelfY = y
        side = min(room * 0.42 * 2 * tanV * depth, (portrait ? 0.29 : 0.34) * 2 * tanH * depth)
        captionGap += (max(0.36, caption / side) - captionGap) * blend
        // The column is longer below the front sleeve (its caption, then the later records) than above it: raised by the
        // difference, it ends above the controls.
        let wanted = SIMD4(shelfX * tanH * depth, shelfY * tanV * depth + side * 0.22 + (side * captionGap - side * 0.36) * 0.5, depth, side)
        let place = simd_mix(shelfPlace ?? wanted, wanted, SIMD4(repeating: blend))
        shelfPlace = place
        shelf.simdPosition = eye + viewForward * place.z + viewRight * place.x + viewUp * place.y
        shelf.simdLook(at: eye, up: viewUp, localFront: [0, 0, 1])
        shelf.simdScale = SIMD3(repeating: place.w / (sleeveSize.x * Self.sleeveScale))
        shelf.opacity = CGFloat(max(0, 1 - shelfSlide * 1.4))
        shelf.isHidden = shelfSlide > 0.98
        // Moving by less than a hundredth of a millimetre a frame, the easing has as good as arrived (well under a pixel).
        func moved(_ a: simd_float4x4, _ b: simd_float4x4) -> Bool {
            let d = a - b
            return max(simd_reduce_max(abs(d.columns.0)), simd_reduce_max(abs(d.columns.1)), simd_reduce_max(abs(d.columns.2)),
                       simd_reduce_max(abs(d.columns.3))) > 2e-6
        }
        return reshaping > 0 || moved(before.0, cameraNode.simdTransform) || moved(before.1, shelf.simdTransform)
            || abs(before.2 - shelf.opacity) > 0.001
    }

    /// The front sleeve's foot, projected: its middle and its width, as shares of the view.
    private func measureCaption(aspect: Float) -> (x: Double, y: Double, width: Double, alpha: Double) {
        let side = sleeveSize.x * Self.sleeveScale
        let toCamera = cameraNode.simdWorldTransform.inverse
        let tanV = tan(radians(30) / 2), tanH = tanV * aspect
        func project(_ local: SIMD3<Float>) -> SIMD2<Float> {
            let world = shelf.simdConvertPosition(local, to: nil)
            let p = toCamera * SIMD4(world, 1)
            let depth = max(0.01, -p.z)
            return SIMD2((1 + p.x / depth / tanH) / 2, (1 - p.y / depth / tanV) / 2)
        }
        let left = project([-side / 2, -side / 2, 0]), right = project([side / 2, -side / 2, 0])
        return (Double((left.x + right.x) / 2), Double(max(left.y, right.y)), Double(right.x - left.x), Double(shelf.isHidden ? 0 : shelf.opacity * scene.rootNode.opacity))
    }

    /// Where the camera goes, looking along `look`, for the deck (lid up) to fill a part of the view, given from -1 to 1.
    private func fit(look: simd_quatf, across: (Float, Float), up: (Float, Float), tanH: Float, tanV: Float) -> SIMD3<Float> {
        let forward = look.act([0, 0, -1]), right = look.act([1, 0, 0]), upward = look.act([0, 1, 0])
        let base = deck.simdWorldPosition
        var corners: [SIMD3<Float>] = []
        for x in [shape.low.x, shape.high.x] { for y in [shape.low.y, shape.high.y] { for z in [shape.low.z, shape.high.z] { corners.append(base + SIMD3(x, y, z)) } } }
        // The lid, raised, stands up over the deck: the framing makes room for it as it opens.
        if let lid {
            if lidBox == nil || abs(lidBox!.angle - lidAngle) > 1 {
                let (low, high) = Self.extent(of: lid)
                lidBox = (low, high, lidAngle)
            }
            if let box = lidBox {
                for x in [box.low.x, box.high.x] { for y in [box.low.y, box.high.y] { for z in [box.low.z, box.high.z] { corners.append(base + SIMD3(x, y, z)) } } }
            }
        }
        let center = base + SIMD3(0, 0.08, 0)
        let wanted = SIMD2((across.0 + across.1) / 2, (up.0 + up.1) / 2)
        let half = SIMD2((across.1 - across.0) / 2, (up.1 - up.0) / 2)
        // The corners' extent in the view from a camera at a distance with a sideways and upward shift.
        func bounds(_ distance: Float, _ shift: SIMD2<Float>) -> (SIMD2<Float>, SIMD2<Float>) {
            let eye = center - forward * distance - right * shift.x - upward * shift.y
            var low = SIMD2<Float>(repeating: .infinity), high = SIMD2<Float>(repeating: -.infinity)
            for corner in corners {
                let p = corner - eye
                let depth = max(0.01, simd_dot(p, forward))
                let ndc = SIMD2(simd_dot(p, right) / (depth * tanH), simd_dot(p, upward) / (depth * tanV))
                low = simd_min(low, ndc)
                high = simd_max(high, ndc)
            }
            return (low, high)
        }
        var distance: Float = 1.2, shift = SIMD2<Float>(0, 0)
        for _ in 0..<4 {
            // Nearest distance at which the deck fits the part's size, then the shift that centres it there.
            var near: Float = 0.25, far: Float = 8
            for _ in 0..<24 {
                let middle = (near + far) / 2
                let (low, high) = bounds(middle, shift)
                let size = (high - low) / 2
                if size.x <= half.x && size.y <= half.y { far = middle } else { near = middle }
            }
            distance = far
            let (low, high) = bounds(distance, shift)
            let middle = (low + high) / 2
            shift += (wanted - middle) * SIMD2(tanH, tanV) * distance
        }
        return center - forward * distance - right * shift.x - upward * shift.y
    }

    private func buildLights() {
        scene.lightingEnvironment.contents = Self.studioEnvironment()
        scene.lightingEnvironment.intensity = 2.4

        let light = SCNLight()
        light.type = .spot
        light.intensity = 90
        light.temperature = 4800
        light.spotInnerAngle = 22
        light.spotOuterAngle = 70
        light.attenuationStartDistance = 3
        light.attenuationEndDistance = 6
        light.castsShadow = true
        light.shadowMapSize = CGSize(width: 2048, height: 2048)
        light.shadowSampleCount = 16
        light.shadowRadius = 8
        if self.light {
            // A quarter of the pixels, half the samples; the radius halves with the map, so the shadow is as soft.
            light.shadowMapSize = CGSize(width: 1024, height: 1024)
            light.shadowSampleCount = 8
            light.shadowRadius = 4
        }
        light.shadowColor = CGColor(gray: 0, alpha: 0.55)
        light.zNear = 0.2
        light.zFar = 4
        light.shadowBias = 0.4
        light.categoryBitMask = ~Self.shelfCategory
        key.light = light
        key.simdPosition = SIMD3(-0.45, 1.25, 0.35)
        key.simdLook(at: SIMD3(0.02, 0.05, 0))
        scene.rootNode.addChildNode(key)

        // A low warm rim from behind, so the deck's edges read against the dark.
        let rim = SCNLight()
        rim.type = .directional
        rim.intensity = 900
        rim.temperature = 3800
        rim.categoryBitMask = ~(Self.lidCategory | Self.shelfCategory)
        glow.light = rim

        // The shelf's own light: soft, from just above the viewer (it goes with the camera), with some fill, so every sleeve
        // is lit the same wherever the deck's lights stand, its edges and spines clear and none of it murky.
        let front = SCNLight()
        front.type = .directional
        front.intensity = 700
        front.categoryBitMask = Self.shelfCategory
        let frontNode = SCNNode()
        frontNode.light = front
        frontNode.simdOrientation = simd_quatf(angle: radians(-28), axis: [1, 0, 0])
        cameraNode.addChildNode(frontNode)
        let fill = SCNLight()
        fill.type = .ambient
        fill.intensity = 420
        fill.categoryBitMask = Self.shelfCategory
        let fillNode = SCNNode()
        fillNode.light = fill
        scene.rootNode.addChildNode(fillNode)
        glow.simdPosition = SIMD3(0.4, 0.35, -1.0)
        glow.simdLook(at: .zero)
        scene.rootNode.addChildNode(glow)
        keyRest = key.simdTransform
        glowRest = glow.simdTransform

        // The floor shows only the shadows.
        let plane = SCNPlane(width: 8, height: 8)
        let material = SCNMaterial()
        material.lightingModel = .shadowOnly
        // Drawn first and out of the depth buffer: the shelf hangs in front of the camera and its lower sleeves dip under the
        // floor's level, where the floor hid them (cut off along a diagonal) and laid the deck's shadow over them.
        material.writesToDepthBuffer = false
        plane.materials = [material]
        ground.renderingOrder = -100
        ground.geometry = plane
        ground.simdOrientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        ground.simdPosition = SIMD3(0, -0.0005, 0)
        ground.castsShadow = false
        scene.rootNode.addChildNode(ground)
    }

    // MARK: The arm's swing

    /// Swings the arm through its range with the needle down and notes how far from the spindle the stylus lands.
    private func measureSwing() {
        guard let tonearm, let stylus = tonearm.childNode(withName: "stylus", recursively: true) else { return }
        let (low, high) = stylus.boundingBox
        let tip = SCNVector3((low.x + high.x) / 2, low.y, (low.z + high.z) / 2)
        let spindle = shape.discCenter
        var table: [(Float, Float)] = []
        for step in 0...(shape.reach * 2) {
            let yaw = -Float(step) * 0.5
            tonearm.simdOrientation = simd_quatf(angle: radians(yaw), axis: [0, 1, 0]) * simd_quatf(angle: radians(shape.armLowered), axis: [1, 0, 0])
            let point = stylus.convertPosition(tip, to: deck)
            table.append((yaw, simd_length(SIMD2(Float(point.x) - spindle.x, Float(point.z) - spindle.z))))
        }
        tonearm.simdOrientation = simd_quatf(angle: 0, axis: [0, 1, 0])
        swingTable = table
    }

    /// The swing that puts the stylus where the song is: from the lead-in groove to just outside the label.
    private func yaw(for progress: Float) -> Float {
        guard swingTable.count > 1 else { return shape.leadInYaw - progress * shape.runOutSwing }
        let start = radius(at: shape.leadInYaw)
        let end: Float = 0.064
        let wanted = start + (end - start) * max(0, min(1, progress))
        for (a, b) in zip(swingTable, swingTable.dropFirst()) where (a.radius - wanted) * (b.radius - wanted) <= 0 && a.radius != b.radius {
            return a.yaw + (b.yaw - a.yaw) * (wanted - a.radius) / (b.radius - a.radius)
        }
        return shape.leadInYaw - progress * shape.runOutSwing
    }

    private func radius(at yaw: Float) -> Float {
        for (a, b) in zip(swingTable, swingTable.dropFirst()) where a.yaw >= yaw && yaw >= b.yaw {
            return a.radius + (b.radius - a.radius) * (a.yaw - yaw) / (a.yaw - b.yaw)
        }
        return 0.146
    }

    // MARK: Helpers

    private func approach(_ value: Float, _ target: Float, rate: Float, dt: Float) -> Float {
        let step = rate * dt
        return abs(target - value) <= step ? target : value + (target > value ? step : -step)
    }

    private func smooth(_ x: Float) -> Float {
        let u = max(0, min(1, x))
        return u * u * (3 - 2 * u)
    }

    private func radians(_ degrees: Float) -> Float { degrees * .pi / 180 }

    /// Two colours mixed, `amount` of the second.
    private static func mixed(_ first: CGColor, _ second: CGColor, _ amount: CGFloat) -> CGColor {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let a = first.converted(to: space, intent: .defaultIntent, options: nil)?.components,
              let b = second.converted(to: space, intent: .defaultIntent, options: nil)?.components, a.count >= 3, b.count >= 3 else { return second }
        return CGColor(srgbRed: a[0] + (b[0] - a[0]) * amount, green: a[1] + (b[1] - a[1]) * amount, blue: a[2] + (b[2] - a[2]) * amount, alpha: 1)
    }

    private static func translation(_ offset: SIMD3<Float>) -> simd_float4x4 {
        var matrix = matrix_identity_float4x4
        matrix.columns.3 = SIMD4(offset, 1)
        return matrix
    }

    private static func rotationY(_ angle: Float) -> simd_float4x4 { simd_float4x4(simd_quatf(angle: angle, axis: [0, 1, 0])) }

    /// The record's label: the cover in a circle, a thin ring at its edge and the spindle hole.
    static func labelPrint(_ cover: CGImage?) -> CGImage? {
        let side = 512
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let full = CGRect(x: 0, y: 0, width: side, height: side)
        context.setFillColor(CGColor(gray: 0.08, alpha: 1))
        context.fill(full)
        if let cover { context.draw(cover, in: full) }
        // A soft shade towards the edge, as on a printed label, and a fine ring.
        if let shade = CGGradient(colorsSpace: nil, colors: [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 0.35)] as CFArray, locations: [0.6, 1]) {
            context.drawRadialGradient(shade, startCenter: CGPoint(x: side / 2, y: side / 2), startRadius: 0,
                                       endCenter: CGPoint(x: side / 2, y: side / 2), endRadius: CGFloat(side) / 2, options: [])
        }
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.28))
        context.setLineWidth(3)
        context.strokeEllipse(in: full.insetBy(dx: 18, dy: 18))
        context.setFillColor(CGColor(gray: 0.04, alpha: 1))
        context.fillEllipse(in: CGRect(x: side / 2 - 14, y: side / 2 - 14, width: 28, height: 28))
        return context.makeImage()
    }

    /// The back of a sleeve: its colour, with the song's title and artist.
    /// A sleeve's spine: its card colour with the title and the artist along it, in the system font (which has CJK too).
    static func spinePrint(_ record: TurntableRecord, color: CGColor) -> CGImage? {
        let width = 1440, height = Int(Float(width) * sleeveDepth)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let light = luminance(color) > 0.55
        let size = CGFloat(height) * 0.5
        let bold = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) ?? CTFontCreateWithName("HelveticaNeue-Bold" as CFString, size, nil)
        let plain = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("HelveticaNeue" as CFString, size, nil)
        let text = NSMutableAttributedString(string: record.title, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): bold,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: light ? 0.08 : 1, alpha: 0.92),
        ])
        if !record.artist.isEmpty {
            text.append(NSAttributedString(string: "   " + record.artist, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): plain,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: light ? 0.08 : 1, alpha: 0.6),
            ]))
        }
        let inset = CGFloat(height) * 0.9
        let full = CTLineCreateWithAttributedString(text)
        let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): plain,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: light ? 0.08 : 1, alpha: 0.6),
        ]))
        let line = CTLineCreateTruncatedLine(full, Double(CGFloat(width) - inset * 2), .end, ellipsis) ?? full
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        _ = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        context.textPosition = CGPoint(x: inset, y: (CGFloat(height) - ascent - descent) / 2 + descent)
        CTLineDraw(line, context)
        return context.makeImage()
    }

    /// How light a colour looks, 0...1.
    static func luminance(_ color: CGColor) -> CGFloat {
        guard let rgb = color.converted(to: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(), intent: .defaultIntent, options: nil),
              let c = rgb.components, c.count >= 3 else { return 0.5 }
        return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
    }

    static func backPrint(_ record: TurntableRecord, color: CGColor) -> CGImage? {
        let side = 384
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let lines = [(record.title, CGFloat(30), CGFloat(0.9)), (record.artist, CGFloat(22), CGFloat(0.6))]
        var y = CGFloat(side) - 70
        for (text, size, alpha) in lines where !text.isEmpty {
            let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, size, nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: alpha),
            ]))
            context.textPosition = CGPoint(x: 32, y: y)
            CTLineDraw(line, context)
            y -= size * 1.5
        }
        return context.makeImage()
    }

    /// A colour lifted to a light's strength, keeping its hue.
    static func brightened(_ color: CGColor) -> CGColor {
        guard let rgb = color.converted(to: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(), intent: .defaultIntent, options: nil),
              let c = rgb.components, c.count >= 3 else { return color }
        let peak = max(c[0], c[1], c[2], 0.01)
        return CGColor(srgbRed: 0.35 + 0.65 * c[0] / peak, green: 0.35 + 0.65 * c[1] / peak, blue: 0.35 + 0.65 * c[2] / peak, alpha: 1)
    }

    /// A cover for a song without one: a dark gradient from its title, with the title on it.
    static func placeholder(_ record: TurntableRecord?) -> CGImage? {
        let side = 384
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let seed = (record?.title ?? "").unicodeScalars.reduce(UInt32(7)) { $0 &* 31 &+ $1.value }
        let hue = CGFloat(seed % 360) / 360
        func color(_ saturation: CGFloat, _ brightness: CGFloat) -> CGColor {
            let h = hue * 6, i = floor(h), f = h - i
            let p = brightness * (1 - saturation), q = brightness * (1 - saturation * f), t = brightness * (1 - saturation * (1 - f))
            let (r, g, b): (CGFloat, CGFloat, CGFloat) = switch Int(i) % 6 {
            case 0: (brightness, t, p)
            case 1: (q, brightness, p)
            case 2: (p, brightness, t)
            case 3: (p, q, brightness)
            case 4: (t, p, brightness)
            default: (brightness, p, q)
            }
            return CGColor(srgbRed: r, green: g, blue: b, alpha: 1)
        }
        if let gradient = CGGradient(colorsSpace: nil, colors: [color(0.55, 0.42), color(0.7, 0.14)] as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(side)), end: CGPoint(x: CGFloat(side), y: 0), options: [])
        }
        if let title = record?.title, !title.isEmpty {
            let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 34, nil)
            let words = NSAttributedString(string: title, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 0.92),
            ])
            let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(words), CFRange(location: 0, length: 0),
                                                 CGPath(rect: CGRect(x: 30, y: 30, width: side - 60, height: 150), transform: nil), nil)
            CTFrameDraw(frame, context)
        }
        return context.makeImage()
    }

    /// The colour of a cover's left edge, darkened, for its sleeve's spine.
    static func edgeColor(_ image: CGImage) -> CGColor? {
        guard let edge = image.cropping(to: CGRect(x: 0, y: 0, width: max(1, image.width / 12), height: image.height)),
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(edge, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        return CGColor(srgbRed: CGFloat(data[0]) / 255 * 0.7, green: CGFloat(data[1]) / 255 * 0.7, blue: CGFloat(data[2]) / 255 * 0.7, alpha: 1)
    }

    /// A studio to reflect: a dark room with a large soft box above left, a strip light right and a warm floor bounce.
    static func studioEnvironment() -> CGImage? {
        let width = 512, height = 256
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let h = CGFloat(height), w = CGFloat(width)
        if let sky = CGGradient(colorsSpace: nil, colors: [CGColor(srgbRed: 0.16, green: 0.15, blue: 0.16, alpha: 1),
                                                          CGColor(srgbRed: 0.07, green: 0.065, blue: 0.07, alpha: 1),
                                                          CGColor(srgbRed: 0.11, green: 0.085, blue: 0.07, alpha: 1)] as CFArray,
                                locations: [0, 0.55, 1]) {
            context.drawLinearGradient(sky, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: 0), options: [])
        }
        func softbox(_ rect: CGRect, _ level: CGFloat) {
            context.saveGState()
            context.setShadow(offset: .zero, blur: 18, color: CGColor(gray: level, alpha: 1))
            context.setFillColor(CGColor(gray: level, alpha: 1))
            context.fill(rect)
            context.restoreGState()
        }
        // Equirectangular: x is the direction around, y the height (top of the picture is up).
        softbox(CGRect(x: w * 0.30, y: h * 0.72, width: w * 0.16, height: h * 0.16), 1.0)
        softbox(CGRect(x: w * 0.78, y: h * 0.52, width: w * 0.035, height: h * 0.28), 0.85)
        softbox(CGRect(x: w * 0.02, y: h * 0.58, width: w * 0.06, height: h * 0.12), 0.45)
        return context.makeImage()
    }
}
