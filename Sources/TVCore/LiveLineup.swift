import Foundation

/// Live channels in the order they were listed (a playlist, or the favorites), to switch between them in the player
/// (#1010).
public struct LiveLineup: Sendable {
    public let title: String
    public let channels: [Channel]
    private let positions: [String: Int]
    /// The rooms of a live platform: one list, as on its page. Split by category, as a playlist is by group, a page of
    /// rooms came down to the two or three of the same game (#10093).
    public let isRooms: Bool
    /// The pages of rooms after these.
    public let more: LiveRoomPager?
    public init(title: String, channels: [Channel], isRooms: Bool = false, more: LiveRoomPager? = nil) {
        self.title = title
        self.isRooms = isRooms
        self.more = more
        self.channels = channels
        var positions: [String: Int] = [:]
        for (index, channel) in channels.enumerated() where positions[channel.id] == nil { positions[channel.id] = index }
        self.positions = positions
    }
    public func position(of channel: Channel) -> Int? { positions[channel.id] }
    /// What the list is split by, in its own order.
    public var groups: [String] { isRooms ? [] : Self.groupOrder(of: channels) }
    /// A playlist's groups in the order it first lists them (#11911): the group-title order of an m3u, or the
    /// #genre# order of a txt list, as the player's channel list already keeps them. Not alphabetical.
    public static func groupOrder(of channels: [Channel]) -> [String] {
        var seen = Set<String>()
        return channels.map(\.group).filter { seen.insert($0).inserted }
    }
    public func adding(_ rooms: [Channel]) -> LiveLineup {
        LiveLineup(title: title, channels: channels + rooms, isRooms: isRooms, more: more)
    }
    /// The first of `lists` (a title and its channels) that holds the channel: the playlist a channel found by search
    /// came from, to switch through in the player (#1172).
    public static func first(holding channel: Channel, in lists: [(title: String, channels: [Channel])]) -> LiveLineup? {
        lists.first { $0.channels.contains { $0.id == channel.id } }.map { LiveLineup(title: $0.title, channels: $0.channels) }
    }
    /// The channel before or after, round from the end to the start as a TV's channel buttons go.
    public func neighbor(of channel: Channel, back: Bool) -> Channel? {
        guard channels.count > 1, let at = position(of: channel) else { return nil }
        return channels[(at + (back ? channels.count - 1 : 1)) % channels.count]
    }
}

/// The pages of a live platform's rooms after those its page had loaded, for the player's channel list, which ended where
/// the page had been scrolled to (#10093).
@MainActor public final class LiveRoomPager {
    private let load: @Sendable (Int) async throws -> [Channel]
    private var page: Int
    private var loading = false, ended = false

    /// `page`: the last one already in the list.
    public nonisolated init(after page: Int, load: @escaping @Sendable (Int) async throws -> [Channel]) {
        self.page = page; self.load = load
    }

    /// The next page's rooms that aren't in `known`; none while one loads, after the last page, and when it fails, which
    /// asks for the same page next time.
    public func next(after known: [Channel]) async -> [Channel] {
        guard !loading, !ended else { return [] }
        loading = true
        defer { loading = false }
        guard let rooms = try? await load(page + 1) else { return [] }
        page += 1
        // By address: a room's id has its title and category in it, which change while it is on.
        var seen = Set(known.map(\.url))
        let fresh = rooms.filter { seen.insert($0.url).inserted }
        // A page of only rooms already listed means the platform has started over.
        ended = fresh.isEmpty
        return fresh
    }
}

/// The live channel watched last and the playlist it was picked from (#3985): with Play Last Channel on, opening Live TV
/// plays it again at once instead of asking for a playlist and a channel first.
public struct LastLiveChannel: Codable, Equatable, Sendable {
    /// The playlist's `LiveSource.id`.
    public let source: String
    public let channel: Channel
    public init(source: String, channel: Channel) { self.source = source; self.channel = channel }

