import CoreGraphics
import Foundation

/// A view of a player layout as its script returned it (ScriptAssets/player/prelude.js): what it is, its options, what was
/// done to it in order, and what it holds.
public struct PlayerLayoutNode: Sendable, Equatable {
    public enum Kind: String, Sendable { case v, h, z, fits, spacer, text, icon, shape, shade, button, part, rail, cover, grid, pages, progress, field, toggle, slider, choices }
    public struct Modifier: Sendable, Equatable {
        public let name: String
        public let value: JSONValue
        /// The view of `background` and `overlay`.
        public let view: PlayerLayoutNode?
    }
    public let kind: Kind
    public let options: [String: JSONValue]
    public let modifiers: [Modifier]
    public let children: [PlayerLayoutNode]
    /// Its place in the tree, the same from one run of the script to the next while the tree keeps its shape.
    public let id: String

    static let deepest = 40

    public init?(_ value: JSONValue, id: String = "0", depth: Int = 0) {
        guard depth < Self.deepest, let object = value.object, let kind = object["k"]?.string.flatMap(Kind.init) else { return nil }
        self.kind = kind
        self.id = id
        options = object["o"]?.object ?? [:]
        var children: [PlayerLayoutNode] = []
        for (index, child) in (object["c"]?.array ?? []).enumerated() {
            guard let node = PlayerLayoutNode(child, id: id + ".\(index)", depth: depth + 1) else { return nil }
            children.append(node)
        }
        self.children = children
        var modifiers: [Modifier] = []
        for (index, item) in (object["m"]?.array ?? []).enumerated() {
            guard let pair = item.array, pair.count == 2, let name = pair[0].string else { return nil }
            var view: PlayerLayoutNode?
            if let inner = pair[1].object?["view"] {
                view = PlayerLayoutNode(inner, id: id + "~\(index)", depth: depth + 1)
                if view == nil { return nil }
            }
            modifiers.append(Modifier(name: name, value: view == nil ? pair[1] : .null, view: view))
        }
        self.modifiers = modifiers
    }

    /// `Section("trending")` is a part too: the app's own page has it.
    public var part: String? { kind == .part ? options["section"]?.string ?? options["name"]?.string : nil }
    /// Every part of the player it places.
    public var parts: Set<String> {
        children.reduce(into: Set([part].compactMap { $0 })) { $0.formUnion($1.parts) }
            .union(modifiers.compactMap(\.view).flatMap(\.parts))
    }
}

/// A number of the playing video on a scale, which the app follows without the script.
public struct PlayerLayoutLive: Sendable, Equatable {
    public enum Name: String, Sendable { case progress, buffered, time, duration, remaining }
    public let name: Name
    public let from: Double, to: Double
    public init?(value: JSONValue?) { self.init(value) }
    init?(_ value: JSONValue?) {
        guard let object = value?.object, let name = object["live"]?.string.flatMap(Name.init) else { return nil }
        self.name = name
        from = object["from"]?.number ?? 0; to = object["to"]?.number ?? 1
    }
}

/// Something to draw, and where. Later ones lie over earlier ones.
public struct PlayerLayoutItem: Sendable, Equatable, Identifiable {
    public enum Content: Sendable, Equatable {
        case part(String), shape, glass, text, icon, shade, cover
        /// Takes touches: a handler for a tap, a long press or a drag, or a drag through the video.
        case touch(tap: Int?, press: Int?, drag: Int?, scrub: Bool, button: Bool, label: String)
    }
    public let id: String
    public var content: Content
    public var frame: CGRect
    public var options: [String: JSONValue] = [:]
    public var opacity: CGFloat = 1
    /// Steps aside while the seek bar is held.
    public var scrubs = false
    /// How it moves to a new place: nil jumps, 0 is a spring, else seconds.
    public var motion: Double?
    /// Its width is this part of `frame`'s, or it is moved by this part of it.
    public var liveWidth: PlayerLayoutLive?
    public var liveOffset: PlayerLayoutLive?
    /// How far a live offset of 1 moves it: from one end of the room it has to the other.
    public var travel: CGFloat = 0
    /// It is drawn this many times its size; `frame` is what that takes.
    public var scale: CGFloat = 1
}

