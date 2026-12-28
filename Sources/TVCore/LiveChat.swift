import Foundation

/// Receives a live room's comments as they arrive: the text, its colour (0xRRGGBB) and where it shows.
public typealias LiveChatHandler = @Sendable (_ text: String, _ color: UInt32, _ position: Danmaku.Position) -> Void

/// A live room's chat, which the player shows as danmaku while the room plays.
public protocol LiveChat: AnyObject, Sendable {
    func start(_ handler: @escaping LiveChatHandler)
    func stop()
}

public enum LiveChats {
    /// The chat of the room at `address` on `platform`: the plugin's own for a plugin platform
    /// (`<id>-plugin-live://room/<room>?u=<user>`), else the app's for the platform's protocol.
    public static func make(_ platform: LivePlatform, room id: String, address: URL) -> (any LiveChat)? {
        guard let plugin = platform.plugin else { return make(platform.chat, room: id) }
        let user = URLComponents(url: address, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "u" }?.value ?? ""
        return LivePluginChat(plugin: plugin, room: id, user: user)
    }

    /// The chat of room `id` on a platform whose rooms speak `kind` (`LivePlatform.chat`), or nil when
    /// the app doesn't know that protocol or the id isn't one it accepts.
    public static func make(_ kind: String?, room id: String) -> (any LiveChat)? {
        switch kind {
        case "bilibili": Int(id).map { BilibiliLiveChat(room: $0) }
        case "douyu": Int(id).map { DouyuLiveChat(room: $0) }
        case "huya": Int(id) != nil ? HuyaLiveChat(room: id) : nil
        default: nil
        }
    }

    /// The chat of a live playlist's channel that relays a platform's room (`https://relay/huya/11342412`,
    /// `…/douyu.php?id=9999`), or nil for any other channel (#10194). A platform the app has no protocol for is left to
    /// its installed live plugin.
    public static func make(relayed address: URL, plugins: [LivePlatform] = LivePlugins.shared.platforms) -> (any LiveChat)? {
        guard let room = relayedRoom(address) else { return nil }
        if let chat = make(room.kind, room: room.id) { return chat }
        return plugins.first { $0.plugin?.lowercased() == room.kind }?.plugin.map { LivePluginChat(plugin: $0, room: room.id, user: "") }
    }

    /// The platform and room number an address names: a room's own page, or a relay's path or query. Both have to be
    /// there; a stream's own address on a platform's servers mostly carries another number.
    static func relayedRoom(_ address: URL) -> (kind: String, id: String)? {
        guard ["http", "https"].contains(address.scheme?.lowercased() ?? ""), let host = address.host()?.lowercased() else { return nil }
        let kinds = ["bilibili": "bilibili", "bili": "bilibili", "huya": "huya", "douyu": "douyu", "douyin": "douyin"]
        func stem(_ text: String) -> String { String(text.lowercased().prefix { $0 != "." }) }
        func number(_ text: String?) -> String? {
            guard let id = text.map(stem), (1...20).contains(id.count), id.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return id
        }
        let path = address.pathComponents.filter { $0 != "/" }
        let pages = ["live.bilibili.com": "bilibili", "www.huya.com": "huya", "m.huya.com": "huya", "www.douyu.com": "douyu", "m.douyu.com": "douyu", "live.douyin.com": "douyin"]
        if let kind = pages[host] { return path.count == 1 ? number(path[0]).map { (kind, $0) } : nil }
        let query = Dictionary((URLComponents(url: address, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") }) { first, _ in first }
        let asked = ["id", "rid", "room", "roomid", "room_id"].lazy.compactMap { number(query[$0]) }.first
        for (index, part) in path.enumerated() {
            guard let kind = kinds[stem(part)] else { continue }
            if index + 1 < path.count, let id = number(path[index + 1]) { return (kind, id) }
            if let asked { return (kind, asked) }
        }
        guard let asked, let kind = ["platform", "type", "site"].lazy.compactMap({ kinds[query[$0]?.lowercased() ?? ""] }).first else { return nil }
        return (kind, asked)
    }
}

/// The WebSocket a chat listens on: once open it sends the greeting, then the heartbeat every
/// `interval`, and passes each binary message on until `close`. A socket that ends is opened
/// again, waiting longer each time, as a plugin room's chat already does (#5874).
final class LiveChatLink: @unchecked Sendable {
    private static let session = URLSession(configuration: .default)
    private let lock = NSLock()
    private var socket: URLSessionWebSocketTask?
    private var closed = false

    func open(_ request: URLRequest, greeting: [Data], heartbeat: Data, every interval: Duration, read: @escaping (Data) -> Void) async {
        var failures = 0
        while !lock.withLock({ closed }) {
            let started = ContinuousClock.now
            await listen(request, greeting: greeting, heartbeat: heartbeat, every: interval, read: read)
            guard !lock.withLock({ closed }) else { break }
            // 2, 4, 8 … 64 s between tries; a connection that lasted a minute starts the count again.
            failures = ContinuousClock.now - started > .seconds(60) ? 1 : failures + 1
            guard failures <= 8 else {
                Diagnostics.shared.record(.warning, "live.chat", "socket host=\(request.url?.host() ?? "-") gave up after \(failures - 1) tries")
                break
            }
            try? await Task.sleep(for: .seconds(1 << failures))
        }
    }

    /// One connection, from the greeting until the socket ends or `close`.
    private func listen(_ request: URLRequest, greeting: [Data], heartbeat: Data, every interval: Duration, read: @escaping (Data) -> Void) async {
        let socket = Self.session.webSocketTask(with: request)
        guard lock.withLock({ () -> Bool in
            guard !closed else { return false }
            self.socket = socket
            return true
        }) else { return }
        socket.resume()
        for data in greeting { try? await socket.send(.data(data)) }
        let beat = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { break }
                try? await socket.send(.data(heartbeat))
            }
        }
        while !lock.withLock({ closed }) {
            let message: URLSessionWebSocketTask.Message
            do { message = try await socket.receive() } catch {
                // The chat stops here; say why unless it was closed on purpose.
                if !lock.withLock({ closed }) {
                    Diagnostics.shared.record(.warning, "live.chat", "socket ended host=\(request.url?.host() ?? "-") error=\(error.localizedDescription)")
                }
                break
            }
            if case .data(let data) = message { read(data) }
        }
        beat.cancel()
        socket.cancel(with: .goingAway, reason: nil)
    }

    func close() {
        let socket = lock.withLock { () -> URLSessionWebSocketTask? in
            closed = true
            defer { self.socket = nil }
            return self.socket
        }
        socket?.cancel(with: .goingAway, reason: nil)
    }
}
