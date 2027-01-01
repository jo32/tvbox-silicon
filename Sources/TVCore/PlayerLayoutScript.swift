import Foundation
import Observation
import QuickJS

/// What a player layout's script can see of the player, and of what is playing its name and cover: no address, no source.
public struct PlayerLayoutContext: Encodable, Equatable, Sendable {
    public enum Bottom: String, Encodable, Sendable { case none, live, timeline, replay, connecting }
    /// The room for the controls, inside the safe area.
    public var width = 0.0, height = 0.0
    public var landscape = false, upright = false, pad = false
    /// In a page, not filling the screen.
    public var inline = false
    public var classic = false, lockOnRight = false, timeBeside = false
    public var paused = false, live = false, muted = false, locked = false, scrubbing = false, fullScreen = false
    /// Play shows (not while a video loads); the channel before and after stand beside it.
    public var transport = false, channelSteps = false
    public var bottom = Bottom.none
    public var speed = 1.0
    /// As the player's own title says it, and the next one's name. They change with the video only.
    public var title = "", episode = "", nextEpisode: String?
    /// The app's name for its cover (`https://layout.local/cover/0`).
    public var poster: String?
    public init() {}
}

public enum PlayerLayoutError: LocalizedError, Equatable {
    case script(String), slow, noBack, noEpisodes, lacks(String), unreadable, large
    public var errorDescription: String? {
        switch self {
        case .script(let message): L10n.text("The layout's script failed: %@", message)
        case .slow: L10n.text("The layout's script took too long.")
        case .noBack: L10n.text("The layout has no Back button.")
        case .noEpisodes: L10n.text("The page has no Episodes, so nothing could be played.")
        case .lacks(let parts): L10n.text("The page needs one of these: %@.", parts)
        case .unreadable: L10n.text("The layout can't be read.")
        case .large: L10n.text("The layout is larger than 256 KB.")
        }
    }
}

/// A player layout's running script, on a QuickJS runtime and thread of its own. It reaches nothing: the runtime answers
/// no host call and loads no module but the layout.
public final class PlayerLayoutScript: @unchecked Sendable {
    public struct Info: Equatable, Sendable { public var name = "", author = "", version = "" }
    /// Something the script asked the player to do.
    public struct Command: Equatable, Sendable { public let name: String; public let value: Double?
        /// What `open` is for.
        public var text: String? = nil
        public init(name: String, value: Double?, text: String? = nil) { self.name = name; self.value = value; self.text = text } }
    /// Something a page asked the app for (`page.load`); `answered` takes the answer.
    public struct Ask: Equatable, Sendable { public let key: String, name: String, options: [String: JSONValue] }
    public struct Answer: Equatable, Sendable { public let view: PlayerLayoutNode; public let commands: [Command]; public let asks: [Ask]; public let run: Int
        /// How many functions the layout gave its views: `call` takes 0 up to it.
        public let handlers: Int
        /// Without what it asks the app to do.
        public var quiet: Answer { Answer(view: view, commands: [], asks: asks, run: run, handlers: handlers) } }

    static let memoryLimit = 32 << 20
    /// A run answers in about a millisecond; one that takes this long is stuck.
    static let runSeconds = 0.5
    public static let largest = 256 << 10

    public private(set) var info = Info()
    private let thread = ScriptThread(label: "player layout")
    /// Used on `thread` only.
    private var script: OpaquePointer?
    private let source: Source

    /// The project's files: the only modules there are.
    private final class Source {
        let files: [String: String], entry: String
        init(_ project: LayoutProject, entry: String) { files = project.files; self.entry = entry }

        static let scheme = "layout://project/"
        /// The file `name` means in the module `base`; nil outside the project.
        func resolve(_ name: String, from base: String) -> String? {
            if base == "layout://start" { return name == "layout://main" ? entry : nil }
            guard base.hasPrefix(Self.scheme), name.hasPrefix("./") || name.hasPrefix("../") else { return nil }
            var parts = base.dropFirst(Self.scheme.count).split(separator: "/").dropLast().map(String.init)
            for part in name.split(separator: "/") where part != "." {
                if part != ".." { parts.append(String(part)) } else if parts.popLast() == nil { return nil }
            }
            let path = parts.joined(separator: "/")
            return files[path] == nil ? nil : path
        }
    }

