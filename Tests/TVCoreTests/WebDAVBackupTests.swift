import Foundation
import Testing
@testable import TVCore

/// The backup account answers only its own server: a redirect to another host, or down from https
/// to http, gets neither the password nor a PUT's body.
@Test func theBackupAccountStaysOnItsOwnHost() throws {
    let base = try #require(URL(string: "https://dav.example.com/dav/"))
    #expect(WebDAVBackupClient.answersChallenge(base: base, host: "dav.example.com", scheme: "https"))
    #expect(WebDAVBackupClient.answersChallenge(base: base, host: "DAV.EXAMPLE.COM", scheme: "https"))
    #expect(!WebDAVBackupClient.answersChallenge(base: base, host: "evil.example.com", scheme: "https"))
    #expect(!WebDAVBackupClient.answersChallenge(base: base, host: "dav.example.com", scheme: "http"))
    #expect(!WebDAVBackupClient.answersChallenge(base: nil, host: "dav.example.com", scheme: "https"))

    #expect(WebDAVBackupClient.followsRedirect(base: base, to: try #require(URL(string: "https://dav.example.com/dav/Yingxia/"))))
    #expect(!WebDAVBackupClient.followsRedirect(base: base, to: try #require(URL(string: "https://evil.example.com/dav/"))))
    #expect(!WebDAVBackupClient.followsRedirect(base: base, to: try #require(URL(string: "http://dav.example.com/dav/"))))

    // An http address may still be redirected up to https on the same host, as NAS shares do.
    let plain = try #require(URL(string: "http://nas.local:5005/dav/"))
    #expect(WebDAVBackupClient.followsRedirect(base: plain, to: try #require(URL(string: "https://nas.local:5006/dav/"))))
    #expect(WebDAVBackupClient.answersChallenge(base: plain, host: "nas.local", scheme: "http"))
}