public struct PlayerLayoutResult: Sendable, Equatable {
    public var items: [PlayerLayoutItem] = []
    /// Where the view marked `topBar()` ends.
    public var topBar: CGFloat?
}

/// Sizes only the app knows: its parts, text and symbols. Nil is a part the video doesn't offer. An infinite proposal asks
/// for the most it takes, zero for the least, nil for the size it likes.
public protocol PlayerLayoutMeasuring {
    func size(of node: PlayerLayoutNode, width: CGFloat?, height: CGFloat?) -> CGSize?
}

/// Arranges a layout's views as SwiftUI does: a parent proposes room, a child answers with its size, the parent places it.
/// Two rules differ, both so that a row stays as wide as what is in it: a Spacer takes the place of the gap it stands in,
/// and gets what the other views leave.
public struct PlayerLayoutEngine {
    private struct Key: Hashable { let id: String, level: Int, width: CGFloat?, height: CGFloat? }
    /// What a view inherits from those around it.
    private struct Context { var opacity: CGFloat = 1, scrubs = false, motion: Double? }

    private let host: PlayerLayoutMeasuring
    private var sizes: [Key: CGSize?] = [:]
    private var result = PlayerLayoutResult()

    private init(host: PlayerLayoutMeasuring) { self.host = host }

    public static func arrange(_ root: PlayerLayoutNode, in bounds: CGRect, host: PlayerLayoutMeasuring) -> PlayerLayoutResult {
        var engine = PlayerLayoutEngine(host: host)
        engine.place(root, root.modifiers.count, in: bounds, align: .init("center"), Context())
        // A script's numbers can be anything; a layer given a place that isn't a number ends the app.
        engine.result.items.removeAll { !$0.frame.isSound }
        if let top = engine.result.topBar, !top.isFinite || abs(top) > CGRect.farthest { engine.result.topBar = nil }
        return engine.result
    }

    // MARK: Sizes

    /// `level`: how many of its modifiers are around the view so far.
    private mutating func size(_ node: PlayerLayoutNode, _ level: Int, _ width: CGFloat?, _ height: CGFloat?) -> CGSize? {
        let key = Key(id: node.id, level: level, width: width, height: height)
        if let known = sizes[key] { return known }
        let value = level == 0 ? bare(node, width, height) : modified(node, level, width, height)
        sizes[key] = .some(value)
        return value
    }

    private mutating func modified(_ node: PlayerLayoutNode, _ level: Int, _ width: CGFloat?, _ height: CGFloat?) -> CGSize? {
        let modifier = node.modifiers[level - 1]
        switch modifier.name {
        case "padding":
            let inset = Insets(modifier.value)
            guard let inner = size(node, level - 1, width.map { max(0, $0 - inset.left - inset.right) }, height.map { max(0, $0 - inset.top - inset.bottom) }) else { return nil }
            return CGSize(width: inner.width + inset.left + inset.right, height: inner.height + inset.top + inset.bottom)
        case "frame":
            let frame = Frame(modifier.value)
            guard let inner = size(node, level - 1, frame.horizontal.proposal(width), frame.vertical.proposal(height)) else { return nil }
            return CGSize(width: frame.horizontal.answer(inner.width, width), height: frame.vertical.answer(inner.height, height))
        case "scale":
            let scale = Self.scale(modifier.value)
            guard let inner = size(node, level - 1, width.map { $0 / scale }, height.map { $0 / scale }) else { return nil }
            return CGSize(width: inner.width * scale, height: inner.height * scale)
        default: return size(node, level - 1, width, height)
        }
    }