    private let page: LayoutProject.Page
    private init(_ project: LayoutProject, entry: String, page: LayoutProject.Page) { source = Source(project, entry: entry); self.page = page }
    deinit {
        let script = script, source = source, thread = thread
        // The runtime points at `source`, so it goes first.
        thread.run { if let script { tv_script_free(script) }; withExtendedLifetime(source) {} } then: { thread.cancel() }
    }

    /// Starts the script and reads its name. Nothing is drawn yet.
    public static func load(_ text: String) async throws -> PlayerLayoutScript { try await load(LayoutProject(player: text)) }
    public static func load(_ project: LayoutProject, page: LayoutProject.Page = .player) async throws -> PlayerLayoutScript {
        guard let entry = project.pages[page], entry.draw == .views else { throw PlayerLayoutError.unreadable }
        let layout = PlayerLayoutScript(project, entry: entry.file, page: page)
        layout.thread.start()
        let failure: PlayerLayoutError? = await layout.thread.run(stopped: .unreadable) { layout.start() }
        if let failure { throw failure }
        return layout
    }

    /// Starts the script and runs it as the player would in each kind of place, so a broken one is refused when it is added.
    public static func check(_ text: String) async throws -> PlayerLayoutScript {
        let layout = try await load(text)
        for context in samples { _ = try await layout.render(context) }
        return layout
    }
    /// Every page of a project that is made of views, as `check`; a 3D scene only runs in the app. Its name and author.
    public static func check(_ project: LayoutProject) async throws -> Info {
        guard project.isFolder else { return try await check(project.files["player.js"] ?? "").info }
        for page in LayoutProject.Page.allCases where project.pages[page]?.draw == .views {
            let layout = try await load(project, page: page)
            for run in runs(page) { _ = try await run(layout) }
        }
        return project.info
    }

    /// What a page or the player can be like.
    private static func runs(_ page: LayoutProject.Page) -> [@Sendable (PlayerLayoutScript) async throws -> Answer] {
        guard page != .player else { return samples.map { context in { try await $0.render(context) } } }
        return pageSamples.map { sample in { layout in
            var answer = try await layout.render(page: sample)
            // What it asks for comes later, so both without and with it.
            for ask in answer.asks { answer = try await layout.answered(ask, value: found) }
            return answer
        } }
    }
    private static let title: JSONValue = .object(["id": .string("title/1"), "name": .string("A Title"), "overview": .string("What it is about."), "kind": .string("movie"), "year": .number(2026),
        "rating": .number(7.5), "genres": .string("Drama"), "poster": .string("https://layout.local/cover/0"), "backdrop": .string("https://layout.local/cover/1"),
        "episode": .string("1"), "source": .string("A Source"), "progress": .number(0.4), "position": .number(600), "duration": .number(1500)])
    /// An answer to any question: an item itself, with lists of more.
    private static let found: JSONValue = .object((title.object ?? [:]).merging([
        "items": .array([title]), "page": .number(1), "pages": .number(2), "count": .number(1), "song": title, "playing": .bool(true), "saved": .bool(false), "minutes": .number(90), "tagline": .string("A line"), "date": .string("2026-01-01"),
        "cast": .array([title]), "crew": .array([title]), "stills": .array([title]), "studios": .array([title]), "related": .array([title]), "genreList": .array([.string("Drama")]), "countries": .array([.string("US")]), "networks": .array([.string("One")]),
        "seasons": .array([.object(["number": .number(1), "name": .string("Season 1"), "count": .number(8), "year": .number(2026), "poster": .null])]),
    ]) { $1 })
    /// Before anything has loaded, and after, with the music player's lyrics and its queue open too.
    private static let pageSamples: [JSONValue] = [nil, "", "lyrics", "queue"].map { (panel: String?) in
        let lists = panel == nil ? [] : ["featured", "trending", "continue", "favorites"], bare = JSONValue.object(["id": .string("title/1"), "name": .string("A Title")])
        var full = title.object ?? [:]
        full.merge(["author": .string("Someone"), "artist": .string("Someone"), "album": .string("An Album"), "count": .number(2), "status": .string("Ongoing"), "place": .string("Chapter 1"),
                    "tags": .array([.string("Drama")]), "read": .bool(true), "current": .bool(true)]) { $1 }
        let one = panel == nil ? bare : .object(full), items = JSONValue.array(panel == nil ? [] : [one, one])
        return .object(["lists": .array(lists.map { .object(["id": .string($0), "title": .string("A List"), "items": .array([title, title])]) }), "language": .string("en-US"), "saved": .object([:]),
                        "sections": .array(panel == nil ? [] : ["hero", "trending", "shelf"].map(JSONValue.string)), "eager": .number(1), "title": one, "items": items, "song": one, "upNext": items, "panel": panel.flatMap { $0.isEmpty ? nil : .string($0) } ?? .null,
                        "playing": .bool(panel != nil), "busy": .bool(panel == nil), "sideways": .bool(panel == "queue"), "wide": .bool(panel == "lyrics"), "order": .string("inOrder"), "repeats": .bool(false), "podcast": .bool(false)])
    }

