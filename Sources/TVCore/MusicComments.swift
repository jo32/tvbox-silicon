import Foundation

/// A song's comments as its catalogs keep them: QQ Music's and NetEase Cloud Music's, read-only.
/// Both catalogs answer anonymous callers (verified 2026-12-22); no account or cookie is sent.
/// Comments people write in Yingxia itself need the accounts server to store them (the same
/// yingxia-accounts backend as MusicCommunity) and are not part of this client-only piece.
public struct MusicComment: Identifiable, Hashable, Sendable {
    public var id: String
    public var platform: MusicPlatform
    public var author: String
    public var avatar: URL?
    public var text: String
    public var likes: Int
    public var date: Date?
    /// From the catalog's hot list rather than its newest.
    public var hot: Bool

    public init(id: String, platform: MusicPlatform, author: String, avatar: URL?, text: String, likes: Int, date: Date?, hot: Bool) {
        self.id = id; self.platform = platform; self.author = author; self.avatar = avatar
        self.text = text; self.likes = likes; self.date = date; self.hot = hot
    }
}

public enum MusicComments {
    static let timeout: TimeInterval = 8
    public static let pageSize = 25

    /// Which catalogs can answer for `track`: QQ needs its numeric song ID, NetEase its song ID.
    /// A track merged from both catalogs carries both, so both comment sections are reachable.
    public static func platforms(for track: MusicTrack) -> [MusicPlatform] {
        var out: [MusicPlatform] = []
        if track.qqSongID != nil { out.append(.qq) }
        if track.ids[.netease] != nil { out.append(.netease) }
        return out
    }

    /// One page of `platform`'s comments on `track`, hot first on the first page.
    public static func load(_ platform: MusicPlatform, track: MusicTrack, page: Int = 0,
                            transport: MusicTransport = URLSessionMusicTransport()) async throws -> [MusicComment] {
        switch platform {
        case .qq:
            guard let songID = track.qqSongID else { return [] }
            let url = MusicHTTP.url("https://c.y.qq.com/base/fcgi-bin/fcg_global_comment_h5.fcg", [
                ("format", "json"), ("biztype", "1"), ("topid", songID), ("cmd", "8"),
                ("pagenum", String(page)), ("pagesize", String(pageSize)), ("ct", "24"), ("cv", "10101010"),
            ])
            let request = MusicHTTP.request(url, timeout: timeout, headers: ["Referer": "https://y.qq.com/"])
            return parseQQ(try await MusicHTTP.json(transport, request, timeout: timeout), page: page)
        case .netease:
            guard let songID = track.ids[.netease] else { return [] }
            let url = MusicHTTP.url("https://music.163.com/api/v1/resource/comments/R_SO_4_\(songID)", [
                ("limit", String(pageSize)), ("offset", String(page * pageSize)),
            ])
            let request = MusicHTTP.request(url, timeout: timeout, headers: ["Referer": "https://music.163.com/"])
            return parseNetEase(try await MusicHTTP.json(transport, request, timeout: timeout), page: page)
        default:
            return []
        }
    }

    static func parseQQ(_ json: JSONValue, page: Int) -> [MusicComment] {
        func rows(_ value: JSONValue?, hot: Bool) -> [MusicComment] {
            (value?["commentlist"]?.array ?? []).compactMap { row in
                guard let text = row["rootcommentcontent"]?.string, !text.isEmpty else { return nil }
                let avatar = row["avatarurl"]?.string.flatMap { URL(string: $0.replacingOccurrences(of: "http://", with: "https://")) }
                return MusicComment(
                    id: "qq:" + (row["commentid"]?.string ?? text),
                    platform: .qq,
                    author: row["nick"]?.string ?? "",
                    avatar: avatar,
                    text: text,
                    likes: row["praisenum"]?.int ?? 0,
                    date: row["time"]?.double.map { Date(timeIntervalSince1970: $0) },
                    hot: hot)
            }
        }
        let hot = page == 0 ? rows(json["hot_comment"], hot: true) : []
        let seen = Set(hot.map(\.id))
        return hot + rows(json["comment"], hot: false).filter { !seen.contains($0.id) }
    }

    static func parseNetEase(_ json: JSONValue, page: Int) -> [MusicComment] {
        func rows(_ value: JSONValue?, hot: Bool) -> [MusicComment] {
            (value?.array ?? []).compactMap { row in
                guard let text = row["content"]?.string, !text.isEmpty else { return nil }
                let avatar = row["user"]?["avatarUrl"]?.string.flatMap { URL(string: $0.replacingOccurrences(of: "http://", with: "https://")) }
                return MusicComment(
                    id: "netease:" + (row["commentId"]?.string ?? text),
                    platform: .netease,
                    author: row["user"]?["nickname"]?.string ?? "",
                    avatar: avatar,
                    text: text,
                    likes: row["likedCount"]?.int ?? 0,
                    date: row["time"]?.double.map { Date(timeIntervalSince1970: $0 / 1000) },
                    hot: hot)
            }
        }
        let hot = page == 0 ? rows(json["hotComments"], hot: true) : []
        let seen = Set(hot.map(\.id))
        return hot + rows(json["comments"], hot: false).filter { !seen.contains($0.id) }
    }
}
