import Foundation

/// Quark and UC Drive through their web API, signed in with the account saved under Cloud Drive
/// Accounts. Every API answer refreshes the `__puus` cookie, and the CDN refuses a download
/// (HTTP 412) without the latest one, so the cookies live here, not only in the saved account. When the web API won't
/// hand over an original (a free account and a large file), the drive's TV sign-in, if there is one, gets it (`QuarkTV`).
actor QuarkFiles {
    enum Service { case quark, uc }
    static let quark = QuarkFiles(.quark)
    static let uc = QuarkFiles(.uc)
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36"

    let service: Service
    private let session: URLSession
    private let account: @Sendable () -> String
    /// The saved cookie the jar was built from; signing in again starts a new jar.
    private var signedIn = ""
    private var jar = CookieJar()
    /// The drive signed in as its TV app, which hands free accounts the originals the web API won't.
    private let tv: QuarkTV

    init(_ service: Service, session: URLSession? = nil, account: (@Sendable () -> String)? = nil, tv: QuarkTV? = nil) {
        self.service = service
        self.tv = tv ?? QuarkTV.shared(service == .quark ? .quark : .uc)
        self.session = session ?? {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpShouldSetCookies = false
            configuration.timeoutIntervalForRequest = 20
            return URLSession(configuration: configuration)
        }()
        self.account = account ?? {
            let accounts = (try? CloudDriveAccounts.load()) ?? CloudDriveAccounts()
            return service == .quark ? accounts.quarkCookie : accounts.ucCookie
        }
    }

    private var name: String { service == .quark ? L10n.text("Quark") : "UC" }
    private var api: String { service == .quark ? "https://drive-pc.quark.cn/1/clouddrive" : "https://pc-api.uc.cn/1/clouddrive" }
    private var query: String { service == .quark ? "pr=ucpro&fr=pc&uc_param_str=" : "pr=UCBrowser&fr=pc&uc_param_str=" }
    private var referer: String { service == .quark ? "https://pan.quark.cn/" : "https://drive.uc.cn/" }

    /// Every file and folder of one folder, paging until the answer's `_total` is in hand: a fixed page
    /// count silently dropped everything past it. Without a total, a short page ends the folder. Pages are
    /// counted by rows received, not files parsed, so an unparsable row cannot page past the end.
    func list(_ folder: String) async throws -> [CloudFile] {
        var files: [CloudFile] = []
        var received = 0
        var page = 1
        var last: String?
        while true {
            let answer = try await call("/file/sort?\(query)&pdir_fid=\(folder)&_page=\(page)&_size=100&_fetch_total=1&_fetch_sub_dirs=0&_sort=file_type:asc,file_name:asc")
            let items = ((answer["data"] as? [String: Any])?["list"] as? [[String: Any]]) ?? []
            // A server that answers the same page again would never reach the total.
            let first = items.first?["fid"] as? String
            if first != nil, first == last { break }
            last = first
            received += items.count
            files += items.compactMap(Self.file)
            if let total = ((answer["metadata"] as? [String: Any])?["_total"] as? NSNumber)?.intValue {
                if items.isEmpty || received >= total { break }
            } else if items.count < 100 { break }
            page += 1
        }
        return files
    }

    /// Files and folders anywhere in the drive whose names hold `keywords`, newest first.
    func search(_ keywords: String, page: Int, size: Int) async throws -> (files: [CloudFile], total: Int) {
        let words = keywords.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+?#"))) ?? keywords
        let answer = try await call("/file/search?\(query)&q=\(words)&_page=\(page)&_size=\(size)&_fetch_total=1&_sort=file_type:desc,updated_at:desc")
        let files = (((answer["data"] as? [String: Any])?["list"] as? [[String: Any]]) ?? []).compactMap(Self.file)
        return (files, ((answer["metadata"] as? [String: Any])?["_total"] as? NSNumber)?.intValue ?? files.count)
    }

    static func file(_ item: [String: Any]) -> CloudFile? {
        guard let id = item["fid"] as? String, let name = item["file_name"] as? String else { return nil }
        let updated = (item["updated_at"] as? NSNumber)?.doubleValue
        return CloudFile(id: id, name: name, isFolder: item["dir"] as? Bool ?? false, size: (item["size"] as? NSNumber)?.int64Value ?? 0,
                         modified: updated.map { Date(timeIntervalSince1970: $0 / 1000) })
    }

    /// One small signed request, for the cookies its answer sets.
    func refreshCookies() async throws {
        _ = try await call("/file/sort?\(query)&pdir_fid=0&_page=1&_size=1")
    }

    /// Every answer refreshes `__puus`, and a plugin's own refresh only replaces one that is
    /// already there (#9094): a saved cookie saved without it stays broken for plugins however
    /// often the app itself plays. So the first refreshed value is written back to heal such a
    /// cookie; after that the field exists and plugins renew it themselves, so this does not
    /// write (or post `drivesChanged`) on every answer. Only while the saved cookie is still the
    /// one this jar was built from: a sign-in since then is not overwritten.
    private func keepRefreshedPuus() {
        guard service == .quark, let puus = jar["__puus"], !puus.isEmpty,
              CookieJar(signedIn)["__puus"]?.isEmpty != false else { return }
        var accounts = (try? CloudDriveAccounts.load()) ?? CloudDriveAccounts()
        guard accounts.quarkCookie.trimmingCharacters(in: .whitespacesAndNewlines) == signedIn,
              CookieJar(accounts.quarkCookie)["__puus"]?.isEmpty != false else { return }
        var kept = CookieJar(accounts.quarkCookie); kept.set("__puus", puus)
        accounts.quarkCookie = kept.header
        guard (try? accounts.save()) != nil else { return }
        signedIn = accounts.quarkCookie
    }

    /// The original when it plays as stored (MKV and the like through `Remux`), else the drive's transcoded
    /// copy, which is smaller and lower in quality. That copy also stands in for a video the drive won't hand
    /// over as it is: free accounts may not download large files ("download file size limit"), but may play it.
    func stream(_ id: String, name: String) async throws -> URL {
        var copy = CloudStreams.DriveCopy(drive: self.name, refused: false)
        if CloudFile.playsOriginal(name) {
            do {
                let source = try await original(id, name: name)
                return CloudStreams.register(source) { [self] in try? await original(id, name: name) }
            } catch TVError.unsupported(let reason) where CloudFile.kind(of: name) == .video {
                Diagnostics.shared.record(.info, "files", "\(service) original refused, using the transcoded copy: \(reason)")
                copy = CloudStreams.DriveCopy(drive: self.name, refusal: reason)
            }
        }
        guard CloudFile.kind(of: name) == .video else { throw CloudFilesError.unsupportedFormat((name as NSString).pathExtension) }
        let transcode = try await transcoded(id, name: name)
        Diagnostics.shared.record(.info, "files", "\(service) route=transcoded \(transcode.source.length) bytes playlist=\(transcode.playlist)")
        // Most transcoded copies are HLS (`format: m3u8`): a playlist of segments, not the bytes of one file.
        if transcode.playlist { return CloudStreams.markCopy(CloudStreams.registerPlaylist(transcode.source.url, headers: transcode.source.headers), copy) }
        return CloudStreams.markCopy(CloudStreams.register(transcode.source) { [self] in try? await transcoded(id, name: name).source }, copy)
    }

    /// The file as it is stored: from the web API, else from the TV sign-in when the web API refuses it (code 23018,
    /// "download file size limit", for a free account). The diagnostics say which served it, never the file or its link.
    func original(_ id: String, name: String) async throws -> CloudStreams.Source {
        let refusal: Error
        do {
            let source = try await webOriginal(id, name: name)
            Diagnostics.shared.record(.info, "files", "\(service) route=web-original")
            return source
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            refusal = error
        }
        guard await tv.signedIn else { throw refusal }
        do {
            let source = try await tv.original(id, name: name)
            Diagnostics.shared.record(.info, "files", "\(service) route=tv-original")
            return source
        } catch {
            Diagnostics.shared.record(.warning, "files", "\(service) tv original failed: \(QuarkTV.describe(error))")
            throw refusal
        }
    }

    private func webOriginal(_ id: String, name: String) async throws -> CloudStreams.Source {
        let answer = try await call("/file/download?\(query)", body: ["fids": [id]])
        guard let item = (answer["data"] as? [[String: Any]])?.first, let address = item["download_url"] as? String,
              let url = URL(string: address), let size = (item["size"] as? NSNumber)?.intValue, size > 0 else {
            throw TVError.unsupported(L10n.text("%@ didn't return a link for this file. Try again.", name))
        }
        return CloudStreams.Source(url: url, headers: cdnHeaders, length: size, name: name)
    }

    /// The best transcoded copy this account may play: free accounts get the lower resolutions.
    private func transcoded(_ id: String, name: String) async throws -> (source: CloudStreams.Source, playlist: Bool) {
        let answer = try await call("/file/v2/play?\(query)", body: ["fid": id, "resolutions": "normal,low,high,super,2k,4k", "supports": "fmp4,m3u8"])
        let videos = ((answer["data"] as? [String: Any])?["video_list"] as? [[String: Any]]) ?? []
        let ranks = ["4k", "2k", "super", "high", "normal", "low"]
        let playable = videos.compactMap { video -> (rank: Int, url: URL, size: Int, playlist: Bool)? in
            guard video["accessable"] as? Bool != false, let info = video["video_info"] as? [String: Any],
                  let address = info["url"] as? String, let url = URL(string: address),
                  let size = (info["size"] as? NSNumber)?.intValue, size > 0 else { return nil }
            let format = ((info["format"] ?? info["file_format"]) as? String)?.lowercased()
            return (ranks.firstIndex(of: video["resolution"] as? String ?? "") ?? ranks.count, url, size,
                    format == "m3u8" || url.pathExtension.lowercased() == "m3u8")
        }
        guard let best = playable.min(by: { $0.rank < $1.rank }) else {
            throw TVError.unsupported(L10n.text("%@ hasn't prepared a version of this video that Apple devices can play.", self.name))
        }
        return (CloudStreams.Source(url: best.url, headers: cdnHeaders, length: best.size,
                                    name: (name as NSString).deletingPathExtension + (best.playlist ? ".m3u8" : ".mp4")), best.playlist)
    }

    private var cdnHeaders: [String: String] { ["Cookie": jar.header, "User-Agent": Self.userAgent, "Referer": referer] }

    // MARK: - Share links

    /// A video in someone's share, with the token that saving it needs.
    struct SharedVideo: Equatable, Sendable {
        let fid: String
        let token: String
        let name: String
        /// The shared file's size in bytes, 0 when the share listing doesn't say. A saved copy is only
        /// reused when its size matches: two different films often share a name ("E01.mkv").
        var size: Int64 = 0
        /// The names of the share's folders it is in, outermost first.
        var folder: [String] = []
    }

    /// Where each listed shared video is, so playing one reads its folder alone instead of walking the share again.
    private var sharedFolders: [String: String] = [:]

    /// The videos of a share link, folder by folder a few levels down: a series is one folder, often with one folder per
    /// season or picture format inside. Each folder's are in episode order and say which folder they are in. The walk
    /// is bounded (four levels, 64 folders); a folder that can't be read is left out, but the share's own must be.
    /// `wanted` ends it at the level that has that video. A share is public, so listing it needs no account; `signed`
    /// reads it as the account, as saving from it does.
    func sharedVideos(_ link: QuarkShareLink, signed: Bool = false, wanted: ((SharedVideo) -> Bool)? = nil) async throws -> (stoken: String, videos: [SharedVideo]) {
        let answer = try await call("/share/sharepage/token?\(query)", body: ["pwd_id": link.id, "passcode": link.passcode], signed: signed)
        guard let stoken = (answer["data"] as? [String: Any])?["stoken"] as? String, !stoken.isEmpty else {
            throw TVError.unsupported(L10n.text("%@ didn't open this share. The link may have expired.", name))
        }
        if let file = link.file, wanted != nil, let folder = sharedFolders[link.id + "/" + file],
           let videos = try? await sharedFolder(link, stoken: stoken, folder: SharedFolder(fid: folder, path: []), signed: signed).videos, videos.contains(where: { $0.fid == file }) {
            return (stoken, videos)
        }
        var level = [SharedFolder(fid: "0", path: [])]
        var seen: Set<String> = ["0"], listed: Set<String> = []
        var videos: [SharedVideo] = []
        for depth in 0..<4 where !level.isEmpty {
            try Task.checkCancellation()
            let answers: [SharedListing]
            if depth == 0 {
                answers = [try await sharedFolder(link, stoken: stoken, folder: level[0], signed: signed)]
            } else {
                answers = await sharedListings(link, stoken: stoken, folders: level, signed: signed)
            }
            try Task.checkCancellation()
            var next: [SharedFolder] = []
            for answer in answers {
                videos += answer.videos.filter { listed.insert($0.fid).inserted }
                for folder in answer.folders where !seen.contains(folder.fid) {
                    guard seen.count < 64 else { break }
                    seen.insert(folder.fid); next.append(folder)
                }
            }
            if let wanted, videos.contains(where: wanted) { break }
            if seen.count >= 64, depth < 3 { Diagnostics.shared.record(.warning, "files", "\(service) share: more than 64 folders, the rest not listed") }
            level = next
        }
        return (stoken, videos)
    }

    private struct SharedFolder: Sendable { let fid: String; let path: [String] }
    private struct SharedListing: Sendable { var videos: [SharedVideo] = []; var folders: [SharedFolder] = [] }

    /// Several folders of a share, four at a time, in the order asked; one that can't be read is empty.
    private func sharedListings(_ link: QuarkShareLink, stoken: String, folders: [SharedFolder], signed: Bool) async -> [SharedListing] {
        await withTaskGroup(of: (Int, SharedListing).self) { group in
            var next = 0
            func add() {
                guard next < folders.count else { return }
                let index = next, folder = folders[next]
                next += 1
                group.addTask {
                    let listing = try? await self.sharedFolder(link, stoken: stoken, folder: folder, signed: signed)
                    return (index, listing ?? SharedListing())
                }
            }
            for _ in 0..<4 { add() }
            var found = [SharedListing](repeating: SharedListing(), count: folders.count)
            for await (index, listing) in group { found[index] = listing; add() }
            return found
        }
    }

    /// One folder of a share: its videos in episode order, and the folders in it.
    private func sharedFolder(_ link: QuarkShareLink, stoken: String, folder: SharedFolder, signed: Bool) async throws -> SharedListing {
        let items = try await shareFolder(link, stoken: stoken, folder: folder.fid, signed: signed)
        let videos = items.compactMap(Self.sharedVideo).map { video in
            var video = video
            video.folder = folder.path
            return video
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if sharedFolders.count > 5000 { sharedFolders = [:] }
        for video in videos { sharedFolders[link.id + "/" + video.fid] = folder.fid }
        let folders = items.compactMap { item -> SharedFolder? in
            guard item["dir"] as? Bool == true, let fid = item["fid"] as? String, let name = item["file_name"] as? String else { return nil }
            return SharedFolder(fid: fid, path: folder.path + [name])
        }.sorted { ($0.path.last ?? "").localizedStandardCompare($1.path.last ?? "") == .orderedAscending }
        return SharedListing(videos: videos, folders: folders)
    }

    /// Saves a shared video into the drive's top folder and returns the saved copy, ready for `stream`. A share is
    /// someone else's files, so it has to be in this account's drive before the drive's APIs play it. A copy saved
    /// from an earlier tap is reused when name and size both match, so playing a line twice makes no duplicate,
    /// while a same-named different film already in the top folder is never played in its place.
    func saveSharedVideo(_ link: QuarkShareLink) async throws -> CloudFile {
        let share = try await sharedVideos(link, signed: true) { link.file == nil || $0.fid == link.file }
        let wanted: SharedVideo? = if let fid = link.file { share.videos.first(where: { $0.fid == fid }) } else { share.videos.first }
        guard let video = wanted else { throw TVError.unsupported(L10n.text("This %@ share has no video Yingxia can play.", name)) }
        if let saved = try? await list("0"), video.size > 0,
           let copy = saved.first(where: { !$0.isFolder && $0.name == video.name && $0.size == video.size }) {
            Diagnostics.shared.record(.info, "files", "\(service) share: reusing the saved copy")
            return copy
        }
        let task = try await call("/share/sharepage/save?\(query)", body: ["fid_list": [video.fid], "fid_token_list": [video.token],
                                                                         "to_pdir_fid": "0", "pwd_id": link.id, "stoken": share.stoken,
                                                                         "pdir_fid": "0", "scene": "link"])
        guard let taskID = (task["data"] as? [String: Any])?["task_id"] as? String else {
            throw TVError.unsupported(L10n.text("%@ couldn't save this share to your drive. Try again.", name))
        }
        // Saving runs as a task on the drive: a single file is usually done by the first or second check.
        for attempt in 0..<30 {
            let answer = try await call("/task?\(query)&" + Self.form([("task_id", taskID), ("retry_index", String(attempt))]))
            let data = answer["data"] as? [String: Any] ?? [:]
            if (data["status"] as? NSNumber)?.intValue == 2 {
                guard let fid = ((data["save_as"] as? [String: Any])?["save_as_top_fids"] as? [String])?.first else { break }
                Diagnostics.shared.record(.info, "files", "\(service) share: saved to the drive")
                return CloudFile(id: fid, name: video.name, isFolder: false)
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw TVError.unsupported(L10n.text("%@ couldn't save this share to your drive. Try again.", name))
    }

    /// Every file and folder of one folder of a share, paging until the answer's `_total` is in hand: a
    /// fixed page count silently dropped everything past it. Without a total, a short page ends the folder.
    private func shareFolder(_ link: QuarkShareLink, stoken: String, folder: String, signed: Bool) async throws -> [[String: Any]] {
        var items: [[String: Any]] = []
        var page = 1
        var last: String?
        while true {
            let answer = try await call("/share/sharepage/detail?\(query)&" + Self.form([
                ("pwd_id", link.id), ("stoken", stoken), ("pdir_fid", folder), ("force", "0"), ("_page", String(page)),
                ("_size", "50"), ("_fetch_total", "1"), ("_sort", "file_type:asc,file_name:asc")]), signed: signed)
            let rows = ((answer["data"] as? [String: Any])?["list"] as? [[String: Any]]) ?? []
            // A server that answers the same page again would never reach the total.
            let first = rows.first?["fid"] as? String
            if first != nil, first == last { break }
            last = first
            items += rows
            if let total = ((answer["metadata"] as? [String: Any])?["_total"] as? NSNumber)?.intValue {
                if rows.isEmpty || items.count >= total { break }
            } else if rows.count < 50 { break }
            page += 1
        }
        return items
    }

    /// A video file of a share listing; folders and other files are nil.
    static func sharedVideo(_ item: [String: Any]) -> SharedVideo? {
        guard item["dir"] as? Bool != true, let fid = item["fid"] as? String, let token = item["share_fid_token"] as? String,
              let name = item["file_name"] as? String else { return nil }
        let isVideo = item["obj_category"] as? String == "video" || CloudFile.kind(of: name) == .video
        return isVideo ? SharedVideo(fid: fid, token: token, name: name, size: (item["size"] as? NSNumber)?.int64Value ?? 0) : nil
    }

    /// Query pairs with every value percent-encoded: a share's `stoken` holds `/`, `+` and `=`.
    private static func form(_ pairs: [(String, String)]) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return pairs.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.1)" }.joined(separator: "&")
    }

    /// `signed: false` reads a share's public pages, which anyone may: no account is needed and no cookie is sent.
    private func call(_ path: String, body: [String: Any]? = nil, signed: Bool = true) async throws -> [String: Any] {
        if signed {
            let saved = account().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !saved.isEmpty else { throw CloudFilesError.signInRequired(name) }
            if saved != signedIn { signedIn = saved; jar = CookieJar(saved) }
        }
        var request = URLRequest(url: URL(string: api + path)!)
        if signed { request.setValue(jar.header, forHTTPHeaderField: "Cookie") }
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.data(for: request)
        if signed, let http = response as? HTTPURLResponse { jar.update(http); keepRefreshedPuus() }
        let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (answer["code"] as? Int) == 0, (200..<300).contains(status) { return answer }
        let message = answer["message"] as? String ?? ""
        Diagnostics.shared.record(.warning, "files", "\(service) \(path.prefix(while: { $0 != "?" })) status=\(status) code=\(answer["code"] ?? "-") \(message)")
        if status == 401 || (answer["code"] as? Int) == 31001 || message.lowercased().contains("login") {
            throw CloudFilesError.signInRequired(name)
        }
        if !message.isEmpty { throw TVError.unsupported(L10n.text("%@ says: %@", name, message)) }
        throw TVError.http(status)
    }
}

/// Cookies as one `Cookie` header, kept up to date with what responses set.
struct CookieJar: Sendable {
    private var names: [String] = []
    private var values: [String: String] = [:]
    init(_ header: String = "") {
        for part in header.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2, !pair[0].isEmpty { set(pair[0], pair[1]) }
        }
    }
    var header: String { names.map { "\($0)=\(values[$0]!)" }.joined(separator: "; ") }
    subscript(name: String) -> String? { values[name] }
    mutating func set(_ name: String, _ value: String) {
        if values[name] == nil { names.append(name) }
        values[name] = value
    }
    /// The names of the cookies the response set, for diagnostics; one set to nothing ends in `-`.
    @discardableResult mutating func update(_ response: HTTPURLResponse) -> [String] {
        guard let url = response.url else { return [] }
        var fields: [String: String] = [:]
        for (key, value) in response.allHeaderFields { if let key = key as? String, let value = value as? String { fields[key] = value } }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
        for cookie in cookies { set(cookie.name, cookie.value) }
        return cookies.map { $0.value.isEmpty || $0.value == "deleted" ? $0.name + "-" : $0.name }
    }
    /// The names of the cookies held, without their values.
    var cookieNames: [String] { names }
}

