import Foundation

public struct PlaybackChoice: Identifiable, Sendable {
    public let id: Int
    public let name: String
    public let address: String
    static func parse(_ value: JSONValue?, prefix: String = "", fallbackName: String) -> [PlaybackChoice] {
        if let text = value?.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return [PlaybackChoice(id: 0, name: fallbackName, address: prefix + text)]
        }
        if let values = value?.object?["values"]?.array {
            // FongMi's Url: {"values": [{"n": name, "v": address}], "position": the one it plays}; the others are
            // the same episode in other qualities. FongMi's new-SDK spiders answer this (#500).
            let position = value?.object?["position"]?.int ?? 0
            let order = values.indices.contains(position) ? [position] + values.indices.filter { $0 != position } : Array(values.indices)
            var choices: [PlaybackChoice] = []
            for index in order {
                guard let address = values[index].object?["v"]?.string, !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let name = values[index].object?["n"]?.string ?? ""
                choices.append(PlaybackChoice(id: choices.count, name: name.isEmpty ? fallbackName : name, address: prefix + address))
            }
            return choices
        }
        guard let values = value?.array else { return [] }
        var choices: [PlaybackChoice] = []
        for index in stride(from: 0, to: values.count - values.count % 2, by: 2) {
            guard let name = values[index].string, let address = values[index + 1].string,
                  !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            choices.append(PlaybackChoice(id: index / 2, name: name.isEmpty ? fallbackName : name, address: prefix + address))
        }
        return choices
    }
}

public struct PlaybackPlan: Sendable {
    public let choices: [PlaybackChoice]
    public let headers: [String: String]
    public let group: String
    public let requiresWebDetection: Bool
    /// Site click when that is non-empty, otherwise the play result click.
    public let click: String
    /// `json:` or `parse:` copied off the front of the address. Empty when the prefix is already joined on, or there is none.
    public let webPlayURL: String
    /// The play result's subtitle files (`subs`).
    public let subtitles: [ExternalSubtitle]
    /// The play result's opening and ending credits (`skips`).
    public let skips: [PlaybackSkip]
    public init(choices: [PlaybackChoice], headers: [String: String], group: String, requiresWebDetection: Bool, click: String = "", webPlayURL: String = "",
                subtitles: [ExternalSubtitle] = [], skips: [PlaybackSkip] = []) {
        self.skips = skips
        self.choices = choices
        self.headers = headers
        self.group = group
        self.requiresWebDetection = requiresWebDetection
        self.click = click
        self.webPlayURL = webPlayURL
        self.subtitles = subtitles
    }
}

/// The quality last picked for a source, so playback stops asking every time (#2609). Keyed by the source, since
/// one source's "1080P" is another's "原画". Only remembered once it actually plays, so a quality that fails to
/// resolve never becomes the default.
public enum RememberedQuality {
    private static func key(for site: String) -> String { "playback.quality." + site }

    public static func remembered(for site: String, defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: key(for: site))
    }

    public static func remember(_ name: String, for site: String, defaults: UserDefaults = .standard) {
        defaults.set(name, forKey: key(for: site))
    }

    public static func forget(for site: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(for: site))
    }

    /// The plan's choice named like the remembered quality, when the source still offers it (#2806). Only a plan with a
    /// real choice has one: a single choice is the episode's only quality.
    public static func choice(in plan: PlaybackPlan, for site: String, defaults: UserDefaults = .standard) -> PlaybackChoice? {
        guard plan.choices.count > 1, let name = remembered(for: site, defaults: defaults) else { return nil }
        return plan.choices.first { $0.name == name }
    }
}
