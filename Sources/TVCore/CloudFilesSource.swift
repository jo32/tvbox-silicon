import Foundation

/// A folder of a drive in Cloud Files chosen for that drive source's home page (#8450, #5070), as a comic
/// library folder is kept: named by drive key and folder id, so the same folder of another drive stays its
/// own. Only the drive key, the folder id and its name are kept — never a sign-in or cookie; opening it
/// still goes through the drive's own saved sign-in in Cloud Files.
public struct CloudHomeFolder: Codable, Hashable, Identifiable, Sendable {
    public var drive: String
    public var folder: String
    public var name: String
    public var id: String { drive + "|" + folder }

    public init(drive: String, folder: String, name: String) {
        self.drive = drive; self.folder = folder; self.name = name
    }
}

/// The folders chosen for drive sources' home pages, kept in the open profile's defaults like comic
/// libraries, so one profile's chosen folders do not show on another's home pages.
public enum CloudHomeFolders {
    static let key = "cloudHomeFolders.v1"

    public static func all(defaults: UserDefaults) -> [CloudHomeFolder] {
        defaults.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([CloudHomeFolder].self, from: $0) } ?? []
    }

    public static func folders(drive: CloudFilesDrive, defaults: UserDefaults) -> [CloudHomeFolder] {
        all(defaults: defaults).filter { $0.drive == drive.key }
    }

    public static func contains(drive: CloudFilesDrive, folder: String, defaults: UserDefaults) -> Bool {
        all(defaults: defaults).contains { $0.drive == drive.key && $0.folder == folder }
    }

    /// Chooses the folder for its drive source's home page, or takes it off when it already is chosen.
    public static func toggle(drive: CloudFilesDrive, folder: String, name: String, defaults: UserDefaults) {
        var kept = all(defaults: defaults)
        if let index = kept.firstIndex(where: { $0.drive == drive.key && $0.folder == folder }) {
            kept.remove(at: index)
        } else {
            kept.append(CloudHomeFolder(drive: drive.key, folder: folder, name: name))
        }
        defaults.set(try? JSONEncoder().encode(kept), forKey: key)
    }
}

/// Each drive in Cloud Files as a source of its own, so Global Search asks it beside the subscription's
/// sources: Quark and UC search the account's files, an AList server its search index, an Emby or Jellyfin
/// server its libraries. Its page browses the drive as TVBox's drive spiders do, a folder opening as a
/// listing. A folder a search finds opens as a video: its episodes are the files it holds, then each
/// subfolder's as a line of its own, so a series lists its seasons. A WebDAV or SMB share has no index
/// to ask, so its search walks its folders within bounds (`walkSearch`) instead of answering nothing.
public enum CloudFilesSource {
    static let keyPrefix = "builtin.files."
    static let api = "csp_YingxiaCloudFiles"
    static let pageSize = 50
    /// Subfolder listings a folder's details fetch at once.
    static let subfolderWidth = 8
    /// Bounds on a WebDAV or SMB search's walk (#9124): how far below the share's root it lists, how
    /// many folders it asks the share for, how many matches it keeps, and how long it may take. A share is
    /// usually a NAS on the viewer's own network, but a walk is still one listing per folder, so it
    /// stops at these rather than crawl a whole library for one query. The next search goes on from there.
    static let searchDepth = 6
    static let searchListings = 600
    static let searchMatches = 500
    static let searchSeconds: TimeInterval = 20

    /// The sources of the drives in Cloud Files now.
    public static func sites() -> [Site] { CloudFiles.drives().filter(\.searches).map(site) }

    /// The media-server kinds that Cloud Files actually distinguishes. Emby and Jellyfin share one
    /// configured kind; a user-chosen server name cannot tell us which one is answering.
    public enum MediaServerKind: String, CaseIterable, Hashable, Sendable {
        case emby, plex

        public var label: String {
            switch self {
            case .emby: "Emby/Jellyfin"
            case .plex: "Plex"
            }
        }