    /// Runs each function the layout gave its buttons and gestures, as a touch would. Nothing reaches a player. The first
    /// that fails, or nil.
    public static func failingTouch(_ text: String) async throws -> PlayerLayoutError? { try await failingTouch(LayoutProject(player: text), page: .player) }
    public static func failingTouch(_ project: LayoutProject, page: LayoutProject.Page) async throws -> PlayerLayoutError? {
        let layout = try await load(project, page: page)
        for run in runs(page) {
            let count = min(60, try await run(layout).handlers)
            for handler in 0..<count {
                do { _ = try await layout.call(handler, value: 0.5, of: run(layout).run) }
                catch { return error as? PlayerLayoutError }
            }
        }
        return nil
    }

    static var samples: [PlayerLayoutContext] {
        var wide = PlayerLayoutContext()
        wide.width = 734; wide.height = 372; wide.landscape = true; wide.transport = true; wide.bottom = .timeline
        wide.title = "A Title"; wide.episode = "Episode 1"; wide.nextEpisode = "Episode 2"; wide.poster = "https://layout.local/cover/0"
        var upright = wide
        upright.width = 402; upright.height = 778; upright.landscape = false; upright.upright = true
        var inline = upright
        inline.height = 226; inline.inline = true
        var live = wide
        live.live = true; live.channelSteps = true; live.bottom = .live
        live.episode = ""; live.nextEpisode = nil; live.poster = nil
        var starting = wide
        starting.transport = false; starting.bottom = .none
        return [wide, upright, inline, live, starting]
    }

    public func render(_ context: PlayerLayoutContext) async throws -> Answer {
        let json = String(decoding: (try? JSONEncoder().encode(context)) ?? Data("{}".utf8), as: UTF8.self)
        return try await answer("__layout.render(\(json))")
    }

