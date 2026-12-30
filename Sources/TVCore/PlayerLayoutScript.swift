import Foundation
import Observation
import QuickJS

/// What a player layout's script can see of the player. Nothing in it says what is playing.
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
    public init() {}
}

public enum PlayerLayoutError: LocalizedError, Equatable {
    case script(String), slow, noBack, unreadable, large
    public var errorDescription: String? {
        switch self {
        case .script(let message): L10n.text("The layout's script failed: %@", message)
        case .slow: L10n.text("The layout's script took too long.")
        case .noBack: L10n.text("The layout has no Back button.")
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
    public struct Command: Equatable, Sendable { public let name: String; public let value: Double? }
    public struct Answer: Equatable, Sendable { public let view: PlayerLayoutNode; public let commands: [Command]; public let run: Int
        /// How many functions the layout gave its views: `call` takes 0 up to it.
        public let handlers: Int }

    static let memoryLimit = 32 << 20
    /// A run answers in about a millisecond; one that takes this long is stuck.
    static let runSeconds = 0.5
    public static let largest = 256 << 10

    public private(set) var info = Info()
    private let thread = ScriptThread(label: "player layout")
    /// Used on `thread` only.
    private var script: OpaquePointer?
    private let source: Source

    private final class Source { let text: String; init(_ text: String) { self.text = text } }

    private init(_ text: String) { source = Source(text) }
    deinit {
        let script = script, source = source, thread = thread
        // The runtime points at `source`, so it goes first.
        thread.run { if let script { tv_script_free(script) }; withExtendedLifetime(source) {} } then: { thread.cancel() }
    }

    /// Starts the script and reads its name. Nothing is drawn yet.
    public static func load(_ text: String) async throws -> PlayerLayoutScript {
        let layout = PlayerLayoutScript(text)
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

    /// Runs each function the layout gave its buttons and gestures, as a touch would. Nothing reaches a player. The first
    /// that fails, or nil.
    public static func failingTouch(_ text: String) async throws -> PlayerLayoutError? {
        let layout = try await load(text)
        for context in samples {
            let count = min(60, try await layout.render(context).handlers)
            for handler in 0..<count {
                do { _ = try await layout.call(handler, value: 0.5, of: layout.render(context).run) }
                catch { return error as? PlayerLayoutError }
            }
        }
        return nil
    }

    static var samples: [PlayerLayoutContext] {
        var wide = PlayerLayoutContext()
        wide.width = 734; wide.height = 372; wide.landscape = true; wide.transport = true; wide.bottom = .timeline
        var upright = wide
        upright.width = 402; upright.height = 778; upright.landscape = false; upright.upright = true
        var inline = upright
        inline.height = 226; inline.inline = true
        var live = wide
        live.live = true; live.channelSteps = true; live.bottom = .live
        var starting = wide
        starting.transport = false; starting.bottom = .none
        return [wide, upright, inline, live, starting]
    }

    public func render(_ context: PlayerLayoutContext) async throws -> Answer {
        let json = String(decoding: (try? JSONEncoder().encode(context)) ?? Data("{}".utf8), as: UTF8.self)
        return try await answer("__layout.render(\(json))")
    }

    /// Runs a handler of the answer `run`, one of the last few, then the layout again.
    public func call(_ handler: Int, value: Double? = nil, of run: Int) async throws -> Answer {
        try await answer("__layout.call(\(handler), \(value.map { $0.isFinite ? "\($0)" : "0" } ?? "undefined"), \(run))")
    }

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

    /// Answers only for the layout's own text.
    private static let host: TVScriptHost = { opaque, operation, argument in
        guard let opaque, let operation, let argument else { return nil }
        let name = String(cString: argument)
        switch String(cString: operation) {
        case "resolve" where name == "layout://start\nlayout://main": return strdup("layout://main")
        case "module" where name == "layout://main": return strdup(Unmanaged<Source>.fromOpaque(opaque).takeUnretainedValue().text)
        default: return strdup("\u{1}a layout can't load other files")
        }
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
        // Whatever else a layout does, there is a way out of the player.
        guard view.parts.contains("Back") else { throw .noBack }
        let commands = (object["commands"]?.array ?? []).prefix(20).compactMap { item -> Command? in
            guard let name = item.object?["name"]?.string else { return nil }
            return Command(name: name, value: item.object?["value"]?.number)
        }
        return Answer(view: view, commands: commands, run: object["run"]?.int ?? 0, handlers: object["handlers"]?.int ?? 0)
    }
}

/// A player layout the viewer added.
public struct SavedPlayerLayout: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public var name: String
    public var author: String
    public var version: String
    /// Where it came from and is updated from. Nil: the viewer's own, written, pasted or opened as a file here.
    public var address: URL?
}

/// The player layouts added by address or made here (Sources › Player Layouts), and the one in use. The scripts are kept, so the
/// player never waits for the network.
@MainActor @Observable public final class PlayerLayoutLibrary {
    public static let shared = PlayerLayoutLibrary()
    public typealias Item = SavedPlayerLayout
    nonisolated static let chosenKey = "player.layout"

    public private(set) var items: [Item]
    /// Nil is the app's own layout.
    public private(set) var chosen: String?
    /// Why the chosen layout isn't showing: it failed while playing.
    public private(set) var failure: String?
    /// Another count means another script to run: the choice, or an update of it.
    public private(set) var revision = 0

    private let folder: URL
    private let defaults: UserDefaults
    private let fetch: @Sendable (URL) async throws -> Data

    public init(folder: URL? = nil, defaults: UserDefaults = .standard, fetch: (@Sendable (URL) async throws -> Data)? = nil) {
        let folder = folder ?? URL.keptFiles.appending(path: "PlayerLayouts", directoryHint: .isDirectory)
        self.folder = folder; self.defaults = defaults
        self.fetch = fetch ?? { try await SubtitleFile.download($0, headers: [:], session: .shared, limit: PlayerLayoutScript.largest) }
        items = (try? JSONDecoder().decode([Item].self, from: Data(contentsOf: folder.appending(path: "layouts.json")))) ?? []
        let saved = defaults.string(forKey: Self.chosenKey)
        chosen = items.contains { $0.id == saved } ? saved : nil
    }

    /// The app's own layout as a script: the template to start from.
    public nonisolated static var template: String { ScriptAssets.bundled("assets://player/standard.js") ?? "" }

    /// How layouts are written.
    public nonisolated static var guide: String { ScriptAssets.bundled("assets://player/guide.md") ?? "" }

    /// What the player runs. `-qaPlayerLayout template` runs the app's own layout as a script, `-qaPlayerLayout <path>` that file.
    public var playing: String? {
        #if DEBUG
        if let asked = UserDefaults.standard.string(forKey: "qaPlayerLayout") { return asked == "template" ? Self.template : try? String(contentsOfFile: asked, encoding: .utf8) }
        #endif
        return script
    }

    /// The chosen layout's script; nil shows the app's own controls.
    public var script: String? {
        guard let chosen else { return nil }
        return try? String(contentsOf: file(chosen), encoding: .utf8)
    }

    public func choose(_ id: String?) {
        chosen = items.contains { $0.id == id } ? id : nil
        if let chosen { defaults.set(chosen, forKey: Self.chosenKey) } else { defaults.removeObject(forKey: Self.chosenKey) }
        failure = nil
        revision += 1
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
        guard let address = items.first(where: { $0.id == id })?.address else { return }
        _ = try await download(address, id: id)
        if chosen == id { failure = nil; revision += 1 }
    }

    /// Auto Update Subscriptions and Update All, for the layouts.
    func refreshAll(_ mode: SubscriptionAutoUpdate) async -> [SourceRefresh.Failure] {
        var failures: [SourceRefresh.Failure] = []
        for item in items {
            guard let address = item.address, SourceRefresh.due(mode, address: address, defaults: defaults, key: Self.checkedKey(item.id), installed: .distantPast) else { continue }
            guard !Task.isCancelled else { break }
            do {
                let before = try? String(contentsOf: file(item.id), encoding: .utf8)
                _ = try await download(address, id: item.id)
                defaults.set(Date(), forKey: Self.checkedKey(item.id))
                // A player that is open changes only when the script did.
                if chosen == item.id, script != before { failure = nil; revision += 1 }
            } catch {
                if let failed = SourceRefresh.failure(.playerLayout, item: item.id, name: item.name, error) { failures.append(failed) }
            }
        }
        return failures
    }
    private nonisolated static func checkedKey(_ id: String) -> String { "player.layout.checked." + id }

    public func remove(_ id: String) {
        defaults.removeObject(forKey: Self.checkedKey(id))
        items.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: file(id))
        try? FileManager.default.removeItem(at: past(id))
        save()
        if chosen == id { choose(nil) }
    }

    // MARK: The viewer's own

    /// A layout's script.
    public func text(of id: String) -> String? { items.contains { $0.id == id } ? try? String(contentsOf: file(id), encoding: .utf8) : nil }

    /// Tries a script and keeps it: over the viewer's own layout `id`, which keeps its last versions, or as a new one. A
    /// layout added by address stays as it is, since its next update would undo the change; the script becomes a copy.
    @discardableResult public func keep(_ text: String, as id: String? = nil, named fallback: String? = nil) async throws -> Item {
        guard text.utf8.count <= PlayerLayoutScript.largest else { throw PlayerLayoutError.large }
        let info = try await PlayerLayoutScript.check(text).info
        let old = items.first { $0.id == id }
        let id = old?.address != nil ? UUID().uuidString : id ?? UUID().uuidString
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let before = self.text(of: id), before != text {
            try JSONEncoder().encode(([before] + versions(of: id)).prefix(Self.versionsKept).map { $0 }).write(to: past(id), options: .atomic)
        }
        try Data(text.utf8).write(to: file(id), options: .atomic)
        let name = [info.name, fallback ?? ""].first { !$0.isEmpty } ?? L10n.text("My Layout")
        let item = Item(id: id, name: free(name, for: id), author: info.author, version: info.version, address: nil)
        if let index = items.firstIndex(where: { $0.id == id }) { items[index] = item } else { items.append(item) }
        save()
        if chosen == id { failure = nil; revision += 1 }
        return item
    }

    /// What a layout was before its last changes, the latest first.
    public func versions(of id: String) -> [String] { (try? JSONDecoder().decode([String].self, from: Data(contentsOf: past(id)))) ?? [] }
    static let versionsKept = 10
    private func past(_ id: String) -> URL { folder.appending(path: id + ".versions.json") }

    /// A copy of the template is still called Standard: told apart by a number.
    private func free(_ name: String, for id: String) -> String {
        let taken = Set(items.filter { $0.id != id }.map(\.name)).union(["Standard", L10n.text("Standard")])
        return taken.contains(name) ? (2...).lazy.map { "\(name) \($0)" }.first { !taken.contains($0) } ?? name : name
    }

    private func download(_ address: URL, id: String) async throws -> Item {
        // A file's page on GitHub: the file itself.
        let data = try await fetch(GitHubMirrors.gitHubFile(address) ?? address)
        guard !PluginDownloads.isWebPage(data) else {
            throw TVError.unsupported(L10n.text("This address is a web page, not a player layout. Enter the address of the layout's file."))
        }
        let text = String(decoding: data, as: UTF8.self)
        let info = try await PlayerLayoutScript.check(text).info
        let name = info.name.isEmpty ? address.deletingPathExtension().lastPathComponent : info.name
        let item = Item(id: id, name: name, author: info.author, version: info.version, address: address)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file(id), options: .atomic)
        if let index = items.firstIndex(where: { $0.id == id }) { items[index] = item } else { items.append(item) }
        save()
        return item
    }

    private func file(_ id: String) -> URL { folder.appending(path: id + ".js") }
    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: folder.appending(path: "layouts.json"), options: .atomic)
    }
}