    /// Where it is kept: with the open profile's other viewing (`Profiles.currentDefaults`).
    public static let key = "live.lastChannel"
    /// The switch (Settings › Playback), off unless chosen.
    public static let resumeKey = "live.playLastChannel"
    /// Its second switch: the channel starts alone when its playlist takes long. Off unless chosen.
    public static let quickKey = "live.playLastChannelQuickly"

    public static func load(from defaults: UserDefaults) -> LastLiveChannel? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(LastLiveChannel.self, from: $0) }
    }
    public func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    /// The channel in the playlist as loaded now: the same address first, else the same name in the same group, else the
    /// same name (a playlist that renews its addresses). Nil when the playlist no longer lists it.
    public func match(in channels: [Channel]) -> Channel? {
        // A live room is its address: rooms share names, and one from a category isn't in the platform's first list.
        if LiveCatalog.isRoomAddress(channel.url) { return channels.first { $0.url == channel.url } }
        return channels.first { $0.id == channel.id }
            ?? channels.first { $0.group == channel.group && $0.name == channel.name }
            ?? channels.first { $0.name == channel.name }
    }
}

/// The live channels watched lately, newest first: a row on the Live page and a list in the player, so a channel is one
/// tap away without choosing its playlist first (#10028, #9753). Each keeps the playlist it came from (`source`, empty for
/// a live room or a channel of the favorites), as `LastLiveChannel` does.
public enum RecentLiveChannels {
    /// With the open profile's other viewing (`Profiles.currentDefaults`).
    public static let key = "live.recentChannels"
    public static let limit = 20
    /// How long a channel plays before it counts: passing over channels on the way to one doesn't fill the list.
    public static let settles = 8.0

    public static func load(from defaults: UserDefaults) -> [LastLiveChannel] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([LastLiveChannel].self, from: $0) } ?? []
    }
    public static func save(_ list: [LastLiveChannel], to defaults: UserDefaults) {
        if list.isEmpty { defaults.removeObject(forKey: key) } else if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: key) }
    }

    /// The list with `new` first. A playlist that renews its addresses gives a channel another one each time: the same name
    /// in the same group of the same playlist is the same channel. One picked again from the favorites or from this list
    /// keeps the playlist it was first found in.
    public static func adding(_ new: LastLiveChannel, to list: [LastLiveChannel]) -> [LastLiveChannel] {
        let known = list.first { same($0, new) }
        let entry = new.source.isEmpty && known != nil ? LastLiveChannel(source: known!.source, channel: new.channel) : new
        return Array(([entry] + list.filter { !same($0, new) }).prefix(limit))
    }

    private static func same(_ a: LastLiveChannel, _ b: LastLiveChannel) -> Bool {
        a.channel.id == b.channel.id
            || !a.source.isEmpty && a.source == b.source && a.channel.name == b.channel.name && a.channel.group == b.channel.group
    }
}

/// A slide sideways across a live channel's picture, which has nothing to seek (#9916, #9266): left goes to the next
/// channel and right to the one before, as pages turn.
public enum LiveChannelSwipe {
    /// How far a slow slide goes before letting go changes the channel.
    public static func reach(width: Double) -> Double { min(max(56, width * 0.16), 110) }

    /// Whether letting go now goes to the channel before (true) or the next one (false); nil when the slide is too short, or
    /// on its way back.
    public static func goesBack(moved x: Double, velocity: Double, width: Double) -> Bool? {
        guard x.isFinite, velocity.isFinite, width > 0, x != 0 else { return nil }
        let onward = x < 0 ? -velocity : velocity
        guard onward > -200, abs(x) >= reach(width: width) || (abs(x) >= 24 && onward >= 600) else { return nil }
        return x > 0
    }

    /// How far the channel's card has come in from the edge, 0 to 1: it is in place as the slide is long enough.
    public static func travel(moved x: Double, width: Double) -> Double {
        guard x.isFinite, width > 0 else { return 0 }
        return min(1, abs(x) / reach(width: width))
    }
}