        init?(drive: CloudFilesDrive) {
            guard case .alist(let server) = drive else { return nil }
            if server.isEmby { self = .emby }
            else if server.isPlex { self = .plex }
            else { return nil }
        }
    }

    private static let mediaServerKindKey = "cloudFilesMediaServerKind"

    static func site(_ drive: CloudFilesDrive) -> Site {
        let key = keyPrefix + drive.key, name = L10n.text("My %@", drive.name)
        // A drive whose search can only answer empty (Guangya, China Mobile Cloud, Xunlei: see
        // `search`) is still a source to browse, but must not join Global Search as searchable:
        // every query would ask it and get nothing back.
        let searchable: Double = drive.answersSearch ? 1 : 0
        var raw: [String: JSONValue] = ["key": .string(key), "name": .string(name), "type": .number(3), "api": .string(api),
                                        "searchable": .number(searchable), "quickSearch": .number(searchable)]
        // Keep the non-sensitive, typed server kind with the locally produced search source. Reading
        // a result's badge should not load accounts from the Keychain again or contact any server.
        if let kind = MediaServerKind(drive: drive) {
            raw[mediaServerKindKey] = .string(kind.rawValue)
        }
        return Site(key: key, name: name, type: 3, api: api, raw: raw)
    }

    /// Only app-created Cloud Files server sources can advertise their kind. Imported subscription
    /// sources, even those using a similar name or supplying the same raw field, are not evidence.
    public static func mediaServerKind(of site: Site) -> MediaServerKind? {
        guard site.api == api, site.key.hasPrefix(keyPrefix + "alist."), site.provenance == nil,
              let raw = site.raw[mediaServerKindKey]?.string else { return nil }
        return MediaServerKind(rawValue: raw)
    }

    /// Answers a spider request (`play`, `ids`, `wd`, a folder's `t`, or the home page) in TVBox's JSON.
    static func request(_ site: Site, params: [String: String]) async throws -> [String: JSONValue] {
        guard let drive = CloudFiles.drive(key: String(site.key.dropFirst(keyPrefix.count))) else {
            throw TVError.unsupported(L10n.text("This file's drive is no longer in Cloud Files."))
        }
        if let address = params["play"] {
            guard let entry = Entry(address), !entry.isFolder else { throw TVError.invalidURL }
            let url = try await CloudFiles.stream(drive, id: entry.id, name: entry.name)
            return ["parse": .number(0), "url": .string(url.absoluteString)]
        }
        if let ids = params["ids"] {
            guard let entry = Entry(ids) else { throw TVError.invalidURL }
            return ["list": .array([.object(try await details(entry, in: drive))])]
        }
        let page = max(1, Int(params["pg"] ?? "") ?? 1)
        if let query = params["wd"], !query.isEmpty {
            let found = try await search(query, in: drive, page: page)
            return ["list": .array(found.files.map { .object(video($0, opensAsListing: false)) }), "pagecount": .number(Double(found.pages))]
        }
        // Folders chosen for this source's home page (#8450, #5070): one opens as the home page, several
        // list as its folders. Browsing only — search above still asks the whole drive, as before, so a
        // chosen folder does not hide the rest of the drive from search.
        let chosen = params["t"] == nil ? await chosenHomeFolders(drive) : []
        if case .folders(let folders) = home(chosen) {
            guard page == 1 else { return ["list": .array([]), "pagecount": .number(1)] }
            let entries = folders.map { CloudFile(id: $0.folder, name: $0.name, isFolder: true) }
            return ["class": .array([]), "list": .array(entries.map { .object(video($0, opensAsListing: true)) }), "pagecount": .number(1)]
        }
        var homeFolder: CloudHomeFolder?
        if case .folder(let folder) = home(chosen) { homeFolder = folder }
        // An Emby or Jellyfin film or series library lists a page at a time (#1208).
        if case .alist(let server) = drive, server.isEmby {
            let folder = params["t"].flatMap(Entry.init)?.id ?? homeFolder?.folder ?? drive.root
            let found = try await homeListing(homeFolder) { try await Emby.shared.page(server, id: folder, page: page, size: pageSize) }
            let files = CloudFile.arranged(found.files).filter { $0.isFolder || drive.plays($0) }
            return ["class": .array([]), "list": .array(files.map { .object(video($0, opensAsListing: true)) }), "pagecount": .number(Double(found.pages))]
        }
        // A Plex film or series library lists a page at a time, like an Emby one.
        if case .alist(let server) = drive, server.isPlex {
            let folder = params["t"].flatMap(Entry.init)?.id ?? homeFolder?.folder ?? drive.root
            let found = try await homeListing(homeFolder) { try await Plex.shared.page(server, id: folder, page: page, size: pageSize) }
            let files = CloudFile.arranged(found.files).filter { $0.isFolder || drive.plays($0) }
            return ["class": .array([]), "list": .array(files.map { .object(video($0, opensAsListing: true)) }), "pagecount": .number(Double(found.pages))]
        }
        // The home page is the chosen folder, else the drive's first folder; a folder lists in one page.
        guard page == 1 else { return ["list": .array([]), "pagecount": .number(1)] }
        let folder = params["t"].flatMap(Entry.init)?.id ?? homeFolder?.folder ?? drive.root
        let files = try await homeListing(homeFolder) { try await CloudFiles.list(drive, folder: folder) }
            .filter { $0.isFolder || drive.plays($0) }
        return ["class": .array([]), "list": .array(files.map { .object(video($0, opensAsListing: true)) }), "pagecount": .number(1)]
    }

