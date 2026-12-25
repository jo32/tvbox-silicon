import Foundation

/// The User-Agent the viewer typed in for live playlists and their channels (#6614): some servers answer only a certain
/// player. It stands in where nothing else names one, so a playlist's own, or one written after its address, still wins.
public enum LiveUserAgent {
    public static let key = "live.userAgent"

    /// The typed text as a header's value; nil when empty or when it could not be one (a line break would end the header).
    public static func value(_ typed: String) -> String? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 512, text.unicodeScalars.allSatisfy({ (0x20...0x7E).contains($0.value) }) else { return nil }
        return text
    }

    /// `headers` with the typed agent, unless they name one.
    static func filled(_ headers: [String: String], typed: String? = UserDefaults.standard.string(forKey: key)) -> [String: String] {
        guard let agent = typed.flatMap(value), !headers.keys.contains(where: { $0.lowercased() == "user-agent" }) else { return headers }
        return headers.merging(["User-Agent": agent]) { own, _ in own }
    }

    /// The channels of a parsed playlist and their other lines, each filled in on its own: by now every header the list, an
    /// entry or an address itself names is in, whatever its case (`url|user-agent=…`).
    static func fill(_ channels: inout [Channel], typed: String? = UserDefaults.standard.string(forKey: key)) {
        guard typed.flatMap(value) != nil else { return }
        for index in channels.indices {
            channels[index].headers = filled(channels[index].headers, typed: typed)
            for line in channels[index].alternates.indices {
                channels[index].alternates[line].headers = filled(channels[index].alternates[line].headers, typed: typed)
            }
        }
    }
}
