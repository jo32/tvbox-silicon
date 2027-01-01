import Foundation

/// A folder of scripts that arranges the app's pages: `project.json` says which file draws which page, and the files
/// share what they import from each other (ScriptAssets/layouts/guide.md). A player layout of one file is a project too.
public struct LayoutProject: Equatable, Sendable {
    public enum Page: String, CaseIterable, Sendable {
        case player, watchNow = "watch-now", explore
        /// A title's page, and the page of a source's video, under its player.
        case detail, watch
        /// An album or playlist, an artist, a book, a comic, and the music player over the whole screen.
        case album, artist, book, comic, musicPlayer = "music-player"
        /// The Music tab, and the bookshelves of the Manga and Novels pages.
        case music, comics, books
        /// The parts it can't do without, any one of them: whatever else a script does, what the page is about can be played or read.
        public var needs: [String] {
            switch self {
            case .player: ["Back"]
            case .watchNow, .explore, .music, .comics, .books: []
            case .detail, .watch: ["Episodes"]
            case .album, .artist: ["Actions", "Songs"]
            case .book: ["Actions", "Contents", "Chapters"]
            case .comic: ["Actions", "Chapters"]
            case .musicPlayer: ["Transport", "PlayPause"]
            }
        }
        /// The sections of the app's own page that have those parts in them (`Entry.standard`).
        var needsSections: [String] {
            switch self {
            case .player, .watchNow, .explore, .music, .comics, .books: []
            case .detail, .watch: ["episodes"]
            case .album, .artist: ["header", "songs"]
            case .book, .comic: ["top", "actions", "chapters"]
            case .musicPlayer: ["controls"]
            }
        }
        /// What can draw all of it. Every page can also have a 3D scene with its views (`Entry.scene`): the other pages hold what only
        /// the app has, the video, the episodes, the lyrics, which no scene can.
        /// About one title, album or book, on a ground the app draws.
        public var isAboutOne: Bool { switch self { case .album, .artist, .book, .comic: true; default: false } }
        /// About a video, with its picture or its player on top.
        public var isAboutTitle: Bool { self == .detail || self == .watch }
        public var draws: [Draw] { switch self { case .player, .detail, .watch, .album, .artist, .musicPlayer: [.views]; default: [.views, .scene] } }
    }
    /// Views the app draws natively, or a 3D scene (three.js, drawn by ThreeRT).
    public enum Draw: String, Sendable { case views, scene }
    public struct Entry: Equatable, Sendable {
        public let file: String, draw: Draw
        /// The file of the 3D scene behind the page's views, or over the video under the player's.
        public var scene: String?
        /// The page is dark in the light appearance too.
        public var dark = false
        /// The app's own page stays, with its bars, its background and what it does; the script puts its sections in order,
        /// leaves some out and puts views of its own between them.
        public var standard = false
        /// What ThreeRT runs for the page.
        /// Dark in the light appearance too. Without the scene it was made for, such a page is as light as the app's.
        public func isDark(scene drawn: Bool) -> Bool { dark && (drawn || scene == nil) }
        public var drawnInSpace: String? { draw == .scene ? file : scene }
    }
    public struct Problem: LocalizedError, Equatable {
        public let message: String
        public var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }

    public static let manifest = "project.json"
    static let code: Set = ["js", "mjs", "json", "txt", "md"], pictures: Set = ["png", "jpg", "jpeg", "webp"], sounds: Set = ["m4a", "mp3", "wav"]
    static let mostFiles = 200, mostCode = 2 << 20, mostPictures = 10 << 20

    public private(set) var files: [String: String]
    public private(set) var assets: [String: Data]
    public private(set) var info = PlayerLayoutScript.Info()
    public private(set) var pages: [Page: Entry] = [:]

    /// A player layout of one file.
    public init(player text: String) {
        files = ["player.js": text]; assets = [:]
        pages = [.player: Entry(file: "player.js", draw: .views)]
    }

