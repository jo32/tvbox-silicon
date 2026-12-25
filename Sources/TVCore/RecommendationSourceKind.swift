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
    public static func available(in groups: [SourceGroup]) -> [Self] {
        let present = Set(groups.lazy.flatMap(\.sites).map { kind(of: $0) })
        return allCases.filter { present.contains($0) }
    }

    /// Filter a copy of each group, preserving both source and group order, and omitting empty groups.
    public static func filter(_ groups: [SourceGroup], by kind: Self?) -> [SourceGroup] {
        guard let kind else { return groups }
        return groups.compactMap { group in
            var kept = group
            kept.sites = group.sites.filter { Self.kind(of: $0) == kind }
            return kept.sites.isEmpty ? nil : kept
        }
    }
}
