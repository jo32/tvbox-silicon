import Foundation
import Testing
@testable import TVCore

@Test func dandanplaySignatureUsesPathWithoutQueryAndNeverSendsSecret() {
    let credentials = DandanplayCredentials(appId: "test-app", appSecret: "test-secret")
    var request = URLRequest(url: URL(string: "https://api.dandanplay.net/api/v2/search/anime?keyword=test")!)
    credentials.sign(&request, timestamp: 1_735_660_800)
    #expect(request.value(forHTTPHeaderField: "X-AppId") == "test-app")
    #expect(request.value(forHTTPHeaderField: "X-Timestamp") == "1735660800")
    #expect(request.value(forHTTPHeaderField: "X-Signature") == "by3qBixv6/Q+lA3PE55Mys/52PRs2qWDD+OWwQlm7Ac=")
    #expect(request.value(forHTTPHeaderField: "X-AppSecret") == nil)
    for address in ["http://api.dandanplay.net/api/v2/search/anime", "https://example.com/api/v2/search/anime",
                    "https://api.dandanplay.net.example.com/api/v2/search/anime", "https://api.dandanplay.net:8443/api/v2/search/anime"] {
        var custom = URLRequest(url: URL(string: address)!)
        credentials.sign(&custom)
        #expect(custom.value(forHTTPHeaderField: "X-AppId") == nil)
        #expect(custom.value(forHTTPHeaderField: "X-Signature") == nil)
    }
}

@Test func dandanplayCommentRedirectsOnlyToItsCDNWithoutAPIHeaders() throws {
    var request = URLRequest(url: URL(string: "https://cas2.dandanplay.net/api/comment/176170001?sign=server-token")!)
    request.setValue("signature", forHTTPHeaderField: "X-Signature")
    request.setValue("test-app", forHTTPHeaderField: "X-AppId")
    let redirected = try #require(DandanplayRedirectPolicy.sanitized(request))
    #expect(redirected.value(forHTTPHeaderField: "X-Signature") == nil)
    #expect(redirected.value(forHTTPHeaderField: "X-AppId") == nil)
    #expect(redirected.url?.query == "sign=server-token")
    for address in ["https://evil.test/comment", "http://cas2.dandanplay.net/comment", "https://cas2.dandanplay.net.evil.test/comment"] {
        request.url = URL(string: address)
        #expect(DandanplayRedirectPolicy.sanitized(request) == nil)
    }
}