    private mutating func bare(_ node: PlayerLayoutNode, _ width: CGFloat?, _ height: CGFloat?) -> CGSize? {
        switch node.kind {
        case .part, .text, .icon: return host.size(of: node, width: width, height: height)
        case .shape: return CGSize(width: width ?? 10, height: height ?? 10)
        // Only the app's pages have them (App/LayoutViewsPage.swift).
        case .rail, .grid, .pages, .progress, .field, .toggle, .slider, .choices: return nil
        // As large as it can be in its shape.
        case .cover:
            let ratio = CGFloat(min(10, max(0.1, node.options["ratio"]?.number ?? 1)))
            let wide = min(width ?? .infinity, height.map { $0 * ratio } ?? .infinity)
            let found = wide.isFinite ? wide : 60
            return CGSize(width: found, height: found / ratio)
        case .spacer, .shade: return .zero
        case .button: return node.children.first.flatMap { size($0, $0.modifiers.count, width, height) }
        case .fits: return fitting(node, width).flatMap { size($0, $0.modifiers.count, width, height) }
        case .z:
            let found = node.children.compactMap { child in child.kind == .shade ? nil : size(child, child.modifiers.count, width, height) }
            // Shading alone still makes a layer.
            guard !found.isEmpty else { return node.children.contains { $0.kind == .shade } ? .zero : nil }
            return CGSize(width: found.map(\.width).max() ?? 0, height: found.map(\.height).max() ?? 0)
        case .h: return row(node, width, height)?.total
        case .v: return column(node, width, height)?.total
        }
    }

    /// The first that is there and whose least width fits, else the last that is there.
    private mutating func fitting(_ node: PlayerLayoutNode, _ width: CGFloat?) -> PlayerLayoutNode? {
        var last: PlayerLayoutNode?
        for child in node.children {
            guard let least = size(child, child.modifiers.count, 0, nil) else { continue }
            last = child
            guard let width else { return child }
            if least.width <= width + 0.01 { return child }
        }
        return last
    }

    /// `offer`: what each view was offered along the line, to place it as it was measured.
    private typealias Line = (total: CGSize, items: [(node: PlayerLayoutNode, size: CGSize, offer: CGFloat?)])

    private mutating func row(_ node: PlayerLayoutNode, _ width: CGFloat?, _ height: CGFloat?) -> Line? {
        line(node, room: width) { engine, child, along in engine.size(child, child.modifiers.count, along, height) }
            along: { $0.width } make: { CGSize(width: $0, height: $1) } across: { $0.height }
    }
    private mutating func column(_ node: PlayerLayoutNode, _ width: CGFloat?, _ height: CGFloat?) -> Line? {
        line(node, room: height) { engine, child, along in engine.size(child, child.modifiers.count, width, along) }
            along: { $0.height } make: { CGSize(width: $1, height: $0) } across: { $0.width }
    }

    private mutating func line(_ node: PlayerLayoutNode, room: CGFloat?, measure: (inout Self, PlayerLayoutNode, CGFloat?) -> CGSize?,
                               along: (CGSize) -> CGFloat, make: (CGFloat, CGFloat) -> CGSize, across: (CGSize) -> CGFloat) -> Line? {
        let gap = Self.gap(node)
        // What is there, the least and the most each takes.
        var there: [(index: Int, least: CGFloat, most: CGFloat)] = [], spacers: [Int] = []
        for (index, child) in node.children.enumerated() {
            if child.kind == .spacer { spacers.append(index); continue }
            guard let least = measure(&self, child, 0), let most = measure(&self, child, .infinity) else { continue }
            there.append((index, along(least), along(most)))
        }
        guard !there.isEmpty else { return nil }
        let gaps = gap * CGFloat(there.count - 1)
        var sizes: [Int: CGSize] = [:], offers: [Int: CGFloat] = [:]
        if let room {
            // Those with the least give first; each is offered an even part of what is left.
            var left = max(0, room - gaps), waiting = there.count
            for item in there.sorted(by: { ($0.most - $0.least, $0.index) < ($1.most - $1.least, $1.index) }) {
                let offer = max(0, left / CGFloat(waiting))
                let size = measure(&self, node.children[item.index], offer) ?? .zero
                offers[item.index] = offer
                sizes[item.index] = size
                if along(size).isFinite { left = max(0, left - along(size)) }
                waiting -= 1
            }
            // An even part cut one short while another left room: that room goes to the ones that take it.
            if left > 0.01, room.isFinite {
                for item in there where left > 0.01 && item.most > along(sizes[item.index] ?? .zero) + 0.01 {
                    let before = along(sizes[item.index] ?? .zero)
                    let size = measure(&self, node.children[item.index], before + left) ?? .zero
                    offers[item.index] = before + left
                    sizes[item.index] = size
                    left -= max(0, along(size) - before)
                }
            }
            if !spacers.isEmpty {
                for spacer in spacers { sizes[spacer] = make(left / CGFloat(spacers.count), 0) }
            }
        } else {
            for item in there { sizes[item.index] = measure(&self, node.children[item.index], nil) ?? .zero }
            for spacer in spacers { sizes[spacer] = .zero }
        }
        let items = node.children.indices.compactMap { index in sizes[index].map { (node.children[index], $0, offers[index]) } }
        let total = items.reduce(gaps) { $0 + along($1.1) }
        return (make(total, items.map { across($0.1) }.max() ?? 0), items)
    }