    /// How a source's home page opens from its chosen folders: none keeps the drive's root, one opens
    /// that folder, several list as the home page's folders.
    enum Home: Equatable {
        case root, folder(CloudHomeFolder), folders([CloudHomeFolder])
    }

    static func home(_ chosen: [CloudHomeFolder]) -> Home {
        switch chosen.count {
        case 0: .root
        case 1: .folder(chosen[0])
        default: .folders(chosen)
        }
    }

    /// The folders chosen for this drive's source, from the open profile's defaults.
    private static func chosenHomeFolders(_ drive: CloudFilesDrive) async -> [CloudHomeFolder] {
        await MainActor.run { CloudHomeFolders.folders(drive: drive, defaults: Profiles.shared.currentDefaults) }
    }

    /// Listing the one chosen home folder, saying so when it no longer opens instead of answering an
    /// empty home page: it may have been moved or deleted since it was chosen. A refused sign-in or a
    /// folder password keeps its own message, which already says what to do.
    static func homeListing<T>(_ home: CloudHomeFolder?, _ list: () async throws -> T) async throws -> T {
        do {
            return try await list()
        } catch {
            guard let home, !(error is CancellationError), !(error is CloudFilesError) else { throw error }
            throw TVError.unsupported(L10n.text("The folder chosen for this source's home page, %@, could not be opened. It may have been moved or deleted; long-press a folder in Cloud Files to choose another, or remove it there to browse the whole drive again.", home.name))
        }
    }

