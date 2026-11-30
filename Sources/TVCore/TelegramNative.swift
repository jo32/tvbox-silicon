import Foundation
import TelegramSupport

public typealias TelegramAccount = TelegramSupport.TelegramAccount

/// Native source bridge: TDLib handles Telegram, Yingxia handles catalog and playback.
@MainActor
enum TelegramNativeCatalog {
    private static var cursors: [String: [Int: Int64]] = [:]
    /// Channel listings (channel + query) whose first page came from the web preview, so later pages do too.
    private static var web: Set<String> = []
    static func browsesWeb(_ key: String) -> Bool { web.contains(key) }
    static func setBrowsesWeb(_ key: String, _ on: Bool) { if on { web.insert(key) } else { web.remove(key) } }

    /// `request`, but bounded: TDLib waits for the network without a deadline, and where Telegram is
    /// blocked a page would never come back.
    nonisolated static func answer(channel: String, params: [String: String], seconds: Double = 20) async throws -> [String: JSONValue] {
        try await withThrowingTaskGroup(of: [String: JSONValue].self) { group in
            group.addTask { try await request(channel: channel, params: params) }
            group.addTask { try await Task.sleep(for: .seconds(seconds)); throw URLError(.timedOut) }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw URLError(.timedOut) }
            return first
        }
    }

    /// TelegramSupport can't reach the app's strings, so its messages are translated here.
    nonisolated static func localized(_ error: Error) -> Error {
        if let failure = error as? TelegramFailure, let text = failure.errorDescription { return TVError.unsupported(L10n.text(text)) }
        if let failure = error as? TDStreamError, let text = failure.errorDescription { return TVError.unsupported(L10n.text(text)) }
        return error
    }

    static func request(channel: String, params: [String: String]) async throws -> [String: JSONValue] {
        let account = TelegramAccount.shared
        if let play = params["play"], let address = URL(string: play), TelegramMedia.isFile(address) {
            return ["parse": .number(0), "url": .string(play)]
        }
        if let raw = params["ids"] {
            let video: TelegramSupport.TelegramVideo
            if raw.hasPrefix("td:"), let id = Int64(raw.dropFirst(3)), id > 0 {
                video = try await account.video(channel: channel, messageID: id)
            } else if let id = Int64(raw), id > 0 {
                video = try await account.videoLink(channel: channel, postID: id)
            } else { throw TVError.invalidURL }
            var result = fields(video, channel: channel)
            result["vod_content"] = .string(video.caption)
            result["vod_play_from"] = .string("Telegram")
            result["vod_play_url"] = .string("\(L10n.text("Play"))$\(TelegramMedia.address(channel: channel, messageID: video.id).absoluteString)")
            return ["list": .array([.object(result)])]
        }
        let page = max(1, Int(params["pg"] ?? "1") ?? 1)
        let query = (params["wd"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let key = channel.lowercased() + "\n" + query
        if page == 1 { cursors[key] = [1: 0] }
        var loaded: [TelegramSupport.TelegramVideo] = []
        var end = false
        for current in 1...page {
            if current < page, cursors[key]?[current + 1] != nil { continue }
            var before = cursors[key]?[current] ?? 0
            loaded = []
            var batches = 0
            // An empty catalog page stops the browser. Keep scanning while TDLib
            // is still returning older messages, even if none of them are videos.
            // At most 20 batches (2,000 messages) for one page: a channel with no videos at all would otherwise
            // be read to its first post, and Telegram slows down clients that ask that much (FLOOD_WAIT).
            while (batches < 5 || loaded.isEmpty) && batches < 20 {
                try Task.checkCancellation()
                let next = try await account.page(channel: channel, before: before, query: query)
                batches += 1
                loaded.append(contentsOf: next.videos)
                end = next.nextMessageID == 0 || (before > 0 && next.nextMessageID >= before)
                before = next.nextMessageID
                if end || loaded.count >= 30 { break }
            }
            cursors[key, default: [1: 0]][current + 1] = before
            if end { break }
        }
        return ["class": .array([.object(["type_id": .string("latest"), "type_name": .string(L10n.text("Latest"))])]),
                "list": .array(loaded.map { .object(fields($0, channel: channel)) }),
                "pagecount": .number(Double(end ? page : page + 1))]
    }

    private static func fields(_ video: TelegramSupport.TelegramVideo, channel: String) -> [String: JSONValue] {
        var result: [String: JSONValue] = ["vod_id": .string("td:\(video.id)"), "vod_name": .string(video.title.isEmpty ? L10n.text("Telegram Video") : video.title),
            "vod_remarks": .string(video.date.formatted(.dateTime.year().month().day()))]
        if video.thumbnailFileID != nil {
            var url = URLComponents()
            url.scheme = "yingxia-telegram-cover"
            url.host = channel
            url.path = "/\(video.id)"
            url.fragment = video.thumbnail?.base64EncodedString()
            if let address = url.string { result["vod_pic"] = .string(address) }
        } else if let thumbnail = video.thumbnail {
            result["vod_pic"] = .string("data:image/jpeg;base64," + thumbnail.base64EncodedString())
        }
        return result
    }
}

public enum TelegramMedia {
    private static let server = LocalMediaServer()
    public static let scheme = "yingxia-telegram"
    public static func isFile(_ url: URL) -> Bool { url.scheme == scheme && url.host() == "video" }
    public static func original(_ source: any RemuxSource) async throws -> URL { try await server.address(of: source) }
    public static func stop(_ url: URL) { Task { await server.release(url) } }
    /// Whether `url` is a Telegram video this app serves to the player.
    public static func serves(_ url: URL) -> Bool { server.serves(url) }
    /// `url` on a new listener: iOS and tvOS take back a suspended app's sockets (#1761).
    public static func relisten(_ url: URL) async throws -> URL? { try await server.relisten(url) }
    public static func address(channel: String, messageID: Int64) -> URL {
        var parts = URLComponents()
        parts.scheme = scheme; parts.host = "video"; parts.path = "/" + channel
        parts.queryItems = [URLQueryItem(name: "message", value: String(messageID))]
        return parts.url!
    }
    public static func source(_ url: URL) async throws -> any RemuxSource {
        do { return try await openSource(url) } catch { throw TelegramNativeCatalog.localized(error) }
    }
    private static func openSource(_ url: URL) async throws -> any RemuxSource {
        guard isFile(url), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let id = parts.queryItems?.first(where: { $0.name == "message" })?.value.flatMap(Int64.init),
              let channel = url.pathComponents.last, channel != "/" else { throw TVError.invalidURL }
        // Resolve the message on every open: a TDLib file ID belongs to one local session.
        Diagnostics.shared.record(.info, "telegram", "resolving playback message")
        let video = try await TelegramAccount.shared.video(channel: channel, messageID: id)
        Diagnostics.shared.record(.info, "telegram", "resolved video size=\(video.size)")
        guard video.size > 0 else { throw TelegramFailure.invalidFile }
        let reader = TelegramRangeReader(fileID: video.fileID, length: video.size)
        await TelegramAccount.shared.retainPlayback(fileID: video.fileID)
        Diagnostics.shared.record(.info, "telegram", "reader ready")
        return TelegramRemuxSource(length: video.size, fileID: video.fileID, reader: reader)
    }
}

private final class TelegramRemuxSource: RemuxSource, @unchecked Sendable {
    let length: Int64
    let fileID: Int
    let reader: TelegramRangeReader
    private let lock = NSLock()
    private var closed = false
    init(length: Int64, fileID: Int, reader: TelegramRangeReader) {
        self.length = length; self.fileID = fileID; self.reader = reader
    }
    var transfer: (received: Int64, host: String?)? { nil }
    func read(at offset: Int64, count: Int) async throws -> Data {
        do { return try await reader.read(at: offset, count: count) } catch { throw TelegramNativeCatalog.localized(error) }
    }
    func close() async {
        let first = lock.withLock { if closed { return false }; closed = true; return true }
        guard first else { return }
        await reader.close()
        await TelegramAccount.shared.releasePlayback(fileID: fileID)
    }
}
