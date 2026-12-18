import Foundation
import Testing
@testable import TVCore

private func answer(_ key: String, _ error: String?) -> SearchSourceResult {
    SearchSourceResult(site: Site(key: key, name: key, type: 1, api: "https://api.example/" + key, raw: ["key": .string(key)]),
                       page: nil, error: error)
}

@Test func failedAnswersGroupUnderTheirReasonMostCommonFirst() {
    let groups = SearchFailureGroup.make([
        answer("a", "HTTP 404"), answer("b", "请求超时。"), answer("ok", nil),
        answer("c", "请求超时。\n"), answer("d", "HTTP 500"), answer("e", "请求超时。"),
    ])
    // Answers that came back are no reason; the same message with a trailing newline is the same reason.
    #expect(groups.map(\.reason) == ["请求超时。", "HTTP 404", "HTTP 500"])
    #expect(groups.map { $0.results.map(\.site.key) } == [["b", "c", "e"], ["a"], ["d"]])
    #expect(SearchFailureGroup.make([answer("ok", nil)]).isEmpty)
}
