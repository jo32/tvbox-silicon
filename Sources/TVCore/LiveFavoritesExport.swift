import Foundation

/// Favorite live channels as an M3U playlist other players can open (#6553). The attributes are the ones
/// `Playlist` reads back: the group, the logo, the guide id, and the User-Agent and Referer a channel
/// needs. A channel's other lines follow it as entries of the same name in the same group, which the playlist
/// reader takes as that channel's other lines (#679).
public enum LiveFavoritesExport {
    public static func m3u(_ channels: [Channel]) -> String {
        var lines = ["#EXTM3U"]
        for channel in channels {
            lines += entry(channel, url: channel.url, headers: channel.headers)
            for line in channel.alternates where line.url != channel.url {
                lines += entry(channel, url: line.url, headers: line.headers.isEmpty ? channel.headers : line.headers)
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func entry(_ channel: Channel, url: URL, headers: [String: String]) -> [String] {
        var attributes = ""
        if let guideID = channel.guideID, !guideID.isEmpty { attributes += " tvg-id=\"\(quoted(guideID))\"" }
        if let logo = channel.logo { attributes += " tvg-logo=\"\(quoted(logo.absoluteString))\"" }
        if !channel.group.isEmpty { attributes += " group-title=\"\(quoted(channel.group))\"" }
        var lines = ["#EXTINF:-1\(attributes),\(oneLine(channel.name))"]
        if let agent = header("User-Agent", in: headers) { lines.append("#EXTVLCOPT:http-user-agent=\(oneLine(agent))") }
        if let referer = header("Referer", in: headers) { lines.append("#EXTVLCOPT:http-referrer=\(oneLine(referer))") }
        lines.append(url.absoluteString)
        return lines
    }

    private static func header(_ name: String, in headers: [String: String]) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame && !$0.value.isEmpty }?.value
    }

    /// A value inside quoted attributes: quotes would end the attribute early.
    private static func quoted(_ text: String) -> String {
        oneLine(text).replacingOccurrences(of: "\"", with: "'")
    }

    private static func oneLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
    }
}