    public init(files: [String: String], assets: [String: Data] = [:]) throws {
        for name in Array(files.keys) + Array(assets.keys) { try Self.check(name) }
        guard files.count + assets.count <= Self.mostFiles else { throw Problem(L10n.text("A layout project can have at most %d files.", Self.mostFiles)) }
        guard files.values.reduce(0, { $0 + $1.utf8.count }) <= Self.mostCode, assets.values.reduce(0, { $0 + $1.count }) <= Self.mostPictures else {
            throw Problem(L10n.text("The layout project is too large: 2 MB of scripts and 10 MB of pictures and sounds at most."))
        }
        self.files = files; self.assets = assets
        guard let text = files[Self.manifest] else { throw Problem(L10n.text("The layout project has no project.json.")) }
        guard let object = (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)))?.object else { throw Problem(L10n.text("project.json can't be read.")) }
        func words(_ key: String) -> String { String((object[key]?.string ?? "").prefix(200)) }
        info = .init(name: words("name"), author: words("author"), version: words("version"))
        for (name, value) in object["pages"]?.object ?? [:] {
            guard let page = Page(rawValue: name) else {
                throw Problem(L10n.text("project.json: there is no page “%@”. The pages are %@.", name, Page.allCases.map(\.rawValue).joined(separator: ", ")))
            }
            // "explore.js", or { "file": "explore.js", "draw": "scene" }.
            guard let file = value.string ?? value.object?["file"]?.string, files[file] != nil else {
                throw Problem(L10n.text("project.json: the file of the page “%@” isn't there.", name))
            }
            let asked = value.object?["draw"]?.string
            guard let draw = asked.map(Draw.init(rawValue:)) ?? .views, page.draws.contains(draw) else {
                throw Problem(L10n.text("project.json: the page “%@” can't be drawn as “%@”.", name, asked ?? ""))
            }
            // { "file": "album.js", "scene": "record.js", "dark": true }: views with a scene behind them.
            let behind = value.object?["scene"]?.string
            if let behind {
                guard draw == .views else { throw Problem(L10n.text("project.json: the page “%@” can't be drawn as “%@”.", name, "scene")) }
                guard files[behind] != nil else { throw Problem(L10n.text("project.json: the file of the page “%@” isn't there.", name)) }
            }
            // { "file": "explore.js", "base": "standard" }: the app's own page, its sections where the script puts them.
            let base = value.object?["base"]?.string
            guard base == nil || base == "standard" && draw == .views && behind == nil && page != .player else {
                throw Problem(L10n.text("project.json: the page “%@” can't be drawn as “%@”.", name, base ?? ""))
            }
            pages[page] = Entry(file: file, draw: draw, scene: behind, dark: value.object?["dark"] == .bool(true), standard: base != nil)
        }
        guard !pages.isEmpty else { throw Problem(L10n.text("project.json names no pages.")) }
    }

    /// A zipped folder. The project can be in a folder of the archive, as GitHub packs one.
    public init(zip data: Data) throws {
        // Find the project before reading files: unrelated entries must not use up its limits.
        var found: String?
        ZipArchive.forEach(in: data, where: { Self.wanted($0) && ($0 == Self.manifest || $0.hasSuffix("/" + Self.manifest)) }) { name, _ in
            if found.map({ name.count < $0.count }) ?? true { found = name }
        }
        guard let manifest = found else { throw Problem(L10n.text("The layout project has no project.json.")) }
        let folder = String(manifest.dropLast(Self.manifest.count))
        var files: [String: String] = [:], assets: [String: Data] = [:]
        var count = 0, size = 0, tooMany = false
        ZipArchive.forEach(in: data, where: { $0.hasPrefix(folder) && Self.wanted($0) }) { name, entry in
            guard !tooMany, size <= Self.mostCode + Self.mostPictures else { return }
            guard count < Self.mostFiles else { tooMany = true; return }
            // What an archive says of its sizes isn't taken at its word.
            var bytes = Data()
            let whole = entry.read(piece: 64 << 10) { if size <= Self.mostCode + Self.mostPictures { bytes.append(contentsOf: $0); size += $0.count } }
            guard whole else { return }
            count += 1
            let path = String(name.dropFirst(folder.count))
            if Self.pictures.contains(Self.kind(path)) || Self.sounds.contains(Self.kind(path)) { assets[path] = bytes }
            else if let text = String(data: bytes, encoding: .utf8) { files[path] = text }
        }
        guard !tooMany else { throw Problem(L10n.text("A layout project can have at most %d files.", Self.mostFiles)) }
        try self.init(files: files, assets: assets)
    }

    private static func kind(_ path: String) -> String { (path as NSString).pathExtension.lowercased() }
    /// Not what a computer adds by itself.
    private static func wanted(_ name: String) -> Bool {
        !name.hasPrefix("__MACOSX/") && !name.split(separator: "/").contains { $0.hasPrefix(".") } && (code.contains(kind(name)) || pictures.contains(kind(name)) || sounds.contains(kind(name)))
    }
    /// A plain path inside the project.
    static func check(_ path: String) throws {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard path.count <= 120, parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }), path.unicodeScalars.allSatisfy({ $0.value >= 32 && $0 != "\\" && $0 != ":" }),
              code.contains(kind(path)) || pictures.contains(kind(path)) || sounds.contains(kind(path)) else { throw Problem(L10n.text("“%@” can't be a file of a layout project.", path)) }
    }

    /// More than the player layout of one file.
    public var isFolder: Bool { files[Self.manifest] != nil }

    /// The app's own pages and player as they are, to change a little of.
    public static var standard: LayoutProject? {
        guard let root = ScriptAssets.root, var (files, assets) = try? read(root.appending(path: "layouts/standard", directoryHint: .isDirectory)) else { return nil }
        files["pages/player.js"] = PlayerLayoutLibrary.template
        return try? LayoutProject(files: files, assets: assets)
    }
    /// The app's own example in 3D.
    public static var example: LayoutProject? { ScriptAssets.root.flatMap { try? LayoutProject(folder: $0.appending(path: "layouts/gallery", directoryHint: .isDirectory)) } }
    /// How projects are written.
    public static var guide: String { ScriptAssets.bundled("assets://layouts/guide.md") ?? "" }

    // MARK: Changing

    /// With this file written, or without it when `text` is nil. A project that no longer holds together throws.
    public func with(_ path: String, _ text: String?) throws -> LayoutProject {
        var files = files, assets = assets
        if text == nil { assets[path] = nil }
        files[path] = text
        return try LayoutProject(files: files, assets: assets)
    }

    // MARK: Keeping

    public init(folder: URL) throws {
        let (files, assets) = try Self.read(folder)
        try self.init(files: files, assets: assets)
    }
    private static func read(_ folder: URL) throws -> ([String: String], [String: Data]) {
        let base = folder.standardizedFileURL.path(percentEncoded: false)
        var files: [String: String] = [:], assets: [String: Data] = [:]
        for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) ?? .init() {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let path = String(url.standardizedFileURL.path(percentEncoded: false).dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard wanted(path) else { continue }
            if pictures.contains(kind(path)) || sounds.contains(kind(path)) { assets[path] = try Data(contentsOf: url) } else { files[path] = try String(contentsOf: url, encoding: .utf8) }
        }
        return (files, assets)
    }

    /// Written beside the one there and then put in its place, so that a stop in the middle leaves the old one.
    public func write(to folder: URL) throws {
        let manager = FileManager.default
        let fresh = folder.deletingLastPathComponent().appending(path: folder.lastPathComponent + ".new", directoryHint: .isDirectory)
        try? manager.removeItem(at: fresh)
        for (path, data) in files.mapValues({ Data($0.utf8) }).merging(assets, uniquingKeysWith: { first, _ in first }) {
            let url = fresh.appending(path: path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        if manager.fileExists(atPath: folder.path(percentEncoded: false)) { _ = try manager.replaceItemAt(folder, withItemAt: fresh) } else { try manager.moveItem(at: fresh, to: folder) }
    }
}
