import CryptoKit
import Foundation
import Testing
@testable import TVCore

// The Workers check these signatures (Services/*/src/guard.ts).
@Suite struct ServerPassTests {
    @Test func signatureCoversMethodPathAndTime() throws {
        let key = Curve25519.Signing.PrivateKey()
        var request = URLRequest(url: URL(string: "https://yingxia-accounts.getmegaportal.com/v1/playlists/%E6%98%A0?x=1")!)
        request.httpMethod = "post"
        let now = Date(timeIntervalSince1970: 1_797_777_000)
        let header = try #require(ServerPass.signature(for: request, id: "api1", key: key, now: now))
        let parts = header.split(separator: ".").map(String.init)
        #expect(parts.count == 4 && parts[0] == "yx1" && parts[1] == "api1" && parts[2] == "1797777000")
        var base64 = parts[3].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        let signature = try #require(Data(base64Encoded: base64))
        let message = Data("yx1\nPOST\n/v1/playlists/%E6%98%A0\n1797777000".utf8)
        #expect(key.publicKey.isValidSignature(signature, for: message))
        #expect(!key.publicKey.isValidSignature(signature, for: Data("yx1\nGET\n/v1/playlists/%E6%98%A0\n1797777000".utf8)))
    }

    @Test func onlyOurWorkersAreSigned() {
        #expect(ServerPass.isOurs(URL(string: "https://yingxia-sources.getmegaportal.com/v1/tvbox.json")!))
        #expect(ServerPass.isOurs(URL(string: "https://yingxia-tmdb.getmegaportal.com/v1/match")!))
        #expect(!ServerPass.isOurs(URL(string: "https://example.com/yingxia-tvbox.json")!))
        #expect(!ServerPass.isOurs(URL(string: "https://yingxia-sources.getmegaportal.com.evil.example/x")!))
        #expect(!ServerPass.isOurs(URL(string: "http://yingxia-tmdb.getmegaportal.com/v1/")!))
        var other = URLRequest(url: URL(string: "https://example.com/sub.json")!)
        ServerPass.signIfOurs(&other)
        #expect(other.value(forHTTPHeaderField: "X-Yingxia-Sig") == nil && other.value(forHTTPHeaderField: "X-Yingxia-Client") == nil)
    }

    @Test func aNewBuildAsksForAPassAgain() throws {
        let suite = "ServerPassTests.newBuild"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(9e9, forKey: ServerPass.retryKey) // saved by a build that didn't note which one it was
        defaults.set("token", forKey: ServerPass.tokenKey)
        ServerPass.startOver(build: "101", in: defaults)
        #expect(defaults.double(forKey: ServerPass.retryKey) == 0 && defaults.string(forKey: ServerPass.tokenKey) == "token")
        defaults.set(9e9, forKey: ServerPass.retryKey)
        ServerPass.startOver(build: "101", in: defaults)
        #expect(defaults.double(forKey: ServerPass.retryKey) == 9e9)
        ServerPass.startOver(build: "102", in: defaults)
        #expect(defaults.double(forKey: ServerPass.retryKey) == 0)
    }
}