    private static func gap(_ node: PlayerLayoutNode) -> CGFloat { CGFloat(node.options["spacing"]?.number ?? 8) }

    // MARK: Places

    private typealias Offer = (width: CGFloat?, height: CGFloat?)

    /// Places the view at its size, on `align`'s side of `area`.
    private mutating func place(_ node: PlayerLayoutNode, _ level: Int, in area: CGRect, align: Alignment, _ context: Context) {
        place(node, level, in: area, align: align, offer: (area.width, area.height), context)
    }

    private mutating func place(_ node: PlayerLayoutNode, _ level: Int, in area: CGRect, align: Alignment, offer: Offer, _ context: Context) {
        guard let size = size(node, level, offer.width, offer.height) else { return }
        set(node, level, align.rect(size, in: area), offer, context)
    }

    /// `rect` is the view's own; `offer` the room it was measured with, which can be less than it takes.
    private mutating func set(_ node: PlayerLayoutNode, _ level: Int, _ rect: CGRect, _ offer: Offer, _ context: Context) {
        guard level > 0 else { return emit(node, rect, offer, context) }
        let modifier = node.modifiers[level - 1]
        let id = node.id + "/\(level)"
        var context = context
        func item(_ content: PlayerLayoutItem.Content, _ options: [String: JSONValue] = [:]) -> PlayerLayoutItem {
            PlayerLayoutItem(id: id, content: content, frame: rect, options: options, opacity: context.opacity, scrubs: context.scrubs, motion: context.motion)
        }
        switch modifier.name {
        case "padding":
            let inset = Insets(modifier.value)
            set(node, level - 1, CGRect(x: rect.minX + inset.left, y: rect.minY + inset.top, width: max(0, rect.width - inset.left - inset.right),
                                        height: max(0, rect.height - inset.top - inset.bottom)),
                (offer.width.map { max(0, $0 - inset.left - inset.right) }, offer.height.map { max(0, $0 - inset.top - inset.bottom) }), context)
        case "frame":
            let frame = Frame(modifier.value)
            guard let live = PlayerLayoutLive(modifier.value.object?["width"]) else {
                return place(node, level - 1, in: rect, align: frame.align, offer: (frame.horizontal.proposal(offer.width), frame.vertical.proposal(offer.height)), context)
            }
            let first = result.items.count
            set(node, level - 1, rect, offer, context)
            for index in first..<result.items.count { result.items[index].liveWidth = live }
        case "offset":
            let value = modifier.value.object ?? [:]
            let first = result.items.count
            set(node, level - 1, rect.offsetBy(dx: CGFloat(value["x"]?.number ?? 0), dy: CGFloat(value["y"]?.number ?? 0)), offer, context)
            if let live = PlayerLayoutLive(value["x"]) { for index in first..<result.items.count {
                result.items[index].liveOffset = live
                result.items[index].travel = max(0, (offer.width ?? rect.width) - rect.width)
            } }
        case "scale":
            let scale = Self.scale(modifier.value), first = result.items.count
            set(node, level - 1, CGRect(x: rect.minX, y: rect.minY, width: rect.width / scale, height: rect.height / scale),
                (offer.width.map { $0 / scale }, offer.height.map { $0 / scale }), context)
            for index in first..<result.items.count {
                let inner = result.items[index].frame
                result.items[index].frame = CGRect(x: rect.minX + (inner.minX - rect.minX) * scale, y: rect.minY + (inner.minY - rect.minY) * scale,
                                                   width: inner.width * scale, height: inner.height * scale)
                result.items[index].scale *= scale
                result.items[index].travel *= scale
            }
        case "opacity":
            context.opacity *= CGFloat(min(1, max(0, modifier.value.number ?? 1)))
            set(node, level - 1, rect, offer, context)
        case "scrub": context.scrubs = true; set(node, level - 1, rect, offer, context)
        case "animation": context.motion = modifier.value.object?["duration"]?.number ?? 0; set(node, level - 1, rect, offer, context)
        case "topBar": result.topBar = max(result.topBar ?? 0, rect.maxY); set(node, level - 1, rect, offer, context)
        case "glass":
            result.items.append(item(.glass, modifier.value.object ?? [:]))
            set(node, level - 1, rect, offer, context)
        case "background":
            if let view = modifier.view { place(view, view.modifiers.count, in: rect, align: .init("center"), context) }
            set(node, level - 1, rect, offer, context)
        case "overlay":
            set(node, level - 1, rect, offer, context)
            if let view = modifier.view { place(view, view.modifiers.count, in: rect, align: .init("center"), context) }
        // Under what is in it, so a button there keeps its own touches.
        case "tap": touch(item(.touch(tap: modifier.value.int, press: nil, drag: nil, scrub: false, button: false, label: ""))); set(node, level - 1, rect, offer, context)
        case "press": touch(item(.touch(tap: nil, press: modifier.value.int, drag: nil, scrub: false, button: false, label: ""))); set(node, level - 1, rect, offer, context)
        case "drag":
            let value = modifier.value.object ?? [:]
            touch(item(.touch(tap: nil, press: nil, drag: value["handler"]?.int, scrub: value["scrub"] == .bool(true), button: false, label: "")))
            set(node, level - 1, rect, offer, context)
        default: set(node, level - 1, rect, offer, context)
        }
    }

