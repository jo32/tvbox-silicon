import Foundation
import Testing
@testable import TVCore

@Test func yun139PersonalRouteRequiresHTTPSWithAHost() {
    func route(_ url: String) -> [String: Any] {
        ["data": ["routePolicyList": [["modName": "personal", "httpsUrl": url]]]]
    }
    for invalid in ["https://", "https:///path", "https://?q=sample", "https://#sample",
                    "http://example.invalid", "", "example.invalid"] {
        #expect(Yun139Files.personalHost(route(invalid)) == nil)
    }
    #expect(Yun139Files.personalHost(route("https://example.invalid/")) == "https://example.invalid")
    #expect(Yun139Files.personalHost(route("https://example.invalid:8443/path/")) == "https://example.invalid:8443/path")
}

@Test func yun139PersonalRouteIgnoresOtherModulesAndMissingURL() {
    let unrelated: [String: Any] = ["data": ["routePolicyList": [
        ["modName": "family", "httpsUrl": "https://example.invalid/other"],
        ["modName": "personal"]
    ]]]
    #expect(Yun139Files.personalHost(unrelated) == nil)
    let mixed: [String: Any] = ["data": ["routePolicyList": [
        ["modName": "family", "httpsUrl": "https://example.invalid/other"],
        ["modName": "personal", "httpsUrl": "https://example.invalid/personal"]
    ]]]
    #expect(Yun139Files.personalHost(mixed) == "https://example.invalid/personal")
}