    /// Folders and the files that play here, whose names hold `query`.
    static func search(_ query: String, in drive: CloudFilesDrive, page: Int) async throws -> (files: [CloudFile], pages: Int) {
        // One raw page of the drive's own search, before the playable filter below.
        let fetch: (Int) async throws -> (files: [CloudFile], total: Int)
        switch drive {
        case .quark: fetch = { try await QuarkFiles.quark.search(query, page: $0, size: pageSize) }
        case .uc: fetch = { try await QuarkFiles.uc.search(query, page: $0, size: pageSize) }
        case .pan115: fetch = { try await Pan115Files.shared.search(query, page: $0, size: pageSize) }
        case .baidu: fetch = { try await BaiduFiles.shared.search(query, page: $0, size: pageSize) }
        case .tianyi: fetch = { try await TianyiFiles.shared.search(query, page: $0, size: pageSize) }
        case .pan123: fetch = { try await Pan123Files.shared.search(query, page: $0, size: pageSize) }
        // Guangya's web page has no search to ask.
        case .guangya: return ([], 1)
        // China Mobile Cloud's search wants more of the web page's state than its sign-in; browse instead.
        case .yun139: return ([], 1)
        case .aliyun: fetch = { try await AliyunFiles.shared.search(query, page: $0, size: pageSize) }
        // Xunlei's app API has no name search to ask; browse instead.
        case .xunlei: return ([], 1)
        case .alist(let server) where server.isWebDAV || server.isSMB:
            // No index to ask: walk this share's own folders, with only its own account (#9124).
            return try await walkSearch(query, root: drive.root, page: page,
                                        plays: { drive.plays($0) },
                                        kept: { await ShareListings.shared.kept(drive, folder: $0) },
                                        list: { try await ShareListings.shared.list(drive, folder: $0) })
        case .alist(let server) where server.isEmby: fetch = { try await Emby.shared.search(server, query, page: $0, size: pageSize) }
        case .alist(let server) where server.isFnOS: fetch = { try await FnOS.shared.search(server, query, page: $0, size: pageSize) }
        case .alist(let server) where server.isPlex: fetch = { try await Plex.shared.search(server, query, page: $0, size: pageSize) }
        case .alist(let server): fetch = { try await AList.shared.search(server, query, page: $0, size: pageSize) }
        case .local: return ([], 1)
        }
        return try await playableSearchPage(page, plays: { drive.plays($0) }, fetch: fetch)
    }

    /// One page of a drive search's playable results. The drive pages its raw hits — folders and files
    /// that don't play here among them — so filtering one raw page could answer empty while playable
    /// hits sat on later pages, which nothing then reached. Raw pages are read from the first until
    /// this page is full or the hits run out; `pages` counts the playable ones when the end was seen,
    /// and otherwise says only that one more page follows, since the rest hasn't been read.
    static func playableSearchPage(_ page: Int, plays: (CloudFile) -> Bool,
                                   fetch: (Int) async throws -> (files: [CloudFile], total: Int)) async throws -> (files: [CloudFile], pages: Int) {
        let page = max(1, page)
        var playable: [CloudFile] = []
        var rawPage = 1, rawSeen = 0, exhausted = false
        var lastFirst: String?
        while playable.count < page * pageSize {
            try Task.checkCancellation()
            let found = try await fetch(rawPage)
            if let first = found.files.first?.id, first == lastFirst { exhausted = true; break }
            lastFirst = found.files.first?.id
            rawSeen += found.files.count
            playable += found.files.filter { $0.isFolder || plays($0) }
            // An empty raw page, or the drive's own total in hand, ends the hits. A drive that
            // answers the same page again would never reach its total, so a repeat ends them too.
            if found.files.isEmpty || rawSeen >= found.total { exhausted = true; break }
            rawPage += 1
        }
        let start = (page - 1) * pageSize
        let files = start < playable.count ? Array(playable[start..<min(playable.count, start + pageSize)]) : []
        let pages = exhausted ? max(1, (playable.count + pageSize - 1) / pageSize) : page + 1
        return (files, max(pages, files.isEmpty ? 1 : page))
    }