    private mutating func emit(_ node: PlayerLayoutNode, _ rect: CGRect, _ offer: Offer, _ context: Context) {
        func item(_ content: PlayerLayoutItem.Content) -> PlayerLayoutItem {
            PlayerLayoutItem(id: node.id, content: content, frame: rect, options: node.options, opacity: context.opacity, scrubs: context.scrubs, motion: context.motion)
        }
        switch node.kind {
        case .spacer, .rail, .grid, .pages, .progress, .field, .toggle, .slider, .choices: break
        case .part: result.items.append(item(.part(node.part ?? "")))
        case .text: result.items.append(item(.text))
        case .icon: result.items.append(item(.icon))
        case .cover: result.items.append(item(.cover))
        case .shape: result.items.append(item(.shape))
        case .shade: result.items.append(item(.shade))
        case .button:
            result.items.append(item(.touch(tap: node.options["action"]?.int, press: nil, drag: nil, scrub: false, button: true, label: node.options["label"]?.string ?? "")))
            if let face = node.children.first { place(face, face.modifiers.count, in: rect, align: .init("center"), offer: offer, context) }
        case .fits:
            if let child = fitting(node, offer.width) { place(child, child.modifiers.count, in: rect, align: .init("topLeading"), offer: offer, context) }
        case .z:
            let align = Alignment(node.options["align"]?.string ?? "center")
            for child in node.children { place(child, child.modifiers.count, in: rect, align: align, offer: offer, context) }
        case .h:
            guard let line = row(node, offer.width, offer.height) else { return }
            let align = Alignment(node.options["align"]?.string ?? "center")
            var x = rect.minX
            Self.walk(line, gap: Self.gap(node)) { child, size, along, gap in
                if child.kind != .spacer {
                    x += gap
                    set(child, child.modifiers.count, CGRect(x: x, y: align.y(size.height, in: rect), width: size.width, height: size.height), (along, offer.height), context)
                }
                x += size.width
            }
        case .v:
            guard let line = column(node, offer.width, offer.height) else { return }
            let align = Alignment(node.options["align"]?.string ?? "center")
            var y = rect.minY
            Self.walk(line, gap: Self.gap(node)) { child, size, along, gap in
                if child.kind != .spacer {
                    y += gap
                    set(child, child.modifiers.count, CGRect(x: align.x(size.width, in: rect), y: y, width: size.width, height: size.height), (offer.width, along), context)
                }
                y += size.height
            }
        }
    }

    /// One gap before every view but the first, wherever the spacers stand.
    private static func walk(_ line: Line, gap: CGFloat, _ body: (PlayerLayoutNode, CGSize, CGFloat?, CGFloat) -> Void) {
        var first = true
        for item in line.items {
            body(item.node, item.size, item.offer, first ? 0 : gap)
            if item.node.kind != .spacer { first = false }
        }
    }