    /// A page of the app instead of the player: `data` is what its script finds in `page`.
    public func render(page data: JSONValue) async throws -> Answer { try await answer("__layout.page(\(Self.literal(data)))") }
    public func answered(_ ask: Ask, value: JSONValue?, error: String? = nil) async throws -> Answer {
        try await answer("__layout.answered(\(Self.literal(.string(ask.key))), \(value.map(Self.literal) ?? "undefined"), \(error.map { Self.literal(.string($0)) } ?? "undefined"))")
    }
    private static func literal(_ value: JSONValue) -> String { (try? JSONEncoder().encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "null" }

    /// Runs a handler of the answer `run`, one of the last few, then the layout again.
    public func call(_ handler: Int, value: Double? = nil, of run: Int) async throws -> Answer {
        try await answer("__layout.call(\(handler), \(value.map { $0.isFinite ? "\($0)" : "0" } ?? "undefined"), \(run))")
    }

    /// With what was typed, chosen or switched.
    public func call(_ handler: Int, input: JSONValue, of run: Int) async throws -> Answer { try await answer("__layout.call(\(handler), \(Self.literal(input)), \(run))") }

    private func answer(_ expression: String) async throws -> Answer {
        let outcome: Result<Answer, PlayerLayoutError> = await thread.run(stopped: .failure(.unreadable)) {
            Result { () throws(PlayerLayoutError) in try self.read(self.evaluate(expression)) }
        }
        return try outcome.get()
    }

    // MARK: On the script's thread

    private func start() -> PlayerLayoutError? {
        guard let prelude = ScriptAssets.bundled("assets://player/prelude.js"),
              let script = tv_script_create(Unmanaged.passUnretained(source).toOpaque(), Self.host, Self.memoryLimit, 4 << 20) else { return .unreadable }
        self.script = script
        for (name, text) in [("layout://prelude", prelude), ("layout://start", "import * as layout from 'layout://main'; __layout.use(layout);")] {
            if let error = tv_script_module(script, name, text, 2) {
                defer { free(error) }
                return Self.failure(String(cString: error))
            }
        }
        guard let object = try? evaluate("__layoutInfo").object else { return .unreadable }
        info = Info(name: object["name"]?.string ?? "", author: object["author"]?.string ?? "", version: object["version"]?.string ?? "")
        return nil
    }

    /// Answers only for the project's own files.
    private static let host: TVScriptHost = { opaque, operation, argument in
        guard let opaque, let operation, let argument else { return nil }
        let name = String(cString: argument), source = Unmanaged<Source>.fromOpaque(opaque).takeUnretainedValue()
        switch String(cString: operation) {
        case "resolve":
            let parts = name.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            if parts.count == 2, let path = source.resolve(parts[1], from: parts[0]) { return strdup(Source.scheme + path) }
            return strdup("\u{1}there is no file \(parts.last ?? "") in this layout; a file is imported as ./name.js")
        case "module" where name.hasPrefix(Source.scheme):
            if let text = source.files[String(name.dropFirst(Source.scheme.count))] { return strdup(text) }
        default: break
        }
        return strdup("\u{1}a layout can't load other files")
    }

    private func evaluate(_ expression: String) throws(PlayerLayoutError) -> JSONValue {
        guard let script, let output = tv_script_call(script, expression, Self.runSeconds) else { throw .slow }
        defer { free(output) }
        guard let envelope = try? JSONDecoder().decode([String: JSONValue].self, from: Data(String(cString: output).utf8)) else { throw .unreadable }
        if let error = envelope["error"]?.string { throw Self.failure(error) }
        return envelope["value"] ?? .null
    }

    private static func failure(_ message: String) -> PlayerLayoutError {
        message.contains("interrupted") ? .slow : .script(String(message.prefix(300)))
    }

    private func read(_ value: JSONValue) throws(PlayerLayoutError) -> Answer {
        guard let object = value.object, let view = object["view"].flatMap({ PlayerLayoutNode($0) }) else { throw .unreadable }
        let needs = page.needs, placed = view.parts
        if !needs.isEmpty, !needs.contains(where: placed.contains), !page.needsSections.contains(where: placed.contains) {
            switch page { case .player: throw .noBack; case .detail, .watch: throw .noEpisodes; default: throw .lacks(needs.joined(separator: ", ")) }
        }
        let commands = (object["commands"]?.array ?? []).prefix(20).compactMap { item -> Command? in
            guard let name = item.object?["name"]?.string else { return nil }
            return Command(name: name, value: item.object?["value"]?.number, text: item.object?["text"]?.string)
        }
        let asks = (object["asks"]?.array ?? []).prefix(20).compactMap { item -> Ask? in
            guard let key = item.object?["key"]?.string, let name = item.object?["name"]?.string else { return nil }
            return Ask(key: key, name: name, options: item.object?["options"]?.object ?? [:])
        }
        return Answer(view: view, commands: commands, asks: asks, run: object["run"]?.int ?? 0, handlers: object["handlers"]?.int ?? 0)
    }
}

/// A player layout the viewer added.
public struct SavedPlayerLayout: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public var name: String
    /// The viewer's own name for it (#11145), shown instead of `name`: layouts uploaded from files often all
    /// carry the same script name, so the list couldn't tell them apart. Nil or empty shows `name` as before.
    /// Kept apart from `name`, which an update or a save rewrites from the script.
    public var note: String?
    /// What the list calls it.
    public var displayName: String {
        let note = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return note.isEmpty ? name : note
    }
    public var author: String
    public var version: String
    /// Where it came from and is updated from. Nil: the viewer's own, written, pasted or opened as a file here.
    public var address: URL?
    /// The pages a project draws; nil is a player layout of one file.
    public var pages: [String]?
    /// The layout of the store it is, and which version (`LayoutStore`). Updated from there.
    public var store: String?
    public var storeVersion: Int?
    /// Whether who published it lets others make their own from it, as last heard.
    public var copies: Bool?
    /// Its pictures there.
    public var shots: [LayoutStore.Shot]?
    /// The layout of the store the viewer made this one from, which is said when they publish it.
    public var copyOf: String?
    /// Written, pasted or opened here, so it can be changed; one from elsewhere would lose the change with its next update.
    public var isOwn: Bool { address == nil && store == nil }
}

/// The player layouts added by address or made here (Sources › Layouts), and the one in use. The scripts are kept, so the
/// player never waits for the network.
@MainActor @Observable public final class PlayerLayoutLibrary {
    public static let shared = PlayerLayoutLibrary()
    public typealias Item = SavedPlayerLayout
    nonisolated static let chosenKey = "player.layout"
    /// The largest layout file taken in, by address or picked: a project is at most 2 MB of scripts and
    /// 10 MB of pictures, so this leaves room for the archive around them.
    public nonisolated static let largestFile = 14 << 20