    /// A WebDAV or SMB share searched by walking it (#9124): folders and playable files whose names
    /// hold every word of `query`, breadth first from `root`, a level at a time with a few listings at
    /// once. Bounded by `searchDepth`, `searchListings`, `searchMatches` and `searchSeconds`; a folder
    /// already listed is never listed again, so a share that links back into itself cannot loop the
    /// walk, and the bounds stop it even where every link has a new path. A folder that fails to list
    /// is skipped; the root failing throws, so a share that cannot be reached says so instead of
    /// answering an empty search. Matches keep walk order and page like the other drives' searches.
    ///
    /// A folder an earlier search listed (`kept`) costs nothing, so in a library larger than the bounds each search
    /// reaches folders the last one didn't; counting them stopped every search at the same place (#9544). A later page
    /// asks for nothing new: more matches in the middle would move the ones already shown.
    static func walkSearch(_ query: String, root: String, page: Int,
                           plays: @Sendable (CloudFile) -> Bool,
                           kept: @Sendable (String) async -> [CloudFile]? = { _ in nil },
                           list: @escaping @Sendable (String) async throws -> [CloudFile]) async throws -> (files: [CloudFile], pages: Int) {
        let words = Self.searchWords(query)
        guard !words.isEmpty else { return ([], 1) }
        let deadline = ContinuousClock.now + .seconds(searchSeconds)
        var matches: [CloudFile] = [], matched = Set<String>(), visited: Set<String> = [root]
        var level = [root], depth = 0, asked = 0, known = 0, left = 0
        var budget = searchListings
        while !level.isEmpty, matches.count < searchMatches {
            try Task.checkCancellation()
            var answers = [[CloudFile]?](repeating: nil, count: level.count), missing: [Int] = []
            for (index, folder) in level.enumerated() {
                if let files = await kept(folder) { answers[index] = files; known += 1 } else { missing.append(index) }
            }
            if depth == 0 {
                if missing.isEmpty { if page > 1 { budget = 0 } }
                else { answers[0] = try await list(root); asked += 1; missing = [] }
            }
            // A few at a time, so the time limit holds within a level of hundreds of folders too.
            while !missing.isEmpty, asked < budget, ContinuousClock.now < deadline {
                try Task.checkCancellation()
                let batch = Array(missing.prefix(min(subfolderWidth * 2, budget - asked)))
                missing.removeFirst(batch.count)
                asked += batch.count
                let folders = batch.map { CloudFile(id: level[$0], name: level[$0], isFolder: true) }
                let found = await batched(folders, width: subfolderWidth) { (try? await list($0.id)) ?? [] }
                for (index, files) in zip(batch, found) { answers[index] = files }
            }
            left += missing.count
            var next: [String] = []
            for files in answers {
                for file in files ?? [] {
                    if (file.isFolder || plays(file)), matched.insert(file.id).inserted,
                       Self.searchMatches(file, words: words, root: root) {
                        matches.append(file)
                        if matches.count >= searchMatches { break }
                    }
                    if file.isFolder, depth < searchDepth, visited.insert(file.id).inserted {
                        next.append(file.id)
                    }
                }
                if matches.count >= searchMatches { break }
            }
            level = next
            depth += 1
        }
        // Counts only: whether an empty answer covered the whole share or stopped at the bounds.
        Diagnostics.shared.record(.info, "files", "share search asked=\(asked) kept=\(known) left=\(left) levels=\(depth) matches=\(matches.count)")
        let pages = max(1, (matches.count + pageSize - 1) / pageSize)
        let start = (max(1, page) - 1) * pageSize
        guard start < matches.count else { return ([], pages) }
        return (Array(matches[start..<min(matches.count, start + pageSize)]), pages)
    }

    /// Query words with punctuation folded to spaces, so "Iron Man" and "Spider-Man" ask for the
    /// same words a share spells "Iron.Man.2008.mkv" or "Spider Man" (#2328).
    static func searchWords(_ query: String) -> [String] {
        normalizedSearchText(query).split(separator: " ").map(String.init)
    }

    /// Whether every query word is in the file's name or the name of the folder it lies in, one of them at least in its
    /// own name: "Iron Man S01E01" finds "S01E01.mkv" inside an "Iron Man" folder, while "Iron Man" finds the folder
    /// and not each of its files. Folders further up, the share's root among them, say nothing about a file: with the
    /// whole path a word of theirs matched every file of the share.
    static func searchMatches(_ file: CloudFile, words: [String], root: String) -> Bool {
        let own = normalizedSearchText(file.name)
        if words.allSatisfy(own.contains) { return true }
        guard words.contains(where: own.contains) else { return false }
        let folder = file.id.split(separator: "/").dropLast()
        guard folder.count > root.split(separator: "/").count, let name = folder.last else { return false }
        let both = normalizedSearchText(String(name)) + " " + own
        return words.allSatisfy(both.contains)
    }

    private static func normalizedSearchText(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        let spaced = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(spaced).split(separator: " ").joined(separator: " ")
    }

