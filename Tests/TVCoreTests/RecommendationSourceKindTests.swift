import Foundation
import Testing
@testable import TVCore

private func site(_ key: String, type: Int, api: String, catPaw: Bool = false) -> Site {
    var raw: [String: JSONValue] = [:]
    if catPaw { raw["catPawOpen"] = .bool(true) }
    return Site(key: key, name: "Provider name doesn't decide type", type: type, api: api, raw: raw)
}

@Test func recommendationKindsUseTheDeclaredRuntime() {
    typealias Kind = RecommendationSourceKind
    #expect(Kind.kind(of: site("api", type: 1, api: "https://example.com")) == .api)
    #expect(Kind.kind(of: site("api4", type: 4, api: "https://example.com")) == .api)
    #expect(Kind.kind(of: site("js", type: 3, api: "script.js?ver=1")) == .javascript)
    #expect(Kind.kind(of: site("js-private", type: 3, api: "script.yxjs")) == .javascript)
    #expect(Kind.kind(of: site("py", type: 3, api: "main.py")) == .python)
    #expect(Kind.kind(of: site("jar", type: 3, api: "csp_Demo")) == .jar)
    #expect(Kind.kind(of: site("missing", type: 3, api: "")) == .other)
    #expect(Kind.kind(of: site("other", type: 0, api: "https://example.com")) == .other)
    #expect(Kind.kind(of: site("bundle", type: 3, api: "script.js", catPaw: true)) == .catPaw)
    var detected = site("detected", type: 3, api: "https://example.com/script")
    detected.detectedRuntime = .python
    #expect(Kind.kind(of: detected) == .python)
    // Existing synthetic browsable adapters are grouped by the model, not inferred from source names.
    #expect(Kind.kind(of: site("builtin.files.demo", type: 3, api: "cloudFiles")) == .cloudFiles)
    #expect(Kind.kind(of: site("builtin.telegram.demo", type: 3, api: "channel")) == .telegram)
    #expect(Kind.kind(of: site("emby-in-name", type: 3, api: "script.js")) == .javascript)
}

@Test func recommendationKindFiltersKeepGroupAndSourceOrder() {
    typealias Kind = RecommendationSourceKind
    let api = site("api", type: 1, api: "https://example.com")
    let js = site("js", type: 3, api: "script.js")
    let py = site("py", type: 3, api: "main.py")
    let js2 = site("js2", type: 3, api: "another.js")
    let groups = [
        SourceGroup(kind: .pinned, title: "Pinned", sites: [js, api]),
        SourceGroup(kind: .subscription("first"), title: "First", sites: [py, js2, js]),
        SourceGroup(kind: .folder("example"), title: "Group", sites: [api])
    ]
    #expect(Kind.available(in: groups) == [.api, .javascript, .python])
    #expect(Kind.available(in: []) == [])
    let filtered = Kind.filter(groups, by: .javascript)
    #expect(filtered.map(\.id) == ["pinned", "first"])
    #expect(filtered.map { $0.sites.map(\.key) } == [["js"], ["js2", "js"]])
    #expect(Kind.filter(groups, by: .cloudFiles).isEmpty)
    #expect(Kind.filter(groups, by: nil) == groups)
    #expect(groups.map { $0.sites.count } == [2, 3, 1])
}

@MainActor
@Test func sourceKindOverridesFileASourceUnderTheViewersType() throws {
    let defaults = try #require(UserDefaults(suiteName: "source-kind-overrides-\(UUID().uuidString)"))
    let overrides = SourceKindOverrides(defaults: defaults)
    let origin = try #require(URL(string: "https://example.com/sub.json"))
    let other = try #require(URL(string: "https://other.example.com/sub.json"))
    let js = site("js", type: 3, api: "script.js")
    let api = site("api", type: 1, api: "https://example.com")
    // Untouched, a source counts as its detected kind.
    #expect(overrides.override(for: js, origin: origin) == nil)
    #expect(overrides.kind(of: js, origin: origin) == .javascript)
    // Filed under another type, the filter and the available kinds follow the viewer's choice.
    overrides.set(.cloudFiles, for: js, origin: origin)
    #expect(overrides.kind(of: js, origin: origin) == .cloudFiles)
    let groups = [SourceGroup(kind: .subscription("first"), title: "First", sites: [js, api])]
    let kindOf = { overrides.kind(of: $0, origin: origin) }
    #expect(RecommendationSourceKind.available(in: groups, kindOf: kindOf) == [.api, .cloudFiles])
    #expect(RecommendationSourceKind.filter(groups, by: .cloudFiles, kindOf: kindOf).first?.sites.map(\.key) == ["js"])
    #expect(RecommendationSourceKind.filter(groups, by: .javascript, kindOf: kindOf).isEmpty)
    // The same source key in another subscription keeps its own type, and the choice is saved.
    #expect(overrides.kind(of: js, origin: other) == .javascript)
    #expect(SourceKindOverrides(defaults: defaults).kind(of: js, origin: origin) == .cloudFiles)
    // Choosing the detected kind, or Automatic, clears the override.
    overrides.set(.javascript, for: js, origin: origin)
    #expect(overrides.override(for: js, origin: origin) == nil)
    overrides.set(.telegram, for: js, origin: origin)
    overrides.set(nil, for: js, origin: origin)
    #expect(overrides.kind(of: js, origin: origin) == .javascript)
}