    /// A tap, a long press and a drag on one view are one touch area: of two, the upper one took every touch.
    private mutating func touch(_ item: PlayerLayoutItem) {
        guard case .touch(let tap, let press, let drag, let scrub, false, let label) = item.content,
              let last = result.items.last, last.frame == item.frame, case .touch(let tap2, let press2, let drag2, let scrub2, false, _) = last.content else {
            return result.items.append(item)
        }
        result.items[result.items.count - 1].content = .touch(tap: tap ?? tap2, press: press ?? press2, drag: drag ?? drag2, scrub: scrub || scrub2, button: false, label: label)
    }

    // MARK: Values

    private static func scale(_ value: JSONValue) -> CGFloat { CGFloat(min(5, max(0.1, value.number ?? 1))) }

    struct Alignment {
        private let horizontal: CGFloat, vertical: CGFloat
        init(_ name: String) {
            let name = name.lowercased()
            horizontal = name.contains("leading") || name.contains("left") ? 0 : name.contains("trailing") || name.contains("right") ? 1 : 0.5
            vertical = name.contains("top") ? 0 : name.contains("bottom") ? 1 : 0.5
        }
        func x(_ width: CGFloat, in rect: CGRect) -> CGFloat { rect.minX + (rect.width - width) * horizontal }
        func y(_ height: CGFloat, in rect: CGRect) -> CGFloat { rect.minY + (rect.height - height) * vertical }
        func rect(_ size: CGSize, in rect: CGRect) -> CGRect { CGRect(x: x(size.width, in: rect), y: y(size.height, in: rect), width: size.width, height: size.height) }
    }

    private struct Insets {
        let top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat
        init(_ value: JSONValue) {
            let object = value.object ?? [:]
            func side(_ name: String) -> CGFloat { CGFloat(object[name]?.number ?? 0) }
            top = side("top"); left = side("left"); bottom = side("bottom"); right = side("right")
        }
    }

    private struct Frame {
        struct Axis {
            var fixed: CGFloat?, percent: CGFloat?, least: CGFloat?, most: CGFloat?
            func proposal(_ room: CGFloat?) -> CGFloat? {
                if let fixed { return fixed }
                if let percent { return room.map { $0 * percent } }
                guard let room else { return nil }
                return min(max(room, least ?? 0), most ?? .infinity)
            }
            func answer(_ inner: CGFloat, _ room: CGFloat?) -> CGFloat {
                if let fixed { return fixed }
                if let percent, let room { return room * percent }
                guard least != nil || most != nil else { return inner }
                let low = least ?? inner, high = max(low, most ?? max(inner, low))
                return min(max(room ?? inner, min(low, high)), high)
            }
        }
        var horizontal = Axis(), vertical = Axis()
        let align: Alignment
        init(_ value: JSONValue) {
            let object = value.object ?? [:]
            align = Alignment(object["align"]?.string ?? (object["minWidth"] != nil ? "leading" : "center"))
            func read(_ name: String, _ length: WritableKeyPath<Axis, CGFloat?>, _ axis: WritableKeyPath<Frame, Axis>) {
                guard let value = object[name] else { return }
                if let number = value.number { self[keyPath: axis][keyPath: length] = max(0, CGFloat(number)) }
                // A live width fills the room; the app draws a part of it.
                else if value.object?["fill"] != nil || value.object?["live"] != nil {
                    self[keyPath: axis][keyPath: length == \.fixed ? \.percent : length] = length == \.fixed ? 1 : .infinity
                } else if let percent = value.object?["percent"]?.number { self[keyPath: axis].percent = CGFloat(percent) }
            }
            read("width", \.fixed, \.horizontal); read("minWidth", \.least, \.horizontal); read("maxWidth", \.most, \.horizontal)
            read("height", \.fixed, \.vertical); read("minHeight", \.least, \.vertical); read("maxHeight", \.most, \.vertical)
        }
    }
}

private extension CGRect {
    static var farthest: CGFloat { 20_000 }
    var isSound: Bool { [minX, minY, width, height].allSatisfy { $0.isFinite && abs($0) <= Self.farthest } }
}

public extension JSONValue {
    var number: Double? { if case .number(let value) = self { value } else { nil } }
}
