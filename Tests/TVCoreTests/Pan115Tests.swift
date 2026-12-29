import Foundation
import Security
import Testing
@testable import TVCore

/// 115 (issue #332). The m115 vectors come from deadblue/elevengo's reference code (Go): the real key's raw
/// operation, and with a throwaway test key standing in for 115's, a request before RSA and an answer as 115 signs it.
@Suite(.serialized) struct Pan115Tests {
    /// A 1,024-bit RSA key made only for these tests, PKCS #1 DER.
    static let testPrivate = Data(base64Encoded: "MIICXQIBAAKBgQDGK7ITkMaWdMBeN2xakT6ClpUbSgGQ8x6wtJhUrL8AVwjZLpF33Qra0aJ0fdeepqzAU2f+UDtHd9x9Sz36xdeiYO2MjPKmud+vjlW7NZt4NQ1B72ZFJ1QLtq8Gp0ePbolmGcwJxzFIH3urXPCyp1gSROhuPq2tMIQpQkpe6T6kAQIDAQABAoGAAosDAP9FnR6obU0Wxd7BR5m5Fh2QAZUtGqVmoweId++l/Gt9kGU0w3QXOpl2z+FhrCIl3nyXFiaynKT/iZ1KVBRTt+H2ktEO33q20Oq6Lr5XWP6edW3AgRJp4EMhV3jShmsH2U3mM3L0muOG+DwJmO+wWTacHKlT21z4mlycWSUCQQDaL9mMD/Nww+vVbWgr+BzLM4N4W79woN4fU3DmwjbU0jcDUVTWNYbmqM9EAfOEGT4t71/1mzRsWUuh+dn6CH5fAkEA6IPMq4PLcf4S/eqRRi7u40c5wckP2NAmT4kKB9717NFKApyylTSSS/wAR9pspKqYCTAukIHMpZHYzuXgzEs5nwJALHcL8stdZWHIMhq13CAYXiEFbgXkoeNm4SN0ItL5sa2VoIt2qqEF+QP2GXn8UrOCRIJAICGdMWeRTlVI4vfQKQJBALy7Hsqpc93XafsJB1p8hhOdoNgXJ/HJIw+0IJw68kuDphtwrdRGk+lxZ5jrRvxyLG5o2aMaeM58EAwAs/Ofq+kCQQCXFRRCTQh53ozyir8YIoLySirQzekU75+S4oDMsp4I89mV+VUtkfOYnsTVVtTKO8TCfoaynRLCkemH09TKog35")!
    static let testPublic = Data(base64Encoded: "MIGJAoGBAMYrshOQxpZ0wF43bFqRPoKWlRtKAZDzHrC0mFSsvwBXCNkukXfdCtrRonR9156mrMBTZ/5QO0d33H1LPfrF16Jg7YyM8qa536+OVbs1m3g1DUHvZkUnVAu2rwanR49uiWYZzAnHMUgfe6tc8LKnWBJE6G4+ra0whClCSl7pPqQBAgMBAAE=")!
    static let clientKey: [UInt8] = Array(1...16)

    @Test func theRealKeyOpensABlockAs115Does() throws {
        let block = Data(base64Encoded: "AAoRGB8mLTQ7QklQV15lbHN6gYiPlp2kq7K5wMfO1dzj6vH4/wYNFBsiKTA3PkVMU1phaG92fYSLkpmgp661vMPK0djf5u30+wIJEBceJSwzOkFIT1ZdZGtyeYCHjpWco6qxuL/GzdTb4unw9/4FDBMaISgvNj1ES1JZYGdudXw=")!
        let expected = Data(base64Encoded: "Rax6MoUtx/0gp8sof0qfPk5V4b2xNYWaform19qQ6ieLGHgNqej8mIWzlEmejv839zCf+6f7PUcGZinPW/jFCXDhkVXIVnhQYsHuyq6dOmpLQaVViiDovyrh2c6JXmx8Li750twt2CAmw3FxFxNV8q1vJsitvXb9Qag+yZ/AkM0=")!
        #expect(try M115.rsa(M115.publicKey, .rsaEncryptionRaw, block) == expected)
    }

