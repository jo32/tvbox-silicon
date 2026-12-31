#if !os(tvOS)
import Foundation
import Security
import Testing
@testable import TVCore

/// An RSA key that signs ID tokens the way the auth server would, with its JWK.
private struct TestKey: @unchecked Sendable {
    let privateKey: SecKey
    let jwk: JSONValue

    init() {
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2048]
        privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, nil)!
        let der = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(privateKey)!, nil)! as Data
        // PKCS#1 RSAPublicKey: SEQUENCE { INTEGER n, INTEGER e }.
        var bytes = Array(der)[...]
        func read() -> [UInt8] {
            bytes.removeFirst()
            var length = Int(bytes.removeFirst())
            if length >= 0x80 {
                let count = length & 0x7f
                length = bytes.prefix(count).reduce(0) { $0 << 8 | Int($1) }
                bytes.removeFirst(count)
            }
            defer { bytes.removeFirst(length) }
            return Array(bytes.prefix(length))
        }
        bytes = read()[...]
        let n = read(), e = read()
        jwk = ["kty": "RSA", "kid": "k1", "alg": "RS256", "use": "sig",
               "n": .string(ChatGPTSignIn.base64URL(Data(n.drop { $0 == 0 }))), "e": .string(ChatGPTSignIn.base64URL(Data(e)))]
    }

    func sign(_ claims: JSONValue) -> String {
        let input = ChatGPTSignIn.base64URL(Data(#"{"alg":"RS256","kid":"k1","typ":"JWT"}"#.utf8)) + "." + ChatGPTSignIn.base64URL(Data(claims.jsonText.utf8))
        let signature = SecKeyCreateSignature(privateKey, .rsaSignatureMessagePKCS1v15SHA256, Data(input.utf8) as CFData, nil)! as Data
        return input + "." + ChatGPTSignIn.base64URL(signature)
    }
}

private let key = TestKey()

/// What the fake auth server saw and will answer.
private struct FakeAuth: Sendable {
    var challenge = ""
    var nonce = ""
    var refreshes = 0
    var refreshToken = "refresh-1"
    var revoked: [String: String] = [:]
    var refreshError: String?
    var exchange: [String: String] = [:]
    /// Codes refused with invalid_grant before one is accepted.
    var refuseCodes = 0
}

private func formFields(_ data: Data) -> [String: String] {
    var fields: [String: String] = [:]
    for pair in String(decoding: data, as: UTF8.self).split(separator: "&") {
        let parts = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? "" }
        if parts.count == 2 { fields[parts[0]] = parts[1] }
    }
    return fields
}

