import Foundation
import Testing
@testable import TVCore

private final class CloudLoginProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let ticket = query.first { $0.name == "st" }?.value
        let mobile = url.path == "/account/mobileinfo"
        let valid = ticket == "approved-scan" && (!mobile || (query.contains { $0.name == "pr" && $0.value == "ucpro" } && query.contains { $0.name == "fr" && $0.value == "h5" }))
        let body = mobile && valid ? #"{"success":true,"data":{"serviceTicket":"mobile-service-ticket"}}"# : #"{"success":true,"data":{}}"#
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func cloudLoginSession(_ domain: String) -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [CloudLoginProtocol.self]
    for (cookieDomain, name, value) in [(domain, "__pus", "fixture"), ("unrelated.example", "private", "exclude-me")] {
        config.httpCookieStorage?.setCookie(HTTPCookie(properties: [.domain: cookieDomain, .path: "/", .name: name, .value: value])!)
    }
    return URLSession(configuration: config)
}

@Test func quarkScanPreservesWebCookieAndMobileServiceTicket() async throws {
    let session = cloudLoginSession("quark.cn")
    defer { session.invalidateAndCancel() }
    let login = try await CloudDriveQRLogin.complete(.quark, ticket: "approved-scan", session: session)
    #expect(login.cookie == "__pus=fixture")
    #expect(login.serviceTicket == "mobile-service-ticket")
}

@Test func quarkMobileTicketEncodesReservedCharacters() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [EncodedTicketProtocol.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let ticket = try await CloudDriveQRLogin.quarkMobileTicket("a+b/c=", session: session)
    #expect(ticket == "mobile-ok")
}

private final class EncodedTicketProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let raw = request.url?.absoluteString ?? ""
        let encoded = raw.contains("st=a%2Bb%2Fc%3D") && !raw.contains("st=a+")
        let body = encoded ? #"{"success":true,"data":{"serviceTicket":"mobile-ok"}}"# : #"{"success":true,"data":{}}"#
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func quarkIncompleteTicketExchangeDoesNotReportSuccessfulLogin() async {
    let session = cloudLoginSession("quark.cn")
    defer { session.invalidateAndCancel() }
    await #expect(throws: (any Error).self) {
        try await CloudDriveQRLogin.complete(.quark, ticket: "missing-ticket", session: session)
    }
}

@Test func ucScanDoesNotRequireQuarkMobileTicket() async throws {
    let session = cloudLoginSession("uc.cn")
    defer { session.invalidateAndCancel() }
    let login = try await CloudDriveQRLogin.complete(.uc, ticket: "approved-scan", session: session)
    #expect(login.cookie == "__pus=fixture")
    #expect(login.serviceTicket == nil)
}

@Test func savedCloudAccountsRemainReadableAfterAddingMobileTicket() throws {
    let legacy = Data(#"{"quarkCookie":"__pus=old","ucCookie":"","ucToken":"","token":""}"#.utf8)
    var accounts = try JSONDecoder().decode(CloudDriveAccounts.self, from: legacy)
    #expect(accounts.quarkCookie == "__pus=old")
    #expect(accounts.quarkServiceTicket == nil)
    accounts.quarkServiceTicket = "mobile-ticket"
    let restored = try JSONDecoder().decode(CloudDriveAccounts.self, from: JSONEncoder().encode(accounts))
    #expect(restored.quarkServiceTicket == "mobile-ticket")
}

private func baiduFixtureCookie(_ name: String, _ value: String, _ domain: String) throws -> HTTPCookie {
    try #require(HTTPCookie(properties: [.name: name, .value: value, .domain: domain, .path: "/"]))
}

@Test func baiduQRFieldsAcceptOnlyBaiduDomainsAndKnownKeys() throws {
    let cookies = try [
        baiduFixtureCookie("BDUSS", "fixture-bd", "BAIDU.COM"),
        baiduFixtureCookie("PTOKEN", "fixture-pt", ".baidu.com"),
        baiduFixtureCookie("STOKEN", "fixture-st", "PASSPORT.BAIDU.COM"),
        baiduFixtureCookie("BAIDUID", "ignored", ".baidu.com"),
        baiduFixtureCookie("BDUSS", "wrong", "evilbaidu.com"),
        baiduFixtureCookie("PTOKEN", "wrong", ".evilbaidu.com"),
        baiduFixtureCookie("STOKEN", "wrong", "baidu.com.example")
    ]
    #expect(CloudDriveQRLogin.baiduFields(cookies) == [
        "BDUSS": "fixture-bd", "PTOKEN": "fixture-pt", "STOKEN": "fixture-st"
    ])
    let unrelated = try baiduFixtureCookie("BDUSS", "wrong", "evilbaidu.com")
    #expect(CloudDriveQRLogin.baiduFields([unrelated]).isEmpty)
}

@Test func baiduQRFieldsPreferActualPanDomainsNotSimilarSuffixes() throws {
    let passport = try baiduFixtureCookie("STOKEN", "passport-fixture", "passport.baidu.com")
    let similar = try baiduFixtureCookie("STOKEN", "similar-fixture", "notpan.baidu.com")
    let bad = try baiduFixtureCookie("STOKEN", "wrong", "evilpan.baidu.com.example")
    for domain in ["pan.baidu.com", ".PAN.BAIDU.COM", "sub.pan.baidu.com"] {
        let drive = try baiduFixtureCookie("STOKEN", "drive-fixture", domain)
        let cookies = [drive, passport, similar, bad]
        #expect(CloudDriveQRLogin.baiduFields(cookies)["STOKEN"] == "drive-fixture")
        #expect(CloudDriveQRLogin.baiduFields(Array(cookies.reversed()))["STOKEN"] == "drive-fixture")
    }
    // An ordinary Baidu subdomain still supplies a fallback token when no drive token exists.
    #expect(CloudDriveQRLogin.baiduFields([similar])["STOKEN"] == "similar-fixture")
}