    @Test func aRequestIsWrappedAs115Expects() throws {
        let publicKey = try #require(M115.publicKey(der: Self.testPublic))
        let privateKey = try #require(SecKeyCreateWithData(Self.testPrivate as CFData, [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary, nil))
        let encoded = try M115.encode(Data(#"{"pickcode":"a1b2c3"}"#.utf8), key: Self.clientKey, publicKey: publicKey)
        let blocks = [UInt8](try #require(Data(base64Encoded: encoded)))
        #expect(blocks.count == 128)
        let opened = try #require(SecKeyCreateDecryptedData(privateKey, .rsaEncryptionPKCS1, Data(blocks) as CFData, nil) as Data?)
        #expect(opened == Data(base64Encoded: "AQIDBAUGBwgJCgsMDQ4PEHT47kIP82ywS9T41lO1vkpe+C3z7w=="))
    }

    @Test func theDriveListsAndAsksForASignInWhenTheCookieIsStale() async throws {
        Pan115Stub.reset()
        let files = try await Pan115Files(session: Pan115Stub.session, account: { "UID=ok; CID=c; SEID=s" }).list("0")
        #expect(files.map(\.name) == ["庆余年", "第1集.mkv"] && files[1].id == "a1b2c3")
        #expect(Pan115Stub.calls.first?.contains("cid=0") == true && Pan115Stub.calls.first?.contains("show_dir=1") == true)
        await #expect(throws: CloudFilesError.signInRequired(L10n.text("115 Cloud"))) {
            try await Pan115Files(session: Pan115Stub.session, account: { "UID=old; CID=c; SEID=s" }).list("0")
        }
        await #expect(throws: CloudFilesError.signInRequired(L10n.text("115 Cloud"))) {
            try await Pan115Files(session: Pan115Stub.session, account: { "" }).list("0")
        }
    }

    @Test func aRateLimitedListingPausesAndAsksOnceMore() async throws {
        Pan115Stub.reset()
        let waits = Waits()
        let files = try await Pan115Files(session: Pan115Stub.session, account: { "UID=busy; CID=c; SEID=s" },
                                          wait: { waits.record($0) }).list("0")
        #expect(files.map(\.name) == ["庆余年", "第1集.mkv"])
        // The pause is recorded, not slept through, so the pace asks for its own wait after it.
        #expect(Pan115Stub.calls.count == 2 && waits.all.first == 3 && waits.all.count == 2)
    }

}

/// The pauses a drive was asked to take, recorded instead of slept through.
final class Waits: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Double] = []
    var all: [Double] { lock.withLock { recorded } }
    func record(_ seconds: Double) { lock.withLock { recorded.append(seconds) } }
}

/// 115's file listing: one folder and one file for the account "UID=ok", a 405 then the listing for "UID=busy",
/// and the expired-login answer for any other.
final class Pan115Stub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var log: [String] = []
    static var calls: [String] { lock.withLock { log } }
    static func reset() { lock.withLock { log = [] } }
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Pan115Stub.self]
        return URLSession(configuration: configuration)
    }()
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "webapi.115.com" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let client else { return }
        Self.lock.withLock { Self.log.append(url.absoluteString) }
        let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
        let answer: [String: Any]
        var status = 200
        if cookie.hasPrefix("UID=limited") || cookie.hasPrefix("UID=busy") && Self.calls.count == 1 {
            // The rate limit: no JSON worth reading, just the status.
            status = 405
            answer = [:]
        } else if cookie.hasPrefix("UID=ok") || cookie.hasPrefix("UID=busy") {
            answer = ["state": true, "count": 2, "offset": 0, "cid": "0", "data": [
                ["cid": "100", "pid": "0", "n": "庆余年", "pc": "fc100", "te": "1714565700"],
                ["fid": "200", "cid": "0", "n": "第1集.mkv", "s": "1234567", "pc": "a1b2c3", "t": "2024-05-01 20:15", "te": "1714565700"],
            ]]
        } else {
            answer = ["state": false, "error": "登录超时，请重新登录。", "errNo": 990001, "errno": 990001]
        }
        client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: answer))
        client.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