    public private(set) var items: [Item]
    /// Nil is the app's own layout.
    public private(set) var chosen: String?
    /// Why the chosen layout isn't showing: it failed while playing.
    public private(set) var failure: String?
    /// The chosen project or layout; nil is the app's own pages.
    public private(set) var project: LayoutProject?
    /// Why a page of it isn't showing.
    public private(set) var pageFailures: [LayoutProject.Page: String] = [:]
    /// Pages of the chosen project the viewer put back to the app's own layout, one page at a time
    /// (#11666): the rest of the project keeps drawing. Kept per layout, so another layout starts whole.
    public private(set) var standardPages: Set<LayoutProject.Page> = []
    /// Another count means another script to run: the choice, or an update of it.
    public private(set) var revision = 0

    private let folder: URL
    private let defaults: UserDefaults
    private let fetch: @Sendable (URL) async throws -> Data

    public init(folder: URL? = nil, defaults: UserDefaults = .standard, fetch: (@Sendable (URL) async throws -> Data)? = nil) {
        let folder = folder ?? URL.keptFiles.appending(path: "PlayerLayouts", directoryHint: .isDirectory)
        self.folder = folder; self.defaults = defaults
        self.fetch = fetch ?? { try await SubtitleFile.download($0, headers: [:], session: .shared, limit: Self.largestFile) }
        items = DamagedFile.list([Item].self, from: folder.appending(path: "layouts.json")) ?? []
        let saved = defaults.string(forKey: Self.chosenKey)
        chosen = items.contains { $0.id == saved } ? saved : nil
        project = chosen.flatMap { self.project(of: $0) }
        standardPages = Self.standardPages(chosen, defaults)
        // Chosen but unreadable (its file is gone or damaged): the standard layout shows, and says why,
        // instead of a checkmark beside a layout that silently isn't in use.
        if chosen != nil, project == nil { failure = PlayerLayoutError.unreadable.errorDescription }
        #if DEBUG
        // `-qaLayoutProject <folder>`: that project, whatever is chosen; `standard` is the app's own pages as one.
        if let path = UserDefaults.standard.string(forKey: "qaLayoutProject") {
            do { project = path == "standard" ? .standard : try LayoutProject(folder: URL(filePath: path)); failure = nil } catch { NSLog("LayoutProject: %@", error.localizedDescription) }
        }
        #endif
    }

    /// The app's own layout as a script: the template to start from.
    public nonisolated static var template: String { ScriptAssets.bundled("assets://player/standard.js") ?? "" }

    /// How layouts are written.
    public nonisolated static var guide: String { ScriptAssets.bundled("assets://player/guide.md") ?? "" }

    /// What the player runs. `-qaPlayerLayout template` runs the app's own layout as a script, `-qaPlayerLayout <path>` that file.
    public var playing: LayoutProject? {
        #if DEBUG
        if let asked = UserDefaults.standard.string(forKey: "qaPlayerLayout") { return (asked == "template" ? Self.template : try? String(contentsOfFile: asked, encoding: .utf8)).map(LayoutProject.init(player:)) }
        #endif
        return project?.pages[.player] == nil || standardPages.contains(.player) ? nil : project
    }

    /// The project in use, when it draws this page as views and its script hasn't failed.
    public func drawing(_ page: LayoutProject.Page) -> LayoutProject? {
        project?.pages[page]?.draw == .views && pageFailures[page] == nil && !standardPages.contains(page) ? project : nil
    }
    /// The project in use, when it draws this page at all.
    public func drawn(_ page: LayoutProject.Page) -> LayoutProject? {
        project?.pages[page] != nil && pageFailures[page] == nil && !standardPages.contains(page) ? project : nil
    }