/// Registers an auth server on `host` that issues `oaiapp_test`, signs ID tokens with `key`, and rotates refresh tokens.
private func fakeAuthServer(_ host: String, _ auth: AgentLocked<FakeAuth>, grant: String = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct") {
    let issuer = "https://\(host)"
    AgentStubProtocol.register(host) { request, body in
        switch request.url?.path ?? "" {
        case "/.well-known/openid-configuration":
            return .init(text: (["issuer": .string(issuer), "authorization_endpoint": .string(issuer + "/api/accounts/authorize"),
                                 "token_endpoint": .string(issuer + "/api/accounts/oauth/token"),
                                 "revocation_endpoint": .string(issuer + "/api/accounts/oauth/revoke"),
                                 "jwks_uri": .string(issuer + "/.well-known/jwks.json")] as JSONValue).jsonText)
        case "/.well-known/jwks.json":
            return .init(text: (["keys": [key.jwk]] as JSONValue).jsonText)
        case "/api/accounts/oauth/token":
            let fields = formFields(body)
            return auth.update { state -> AgentStubProtocol.Answer in
                if fields["grant_type"] == "authorization_code" {
                    state.exchange = fields
                    if state.refuseCodes > 0 {
                        state.refuseCodes -= 1
                        return .init(status: 400, text: #"{"error":"invalid_grant"}"#)
                    }
                    guard fields["code"] == "code-1", fields["client_id"] == "oaiapp_test",
                          ChatGPTSignIn.challenge(fields["code_verifier"] ?? "") == state.challenge else {
                        return .init(status: 400, text: #"{"error":"invalid_grant"}"#)
                    }
                    let idToken = key.sign(["iss": .string(issuer), "aud": "oaiapp_test", "sub": "user-1", "email": "viewer@example.com",
                                            "nonce": .string(state.nonce), "exp": .number(Date().timeIntervalSince1970 + 3600),
                                            "iat": .number(Date().timeIntervalSince1970)])
                    return .init(text: (["access_token": "access-1", "refresh_token": "refresh-1", "id_token": .string(idToken),
                                         "token_type": "Bearer", "expires_in": 3600, "scope": .string(grant)] as JSONValue).jsonText)
                }
                if let error = state.refreshError { return .init(status: 400, text: #"{"error":"\#(error)"}"#) }
                guard fields["client_id"] == "oaiapp_test", fields["refresh_token"] == state.refreshToken, fields["scope"] == nil else {
                    return .init(status: 400, text: #"{"error":"refresh_token_reused"}"#)
                }
                state.refreshes += 1
                state.refreshToken = "refresh-\(state.refreshes + 1)"
                return .init(text: (["access_token": .string("access-\(state.refreshes + 1)"), "refresh_token": .string(state.refreshToken),
                                     "expires_in": 3600, "scope": .string(grant)] as JSONValue).jsonText)
            }
        case "/api/accounts/oauth/revoke":
            auth.update { $0.revoked = formFields(body) }
            return .init(text: "")
        default:
            return .init(status: 404, text: "")
        }
    }
}

/// Hands a redirect back to the test instead of following it.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

/// Plays the browser: checks the authorize address, then follows the redirect to the app's listener. When the listener
/// sends the page on to another authorization (the retry after a refused code), the same browser goes there too, unless
/// `follows` is off (the viewer closed the page). `visited` collects the authorize addresses the browser opened.
private func browser(_ auth: AgentLocked<FakeAuth>, visited: AgentLocked<[URL]>? = nil, follows: Bool = true,
                     query: @escaping @Sendable (URLComponents) -> [URLQueryItem]) -> @MainActor (URL) -> Void {
    { url in Task.detached { await visit(url, auth, visited: visited, follows: follows, query: query) } }
}

private func visit(_ url: URL, _ auth: AgentLocked<FakeAuth>, visited: AgentLocked<[URL]>?, follows: Bool,
                   query: @escaping @Sendable (URLComponents) -> [URLQueryItem]) async {
    visited?.update { $0.append(url) }
    let components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
    let fields = Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { _, last in last }
    auth.update { $0.challenge = fields["code_challenge"] ?? ""; $0.nonce = fields["nonce"] ?? "" }
    let plain = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
    var redirect = URLComponents(string: fields["redirect_uri"] ?? "")!
    // Someone else's answer first: ignored, and the sign-in keeps waiting.
    redirect.queryItems = [URLQueryItem(name: "code", value: "stolen"), URLQueryItem(name: "state", value: "wrong")]
    _ = try? await plain.data(from: redirect.url!)
    redirect.queryItems = query(components)
    guard let (_, response) = try? await plain.data(from: redirect.url!), let http = response as? HTTPURLResponse,
          http.statusCode == 302, follows, let next = http.value(forHTTPHeaderField: "Location").flatMap(URL.init(string:)) else { return }
    await visit(next, auth, visited: visited, follows: follows, query: query)
}

private func callbackQuery(_ components: URLComponents) -> [URLQueryItem] {
    let state = components.queryItems?.first { $0.name == "state" }?.value
    return [URLQueryItem(name: "code", value: "code-1"), URLQueryItem(name: "state", value: state), URLQueryItem(name: "client_id", value: "oaiapp_test")]
}

@MainActor @Suite struct ChatGPTSignInTests {
    private func make(_ host: String, ports: [UInt16], clock: AgentLocked<Date> = AgentLocked(Date())) -> ChatGPTSignIn {
        let defaults = UserDefaults(suiteName: "agent-signin-tests-\(UUID().uuidString)")!
        return ChatGPTSignIn(endpoints: .init(issuer: URL(string: "https://\(host)")!, resource: "https://api.openai.com/v1", callbackPorts: ports),
                             secrets: MemoryAgentSecrets(), defaults: defaults, session: AgentStubProtocol.session(), now: { clock.get() })
    }

    @Test func pkceMatchesTheRFCExample() {
        // base64url(SHA-256), as Python's hashlib and base64.urlsafe_b64encode give it.
        #expect(ChatGPTSignIn.challenge("dBjftJeZ4CVP-mB92K1uhbHkxGN6OJp-RZ9BJ8yeLnc") == "EEGKcogT8V9Ln5NBi6FkkMQ6zj3lyTv-vbHv0aJhSW0")
        let token = ChatGPTSignIn.randomToken()
        #expect(token.count == 43 && !token.contains("=") && !token.contains("+") && !token.contains("/"))
        #expect(token != ChatGPTSignIn.randomToken())
    }

    @Test func signInRefreshAndSignOut() async throws {
        let host = "auth-flow.agent.test"
        let auth = AgentLocked(FakeAuth())
        fakeAuthServer(host, auth)
        let clock = AgentLocked(Date())
        let signIn = make(host, ports: [18455, 18456, 18457], clock: clock)
        #expect(signIn.status == .signedOut)
        let hostID = signIn.hostID
        #expect(hostID.hasPrefix("urn:uuid:") && signIn.hostID == hostID)
        try await signIn.signIn(open: browser(auth, query: callbackQuery))
        #expect(signIn.status == .signedIn(email: "viewer@example.com"))
        #expect(signIn.clientID == "oaiapp_test")
        #expect(!signIn.isSigningIn)
        let exchange = auth.get().exchange
        #expect(exchange["redirect_uri"]?.hasPrefix("http://127.0.0.1:1845") == true && exchange["resource"] == "https://api.openai.com/v1")
        #expect(try await signIn.accessToken() == "access-1")

        // Near expiry, two callers share one refresh (the refresh token rotates).
        clock.set(Date().addingTimeInterval(3590))
        async let first = signIn.accessToken()
        async let second = signIn.accessToken()
        let tokens = try await [first, second]
        #expect(tokens == ["access-2", "access-2"])
        #expect(auth.get().refreshes == 1)

        #expect(await signIn.signOut())
        #expect(signIn.status == .signedOut)
        #expect(auth.get().revoked == ["token": "refresh-2", "token_type_hint": "refresh_token", "client_id": "oaiapp_test"])
        #expect(signIn.clientID == "oaiapp_test")
        await #expect(throws: AgentFailure.self) { try await signIn.accessToken() }
    }

    @Test func endedRefreshSignsOut() async throws {
        let host = "auth-ended.agent.test"
        let auth = AgentLocked(FakeAuth())
        fakeAuthServer(host, auth)
        let clock = AgentLocked(Date())
        let signIn = make(host, ports: [18465, 18466], clock: clock)
        try await signIn.signIn(open: browser(auth, query: callbackQuery))
        auth.update { $0.refreshError = "refresh_token_expired" }
        clock.set(Date().addingTimeInterval(4000))
        do {
            _ = try await signIn.accessToken()
            Issue.record("refresh passed")
        } catch let failure as AgentFailure {
            #expect(failure.kind == .notSignedIn && failure.code == "refresh_token_expired")
        }
        #expect(signIn.status == .signedOut)
    }

    @Test(.timeLimit(.minutes(1))) func cancelStopsTheWait() async throws {
        let host = "auth-cancel.agent.test"
        let auth = AgentLocked(FakeAuth())
        fakeAuthServer(host, auth)
        let signIn = make(host, ports: [18495, 18496])
        let task = Task { try await signIn.signIn { _ in } }
        for _ in 0..<3000 where !signIn.isSigningIn { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(200))
        // Most often it waits for the browser by now; on a busy Mac it may still be starting, and the cancel holds then
        // too (before, it was lost and the test hung for good).
        signIn.cancelSignIn()
        do { try await task.value; Issue.record("cancel passed") }
        catch let failure as AgentFailure { #expect(failure.kind == .cancelled) }
        #expect(!signIn.isSigningIn)
    }

}
#endif
