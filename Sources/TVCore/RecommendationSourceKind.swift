import Foundation
import Observation

/// Presentation-only source kinds for choosing a recommendation source. They follow the declared runtime,
/// not the source's name: a JavaScript source can call any provider, and not every source is a video site.
public enum RecommendationSourceKind: String, CaseIterable, Sendable {
    case api, catPaw, javascript, python, jar, cloudFiles, telegram, other

    public static func kind(of site: Site) -> Self {
        // These adapters are offered as browsable Sites by the app itself, not third-party scripts.
        if site.isCloudFiles { return .cloudFiles }
        if site.isTelegram { return .telegram }
        // Keep CatPaw distinct even on a device without the engine that runs it.
        if site.isCatPawOpen { return .catPaw }
        switch site.runtime {
        case .api: return .api
        case .javascript: return .javascript
        case .python: return .python
        case .jar: return .jar
        case .unsupported: return .other
        }
    }

    /// Only kinds represented by the picker's eligible sources; stable regardless of their group or order.
    /// `kindOf` says what a source counts as — the detected kind, or the viewer's own (`SourceKindOverrides`, #9092).
    public static func available(in groups: [SourceGroup], kindOf: (Site) -> Self = { kind(of: $0) }) -> [Self] {
        let present = Set(groups.lazy.flatMap(\.sites).map(kindOf))
        return allCases.filter { present.contains($0) }
    }

    /// Filter a copy of each group, preserving both source and group order, and omitting empty groups.
    public static func filter(_ groups: [SourceGroup], by kind: Self?, kindOf: (Site) -> Self = { kind(of: $0) }) -> [SourceGroup] {
        guard let kind else { return groups }
        return groups.compactMap { group in
            var kept = group
            kept.sites = group.sites.filter { kindOf($0) == kind }
            return kept.sites.isEmpty ? nil : kept
        }
    }
}

/// The viewer's own source types (#9092): a source whose declared runtime says one thing but which the viewer
/// counts as another — a JavaScript source that only serves cloud drives, say — can be filed under the type
/// they choose in the subscription's Source Type page. Only the recommendation source picker's type filter
/// reads this; how the source runs is unchanged. Keyed as `HiddenSources` keys its hides, by subscription
/// and source, so the same source key in two subscriptions keeps two types.
@MainActor @Observable public final class SourceKindOverrides {
    private var overrides: [String: RecommendationSourceKind]
    private let defaults: UserDefaults
    private static let storageKey = "sourceKindOverrides.v1"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.dictionary(forKey: Self.storageKey) as? [String: String] ?? [:]
        overrides = saved.compactMapValues { RecommendationSourceKind(rawValue: $0) }
    }

    private func key(_ site: Site, origin: URL) -> String {
        EpisodeSkipSettings.scope(origin: site.origin(or: origin), source: site.sourceKey, video: "")
    }

    /// The type the viewer chose for this source, or nil while it counts as its detected kind.
    public func override(for site: Site, origin: URL) -> RecommendationSourceKind? {
        overrides.isEmpty ? nil : overrides[key(site, origin: origin)]
    }

    /// What this source counts as in the type filter: the viewer's type, else the detected one.
    public func kind(of site: Site, origin: URL) -> RecommendationSourceKind {
        override(for: site, origin: origin) ?? RecommendationSourceKind.kind(of: site)
    }

    /// Files the source under `kind`, or back under its detected kind when `kind` is nil. Choosing the
    /// detected kind itself clears the override too, so the source follows its runtime again if that changes.
    public func set(_ kind: RecommendationSourceKind?, for site: Site, origin: URL) {
        let key = key(site, origin: origin)
        let next = kind == RecommendationSourceKind.kind(of: site) ? nil : kind
        guard overrides[key] != next else { return }
        overrides[key] = next
        defaults.set(overrides.mapValues(\.rawValue), forKey: Self.storageKey)
    }
}
