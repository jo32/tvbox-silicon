import Foundation

/// Live channels in the order they were listed (a playlist, or the favorites), to switch between them in the player
/// (#1010).
public struct LiveLineup: Sendable {
    public let title: String
    public let channels: [Channel]
    private let positions: [String: Int]
    public init(title: String, channels: [Channel]) {
        self.title = title
        self.channels = channels
        var positions: [String: Int] = [:]
        for (index, channel) in channels.enumerated() where positions[channel.id] == nil { positions[channel.id] = index }
        self.positions = positions
    }
    public func position(of channel: Channel) -> Int? { positions[channel.id] }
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

    public static func load(from defaults: UserDefaults) -> LastLiveChannel? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(LastLiveChannel.self, from: $0) }
    }
    public func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    /// The channel in the playlist as loaded now: the same address first, else the same name in the same group, else the
    /// same name (a playlist that renews its addresses). Nil when the playlist no longer lists it.
    public func match(in channels: [Channel]) -> Channel? {
        channels.first { $0.id == channel.id }
            ?? channels.first { $0.group == channel.group && $0.name == channel.name }
            ?? channels.first { $0.name == channel.name }
    }
}
