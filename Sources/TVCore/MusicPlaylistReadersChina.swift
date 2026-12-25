import CryptoKit
import Foundation

// Public playlists of the Chinese music apps, read the way their share pages read them, without an account
// (checked 2026-12-08). NetEase, QQ Music, Kuwo and Migu are catalogs the app plays from, so their songs keep their
// IDs; Kugou's and Qishui's are matched by name.

extension MusicPlaylistReader {
    // MARK: NetEase Cloud Music

    /// Without an account NetEase lists ten songs in full and the rest by ID, which song details fill in 200 at a time.
    func readNetease(_ id: String) async throws -> MusicImportedPlaylist {
        let catalog = NeteaseMusicCatalog(transport: transport)
        let found: (detail: JSONValue?, tracks: [MusicTrack])
        do { found = try await catalog.playlist(id, limit: limit) }
        catch let error as MusicProviderError {
            // A private or removed playlist answers a code other than 200.
            if case .invalidResponse(let detail) = error, detail.hasPrefix("NetEase code") { throw MusicPlaylistImportError.notFound }
            throw error
        }
        guard let detail = found.detail, detail.object != nil else { throw MusicPlaylistImportError.notFound }
        return MusicImportedPlaylist(service: .netease, name: detail["name"]?.string ?? "",
                                     cover: detail["coverImgUrl"]?.string.flatMap { URL(string: $0.components(separatedBy: "?")[0] + "?param=600y600") },
                                     owner: detail[path: "creator", "nickname"]?.string,
                                     songs: found.tracks.map(MusicImportSong.init), total: detail["trackCount"]?.int)
    }

    // MARK: QQ Music

    func readQQ(_ id: String) async throws -> MusicImportedPlaylist {
        let found = try await QQMusicCatalog(transport: transport).playlist(id, limit: limit)
        guard let detail = found.detail, let title = detail["title"]?.string, !title.isEmpty else { throw MusicPlaylistImportError.notFound }
        return MusicImportedPlaylist(service: .qq, name: title, cover: detail["picurl"]?.string.flatMap(URL.init(string:)),
                                     owner: detail[path: "creator", "nick"]?.string ?? detail["host_nick"]?.string,
                                     songs: found.tracks.map(MusicImportSong.init), total: detail["songnum"]?.int)
    }

    // MARK: Kuwo

    func readKuwo(_ id: String) async throws -> MusicImportedPlaylist {
        var songs: [MusicImportSong] = [], info: JSONValue?, seen = Set<String>()
        for page in 0..<50 where songs.count < limit {
            try Task.checkCancellation()
            let url = MusicHTTP.url("https://nplserver.kuwo.cn/pl.svc", [
                ("op", "getlistinfo"), ("pid", id), ("pn", String(page)), ("rn", "300"), ("encode", "utf8"), ("keyset", "pl2012"),
                ("identity", "kuwo"), ("pcmp4", "1"), ("vipver", "MUSIC_9.0.5.0_W1"), ("newver", "1"),
            ])
            let json = try await json(url)
            guard json["result"]?.string == "ok", json["title"] != nil else { throw MusicPlaylistImportError.notFound }
            info = info ?? json
            // A server that ignores the page number sends the first page again: that ends the list.
            let found = Self.kuwoSongs(json).filter { seen.insert($0.track?.id ?? "").inserted }
            songs += found
            if found.isEmpty || songs.count >= json["total"]?.int ?? 0 { break }
        }
        guard let info else { throw MusicPlaylistImportError.notFound }
        return MusicImportedPlaylist(service: .kuwo, name: info["title"]?.string ?? "", cover: Self.kuwoCover(info["pic"]?.string),
                                     owner: info["uname"]?.string, songs: songs, total: info["total"]?.int)
    }

