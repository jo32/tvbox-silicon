import Foundation

extension Site {
    /// A CatVod JavaScript spider that runs on its own: it hands the host a spider object
    /// (`__JS_SPIDER__`, `__jsEvalReturn` or a default export) with the usual methods. A drpy rule
    /// (`var rule = {...}`) needs a drpy engine beside it and is not one.
    static func isJavaScriptSpider(_ data: Data) -> Bool {
        guard !data.starts(with: Data("PK".utf8)) else { return false }
        let text = String(decoding: data.prefix(512 * 1024), as: UTF8.self)
        guard let first = text.first(where: { !$0.isWhitespace && $0 != "\u{FEFF}" }), first != "<", first != "{", first != "[" else { return false }
        return text.contains(#/__JS_SPIDER__|__jsEvalReturn|export[ \t]+default/#) && text.contains(#/\b(detail|category|homeContent|detailContent)\b/#)
    }

    /// The name a Python spider gives itself in `getName`, when it returns a plain string.
    static func pythonSpiderName(_ data: Data) -> String? {
        let text = String(decoding: data.prefix(512 * 1024), as: UTF8.self)
        guard let match = text.firstMatch(of: #/def[ \t]+getName[ \t]*\([ \t]*self[ \t]*\)[ \t]*:\s*return[ \t]+["']([^"'\n]{1,40})["']/#) else { return nil }
        let name = String(match.1).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
}

extension Subscription {
    /// A lone spider added by its own address (`singleSpider`): the subscription's file is the script its source runs.
    var isSingleSpider: Bool { sites.count == 1 && sites[0].api == origin.absoluteString && raw["spider"] == nil }
    /// A lone spider script, a Python `base.spider` class or a CatVod JavaScript spider, added as
    /// a subscription of its own that holds just that source, as a TVBox configuration would list
    /// it: type 3, with the script's address as its api. Nil when `data` is neither.
    static func singleSpider(_ data: Data, origin: URL) -> Subscription? {
        let runtime: SourceRuntime
        // A file named `.py` is a Python spider, whatever it imports: a script that declares a bare
        // `class Spider:` never imports base.spider, so its content says nothing, but the host runs it all the
        // same (#2156).
        if origin.pathExtension.lowercased() == "py", !data.starts(with: Data("PK".utf8)) { runtime = .python }
        else if Site.sniffedRuntime(data) == .python { runtime = .python }
        // A private `.yxjs` script is sealed, so its spider code can't be seen: its header names the language.
        else if Site.isJavaScriptSpider(data) || PrivateScript.header(of: data)?.runtime == .javascript { runtime = .javascript }
        else { return nil }
        let file = origin.deletingPathExtension().lastPathComponent
        let key = file.isEmpty || file == "/" ? "spider" : file
        let name = (runtime == .python ? Site.pythonSpiderName(data) : nil) ?? key
        let api = origin.absoluteString
        let raw: [String: JSONValue] = ["key": .string(key), "name": .string(name), "type": .number(3), "api": .string(api),
                                        "searchable": .number(1), "quickSearch": .number(1), "filterable": .number(1)]
        var site = Site(key: key, name: name, type: 3, api: api, raw: raw)
        // An address that names no `.py` or `.js` file runs as what its content showed.
        if site.runtime != runtime { site.detectedRuntime = runtime }
        return Subscription(origin: origin, importedAt: Date(), sites: [site], lives: [], raw: ["sites": .array([.object(raw)])])
    }
}

/// Spiders and subscriptions the viewer added from a file on this device. Each is copied into the
/// app's storage and gets an address on a reserved host (`.invalid` never resolves, RFC 2606), so
/// subscriptions, sources and the script hosts read it as they read a download, and the address
/// stays the same when an update moves the app's container.
public enum ImportedFiles {
    static let host = "files.yingxia.invalid"
    static var directory: URL {
        #if os(tvOS)
        URL.cachesDirectory.appending(path: "ImportedFiles", directoryHint: .isDirectory)
        #else
        URL.applicationSupportDirectory.appending(path: "ImportedFiles", directoryHint: .isDirectory)
        #endif
    }

    /// Which of several picked files are added as subscriptions. With a subscription among them (a JSON, a playlist),
    /// only the first one is: scripts picked alongside it are its supporting files, which a bare `api` like `视频.js`
    /// needs beside it (#2902). Picked on their own, every script is a spider of its own (#4408).
    public static func subscriptions(among files: [URL]) -> [URL] {
        if let subscription = files.first(where: { !isScript($0) }) { return [subscription] }
        return files
    }

    static func isScript(_ file: URL) -> Bool { ["js", "mjs", "py", "yxjs", "yxpy"].contains(file.pathExtension.lowercased()) }

    /// The name a picked file is stored under: its file name with `/` replaced by `_` and leading or trailing dots
    /// and spaces trimmed. Nil when nothing is left to name it.
    public static func storedName(for fileName: String) -> String? {
        let name = fileName.replacingOccurrences(of: "/", with: "_").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return name.isEmpty ? nil : name
    }

    /// Copies a picked file in, replacing an earlier copy of the same name, and returns its address.
    public static func add(_ file: URL) throws -> URL { try add(file, as: nil) }

    /// Copies a picked file in under `name` (default: its own stored name, `storedName(for:)`), replacing an earlier
    /// copy of that name, and returns its address (#1682: keeping both copies stores the new one under a free name).
    public static func add(_ file: URL, as name: String?) throws -> URL {
        guard let name = storedName(for: name ?? file.lastPathComponent) else { throw TVError.invalidURL }
        let data = try read(file)
        // A picked subscription can be a single-spider script: complete ones run past 20 MB (#5824), so the cap
        // matches the subscription download limit instead of its own smaller one.
        guard data.count <= HTTPClient.subscriptionLimit else { throw TVError.unsupported(L10n.text("The file is larger than %lld MB.", HTTPClient.subscriptionLimit / 1_000_000)) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appending(path: name), options: .atomic)
        return address(name)
    }

    /// Whether a file with `name` is already stored here. Letter case is ignored, as the file system does: "TVBox.json"
    /// and "tvbox.json" are one file on iPhone, iPad and Mac.
    public static func contains(named name: String) -> Bool {
        guard let name = storedName(for: name) else { return false }
        return names().contains { $0.compare(name, options: .caseInsensitive) == .orderedSame }
    }

    /// A free name for a copy kept beside the names in `taken`: "tvbox.json" becomes "tvbox 2.json", then
    /// "tvbox 3.json"; a name without an extension becomes "notes 2". The given name itself when it is free; nil when
    /// there is no usable name.
    public static func availableName(for name: String, taken: Set<String>) -> String? {
        guard let name = storedName(for: name) else { return nil }
        let lower = Set(taken.map { $0.lowercased() })
        guard lower.contains(name.lowercased()) else { return name }
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        // A leading-dot name such as ".hidden" has no extension to keep before the number.
        let stem = base.isEmpty ? name : base
        var number = 2
        while true {
            let candidate = ext.isEmpty || base.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)"
            if !lower.contains(candidate.lowercased()) { return candidate }
            number += 1
        }
    }

    /// How a pick's files would be stored (#1682): each one's stored name, whether its name clashes with a file
    /// already stored or an earlier file of the same pick, and the free name the new copy takes when both are kept.
    public struct Plan: Equatable, Sendable {
        public struct Item: Equatable, Sendable {
            /// The stored name the file replaces when the viewer chooses Replace.
            public let name: String
            /// Whether another stored file (or an earlier file of this pick) already has that name.
            public let isConflict: Bool
            /// The name the file is stored under when the viewer chooses Keep Both; `name` itself when it does not clash.
            public let keptName: String
        }
        public let items: [Item]
        public var hasConflicts: Bool { items.contains(where: \.isConflict) }
        /// The clashing files' names, in the order they were picked.
        public var conflictingNames: [String] { items.filter(\.isConflict).map(\.name) }
        /// The free names the clashing files take when both copies are kept.
        public var keptNames: [String] { items.filter(\.isConflict).map(\.keptName) }
    }

    /// Plans how the picked files named `names` are stored, against the files already stored (`existing`). A name is
    /// compared without letter case, as `contains(named:)` does.
    public static func plan(forNames names: [String], existing: Set<String>) -> Plan {
        var taken = Set(existing.map { $0.lowercased() })
        var items: [Plan.Item] = []
        for raw in names {
            guard let name = storedName(for: raw) else {
                items.append(Plan.Item(name: raw, isConflict: false, keptName: raw))
                continue
            }
            let clash = taken.contains(name.lowercased())
            let kept = clash ? (availableName(for: name, taken: taken) ?? name) : name
            taken.insert(kept.lowercased())
            items.append(Plan.Item(name: name, isConflict: clash, keptName: kept))
        }
        return Plan(items: items)
    }

    /// Reads a picked or opened file through a file coordinator, which first downloads an iCloud Drive file
    /// that is only a placeholder on this device; a plain read fails on those.
    public static func read(_ file: URL) throws -> Data {
        var coordination: NSError?
        var result: Result<Data, Error> = .failure(TVError.invalidURL)
        NSFileCoordinator().coordinate(readingItemAt: file, options: .withoutChanges, error: &coordination) { url in
            result = Result { try Data(contentsOf: url) }
        }
        if let coordination { throw coordination }
        return try result.get()
    }

    /// What kind of file the copy behind `address` is, for the diagnostic line of an import that failed: its extension
    /// and what its first bytes look like, nothing of its content or name. Nil for any other address. A file that isn't
    /// a subscription fails as "the data isn't in the correct format" whatever it is, which alone doesn't say what
    /// people pick (error group a4bc0d19c6fe).
    public static func shape(of address: String) -> String? {
        guard let url = URL(string: address), url.host()?.lowercased() == host, let file = file(for: url) else { return nil }
        let ext = url.pathExtension.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(8)
        guard let data = try? Data(contentsOf: file) else { return "ext=\(ext.isEmpty ? "-" : String(ext)) looks=missing" }
        return "ext=\(ext.isEmpty ? "-" : String(ext)) looks=\(looks(data))"
    }

    /// A coarse name for a file's content from its first bytes.
    static func looks(_ data: Data) -> String {
        let head = [UInt8](data.prefix(4096))
        guard !head.isEmpty else { return "empty" }
        if head.starts(with: [0x50, 0x4B]) { return "zip" }
        if head.starts(with: [0x1F, 0x8B]) { return "gzip" }
        if head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF]) { return "utf16" }
        if head.contains(0) { return "binary" }
        // The cut may fall inside a character: up to three bytes less still reads as UTF-8 when the file is.
        guard let text = (0...3).lazy.compactMap({ String(data: Data(head.dropLast($0)), encoding: .utf8) }).first else { return "other-encoding" }
        let body = text.drop { $0.isWhitespace || $0 == "\u{FEFF}" }
        if body.hasPrefix("{") || body.hasPrefix("[") { return "json" }
        if body.hasPrefix("<") { return "markup" }
        if body.hasPrefix("#EXTM3U") || body.hasPrefix("#EXTINF") { return "playlist" }
        if text.contains(#/\b(var|let|const)\s+rule\s*=/#) { return "rule-script" }
        if text.contains(#/\b(function|import|def|class)\b/#) { return "script" }
        return "text"
    }

    /// Deletes the copy behind an address on the reserved host; any other address is left alone.
    public static func remove(_ address: String) {
        guard let url = URL(string: address), let file = file(for: url) else { return }
        try? FileManager.default.removeItem(at: file)
    }

    public static func isImported(_ address: String) -> Bool { URL(string: address)?.host()?.lowercased() == host }

    /// The names of the files here, sorted (the assistant's script tools, App/Agent/Tools).
    public static func names() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The copy named `name`, straight in the folder; nil for a name that would reach outside it.
    public static func file(named name: String) -> URL? {
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\\") else { return nil }
        return directory.appending(path: name)
    }

    /// The address a subscription or source uses for the copy named `name`.
    public static func address(named name: String) -> URL { address(name) }

    static func address(_ name: String) -> URL {
        var components = URLComponents()
        components.scheme = "https"; components.host = host; components.path = "/" + name
        return components.url!
    }

    /// The copy behind an address on the reserved host: one file, straight in the folder.
    static func file(for url: URL) -> URL? {
        guard url.host()?.lowercased() == host else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 1, let name = parts.first, !name.hasPrefix(".") else { return directory.appending(path: ".missing") }
        return directory.appending(path: name)
    }

    /// What an address on the reserved host holds; nil for every other address, which loads as usual.
    static func data(at url: URL) throws -> Data? {
        guard let file = file(for: url) else { return nil }
        guard let data = try? Data(contentsOf: file) else {
            // A config added as a file can name files beside it (`./x.js`, `./py/x.py`), and only the config itself was
            // added. That isn't a file from another device, so it says what is missing instead. A file right beside the
            // config has a one-part address like a file added on its own, and said "hasn't reached this device" (#4153).
            // A subscription's own file missing here, one added on another device, never gets this far: its row says so
            // and it isn't loaded (`Store.fetch`, #842), so what is read here is a file a loaded config names.
            throw TVError.unsupported(L10n.text("This source needs %@, a file next to its config. Only the config file itself was added, so add the config by its web address instead.", "." + url.path(percentEncoded: false)))
        }
        return data
    }

    /// What a file's address says when its copy isn't here. The subscription list follows the viewer to their other
    /// devices through iCloud, and a file's copy only when it is small (`syncedTexts`, #1235), so this is nearly always a
    /// large file, or one still on its way, added on another device (#842).
    /// Shown on a subscription's row, before anything is read from it.
    public static var missingMessage: String {
        L10n.text("This file hasn't reached this device. A small file added on another device syncs through iCloud; for a large one, use a web address instead.")
    }

    /// An address on the reserved host whose copy isn't on this device.
    public static func isMissing(_ address: String) -> Bool {
        guard let url = URL(string: address), let file = file(for: url) else { return false }
        return !FileManager.default.fileExists(atPath: file.path)
    }
}