    /// A list entry. A folder found by a search opens as details; one met while browsing, as a listing.
    static func video(_ file: CloudFile, opensAsListing: Bool) -> [String: JSONValue] {
        var fields: [String: JSONValue] = ["vod_id": .string(Entry(file).token), "vod_name": .string(title(file))]
        if let artwork = file.artwork { fields["vod_pic"] = .string(artwork.absoluteString) }
        if file.isFolder, opensAsListing { fields["vod_tag"] = .string("folder") }
        if !file.isFolder, file.size > 0 { fields["vod_remarks"] = .string(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)) }
        return fields
    }

    /// A file is one episode. A folder's are the files in it that play here, then each subfolder's as a line.
    static func details(_ entry: Entry, in drive: CloudFilesDrive) async throws -> [String: JSONValue] {
        var fields: [String: JSONValue] = ["vod_id": .string(entry.token), "vod_name": .string(title(entry.file))]
        // The title its name gives, for the page and for its TMDB lookup (#1220, #1333): "The.Silent.Storm.2026.S01.2160p"
        // is The Silent Storm · Season 1, from 2026. The name itself stays in the remarks, where the lookup reads it too.
        let name = MediaName(entry.name, isFile: !entry.isFolder)
        if name.isTitle {
            let season = name.season.map { L10n.text("Season %@", String($0)) }
            fields["vod_name"] = .string([name.title, season].compactMap { $0 }.joined(separator: " "))
            fields["vod_remarks"] = .string(title(entry.file))
            if let year = name.year { fields["vod_year"] = .string(String(year)) }
        }
        guard entry.isFolder else {
            fields["vod_play_from"] = .string(lineName(drive.name))
            // A film an Emby or Jellyfin server keeps in several versions lists each, named by its picture (#3930).
            if case .alist(let server) = drive, server.isEmby, let versions = try? await Emby.shared.versions(server, id: entry.id) {
                fields["vod_play_url"] = .string(versions.map(versionEpisode).joined(separator: "#"))
            } else {
                fields["vod_play_url"] = .string(episode(entry.file))
            }
            return fields
        }
        let (files, versions) = try await folder(entry.id, in: drive)
        // Every subfolder is a line of its own: looking into only the first 20 silently hid the
        // rest of a folder of films (#4619). Listings run a few at a time, in folder order.
        let subfolders = files.filter(\.isFolder)
        let inside = await batched(subfolders, width: subfolderWidth) { file -> Folder in
            (try? await folder(file.id, in: drive)) ?? (files: [], versions: [])
        }
        func named(_ name: String, _ versions: [(label: String, files: [CloudFile])]) -> [(name: String, files: [CloudFile])] {
            versions.map { (name: name + " · " + $0.label, files: $0.files) }
        }
        let lines = playlist(entry.name, files, subfolders: named(entry.name, versions) + zip(subfolders, inside).flatMap { folder, listing in
            [(name: folder.name, files: listing.files)] + named(folder.name, listing.versions)
        }, drive: drive)
        guard !lines.isEmpty else {
            // The kinds of file it held, so a report says why nothing plays.
            let types = Dictionary(grouping: (files + inside.flatMap(\.files)).filter { !$0.isFolder }) { ($0.name as NSString).pathExtension.lowercased() }
                .map { "\($0.key.isEmpty ? "-" : $0.key)×\($0.value.count)" }.sorted().joined(separator: " ")
            Diagnostics.shared.record(.warning, "files", "nothing plays folders=\(subfolders.count) files=\(types.isEmpty ? "none" : types)")
            throw TVError.unsupported(L10n.text("This folder has no videos Apple devices can play."))
        }
        fields["vod_play_from"] = .string(lines.map { lineName($0.name) }.joined(separator: "$$$"))
        fields["vod_play_url"] = .string(lines.map { $0.files.map(episode).joined(separator: "#") }.joined(separator: "$$$"))
        return fields
    }

    /// The folder's own files, then each subfolder's, leaving out those with nothing that plays here.
    static func playlist(_ name: String, _ files: [CloudFile], subfolders: [(name: String, files: [CloudFile])],
                         drive: CloudFilesDrive) -> [(name: String, files: [CloudFile])] {
        ([(name: name, files: files)] + subfolders).map { line in (name: line.name, files: line.files.filter { !$0.isFolder && drive.plays($0) }) }
            .filter { !$0.files.isEmpty }
    }

    private typealias Folder = (files: [CloudFile], versions: [(label: String, files: [CloudFile])])
    /// A folder's files, and the lines its episodes' versions make on an Emby or Jellyfin server (#9643).
    private static func folder(_ id: String, in drive: CloudFilesDrive) async throws -> Folder {
        if case .alist(let server) = drive, server.isEmby {
            let found = try await Emby.shared.folder(server, id: id)
            return (CloudFile.arranged(found.files), found.versions.map { (label: $0.label, files: CloudFile.arranged($0.files)) })
        }
        return (try await CloudFiles.list(drive, folder: id), [])
    }

    /// `work` over every item, at most `width` at a time, answers in item order.
    static func batched<T: Sendable>(_ items: [CloudFile], width: Int,
                                     _ work: @escaping @Sendable (CloudFile) async -> T) async -> [T] {
        await withTaskGroup(of: (Int, T).self) { group in
            var next = 0
            func add() {
                guard next < items.count else { return }
                let index = next
                next += 1
                group.addTask { (index, await work(items[index])) }
            }
            for _ in 0..<min(width, items.count) { add() }
            var answers = [T?](repeating: nil, count: items.count)
            for await (index, answer) in group { answers[index] = answer; add() }
            return answers.map { $0! }
        }
    }

    /// A drive's folder or video as a title of its source: a folder's page lists its videos, then each subfolder's as a line,
    /// and finds the title on TMDB (#880).
    public static func titleVideo(_ file: CloudFile, poster: URL? = nil) -> Video {
        Video(id: Entry(file).token, name: title(file), poster: poster ?? file.artwork)
    }

    /// The folder or file a listed title of a drive's source is, with the artwork its drive keeps.
    public static func file(of video: Video) -> CloudFile? {
        Entry(video.id).map { CloudFile(id: $0.id, name: $0.name, isFolder: $0.isFolder, artwork: video.poster) }
    }

    /// The source a drive's titles open from, in Cloud Files too.
    public static func client(_ drive: CloudFilesDrive, origin: URL) -> CatalogClient {
        CatalogClient(site: site(drive), origin: origin)
    }

    /// The drive a source of Cloud Files browses.
    public static func drive(of site: Site) -> CloudFilesDrive? { drive(sourceKey: site.key) }

    /// The drive behind a source key that history or favorites kept.
    public static func drive(sourceKey: String) -> CloudFilesDrive? {
        sourceKey.hasPrefix(keyPrefix) ? CloudFiles.drive(key: String(sourceKey.dropFirst(keyPrefix.count))) : nil
    }

    static func episode(_ file: CloudFile) -> String { lineName(sized(title(file), file)) + "$" + Entry(file).token }
    /// A version of a film, by what tells it apart: "4K" rather than the film's whole name again.
    static func versionEpisode(_ file: CloudFile) -> String {
        let label = title(file).components(separatedBy: " · ").last ?? title(file)
        return lineName(sized(label, file)) + "$" + Entry(file).token
    }
    /// A version's name with its file size, "4K [2.1 GB]", so the episode pickers can show it under the version
    /// (#10533): the size is on the file, not in the name the server gives. Only a server's version, known by its
    /// version id, and only when the name doesn't already say one: a season's version lines keep the episode's own
    /// name ("1. Part"), with no " · " in it to tell them by. The folder's own line keeps its names, so what was
    /// watched on it resumes. History goes by this name, so it is written the same in every region.
    static func sized(_ name: String, _ file: CloudFile) -> String {
        guard file.size >= 1_000_000, Emby.split(file.id).1 != nil, EpisodeFileInfo.size(name) == nil else { return name }
        let size = file.size >= 1_000_000_000 ? String(format: "%.1f GB", Double(file.size) / 1e9) : "\(file.size / 1_000_000) MB"
        return name + " [" + size + "]"
    }
    /// A file's name without its extension.
    static func title(_ file: CloudFile) -> String { file.isFolder ? file.name : (file.name as NSString).deletingPathExtension }
    /// TVBox's play lists separate episodes with `#` and names from addresses with `$`.
    static func lineName(_ name: String) -> String {
        name.replacingOccurrences(of: "$", with: "＄").replacingOccurrences(of: "#", with: "＃")
    }

    /// A file or folder as a video or episode id: its kind, id and name, so details and playback find it
    /// without listing its folder again.
    struct Entry: Equatable {
        let id: String, name: String, isFolder: Bool
        init(_ file: CloudFile) { id = file.id; name = file.name; isFolder = file.isFolder }
        init?(_ token: String) {
            let parts = token.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count == 3, parts[0] == "d" || parts[0] == "f", let id = parts[1].removingPercentEncoding, !id.isEmpty,
                  let name = parts[2].removingPercentEncoding else { return nil }
            self.id = id; self.name = name; isFolder = parts[0] == "d"
        }
        var token: String { [isFolder ? "d" : "f", Self.escape(id), Self.escape(name)].joined(separator: "|") }
        var file: CloudFile { CloudFile(id: id, name: name, isFolder: isFolder) }
        private static let kept = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~/"))
        private static func escape(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: kept) ?? text }
    }
}

