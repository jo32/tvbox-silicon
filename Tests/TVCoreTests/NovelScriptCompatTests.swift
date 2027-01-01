import Foundation
import Testing
@testable import TVCore

/// What sources written for Legado expect of its script host, all in one source and with no network: a typed address's
/// body as hex, the response's headers by name, the request sent again by loginCheckJs, and an invisible space in the code.
@Test func novelScriptsFindWhatLegadoGivesThem() async throws {
    if NovelRuntime.profilesRoot == nil {
        NovelRuntime.profilesRoot = FileManager.default.temporaryDirectory.appendingPathComponent("novel-compat-tests-\(UUID().uuidString)")
    }
    let source = try #require(NovelSource(object: [
        "bookSourceUrl": "https://compat-\(UUID().uuidString.prefix(8)).example", "bookSourceName": "Compat test", "bookSourceComment": "found = 'yes'",
        "searchUrl": "data:;base64,{{java.base64Encode(key)}},{\"type\":\"x\"}",
        "loginCheckJs": "if (result.headers().get('Set-Cookie') !== null) throw 'header'; java.initUrl(); result = java.getStrResponse(null, null); result",
        "ruleSearch": ["bookList": "@js:eval(String(source.getSource\u{200B}().bookSourceComment)); [{ name: java.hexDecodeToString(result) + found, url: '/1' }]",
                       "name": "$.name", "bookUrl": "$.url"],
    ]))
    let books = try await NovelRuntime.shared.search(source, keyword: "凡人", page: 1)
    #expect(books.map(\.name) == ["凡人yes"])
}
