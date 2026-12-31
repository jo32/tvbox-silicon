import CryptoKit
import Foundation
#if canImport(DeviceCheck)
import DeviceCheck
#endif

/// Proves to our Workers that a request comes from Yingxia as our team signed it, so renamed forks re-signed with
/// someone else's Apple ID can be told apart from the real app. Two proofs:
/// - App Attest (`X-Yingxia-Pass`, TMDB Worker): Apple certifies a Secure Enclave key for our App ID. Can't be copied.
/// - The build key (`X-Yingxia-Sig`, every Worker): release and device builds carry an Ed25519 key that is in no repo
///   (put in at build time by Scripts/generate-script-vault.sh, id "api1"), and sign each request with it. Builds from
///   GitHub don't have it; it covers what App Attest can't (no Secure Enclave, Macs). Worker side:
///   Services/tmdb-match/src/guard.ts (the same file in every Worker).
///
/// Soft mode for now: requests carry what we have (`X-Yingxia-Pass`: a token, or `none:<why>`, plus
/// `X-Yingxia-Client`) and the Worker only counts them. Nothing waits for the pass and nothing fails without one:
/// `sign` adds what's already saved and, when there is none or it runs out soon, gets a new one in the background.
public enum ServerPass {
    static let passHeader = "X-Yingxia-Pass"
    static let clientHeader = "X-Yingxia-Client"
    static let signatureHeader = "X-Yingxia-Sig"
    nonisolated static let tokenKey = "serverPass.token"
    nonisolated static let expiresKey = "serverPass.expires"
    nonisolated static let keyIDKey = "serverPass.keyID"
    nonisolated static let stateKey = "serverPass.state"
    nonisolated static let retryKey = "serverPass.retryAfter"
    nonisolated static let failuresKey = "serverPass.failures"
    nonisolated static let buildKey = "serverPass.build"

    /// A Mac can answer "unsupported" just after the app was replaced by an update, and support it later: ask again in
    /// an hour there. Elsewhere the answer is the device's and stays.
    #if os(macOS)
    nonisolated static let unsupportedWait: TimeInterval = 3_600
    #else
    nonisolated static let unsupportedWait: TimeInterval = 7 * 86_400
    #endif

    /// The first request of a new build asks again at once: the last build's answer may not hold for this one.
    nonisolated static func startOver(build: String, in defaults: UserDefaults) {
        guard defaults.string(forKey: buildKey) != build else { return }
        defaults.set(build, forKey: buildKey)
        defaults.removeObject(forKey: retryKey)
        defaults.removeObject(forKey: failuresKey)
    }

    /// `request` with the pass headers added.
    public static func signed(_ request: URLRequest) -> URLRequest {
        var request = request
        sign(&request)
        return request
    }

    public static func sign(_ request: inout URLRequest) {
        request.setValue(client, forHTTPHeaderField: clientHeader)
        if let key = signingKey, let signature = signature(for: request, id: key.id, key: key.key) {
            request.setValue(signature, forHTTPHeaderField: signatureHeader)
        }
        let defaults = UserDefaults.standard
        let now = Date().timeIntervalSince1970
        if let token = defaults.string(forKey: tokenKey), defaults.double(forKey: expiresKey) > now {
            request.setValue(token, forHTTPHeaderField: passHeader)
            // A day before it runs out, renew it with the same key.
            if defaults.double(forKey: expiresKey) - now < 86_400 { renew() }
        } else {
            request.setValue("none:" + (defaults.string(forKey: stateKey) ?? "pending"), forHTTPHeaderField: passHeader)
            renew()
        }
    }

    /// Signs requests to our Workers only (yingxia-*.getmegaportal.com): for generic paths that also reach other sites,
    /// such as subscriptions and their scripts (HTTPClient) and music lookups.
    public static func signIfOurs(_ request: inout URLRequest) {
        guard let url = request.url, isOurs(url) else { return }
        sign(&request)
    }

    public static func signedIfOurs(_ request: URLRequest) -> URLRequest {
        var request = request
        signIfOurs(&request)
        return request
    }

    static func isOurs(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host()?.lowercased() else { return false }
        return host.hasPrefix("yingxia-") && host.hasSuffix(".getmegaportal.com")
    }

    /// The build key, unsealed once. None in builds without the injected vault (contributors, CI, simulators).
    static let signingKey: (id: String, key: Curve25519.Signing.PrivateKey)? = BundledScriptVault.apiSigningKey()

    /// `yx1.<key id>.<unix seconds>.<base64url Ed25519 signature>` over "yx1\n<METHOD>\n<path>\n<seconds>" (the path
    /// percent-encoded as sent, no query, no body: so uploads and streams need nothing more).
    static func signature(for request: URLRequest, id: String, key: Curve25519.Signing.PrivateKey, now: Date = Date()) -> String? {
        guard let url = request.url else { return nil }
        let path = url.path(percentEncoded: true)
        let seconds = Int(now.timeIntervalSince1970)
        let message = "yx1\n\((request.httpMethod ?? "GET").uppercased())\n\(path.isEmpty ? "/" : path)\n\(seconds)"
        guard let signature = try? key.signature(for: Data(message.utf8)) else { return nil }
        let encoded = signature.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return "yx1.\(id).\(seconds).\(encoded)"
    }

