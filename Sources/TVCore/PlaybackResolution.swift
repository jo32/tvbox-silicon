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

    /// A pick is the source's from now on, and the app's last pick, which a source that has none of its own may follow
    /// (`QualityDefault.lastPicked`).
    public static func remember(_ name: String, for site: String, defaults: UserDefaults = .standard) {
        defaults.set(name, forKey: key(for: site))
        defaults.set(name, forKey: lastKey)
        defaults.set(true, forKey: severalKey(for: site))
    }

    public static func forget(for site: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(for: site))
    }

    /// Not under `playback.quality.`, where a source's key could name it.
    private static let lastKey = "playback.lastPickedQuality"
    private static func severalKey(for site: String) -> String { "playback.severalQualities." + site }

    /// The quality picked last on any source.
    public static func lastPicked(defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: lastKey)
    }

    /// Whether the source has offered an episode in several qualities: only then does an episode's menu offer Choose
    /// Quality, now that most first plays no longer ask.
    public static func offersSeveral(_ site: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: severalKey(for: site)) || remembered(for: site, defaults: defaults) != nil
    }

    public static func noteChoices(in plan: PlaybackPlan, for site: String, defaults: UserDefaults = .standard) {
        if plan.choices.count > 1, !defaults.bool(forKey: severalKey(for: site)) { defaults.set(true, forKey: severalKey(for: site)) }
    }

    /// The plan's choice named like the remembered quality, when the source still offers it (#2806). Only a plan with a
    /// real choice has one: a single choice is the episode's only quality.
    public static func choice(in plan: PlaybackPlan, for site: String, defaults: UserDefaults = .standard) -> PlaybackChoice? {
        guard plan.choices.count > 1, let name = remembered(for: site, defaults: defaults) else { return nil }
        return plan.choices.first { $0.name == name }
    }

    /// The choice that plays without asking, or nil when the viewer is to be asked (#1708, #2474). The source's own
    /// pick comes first; then `mode`, Settings › Playback › Default Quality. A single choice always plays.
    public static func automaticChoice(in plan: PlaybackPlan, for site: String, mode: QualityDefault? = nil,
                                       defaults: UserDefaults = .standard) -> PlaybackChoice? {
        guard let first = plan.choices.first else { return nil }
        guard plan.choices.count > 1 else { return first }
        if let own = choice(in: plan, for: site, defaults: defaults) { return own }
        switch mode ?? QualityDefault.current(defaults: defaults) {
        case .ask: return nil
        case .first: return first
        case .lastPicked: return lastPicked(defaults: defaults).flatMap { named($0, in: plan) } ?? first
        }
    }

    /// The choice of that name, matched loosely: another source's "原画 " or "1080p" is the same quality.
    static func named(_ name: String, in plan: PlaybackPlan) -> PlaybackChoice? {
        let wanted = normalized(name)
        guard !wanted.isEmpty else { return nil }
        return plan.choices.first { $0.name == name } ?? plan.choices.first { normalized($0.name) == wanted }
    }

    private static func normalized(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// What plays when a source offers an episode in several qualities (a drive line's 原画 / 代理 / 普画, a site's parse
/// lines) and none was picked for that source yet. Asking on every new source was the complaint (#2609, #1708, #2474):
/// it now plays, and the player's Quality menu switches.
public enum QualityDefault: String, CaseIterable, Sendable {
    /// The quality picked last on any source, by its name, else the source's first.
    case lastPicked
    /// The first the source lists, which is where sources put their best.
    case first
    /// Ask once for each source, as before.
    case ask

    public static let key = "playback.qualityDefault"
    public static let standard = QualityDefault.lastPicked

    public static func current(defaults: UserDefaults = .standard) -> QualityDefault {
        defaults.string(forKey: key).flatMap(QualityDefault.init(rawValue:)) ?? standard
    }

    public var title: String {
        switch self {
        case .lastPicked: L10n.text("Last Picked")
        case .first: L10n.text("Source's First")
        case .ask: L10n.text("Ask for Each Source")
        }
    }

    /// Settings' note under the picker.
    public static var note: String {
        L10n.text("Some sources offer an episode in several qualities, such as original and proxy. Last Picked plays the one you chose last, matched by name, or else the source's first. A quality you choose for a source, when asked or from the player's Quality menu, stays with that source.")
    }
}
