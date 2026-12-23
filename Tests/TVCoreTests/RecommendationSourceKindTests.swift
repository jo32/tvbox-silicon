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