    /// What the layout's scripts keep for themselves.
    public static func notesKey(_ id: String) -> String { "player.layout.notes." + id }
    private static func standardPagesKey(_ id: String) -> String { "player.layout.standardPages." + id }
    private static func standardPages(_ id: String?, _ defaults: UserDefaults) -> Set<LayoutProject.Page> {
        guard let id else { return [] }
        return Set((defaults.stringArray(forKey: standardPagesKey(id)) ?? []).compactMap(LayoutProject.Page.init(rawValue:)))
    }
    private func saveStandardPages() {
        guard let chosen else { return }
        let pages = standardPages.map(\.rawValue).sorted()
        if pages.isEmpty { defaults.removeObject(forKey: Self.standardPagesKey(chosen)) }
        else { defaults.set(pages, forKey: Self.standardPagesKey(chosen)) }
    }
    /// This page alone goes back to the app's own layout; the project's other pages keep theirs (#11666).
    public func useStandard(_ page: LayoutProject.Page) {
        guard chosen != nil, !standardPages.contains(page) else { return }
        standardPages.insert(page)
        saveStandardPages()
        revision += 1
    }
    /// The project draws this page again.
    public func useLayout(_ page: LayoutProject.Page) {
        guard standardPages.contains(page) else { return }
        standardPages.remove(page)
        saveStandardPages()
        revision += 1
    }

    /// The chosen player layout's script, when it is one file.
    public var script: String? { chosen.flatMap { text(of: $0) } }

    /// The chosen one is another now, or runs again.
    public func restart() {
        project = chosen.flatMap { self.project(of: $0) }
        failure = chosen != nil && project == nil ? PlayerLayoutError.unreadable.errorDescription : nil
        pageFailures = [:]
        revision += 1
    }
    /// A page's script gave up: the app's own page shows.
    public func failed(_ page: LayoutProject.Page, _ reason: String) {
        pageFailures[page] = reason
        Diagnostics.shared.record(.warning, "layout", "\(page.rawValue) failed: \(reason.prefix(200))")
    }

    public func choose(_ id: String?) {
        // Picking the layout in use again takes it whole: every page it draws comes back (#11666).
        if let id, id == chosen, !standardPages.isEmpty {
            standardPages = []
            saveStandardPages()
            revision += 1
            return
        }
        chosen = items.contains { $0.id == id } ? id : nil
        standardPages = Self.standardPages(chosen, defaults)
        if let chosen { defaults.set(chosen, forKey: Self.chosenKey) } else { defaults.removeObject(forKey: Self.chosenKey) }
        restart()
    }

    /// The player gave up on the chosen layout and shows its own.
    public func failed(_ error: Error) {
        failure = error.localizedDescription
        Diagnostics.shared.record(.warning, "player", "layout failed: \((error as? PlayerLayoutError).map { String(describing: $0).prefix(200) } ?? "unknown")")
    }

    /// Downloads a layout, tries it, keeps it and uses it. An address added before is updated instead.
    @discardableResult public func add(_ text: String) async throws -> Item {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let address = URL(string: text), ["http", "https"].contains(address.scheme?.lowercased() ?? ""), address.host() != nil else {
            throw TVError.unsupported(L10n.text("Enter an address that starts with http:// or https://."))
        }
        let item = try await download(address, id: items.first { $0.address == address }?.id ?? UUID().uuidString)
        choose(item.id)
        return item
    }

    /// Fetches the layout again. The kept one stays when that fails.
    public func update(_ id: String) async throws {
        guard let item = items.first(where: { $0.id == id }) else { return }
        if let store = item.store { try await install(LayoutStore.layout(store)) } else if let address = item.address { _ = try await download(address, id: id) } else { return }
        if chosen == id { restart() }
    }