/// A Quark share link (`pan.quark.cn/s/<id>`, with a `?pwd=` passcode when it has one) as a Telegram channel posts it.
/// `file` is the video of the share an episode line plays (`&fid=`, added by `TelegramSource`); without it, the first.
struct QuarkShareLink: Equatable {
    let id: String
    let passcode: String
    let file: String?

    init?(url: URL) {
        guard url.host()?.lowercased() == "pan.quark.cn" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 2, parts[0] == "s", BaiduShareLink.isToken(parts[1]) else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let passcode = items.first { $0.name == "pwd" }?.value ?? ""
        let fileItem = items.first { $0.name == "fid" }
        // A bare fid has no value; it is not the same as an absent selector (which plays the first file).
        if let fileItem, fileItem.value == nil { return nil }
        let file = fileItem?.value
        // A channel's post is anyone's text: only values shaped like Quark's go into its requests.
        guard passcode.isEmpty || (passcode.count <= 16 && BaiduShareLink.isToken(passcode)),
              file.map(BaiduShareLink.isToken) ?? true else { return nil }
        id = parts[1]
        self.passcode = passcode
        self.file = file
    }

    /// The line that plays one video of the share.
    func address(file: String) -> String {
        var components = URLComponents()
        components.scheme = "https"; components.host = "pan.quark.cn"; components.path = "/s/" + id
        components.queryItems = (passcode.isEmpty ? [] : [URLQueryItem(name: "pwd", value: passcode)]) + [URLQueryItem(name: "fid", value: file)]
        return components.url?.absoluteString ?? "https://pan.quark.cn/s/" + id
    }
}