    static func kuwoSongs(_ json: JSONValue) -> [MusicImportSong] {
        (json["musiclist"]?.array ?? []).compactMap { song in
            guard let id = song["id"]?.string, !id.isEmpty, let title = song["name"]?.string.map(MusicText.plain), !title.isEmpty else { return nil }
            let artists = (song["artist"]?.string).map { MusicText.plain($0).components(separatedBy: "&").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } } ?? []
            let track = MusicTrack(platform: .kuwo, songID: id, title: title, artists: artists, album: song["album"]?.string.map(MusicText.plain),
                                   duration: song["duration"]?.double, artwork: kuwoCover(song["albumpic"]?.string))
            return MusicImportSong(track)
        }
    }

    /// Kuwo's covers come 120 or 150 pixels on a side; the same path serves 500.
    static func kuwoCover(_ text: String?) -> URL? {
        guard var text, !text.isEmpty else { return nil }
        text = text.replacingOccurrences(of: "http://", with: "https://", options: .anchored)
        text = text.replacingOccurrences(of: "albumcover/120/", with: "albumcover/500/").replacingOccurrences(of: "albumcover/150/", with: "albumcover/500/")
            .replacingOccurrences(of: "_150.jpg", with: "_700.jpg")
        return URL(string: text)
    }

    // MARK: Migu

    func readMigu(_ id: String) async throws -> MusicImportedPlaylist {
        let info = try await json(MusicHTTP.url("https://app.c.nf.migu.cn/MIGUM3.0/resource/playlist/v2.0", [("playlistId", id)]), agent: Self.phoneAgent)
        guard info["code"]?.string == "000000", let data = info["data"], let title = data["title"]?.string else { throw MusicPlaylistImportError.notFound }
        var songs: [MusicImportSong] = [], seen = Set<String>()
        for page in 1...60 where songs.count < limit {
            try Task.checkCancellation()
            // Migu serves at most 50 a page whatever pageSize asks, but counts the offset by the size asked: asking
            // 100 made page 2 start past a 96-song playlist, which imported 50 of 96 (#9597).
            let json = try await json(MusicHTTP.url("https://app.c.nf.migu.cn/MIGUM2.0/v1.0/user/queryMusicListSongs.do", [
                ("musicListId", id), ("pageNo", String(page)), ("pageSize", "50"),
            ]), agent: Self.phoneAgent)
            let found = Self.miguSongs(json).filter { seen.insert($0.track?.id ?? "").inserted }
            songs += found
            let total = max(json["totalCount"]?.int ?? 0, data["musicNum"]?.int ?? 0)
            if found.isEmpty || (total > 0 && songs.count >= total) { break }
        }
        return MusicImportedPlaylist(service: .migu, name: title, cover: (data[path: "imgItem", "img"]?.string ?? data["originalImgUrl"]?.string).flatMap(URL.init(string:)),
                                     owner: data["ownerName"]?.string, songs: songs, total: data["musicNum"]?.int)
    }

    static func miguSongs(_ json: JSONValue) -> [MusicImportSong] {
        (json["list"]?.array ?? []).compactMap { song in
            guard let content = song["contentId"]?.string, !content.isEmpty, let copyright = song["copyrightId"]?.string, !copyright.isEmpty,
                  let title = song["songName"]?.string.map(MusicText.plain), !title.isEmpty else { return nil }
            var artists = (song["artists"]?.array ?? []).compactMap { $0["name"]?.string }
            if artists.isEmpty { artists = song["singer"]?.string.map { MusicPlaylistText.split($0) } ?? [] }
            // The largest of the listed sizes is last.
            let cover = (song["albumImgs"]?.array ?? []).compactMap { $0["img"]?.string }.last
            let track = MusicTrack(platform: .migu, songID: content + "_" + copyright, title: title, artists: artists,
                                   album: song["album"]?.string, duration: seconds(song["length"]?.string), artwork: cover.flatMap(URL.init(string:)))
            return MusicImportSong(track)
        }
    }

    // MARK: Kugou

    /// Kugou's share pages ask its servers with requests signed by an MD5 of the sorted parameters between two keys
    /// its web and Android apps carry. A playlist is a "global collection" (`collection_3_<owner>_<n>_0`); links also
    /// name it encoded (`gcid_…`) or by an older numeric ID.
    func readKugou(_ id: String) async throws -> MusicImportedPlaylist {
        let collection: String
        if id.hasPrefix("collection_") { collection = id }
        else if id.hasPrefix("gcid_") { collection = try await kugouDecode(id) }
        else if id.hasPrefix("special_") {
            let special = String(id.dropFirst("special_".count))
            let info = try await json(MusicHTTP.url("https://mobilecdnbj.kugou.com/api/v5/special/info", [("specialid", special)]))
            guard let gid = info[path: "data", "global_specialid"]?.string, gid.hasPrefix("collection_") else { throw MusicPlaylistImportError.notFound }
            collection = gid
        } else { throw MusicPlaylistImportError.notFound }

        let time = "1586163242519"
        let infoParams = "appid=1058&specialid=0&global_specialid=\(collection)&format=jsonp&srcappid=2919&clientver=20000&clienttime=\(time)&mid=\(time)&uuid=\(time)&dfid=-"
        let info = try await json(URL(string: "https://mobiles.kugou.com/api/v5/special/info_v2?\(infoParams)&signature=\(Self.kugouSignature(infoParams, web: true))")!,
                                  agent: Self.phoneAgent, headers: ["mid": time, "Referer": "https://m3ws.kugou.com/share/index.php", "dfid": "-", "clienttime": time])
        guard let data = info["data"], let name = data["specialname"]?.string else { throw MusicPlaylistImportError.notFound }
        let total = data["songcount"]?.int
        var songs: [MusicImportSong] = [], seen = Set<String>()
        for page in 1...40 where songs.count < limit {
            try Task.checkCancellation()
            let params = "specialid=0&need_sort=1&module=CloudMusic&clientver=11409&pagesize=300&global_collection_id=\(collection)&userid=0&page=\(page)&type=1&area_code=1&appid=1005"
            let json = try await json(URL(string: "https://pubsongscdn.kugou.com/v2/get_other_list_file?\(params)&signature=\(Self.kugouSignature(params))")!)
            let found = Self.kugouSongs(json).filter { seen.insert("\($0.title)|\($0.artistLine)|\($0.duration ?? 0)").inserted }
            songs += found
            if found.isEmpty || songs.count >= total ?? json[path: "data", "count"]?.int ?? 0 { break }
        }
        return MusicImportedPlaylist(service: .kugou, name: name, cover: Self.kugouImage(data["imgurl"]?.string),
                                     owner: data["nickname"]?.string, songs: songs, total: total)
    }

    /// An encoded playlist ID (`gcid_…`) as the global collection it stands for.
    func kugouDecode(_ gcid: String) async throws -> String {
        let params = "dfid=-&appid=1005&mid=0&clientver=20109&clienttime=640612895&uuid=-"
        let body = #"{"ret_info":1,"data":[{"id":"\#(gcid)","id_type":2}]}"#
        let json = try await postJSON(URL(string: "https://t.kugou.com/v1/songlist/batch_decode?\(params)&signature=\(Self.kugouSignature(params, body: body))")!,
                                      body: Data(body.utf8), agent: Self.phoneAgent, headers: ["Referer": "https://m.kugou.com/"])
        guard let id = json[path: "data", "list"]?.array?.first?["global_collection_id"]?.string, id.hasPrefix("collection_") else {
            throw MusicPlaylistImportError.notFound
        }
        return id
    }

    static func kugouSignature(_ params: String, web: Bool = false, body: String = "") -> String {
        let key = web ? "NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt" : "OIlwieks28dk2k092lksi2UIkp"
        let signed = key + params.split(separator: "&").map(String.init).sorted().joined() + body + key
        return Insecure.MD5.hash(data: Data(signed.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Kugou names a song "Artist - Title"; the artists are listed apart too.
    static func kugouSongs(_ json: JSONValue) -> [MusicImportSong] {
        (json[path: "data", "info"]?.array ?? []).compactMap { song in
            guard let name = song["name"]?.string.map(MusicText.plain), !name.isEmpty else { return nil }
            var artists = (song["singerinfo"]?.array ?? []).compactMap { $0["name"]?.string }
            var title = name
            if let range = name.range(of: " - ") {
                title = String(name[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                if artists.isEmpty { artists = name[..<range.lowerBound].components(separatedBy: "、").map { $0.trimmingCharacters(in: .whitespaces) } }
            }
            return MusicImportSong(title: title, artists: artists, album: song[path: "albuminfo", "name"]?.string,
                                   duration: song["timelen"]?.double.map { $0 / 1000 })
        }
    }

    /// "http://imge.kugou.com/soft/collection/{size}/…" at 400 pixels.
    static func kugouImage(_ text: String?) -> URL? {
        guard let text, !text.isEmpty else { return nil }
        return URL(string: text.replacingOccurrences(of: "{size}", with: "400").replacingOccurrences(of: "http://", with: "https://", options: .anchored))
    }

    /// The playlist a Kugou share page names, as a global collection or an encoded ID.
    static func kugouID(inPage page: String) -> String? {
        for pattern in [#"collection_\d+_\d+_\d+_\d+"#, #"gcid_[A-Za-z0-9]+"#] {
            if let range = page.range(of: pattern, options: .regularExpression) { return String(page[range]) }
        }
        return nil
    }

    // MARK: Qishui (汽水音乐)

    /// The app's own playlist API: 200 songs a request, then the cursor it gives back. Hosts tried in turn.
    static let qishuiHosts = ["https://beta-luna.douyin.com", "https://api.qishui.com", "https://api5-lf.qishui.com"]

    func readQishui(_ id: String) async throws -> MusicImportedPlaylist {
        var songs: [MusicImportSong] = [], seen = Set<String>(), cursor = "0", info: JSONValue?, host = 0
        for _ in 0..<50 where songs.count < limit {
            try Task.checkCancellation()
            let body = try JSONSerialization.data(withJSONObject: ["playlist_id": id, "cursor": cursor, "count": 200])
            var page: JSONValue?, failure: Error?
            for attempt in 0..<Self.qishuiHosts.count {
                let index = (host + attempt) % Self.qishuiHosts.count
                do {
                    let json = try await postJSON(URL(string: Self.qishuiHosts[index] + "/luna/playlist/detail")!, body: body, agent: "Luna/19.1.0 Android")
                    if json[path: "playlist", "title"]?.string?.isEmpty == false { page = json; host = index; break }
                } catch { failure = error }
            }
            guard let page else {
                if info == nil { throw failure.map(MusicPlaylistImportError.init) ?? MusicPlaylistImportError.notFound }
                break
            }
            info = info ?? page["playlist"]
            let found = Self.qishuiSongs(page).filter { seen.insert($0.track?.id ?? "\($0.title)|\($0.artistLine)|\($0.duration ?? 0)").inserted }
            songs += found
            let next = page["next_cursor"]?.string ?? ""
            if page["has_more"] != .bool(true) || next.isEmpty || next == cursor || found.isEmpty { break }
            cursor = next
        }
        guard let info else { throw MusicPlaylistImportError.notFound }
        return MusicImportedPlaylist(service: .qishui, name: info["title"]?.string ?? "", cover: Self.qishuiImage(info["url_cover"]),
                                     owner: info[path: "owner", "nickname"]?.string, songs: songs, total: info["count_tracks"]?.int)
    }

    static func qishuiSongs(_ json: JSONValue) -> [MusicImportSong] {
        (json["media_resources"]?.array ?? []).compactMap { media in
            guard media["type"]?.string == "track" else { return nil }
            let song = media[path: "entity", "track_wrapper", "track"] ?? media[path: "entity", "track"]
            guard let song, let title = song["name"]?.string, !title.isEmpty else { return nil }
            return MusicImportSong(title: title, artists: (song["artists"]?.array ?? []).compactMap { $0["name"]?.string },
                                   album: song[path: "album", "name"]?.string, duration: song["duration"]?.double.map { $0 / 1000 })
        }
    }

    /// A picture as Qishui describes it: hosts, a URI and a template prefix.
    static func qishuiImage(_ image: JSONValue?) -> URL? {
        guard let image, let uri = image["uri"]?.string, let host = image["urls"]?.array?.first?.string else { return nil }
        let template = image["template_prefix"]?.string ?? "tplv-b829550vbb"
        return URL(string: host + uri + "~" + template + "-resize:600:600.jpg")
    }
}