    /// Auto Update Subscriptions and Update All, for the layouts.
    func refreshAll(_ mode: SubscriptionAutoUpdate) async -> [SourceRefresh.Failure] {
        var failures: [SourceRefresh.Failure] = []
        failures += await refreshStore(mode)
        for item in items {
            guard let address = item.address, SourceRefresh.due(mode, address: address, defaults: defaults, key: Self.checkedKey(item.id), installed: .distantPast) else { continue }
            guard !Task.isCancelled else { break }
            do {
                let before = project(of: item.id)
                _ = try await download(address, id: item.id)
                defaults.set(Date(), forKey: Self.checkedKey(item.id))
                // A player that is open changes only when the script did.
                if chosen == item.id, project(of: item.id) != before { restart() }
            } catch {
                if let failed = SourceRefresh.failure(.playerLayout, item: item.id, name: item.name, error) { failures.append(failed) }
            }
        }
        return failures
    }
    /// Those of the store: one question for all, then only what changed.
    private func refreshStore(_ mode: SubscriptionAutoUpdate) async -> [SourceRefresh.Failure] {
        let due = items.filter { item in item.store.map { SourceRefresh.due(mode, address: AccountService.address.appending(path: $0), defaults: defaults, key: Self.checkedKey(item.id), installed: .distantPast) } ?? false }
        // One taken out of the store stays here as it is. No network is no news either: the next round asks again.
        guard !due.isEmpty, let versions = try? await LayoutStore.versions(due.compactMap(\.store)) else { return [] }
        var failures: [SourceRefresh.Failure] = []
        for item in due {
            guard !Task.isCancelled else { break }
            do {
                if let now = item.store.flatMap({ versions[$0] }), now != item.storeVersion { try await update(item.id) }
                defaults.set(Date(), forKey: Self.checkedKey(item.id))
            } catch { if let failed = SourceRefresh.failure(.playerLayout, item: item.id, name: item.name, error) { failures.append(failed) } }
        }
        return failures
    }
    /// Takes a layout of the store in, or its newer version. It isn't put in use.
    @discardableResult public func install(_ layout: LayoutStore.Layout) async throws -> Item {
        let project = try await LayoutStore.project(layout)
        _ = try await PlayerLayoutScript.check(project)
        let old = items.first { $0.store == layout.id }, id = old?.id ?? UUID().uuidString
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try write(project, id)
        put(Item(id: id, name: layout.name, note: old?.note, author: layout.person?.name ?? "", version: String(layout.version), address: nil, pages: Self.pages(project), store: layout.id, storeVersion: layout.version, shots: layout.shots))
        if let index = items.firstIndex(where: { $0.id == id }) { items[index].copies = layout.copies; save() }
        return items.first { $0.id == id }!
    }
    public func item(store id: String) -> Item? { items.first { $0.store == id } }
    func put(_ item: Item) {
        if let index = items.firstIndex(where: { $0.id == item.id }) { items[index] = item } else { items.append(item) }
        save()
    }
    private nonisolated static func checkedKey(_ id: String) -> String { "player.layout.checked." + id }

    /// Gives a layout the viewer's own name, or clears it with an empty one (#11145). Only the list changes:
    /// the script, its address and which layout is in use stay as they are.
    public func note(_ id: String, _ note: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        items[index].note = note.isEmpty ? nil : note
        save()
    }

    public func remove(_ id: String) {
        defaults.removeObject(forKey: Self.checkedKey(id))
        defaults.removeObject(forKey: Self.standardPagesKey(id))
        defaults.removeObject(forKey: Self.notesKey(id))
        items.removeAll { $0.id == id }
        for url in [file(id), files(id), past(id)] { try? FileManager.default.removeItem(at: url) }
        save()
        if chosen == id { choose(nil) }
    }

    // MARK: The viewer's own

    /// The script of a player layout that is one file.
    public func text(of id: String) -> String? { items.contains { $0.id == id } ? try? String(contentsOf: file(id), encoding: .utf8) : nil }
    public func project(of id: String) -> LayoutProject? {
        guard let item = items.first(where: { $0.id == id }) else { return nil }
        return item.pages == nil ? text(of: id).map(LayoutProject.init(player:)) : try? LayoutProject(folder: files(id))
    }

    /// Tries a script and keeps it: over the viewer's own layout `id`, which keeps its last versions, or as a new one. A
    /// layout added by address stays as it is, since its next update would undo the change; the script becomes a copy.
    @discardableResult public func keep(_ text: String, as id: String? = nil, named fallback: String? = nil) async throws -> Item {
        guard text.utf8.count <= PlayerLayoutScript.largest else { throw PlayerLayoutError.large }
        return try await keep(LayoutProject(player: text), as: id, named: fallback)
    }
    @discardableResult public func keep(_ project: LayoutProject, as id: String? = nil, named fallback: String? = nil, from origin: String? = nil) async throws -> Item {
        let info = try await PlayerLayoutScript.check(project)
        let old = items.first { $0.id == id }
        let id = old?.isOwn == false ? UUID().uuidString : id ?? UUID().uuidString
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let before = self.project(of: id)?.files, before != project.files {
            try JSONEncoder().encode(([before] + versions(of: id)).prefix(Self.versionsKept).map { $0 }).write(to: past(id), options: .atomic)
        }
        try write(project, id)
        let name = [info.name, fallback ?? ""].first { !$0.isEmpty } ?? L10n.text("My Layout")
        let item = Item(id: id, name: free(name, for: id), note: old?.id == id ? old?.note : nil,
                        author: info.author, version: info.version, address: nil, pages: Self.pages(project), copyOf: origin ?? old?.copyOf ?? old?.store)
        put(item)
        if chosen == id { restart() }
        return item
    }
    private static func pages(_ project: LayoutProject) -> [String]? {
        project.isFolder ? LayoutProject.Page.allCases.filter { project.pages[$0] != nil }.map(\.rawValue) : nil
    }
    /// One file or a folder, and not what it was before.
    private func write(_ project: LayoutProject, _ id: String) throws {
        if project.isFolder { try project.write(to: files(id)) } else { try Data((project.files["player.js"] ?? "").utf8).write(to: file(id), options: .atomic) }
        try? FileManager.default.removeItem(at: project.isFolder ? file(id) : files(id))
    }