    /// "bundle|name|version (build)|platform", the name percent-encoded: the Worker counts which builds call it.
    static let client: String = {
        let info = Bundle.main.infoDictionary ?? [:]
        let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? ""
        let version = "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
        #if os(tvOS)
        let platform = "tvos"
        #elseif os(macOS)
        let platform = "macos"
        #else
        let platform = "ios"
        #endif
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return [Bundle.main.bundleIdentifier ?? "", encoded, version, platform].joined(separator: "|")
    }()

    static func renew() {
        Task.detached(priority: .utility) { await Renewal.shared.run() }
    }

    /// What the Worker answers for a proof.
    struct Issued: Decodable { let token: String; let expires: Double }
    struct Challenge: Decodable { let challenge: String; let attest: Bool }
    struct Refusal: Decodable { let error: String }
}

/// Gets a pass, one attempt at a time; failures wait longer each time (1 h, 2 h, … up to a day).
actor Renewal {
    static let shared = Renewal()
    private var running = false

    func run() async {
        let defaults = UserDefaults.standard
        let now = Date().timeIntervalSince1970
        if let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String { ServerPass.startOver(build: build, in: defaults) }
        guard !running, defaults.double(forKey: ServerPass.retryKey) <= now else { return }
        running = true
        defer { running = false }
        let outcome = await attempt()
        switch outcome {
        case .issued(let issued):
            defaults.set(issued.token, forKey: ServerPass.tokenKey)
            defaults.set(issued.expires, forKey: ServerPass.expiresKey)
            defaults.removeObject(forKey: ServerPass.stateKey)
            defaults.removeObject(forKey: ServerPass.failuresKey)
            defaults.set(0, forKey: ServerPass.retryKey)
        case .later(let state, let seconds):
            defaults.set(state, forKey: ServerPass.stateKey)
            defaults.set(now + seconds, forKey: ServerPass.retryKey)
        case .failed(let state):
            let failures = defaults.integer(forKey: ServerPass.failuresKey) + 1
            defaults.set(failures, forKey: ServerPass.failuresKey)
            defaults.set("failed:" + state, forKey: ServerPass.stateKey)
            defaults.set(now + min(86_400, 3_600 * pow(2, Double(min(failures - 1, 5)))), forKey: ServerPass.retryKey)
        }
    }

    enum Outcome { case issued(ServerPass.Issued), later(String, TimeInterval), failed(String) }

    private func attempt() async -> Outcome {
        #if canImport(DeviceCheck) && !targetEnvironment(simulator)
        let service = DCAppAttestService.shared
        guard service.isSupported else { return .later("unsupported", ServerPass.unsupportedWait) }
        let base = TMDBMatch.base
        let challenge: ServerPass.Challenge
        do {
            let (data, response) = try await BoundedHTTPData.load(URLRequest(url: base.appending(path: "attest/challenge"), timeoutInterval: 20), session: URLSession.shared, maximumBytes: 1_000_000)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return .failed("http") }
            challenge = try JSONDecoder().decode(ServerPass.Challenge.self, from: data)
        } catch { return .failed("network") }
        guard challenge.attest else { return .later("deferred", 86_400) }
        let hash = Data(SHA256.hash(data: Data(challenge.challenge.utf8)))
        let defaults = UserDefaults.standard

        // A key Apple already certified: prove it again with an assertion (attestations are rate-limited).
        if let keyID = defaults.string(forKey: ServerPass.keyIDKey) {
            do {
                let assertion = try await service.generateAssertion(keyID, clientDataHash: hash)
                switch await send("attest/assert", ["keyId": keyID, "assertion": assertion.base64EncodedString(), "challenge": challenge.challenge]) {
                case .issued(let issued): return .issued(issued)
                case .refused("unknown-key"): defaults.removeObject(forKey: ServerPass.keyIDKey)
                case .refused(let code): return .failed(code)
                case .unreachable: return .failed("network")
                }
            } catch let error as DCError where error.code == .invalidKey {
                defaults.removeObject(forKey: ServerPass.keyIDKey)
            } catch {
                return .failed("assert")
            }
            return .later("rekey", 0)
        }

        // A new key, certified by Apple for this app.
        do {
            let keyID = try await service.generateKey()
            let attestation = try await service.attestKey(keyID, clientDataHash: hash)
            switch await send("attest", ["keyId": keyID, "attestation": attestation.base64EncodedString(), "challenge": challenge.challenge]) {
            case .issued(let issued):
                defaults.set(keyID, forKey: ServerPass.keyIDKey)
                return .issued(issued)
            case .refused(let code): return .failed(code)
            case .unreachable: return .failed("network")
            }
        } catch let error as DCError {
            return .failed("dc\(error.code.rawValue)")
        } catch {
            return .failed("attest")
        }
        #else
        return .later("unsupported", ServerPass.unsupportedWait)
        #endif
    }

    enum Reply { case issued(ServerPass.Issued), refused(String), unreachable }

    private func send(_ path: String, _ body: [String: String]) async -> Reply {
        var request = URLRequest(url: TMDBMatch.base.appending(path: path), timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try? JSONEncoder().encode(body)
        guard let (data, response) = try? await BoundedHTTPData.load(request, session: URLSession.shared, maximumBytes: 1_000_000) else { return .unreachable }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 200, let issued = try? JSONDecoder().decode(ServerPass.Issued.self, from: data) { return .issued(issued) }
        let code = (try? JSONDecoder().decode(ServerPass.Refusal.self, from: data))?.error ?? "http\(status)"
        return .refused(String(code.prefix(24)))
    }
}