/// The folders a share search has listed, kept half an hour: Global Search asks the share again for every query and
/// every page of answers, a large library takes several searches to walk (#9544), and each walk is up to `CloudFilesSource.searchListings` requests to someone's NAS or drive.
/// Browsing always asks the share itself.
actor ShareListings {
    static let shared = ShareListings { try await CloudFiles.list($0, folder: $1) }
    static let keeps: TimeInterval = 1800
    static let limit = 2000
    private struct Key: Hashable { let drive: CloudFilesDrive; let folder: String }
    private var kept: [Key: (files: [CloudFile], date: Date)] = [:]
    private let ask: @Sendable (CloudFilesDrive, String) async throws -> [CloudFile]

    init(ask: @escaping @Sendable (CloudFilesDrive, String) async throws -> [CloudFile]) { self.ask = ask }

    /// What the folder held when a search listed it, while that is kept.
    func kept(_ drive: CloudFilesDrive, folder: String, now: Date = Date()) -> [CloudFile]? {
        kept[Key(drive: drive, folder: folder)].flatMap { now.timeIntervalSince($0.date) < Self.keeps ? $0.files : nil }
    }

    func list(_ drive: CloudFilesDrive, folder: String, now: Date = Date()) async throws -> [CloudFile] {
        let key = Key(drive: drive, folder: folder)
        if let files = kept(drive, folder: folder, now: now) { return files }
        // A folder that fails is asked again next time.
        let files = try await ask(drive, folder)
        if kept.count >= Self.limit { kept = kept.filter { now.timeIntervalSince($0.value.date) < Self.keeps } }
        // Full: the folders kept stay, as dropping them would start the next search over.
        if kept.count < Self.limit || kept[key] != nil { kept[key] = (files, now) }
        return files
    }
}

extension Site {
    /// A drive in Cloud Files, searched and browsed as a source.
    public var isCloudFiles: Bool { key.hasPrefix(CloudFilesSource.keyPrefix) }
}

extension CloudFilesDrive {
    /// Whether its files can be searched: all but folders on this device. A WebDAV or SMB share has
    /// no index, so its search walks its folders within bounds instead (#9124).
    public var searches: Bool {
        if case .local = self { return false }
        return true
    }

    /// Whether a search of its files can answer anything: Guangya, China Mobile Cloud and Xunlei
    /// have no name search to ask (see `CloudFilesSource.search`), so their source browses but
    /// does not join Global Search. Folders on this device never become a source at all.
    public var answersSearch: Bool {
        switch self {
        case .guangya, .yun139, .xunlei, .local: return false
        default: return true
        }
    }
}