    /// The files of a layout before its last changes, the latest first. Pictures are only kept as they are now.
    public func versions(of id: String) -> [[String: String]] {
        guard let data = try? Data(contentsOf: past(id)) else { return [] }
        // Written before there were projects: only scripts.
        return (try? JSONDecoder().decode([[String: String]].self, from: data)) ?? (try? JSONDecoder().decode([String].self, from: data))?.map { ["player.js": $0] } ?? []
    }
    /// Files as they are to be kept: a project, or a player layout of one file.
    public nonisolated static func project(_ files: [String: String], assets: [String: Data] = [:]) throws -> LayoutProject {
        if files.count == 1, assets.isEmpty, let text = files["player.js"] {
            guard text.utf8.count <= PlayerLayoutScript.largest else { throw PlayerLayoutError.large }
            return LayoutProject(player: text)
        }
        return try LayoutProject(files: files, assets: assets)
    }
    /// A file someone picked, refused by its size before it is read whole into memory.
    public nonisolated static func project(fileAt url: URL) throws -> LayoutProject {
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > largestFile {
            throw LayoutProject.Problem(L10n.text("The layout project is too large: 2 MB of scripts and 10 MB of pictures at most."))
        }
        return try project(data: Data(contentsOf: url))
    }
    /// A file someone picked or an address answered with: a zipped project or a player layout.
    public nonisolated static func project(data: Data) throws -> LayoutProject {
        if data.starts(with: [0x50, 0x4b, 0x03, 0x04]) { return try LayoutProject(zip: data) }
        guard data.count <= PlayerLayoutScript.largest else { throw PlayerLayoutError.large }
        guard let text = String(data: data, encoding: .utf8) else { throw PlayerLayoutError.unreadable }
        return LayoutProject(player: text)
    }
    static let versionsKept = 10
    private func past(_ id: String) -> URL { folder.appending(path: id + ".versions.json") }

    /// A copy of the template is still called Standard: told apart by a number.
    private func free(_ name: String, for id: String) -> String {
        let taken = Set(items.filter { $0.id != id }.map(\.name)).union(["Standard", L10n.text("Standard")])
        return taken.contains(name) ? Self.next(name, taken) : name
    }
    /// "Mine" and "Mine 2" are both followed by "Mine 3", not by "Mine 2 2".
    nonisolated static func next(_ name: String, _ taken: Set<String>) -> String {
        let words = name.split(separator: " ", omittingEmptySubsequences: false)
        let last = words.count > 1 ? words.last.flatMap { Int($0) }.flatMap { (2..<10_000).contains($0) ? $0 : nil } : nil
        let base = last == nil ? name : words.dropLast().joined(separator: " ")
        return (((last ?? 1) + 1)...).lazy.map { "\(base) \($0)" }.first { !taken.contains($0) } ?? name
    }

    private func download(_ address: URL, id: String) async throws -> Item {
        // A file's page on GitHub: the file itself.
        let data = try await fetch(GitHubMirrors.gitHubFile(address) ?? address)
        guard !PluginDownloads.isWebPage(data) else {
            throw TVError.unsupported(L10n.text("This address is a web page, not a layout. Enter the address of the layout's file."))
        }
        let project = try Self.project(data: data)
        let info = try await PlayerLayoutScript.check(project)
        let name = info.name.isEmpty ? address.deletingPathExtension().lastPathComponent : info.name
        let item = Item(id: id, name: name, note: items.first { $0.id == id }?.note,
                        author: info.author, version: info.version, address: address, pages: Self.pages(project))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try write(project, id)
        put(item)
        return item
    }

    private func file(_ id: String) -> URL { folder.appending(path: id + ".js") }
    private func files(_ id: String) -> URL { folder.appending(path: id, directoryHint: .isDirectory) }
    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: folder.appending(path: "layouts.json"), options: .atomic)
    }
}
