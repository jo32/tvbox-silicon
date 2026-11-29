import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Security

// MARK: Trakt (#2957)
// Signing in to Trakt with a device code (typed on trakt.tv/activate, or reached by scanning a QR code, so Apple TV needs
// no keyboard), and the tokens that come of it. What the player tells Trakt is in TraktScrobble.swift.

public enum Trakt {
    /// The redirect URI of apps that sign in with a device code. The flow never redirects, but the app registered on
    /// trakt.tv and the token refresh both have to name it.
    public static let redirectURI = "urn:ietf:wg:oauth:2.0:oob"
    static let endpoint = URL(string: "https://api.trakt.tv/")!

    /// The Trakt app's ID and secret. A build without them has no Trakt at all: Settings hides the row.
    public struct Credentials: Sendable, Equatable {
        public let clientID: String
        public let clientSecret: String

        public init?(clientID: String?, clientSecret: String?) {
            let id = clientID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let secret = clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // An unexpanded "$(TRAKT_CLIENT_ID)" is no ID either.
            guard !id.isEmpty, !secret.isEmpty, !id.hasPrefix("$("), !secret.hasPrefix("$(") else { return nil }
            self.clientID = id
            self.clientSecret = secret
        }

        /// Info.plist's `YingxiaTraktClientID` and `YingxiaTraktClientSecret`: the TRAKT_CLIENT_ID and
        /// TRAKT_CLIENT_SECRET build settings (project.yml).
        public init?(info: [String: Any]?) {
            self.init(clientID: info?["YingxiaTraktClientID"] as? String, clientSecret: info?["YingxiaTraktClientSecret"] as? String)
        }
    }

    public static let credentials = Credentials(info: Bundle.main.infoDictionary)
    /// Whether this build can sign in to Trakt.
    public static var isAvailable: Bool { credentials != nil }

    /// Debug builds can point at a local server: `-qaTrakt http://127.0.0.1:8791`.
    public static var base: URL {
        #if DEBUG
        if let value = UserDefaults.standard.string(forKey: "qaTrakt"), let url = URL(string: value.hasSuffix("/") ? value : value + "/") {
            return url
        }
        #endif
        return endpoint
    }
}

/// A signed-in Trakt account's tokens, kept in the Keychain on this device only.
public struct TraktTokens: Codable, Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String
    public var expiresAt: Date
    /// The account's name on Trakt, for Settings; nil until Trakt said it.
    public var username: String?

    public init(accessToken: String, refreshToken: String, expiresAt: Date, username: String? = nil) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.username = username
    }

    /// Five minutes early, so a scrobble never goes out with a token that runs out on the way.
    public func isExpiring(at now: Date) -> Bool { expiresAt.timeIntervalSince(now) < 300 }
}

/// What /oauth/device/token and /oauth/token answer.
struct TraktTokenResponse: Decodable {
    let accessToken: String
    let refreshToken: String
    let expiresIn: Double

    /// Timed by the device's own clock, which the expiry check uses too (`created_at` is Trakt's).
    func tokens(now: Date, username: String?) -> TraktTokens {
        TraktTokens(accessToken: accessToken, refreshToken: refreshToken, expiresAt: now.addingTimeInterval(expiresIn), username: username)
    }

    static func decode(_ data: Data) -> TraktTokenResponse? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(TraktTokenResponse.self, from: data)
    }
}

public protocol TraktTokenStore: Sendable {
    func load() -> TraktTokens?
    /// Nil removes them.
    func save(_ tokens: TraktTokens?)
}

/// The Keychain, on this device only: never synced, and never restored from a backup onto another device.
public struct KeychainTraktTokenStore: TraktTokenStore {
    let service: String
    public init(service: String = "com.jo32.yingxia.trakt") { self.service = service }

    public func load() -> TraktTokens? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            if status != errSecItemNotFound { Diagnostics.shared.record(.warning, "trakt", "keychain read failed status=\(status)") }
            return nil
        }
        return try? JSONDecoder().decode(TraktTokens.self, from: data)
    }

    public func save(_ tokens: TraktTokens?) {
        SecItemDelete(base as CFDictionary)
        guard let tokens, let data = try? JSONEncoder().encode(tokens) else { return }
        var item = base
        item[kSecValueData as String] = data
        // After the first unlock, so a video playing on after the screen locks can still check in.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        if status != errSecSuccess { Diagnostics.shared.record(.warning, "trakt", "keychain save failed status=\(status)") }
    }

    private var base: [String: Any] {
        // On the Mac this is the login keychain: the data-protection one needs an entitlement Debug builds lack.
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "tokens",
         kSecAttrSynchronizable as String: false]
    }
}

/// Tokens held in memory, for tests.
public final class MemoryTraktTokenStore: TraktTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: TraktTokens?
    public init(_ tokens: TraktTokens? = nil) { stored = tokens }
    public func load() -> TraktTokens? { lock.withLock { stored } }
    public func save(_ tokens: TraktTokens?) { lock.withLock { stored = tokens } }
}

/// The code Trakt gives for one sign-in: the viewer types `userCode` at `verificationURL`.
public struct TraktDeviceCode: Decodable, Sendable, Equatable {
    public let deviceCode: String
    public let userCode: String
    public let verificationURL: URL
    public let expiresIn: Int
    public let interval: Int

    enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code", userCode = "user_code", verificationURL = "verification_url", expiresIn = "expires_in", interval
    }
}

/// One device-code sign-in, as it stands after each poll of /oauth/device/token.
public struct TraktDeviceFlow: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        /// Not approved yet: poll again after `interval`.
        case waiting
        /// Approved: the tokens are saved.
        case approved
        /// The code ran out before it was approved.
        case expired
        /// The viewer declined on trakt.tv.
        case denied
        /// Trakt doesn't know the code, or it was used already: a new one is needed.
        case invalid
    }

    public let code: TraktDeviceCode
    public let deadline: Date
    /// Seconds between polls: Trakt's, and five more each time it says to slow down (RFC 8628).
    public private(set) var interval: Int
    public private(set) var state = State.waiting

    public init(code: TraktDeviceCode, started: Date) {
        self.code = code
        deadline = started.addingTimeInterval(TimeInterval(max(1, code.expiresIn)))
        interval = max(1, code.interval)
    }

    /// Takes one poll's HTTP status (0 when the request itself failed). 200 approved, 400 not yet, 429 too fast,
    /// 404 unknown code, 409 already used, 410 expired, 418 declined; anything else is a hiccup, asked again next turn.
    public mutating func handle(status: Int, now: Date) {
        guard state == .waiting else { return }
        switch status {
        case 200: state = .approved
        case 429: interval += 5
        case 410: state = .expired
        case 418: state = .denied
        case 404, 409: state = .invalid
        default: break
        }
        if state == .waiting, now >= deadline { state = .expired }
    }
}
