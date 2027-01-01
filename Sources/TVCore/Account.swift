import CryptoKit
import Foundation
import Security

/// A Yingxia account, kept by the accounts server (the private yingxia-accounts repo): who signed in (with Apple or Telegram), the
/// feedback that counts for them (what their signed-in installs sent, and how much of it the developer adopted), and
/// Pro, which comes from redeem codes. The app keeps the session token in the keychain and the last copy of the
/// account in its preferences, so Settings shows it at once and Pro holds offline.
public struct Account: Codable, Sendable, Equatable {
    public struct Identity: Codable, Sendable, Equatable, Identifiable {
        /// `apple` or `telegram`.
        public var provider: String
        /// An email address, @username or name.
        public var label: String
        public var created: Double
        /// Telegram's numeric user ID (nil for Apple, whose ID stays on the server).
        public var subject: String?
        public var id: String { provider }
    }

    public struct Pro: Codable, Sendable, Equatable {
        public var active: Bool
        /// Unix seconds; nil when never Pro.
        public var until: Double?
        public var lifetime: Bool
    }

    /// What the server signed: the person and when Pro ends. `ProEntitlement.until` checks it.
    public struct Entitlement: Codable, Sendable, Equatable {
        public var payload: String
        public var signature: String
    }

    public struct Feedback: Codable, Sendable, Equatable {
        public struct Issue: Codable, Sendable, Equatable, Identifiable {
            public var number: Int
            public var title: String
            /// open, fixed (a reported bug), adopted (a suggested idea), closed, declined or duplicate.
            public var status: String
            public var sent: Double
            /// "pro" or "core": has that label (a Pro or Core member's, taken first). Nil for neither, and from a server from before.
            public var tier: String?
            public var id: Int { number }
        }
        public var sent: Int
        /// Reported bugs the developer fixed. Optional: accounts saved before the app read it have none.
        public var fixed: Int?
        /// Suggested ideas the developer adopted; fixed bugs are counted in `fixed`.
        public var adopted: Int
        public var declined: Int
        /// Both kinds of feedback that were used, as the points page's Feedback Adopted counts them.
        public var used: Int { (fixed ?? 0) + adopted }
        public var points: Int
        /// Pro days each adopted message gives; 0 when adopting gives none.
        public var rewardDays: Int
        public var issues: [Issue]
        /// The account's messages that aren't among `numbers`, newest first: what its other devices sent (#9435).
        public func issues(besides numbers: [Int]) -> [Issue] {
            let known = Set(numbers)
            return issues.filter { !known.contains($0.number) }.sorted { $0.sent > $1.sent }
        }

        /// The account's messages with this device's own added back, newest first (#11731): the
        /// server's list stops short of everything sent, so the account page showed about twenty
        /// of twenty-eight while Send Feedback, which lists this device's own, showed them all.
        /// One the server didn't list keeps no status but "sent": how it is doing is asked when
        /// its row opens, as Send Feedback asks.
        public func issues(merging sent: [Feedback.Sent]) -> [Issue] {
            let known = Set(issues.map(\.number))
            let local = sent.filter { !known.contains($0.number) }.map {
                Issue(number: $0.number, title: $0.title, status: "sent",
                      sent: $0.date.timeIntervalSince1970, tier: $0.tier)
            }
            return (issues + local).sorted { $0.sent > $1.sent }
        }
    }

    /// Points (yingxia-accounts src/points.ts): what the person's help is worth, with the rules so the app can explain
    /// them. They reward feedback and code that get used far more than volume.
    public struct Points: Codable, Sendable, Equatable {
        public struct Rules: Codable, Sendable, Equatable {
            public var daily: Int
            public var sent: Int
            public var sentPerDay: Int
            /// A reported bug the developer fixed (the `fixed` label).
            public var fixed: Int
            /// A suggested idea the developer adopted (the `adopted` label).
            public var adopted: Int
            /// A merged pull request.
            public var pullRequest: Int
            /// An easy (small) merged pull request instead, merged from 2026-12-06 on. The app never says where "easy"
            /// ends (the server's line count), so nobody aims just past it. A server from before sends none: standard.
            public var pullRequestSmall: Int
            /// Someone opened the page of the person's year; once for each year.
            public var recapOpened: Int
            /// The server's own (yingxia-accounts wrangler.jsonc), for explaining points before an account or a server
            /// has sent any.
            public static let standard = Rules(daily: 1, sent: 1, sentPerDay: 3, fixed: 50, adopted: 100, pullRequest: 500,
                                               pullRequestSmall: 100)

            public init(daily: Int, sent: Int, sentPerDay: Int, fixed: Int, adopted: Int, pullRequest: Int,
                        pullRequestSmall: Int, recapOpened: Int = 10) {
                self.daily = daily; self.sent = sent; self.sentPerDay = sentPerDay
                self.fixed = fixed; self.adopted = adopted; self.pullRequest = pullRequest
                self.pullRequestSmall = pullRequestSmall; self.recapOpened = recapOpened
            }

            /// A server from before fixed bugs had their own rule paid them as adopted.
            public init(from decoder: any Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                daily = try values.decode(Int.self, forKey: .daily)
                sent = try values.decode(Int.self, forKey: .sent)
                sentPerDay = try values.decode(Int.self, forKey: .sentPerDay)
                adopted = try values.decode(Int.self, forKey: .adopted)
                fixed = try values.decodeIfPresent(Int.self, forKey: .fixed) ?? adopted
                pullRequest = try values.decode(Int.self, forKey: .pullRequest)
                pullRequestSmall = try values.decodeIfPresent(Int.self, forKey: .pullRequestSmall) ?? Self.standard.pullRequestSmall
                recapOpened = try values.decodeIfPresent(Int.self, forKey: .recapOpened) ?? Self.standard.recapOpened
            }
        }
        public var total: Int
        /// Days the app was open while signed in.
        public var days: Int
        /// Feedback messages that earned their point: at most `sentPerDay` a day, never duplicates or declined ones.
        public var sent: Int
        /// Reported bugs the developer fixed; a server from before this rule counts them in `adopted`.
        public var fixed: Int
        /// Suggested ideas the developer adopted.
        public var adopted: Int
        /// Merged pull requests earning `rules.pullRequest` each; small ones are in `pullRequestsSmall`.
        public var pullRequests: Int
        /// Small merged pull requests, `rules.pullRequestSmall` each; 0 from a server from before.
        public var pullRequestsSmall: Int
        /// Added (or taken away) by the developer.
        public var adjusted: Int
        /// For pages of the person's years that someone opened.
        public var recaps: Int
        public var rules: Rules

        private enum CodingKeys: String, CodingKey {
            case total, days, sent, fixed, adopted, pullRequests, pullRequestsSmall, adjusted, recaps, rules
        }

        public func encode(to encoder: any Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(total, forKey: .total)
            try values.encode(days, forKey: .days)
            try values.encode(sent, forKey: .sent)
            try values.encode(fixed, forKey: .fixed)
            try values.encode(adopted, forKey: .adopted)
            try values.encode(pullRequests, forKey: .pullRequests)
            try values.encode(pullRequestsSmall, forKey: .pullRequestsSmall)
            try values.encode(adjusted + recaps, forKey: .adjusted)  // As the server sends it: the account is kept and read again.
            try values.encode(recaps, forKey: .recaps)
            try values.encode(rules, forKey: .rules)
        }

        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            total = try values.decode(Int.self, forKey: .total)
            days = try values.decode(Int.self, forKey: .days)
            sent = try values.decode(Int.self, forKey: .sent)
            fixed = try values.decodeIfPresent(Int.self, forKey: .fixed) ?? 0
            adopted = try values.decode(Int.self, forKey: .adopted)
            pullRequests = try values.decode(Int.self, forKey: .pullRequests)
            pullRequestsSmall = try values.decodeIfPresent(Int.self, forKey: .pullRequestsSmall) ?? 0
            recaps = try values.decodeIfPresent(Int.self, forKey: .recaps) ?? 0
            // The server counts them in `adjusted` too, for the apps from before.
            adjusted = try values.decode(Int.self, forKey: .adjusted) - recaps
            rules = try values.decode(Rules.self, forKey: .rules)
        }

        /// What fixed bugs and adopted ideas brought together.
        public var feedbackEarned: Int { fixed * rules.fixed + adopted * rules.adopted }
        /// Every merged pull request that counts, small or not.
        public var merged: Int { pullRequests + pullRequestsSmall }
        /// What merged pull requests brought together.
        public var pullRequestsEarned: Int { pullRequests * rules.pullRequest + pullRequestsSmall * rules.pullRequestSmall }
    }

    /// A merged pull request that counts for the person.
    public struct PullRequest: Codable, Sendable, Equatable, Identifiable {
        public var number: Int
        public var title: String
        public var merged: Double
        /// Small (few lines changed), so it earns `points` = the small rule; nil from a server from before.
        public var small: Bool?
        /// What it earned; nil from a server from before.
        public var points: Int?
        public var id: Int { number }
    }

    public var id: String
    public var name: String
    public var identities: [Identity]
    public var pro: Pro
    /// Core: Pro's feedback perks (more messages a day, taken first) given by the developer, without Pro. Nil from a
    /// server from before.
    public var core: Pro?
    public var entitlement: Entitlement?
    public var feedback: Feedback
    public var points: Points?
    public var pullRequests: [PullRequest]?
    /// The SKU IDs of the Pro bought (yingxia-accounts src/skus.ts), e.g. `ifdian-pro-2`.
    public var skus: [String]?
    public var telegramBot: String?
    /// Paid for Pro, and whether Settings › Supporters lists them; nil from a server from before the list.
    public var supporter: SupporterStatus?

    public struct SupporterStatus: Codable, Sendable, Equatable {
        public var paid: Bool
        public var shown: Bool
    }

    /// Whether Settings › Points Leaderboard ranks them (yingxia-accounts src/leaderboard.ts); nil from a server from
    /// before the leaderboards.
    public var leaderboard: LeaderboardStatus?

    public struct LeaderboardStatus: Codable, Sendable, Equatable {
        public var shown: Bool
    }

    /// How others see the person in a title's audience (yingxia-accounts src/social.ts); nil from a server from before.
    public var social: Social?
    /// Whether the server lets the person choose their name (`AccountService.setName`); nil from a server from before.
    public var renames: Bool?

    public struct Social: Codable, Sendable, Equatable {
        /// Their public profile's ID (`Audience.profile`, `Audience.shareURL(person:)`); it never reveals the account. Nil
        /// from a server from before.
        public var id: String?
        /// The picture others see: the uploaded one, else Telegram's public one (through the server); nil for neither.
        public var avatar: URL?
        /// Whether what they watch (titles matched on TMDB) shows in those titles' audiences.
        public var sharing: Bool
        /// Whether their profile lists what they watched (nil from a server from before: shown).
        public var history: Bool?
        public var showsHistory: Bool { history ?? true }
        /// Whether their profile lists their songs and books: off until they turn it on. Nil from a server from before.
        public var shelf: Bool?
    }

    public func has(_ provider: String) -> Bool { identities.contains { $0.provider == provider } }

    /// Whether revoking Sign in with Apple in the system's Settings signs this account out here (#10080):
    /// only when Apple is its one way in. With Telegram beside it the account stays signed in that way, and
    /// taking the Apple identity off the account is the server's to do.
    public var appleRevocationSignsOut: Bool { identities.map(\.provider) == ["apple"] }

    /// Telegram's public profile picture, when its identity has a public username.
    public var telegramAvatar: URL? {
        guard let label = identities.first(where: { $0.provider == "telegram" })?.label,
              label.range(of: #"^@[A-Za-z0-9_]{1,32}$"#, options: .regularExpression) != nil
        else { return nil }
        return URL(string: "https://t.me/i/userpic/320/\(label.dropFirst()).jpg")
    }
    /// The name, or how they signed in.
    public var displayName: String { name.isEmpty ? identities.first?.label ?? "" : name }
}

/// Yingxia Pro on TestFlight, joined in the app (yingxia-accounts src/tfapp.ts, the rules of the bot's /pro): the
/// account's invited address, a code waiting to be entered, and the rules.
public struct ProTestFlight: Codable, Sendable, Equatable {
    public struct Invite: Codable, Sendable, Equatable {
        public var email: String
        /// Unix seconds.
        public var invited: Double
        /// From when another address can take its place.
        public var changeFrom: Double
    }
    public struct Pending: Codable, Sendable, Equatable {
        public var email: String
        public var expires: Double
    }
    public var pro: Bool
    public var invite: Invite?
    public var pending: Pending?
    public var changeDays: Int
    /// The mail domains invitations go to (icloud.com, gmail.com, ...).
    public var domains: [String]

    /// No address yet, or the current one may be changed now.
    public var canChange: Bool { invite.map { Date().timeIntervalSince1970 >= $0.changeFrom } ?? true }
}

/// The accounts server's routes.
public enum AccountService {
    public static let address = URL(string: "https://yingxia-accounts.getmegaportal.com")!

    /// Debug builds take another server with `-qaAccounts <url>`, or the one built in with `ACCOUNTS_SERVER=<url>`.
    static var base: URL {
        #if DEBUG
        if let text = UserDefaults.standard.string(forKey: "qaAccounts"), let url = URL(string: text) { return url }
        if let text = Bundle.main.object(forInfoDictionaryKey: "YingxiaAccountsServer") as? String, !text.isEmpty,
           let url = URL(string: text) { return url }
        #endif
        return address
    }

    public enum Failure: LocalizedError, Equatable {
        case signedOut, rejected, identityTaken, expired, tooMany, unavailable, failed
        /// A code that didn't redeem, with the server's reason.
        case code(String)
        /// An ifdian order that didn't come over, with the server's reason.
        case order(String)
        /// Yingxia Pro on TestFlight refused, with the server's reason; `left`: tries after a wrong code; `changeFrom`:
        /// when the address can change.
        case testFlight(String, left: Int? = nil, changeFrom: Double? = nil)
        /// A recommendation's note refused, with the server's reason (`note_too_long`, `note_link`).
        case note(String)
        /// A name refused, with the server's reason (`bad_name`, `name_too_long`, `name_refused`).
        case name(String)

        public var errorDescription: String? {
            switch self {
            case .signedOut: L10n.text("You've been signed out. Sign in again.")
            case .rejected: L10n.text("Couldn't sign in. Please try again.")
            case .identityTaken: L10n.text("This sign-in already belongs to another Yingxia account.")
            case .expired: L10n.text("This sign-in link has expired. Start again.")
            case .tooMany: L10n.text("Too many tries. Wait a minute and try again.")
            case .unavailable: L10n.text("Accounts aren't available right now. Please try again later.")
            case .failed: L10n.text("Couldn't reach the server. Please try again.")
            case .code(let reason):
                switch reason {
                case "not_found", "invalid": L10n.text("There's no such code. Check it and try again.")
                case "revoked": L10n.text("This code has been withdrawn.")
                case "expired": L10n.text("This code has expired.")
                case "used_up": L10n.text("This code has already been used.")
                case "already_redeemed": L10n.text("You've already redeemed this code.")
                default: L10n.text("Couldn't redeem this code.")
                }
            case .order(let reason):
                switch reason {
                case "order", "not_found": L10n.text("There's no ifdian order with this number. Check the 订单号 in ifdian › My orders.")
                case "unpaid": L10n.text("This ifdian order isn't paid yet.")
                case "other_item": L10n.text("This ifdian order isn't for Yingxia Pro.")
                case "telegram": L10n.text("This order was claimed in the Telegram bot. Add that Telegram account to this one below, and it comes over.")
                case "taken": L10n.text("This order already belongs to another Yingxia account.")
                case "unreachable": L10n.text("ifdian can't be reached right now. Try again in a few minutes.")
                default: L10n.text("Couldn't add this order.")
                }
            case .testFlight(let reason, let left, let changeFrom):
                switch reason {
                case "invalid": L10n.text("That isn't an email address.")
                case "domain": L10n.text("Invitations can't go to this mail service. Use one of the addresses listed below.")
                case "not_pro": L10n.text("Yingxia Pro on TestFlight is for Pro members.")
                case "current": L10n.text("This is already your Yingxia Pro address.")
                case "too_soon":
                    L10n.text("Your address can be changed from %@.",
                              Date(timeIntervalSince1970: changeFrom ?? 0).formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: L10n.locale)))
                case "taken": L10n.text("This address is already used by another Pro account.")
                case "wait": L10n.text("A code was just sent. Wait a minute before asking for another.")
                case "too_many": L10n.text("Too many codes today. Try again tomorrow.")
                case "unavailable": L10n.text("Codes can't be sent right now. Try again later.")
                case "failed": L10n.text("The email couldn't be sent. Check the address, or try again later.")
                case "none": L10n.text("This code is no longer valid. Ask for a new one.")
                case "wrong":
                    if let left, left > 0 { L10n.text("That code isn't right. Tries left: %lld.", left) }
                    else if left == 0 { L10n.text("That code isn't right. Ask for a new one.") }
                    else { L10n.text("Enter the 6-digit code from the email.") }
                case "tries": L10n.text("Too many tries. Wait a minute and try again.")
                case "not_sent": L10n.text("The invitation couldn't be sent right now. Try the same code again in a little while.")
                default: L10n.text("Couldn't reach the server. Please try again.")
                }
            case .note(let reason):
                switch reason {
                case "note_too_long": L10n.text("The note is too long. Keep it under %lld characters.", Audience.Recommendation.noteLimit)
                case "note_link": L10n.text("Notes can't have links or web addresses.")
                default: L10n.text("Couldn't save this recommendation.")
                }
            case .name(let reason):
                switch reason {
                case "name_too_long": L10n.text("The name is too long. Keep it under %lld characters.", AccountService.nameLimit)
                case "name_refused": L10n.text("This name isn't allowed. Choose another.")
                default: L10n.text("Enter a name with letters or numbers.")
                }
            }
        }
    }

    public struct SignIn: Sendable {
        /// A new session; nil when an account already signed in only gained a way to sign in.
        public let token: String?
        public let account: Account
    }

    /// A sign-in finished somewhere else: in the Telegram bot, or on Apple's web page (yingxia-accounts
    /// src/appleweb.ts). The app asks with `code` until it is done.
    public struct PendingLogin: Codable, Sendable, Equatable {
        public let code: String
        /// Telegram: t.me/<bot>?start=<code>, whose Start finishes the sign-in. Apple: the page that goes on to Apple's
        /// sign-in (a web sheet, or a QR code on Apple TV); its ticket isn't `code`.
        public let url: URL
        public let expires: Double
    }
    public typealias TelegramLogin = PendingLogin

    private struct SignInBody: Decodable { let token: String?; let account: Account }
    private struct RedeemBody: Decodable { let days: Int?; let account: Account }
    private struct OrderBody: Decodable { let gifts: [String]; let account: Account }
    private struct DayBody: Decodable { let counted: Bool; let account: Account }
    private struct SupporterBody: Decodable { let account: Account }
    private struct ErrorBody: Decodable { let error: String }

    private static func call(_ path: String, method: String = "POST", body: [String: String]? = nil, json: Data? = nil, token: String? = nil,
                             session: URLSession = .shared) async throws -> (Data, Int) {
        var request = URLRequest(url: base.appending(path: path), timeoutInterval: 20)
        request.httpMethod = method
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        } else if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = json
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: ServerPass.signed(request)) } catch { throw Failure.failed }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200..<300: return (data, status)
        case 400 where path == "v1/me/name": throw Failure.name((try? JSONDecoder().decode(ErrorBody.self, from: data))?.error ?? "")
        case 401: throw Failure.signedOut
        case 409 where (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error == "identity_taken": throw Failure.identityTaken
        case 410: throw Failure.expired
        case 429: throw Failure.tooMany
        case 503: throw Failure.unavailable
        default: throw Failure.failed
        }
    }

    private struct AvailableBody: Decodable { let available: Bool }

    /// Whether the server offers Sign in with Apple on Apple's web page (yingxia-accounts src/appleweb.ts): for builds
    /// that can't show the system's sheet. False from a server without it (404).
    public static func appleWebAvailable() async throws -> Bool {
        var request = URLRequest(url: base.appending(path: "v1/auth/apple/web"), timeoutInterval: 20)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: ServerPass.signed(request)) } catch { throw Failure.failed }
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return (try? JSONDecoder().decode(AvailableBody.self, from: data))?.available ?? false
        case 404, 405: return false
        default: throw Failure.failed
        }
    }

    /// Starts Sign in with Apple on Apple's web page; `token`: already signed in, so Apple joins that account.
    public static func startAppleWeb(token: String?) async throws -> PendingLogin {
        let (data, _) = try await call("v1/auth/apple/web", body: device, token: token)
        return try JSONDecoder().decode(PendingLogin.self, from: data)
    }

    /// The sign-in once the person finished on Apple's page, nil while it is still waiting. 409: that Apple ID belongs
    /// to another account (`identityTaken`).
    public static func pollAppleWeb(code: String, token: String?) async throws -> SignIn? {
        let (data, status) = try await call("v1/auth/apple/web/poll", body: ["code": code], token: token)
        if status == 202 { return nil }
        let decoded = try JSONDecoder().decode(SignInBody.self, from: data)
        return SignIn(token: decoded.token, account: decoded.account)
    }

    /// The install (its error reports and feedback carry the same random ID) and platform, so the server can count
    /// the feedback it sent for the person.
    private static var device: [String: String] { ["install": ErrorReports.shared.install, "platform": ErrorReports.platform] }

    /// `token`: already signed in (with Telegram), so Apple joins that account.
    public static func signInWithApple(identityToken: String, authorizationCode: String?, name: String?, token: String?) async throws -> SignIn {
        var body = device
        body["identityToken"] = identityToken
        if let authorizationCode { body["authorizationCode"] = authorizationCode }
        if let name, !name.isEmpty { body["name"] = name }
        do {
            let (data, _) = try await call("v1/auth/apple", body: body, token: token)
            let decoded = try JSONDecoder().decode(SignInBody.self, from: data)
            return SignIn(token: decoded.token, account: decoded.account)
        } catch Failure.signedOut where token == nil {
            throw Failure.rejected // without a session, a 401 means Apple's token didn't check out
        }
    }

    public static func startTelegram(token: String?) async throws -> TelegramLogin {
        let (data, _) = try await call("v1/auth/telegram", body: device, token: token)
        return try JSONDecoder().decode(TelegramLogin.self, from: data)
    }

    /// The sign-in once the bot has seen it, nil while it is still waiting.
    public static func pollTelegram(code: String, token: String?) async throws -> SignIn? {
        let (data, status) = try await call("v1/auth/telegram/poll", body: ["code": code], token: token)
        if status == 202 { return nil }
        let decoded = try JSONDecoder().decode(SignInBody.self, from: data)
        return SignIn(token: decoded.token, account: decoded.account)
    }

    public static func account(token: String) async throws -> Account {
        let (data, _) = try await call("v1/me", method: "GET", token: token)
        return try JSONDecoder().decode(Account.self, from: data)
    }

    /// The app is open today: the day's point. The server counts a day once per account, and gives each device's day to
    /// one account only.
    public static func markActiveDay(token: String) async throws -> Account {
        let (data, _) = try await call("v1/me/day", body: [:], token: token)
        return try JSONDecoder().decode(DayBody.self, from: data).account
    }

    public static func redeem(code: String, token: String) async throws -> (days: Int?, account: Account) {
        var request = URLRequest(url: base.appending(path: "v1/me/redeem"), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["code": code])
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: ServerPass.signed(request)) } catch { throw Failure.failed }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 || status == 409, let reason = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error { throw Failure.code(reason) }
        switch status {
        case 200..<300:
            let decoded = try JSONDecoder().decode(RedeemBody.self, from: data)
            return (decoded.days, decoded.account)
        case 401: throw Failure.signedOut
        case 429: throw Failure.tooMany
        case 503: throw Failure.unavailable
        default: throw Failure.failed
        }
    }

    /// Settings › Account: an ifdian order number brings the Pro it paid for (and what the website's Claim Pro made of
    /// it) into this account. `gifts` are the order's other codes, when it had more than one item.
    public static func attachOrder(_ order: String, token: String) async throws -> (gifts: [String], account: Account) {
        var request = URLRequest(url: base.appending(path: "v1/me/afdian"), timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["order": order])
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: ServerPass.signed(request)) } catch { throw Failure.failed }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200..<300:
            let decoded = try JSONDecoder().decode(OrderBody.self, from: data)
            return (decoded.gifts, decoded.account)
        case 401: throw Failure.signedOut
        case 429: throw Failure.tooMany
        case 503: throw Failure.unavailable
        default:
            if let reason = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error { throw Failure.order(reason) }
            throw Failure.failed
        }
    }

    /// Lists the account under Settings › Supporters, or takes it off.
    public static func setSupporterShown(_ shown: Bool, token: String) async throws -> Account {
        let (data, _) = try await call("v1/me/supporter", json: try JSONEncoder().encode(["shown": shown]), token: token)
        return try JSONDecoder().decode(SupporterBody.self, from: data).account
    }

    /// Ranks the account on Settings › Points Leaderboard, or takes it off.
    public static func setLeaderboardShown(_ shown: Bool, token: String) async throws -> Account {
        let (data, _) = try await call("v1/me/leaderboard", json: try JSONEncoder().encode(["shown": shown]), token: token)
        return try JSONDecoder().decode(SupporterBody.self, from: data).account
    }

    // The person in titles' audiences (yingxia-accounts src/social.ts).

    /// Uploads the viewer's own picture (a JPEG `ProfileAvatar.prepare` made), so others see it in audiences.
    public static func uploadAvatar(_ jpeg: Data, token: String) async throws -> Account {
        var request = URLRequest(url: base.appending(path: "v1/me/avatar"), timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        request.httpBody = jpeg
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: ServerPass.signed(request)) } catch { throw Failure.failed }
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: return try JSONDecoder().decode(SupporterBody.self, from: data).account
        case 401: throw Failure.signedOut
        case 429: throw Failure.tooMany
        case 503: throw Failure.unavailable
        default: throw Failure.failed
        }
    }

    public static func removeAvatar(token: String) async throws -> Account {
        let (data, _) = try await call("v1/me/avatar", method: "DELETE", token: token)
        return try JSONDecoder().decode(SupporterBody.self, from: data).account
    }

    /// Shares what the person watches in titles' audiences, or stops (which also forgets what was shared).
    public static func setSharing(_ sharing: Bool, token: String) async throws -> Account {
        let (data, _) = try await call("v1/me/sharing", json: try JSONEncoder().encode(["sharing": sharing]), token: token)
        return try JSONDecoder().decode(SupporterBody.self, from: data).account
    }

    /// The most characters a name may have (yingxia-accounts src/name.ts).
    public static let nameLimit = 24
    /// Changes the name others see; signing in with Apple or Telegram again keeps it.
    public static func setName(_ name: String, token: String) async throws -> Account {
        let (data, _) = try await call("v1/me/name", body: ["name": name], token: token)
        return try JSONDecoder().decode(SupporterBody.self, from: data).account
    }

    /// Whether the profile others open lists what they watched; off keeps them in audiences.
    public static func setHistoryShown(_ shown: Bool, token: String) async throws -> Account {
        let (data, _) = try await call("v1/me/sharing", json: try JSONEncoder().encode(["history": shown]), token: token)
        return try JSONDecoder().decode(SupporterBody.self, from: data).account
    }

    /// Whether the profile lists the songs they played and the books they read; off also forgets the books.
    public static func setShelfShown(_ shown: Bool, token: String) async throws -> Account {
        let (data, _) = try await call("v1/me/sharing", json: try JSONEncoder().encode(["shelf": shown]), token: token)
        return try JSONDecoder().decode(SupporterBody.self, from: data).account
    }

    /// A title matched on TMDB was watched: `work` is `movie:<id>` or `tv:<show id>`, `progress` in percent.
    public static func reportWatched(work: String, progress: Double, season: Int?, episode: Int?, token: String) async throws {
        var object: [String: Any] = ["work": work, "progress": (min(100, max(0, progress)) * 10).rounded() / 10]
        if let season { object["season"] = season }
        if let episode { object["episode"] = episode }
        _ = try await call("v1/me/watched", json: try JSONSerialization.data(withJSONObject: object), token: token)
    }

    // Recommendations: a title with a note, on the person's profile and at its own web page.
    private struct RecommendationBody: Decodable { let recommendation: Audience.Recommendation }

    /// Recommends a title (`movie:<id>` or `tv:<id>`) with a note; recommending one again changes its note and keeps its
    /// ID, so a link already shared shows the new note.
    public static func recommend(work: String, note: String, token: String) async throws -> Audience.Recommendation {
        var request = URLRequest(url: base.appending(path: "v1/me/recommendations"), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["work": work, "note": String(note.prefix(Audience.Recommendation.noteLimit))])
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: ServerPass.signed(request)) } catch { throw Failure.failed }
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: return try JSONDecoder().decode(RecommendationBody.self, from: data).recommendation
        case 400:
            // A note the server won't keep says why; a bad work is the app's own mistake.
            let reason = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error ?? ""
            throw reason.hasPrefix("note_") || reason == "bad_note" ? Failure.note(reason) : Failure.failed
        case 401: throw Failure.signedOut
        case 429: throw Failure.tooMany
        case 503: throw Failure.unavailable
        default: throw Failure.failed
        }
    }

    public static func deleteRecommendation(_ id: String, token: String) async throws {
        _ = try await call("v1/me/recommendations/\(id)", method: "DELETE", token: token)
    }

    /// Someone else's note that shouldn't be there; enough reports hide it.
    public static func reportRecommendation(_ id: String, reason: String? = nil, token: String) async throws {
        _ = try await call("v1/recommendations/\(id)/report", json: try JSONEncoder().encode(reason.map { ["reason": $0] } ?? [:]), token: token)
    }

    // Yingxia Pro on TestFlight (yingxia-accounts src/tfapp.ts).
    private struct TestFlightError: Decodable { let error: String; let left: Int?; let changeFrom: Double? }
    private struct TestFlightSent: Decodable { let testflight: ProTestFlight }
    private struct TestFlightDone: Decodable { let invited: String; let previous: String?; let testflight: ProTestFlight }

    private static func testFlightCall(_ path: String, body: [String: String]?, token: String) async throws -> Data {
        var request = URLRequest(url: base.appending(path: path), timeoutInterval: 30)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: ServerPass.signed(request)) } catch { throw Failure.failed }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(status) { return data }
        if status == 401 { throw Failure.signedOut }
        if let refusal = try? JSONDecoder().decode(TestFlightError.self, from: data) {
            throw Failure.testFlight(refusal.error, left: refusal.left, changeFrom: refusal.changeFrom)
        }
        throw status == 503 ? Failure.unavailable : Failure.failed
    }

    /// The account's Yingxia Pro address, a code waiting, and the rules.
    public static func proTestFlight(token: String) async throws -> ProTestFlight {
        try JSONDecoder().decode(ProTestFlight.self, from: try await testFlightCall("v1/me/testflight", body: nil, token: token))
    }

    /// Emails a 6-digit code to `email`.
    public static func sendTestFlightCode(email: String, token: String) async throws -> ProTestFlight {
        let data = try await testFlightCall("v1/me/testflight/email", body: ["email": email], token: token)
        return try JSONDecoder().decode(TestFlightSent.self, from: data).testflight
    }

    /// Confirms the emailed code: App Store Connect invites the address. `previous`: the address it replaced.
    public static func confirmTestFlight(code: String, token: String) async throws -> (invited: String, previous: String?, status: ProTestFlight) {
        let data = try await testFlightCall("v1/me/testflight/confirm", body: ["code": code], token: token)
        let done = try JSONDecoder().decode(TestFlightDone.self, from: data)
        return (done.invited, done.previous, done.testflight)
    }

    public static func signOut(token: String) async {
        _ = try? await call("v1/sign-out", token: token)
    }

    /// Deletes the account and everything the server keeps about the person; Apple's sign-in is revoked too.
    public static func delete(token: String) async throws {
        _ = try await call("v1/me", method: "DELETE", token: token)
    }
}

/// Pro, as the app knows it offline: the server's signed entitlement, checked with its Ed25519 public key. The
/// private key is the accounts server's ENTITLEMENT_KEY secret.
public enum ProEntitlement {
    static let publicKey = "Z+s/rd1C+C0Nf5M7LNT0oWnzq2EsSK7f8uWEZ1HnJLE="

    private struct Payload: Decodable { let v: Int; let user: String; let until: Double }

    /// When Pro ends for `user`, or nil when the entitlement isn't the server's, is someone else's, or gives no Pro.
    public static func until(_ entitlement: Account.Entitlement, user: String) -> Date? {
        until(entitlement, user: user, key: publicKey)
    }

    static func until(_ entitlement: Account.Entitlement, user: String, key: String) -> Date? {
        guard let raw = Data(base64Encoded: key), let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              let payload = Data(base64URL: entitlement.payload), let signature = Data(base64URL: entitlement.signature),
              publicKey.isValidSignature(signature, for: payload),
              let decoded = try? JSONDecoder().decode(Payload.self, from: payload),
              decoded.v == 1, decoded.user == user, decoded.until > 0 else { return nil }
        return Date(timeIntervalSince1970: decoded.until)
    }
}

extension Data {
    init?(base64URL text: String) {
        var plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        plain += String(repeating: "=", count: (4 - plain.count % 4) % 4)
        self.init(base64Encoded: plain)
    }
}

/// The session token, in the keychain (this device only). QA runs with `-qaIsolatedData` keep their own. A pending
/// Telegram sign-in is kept beside it (#5918): its code can be exchanged for a session, so it gets the session's
/// storage, not UserDefaults'.
public enum AccountKeychain {
    static var service: String {
        "com.jo32.yingxia.account" + (UserDefaults.standard.bool(forKey: "qaIsolatedData") ? ".qa" : "")
    }

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    private static func data(_ account: String) -> Data? {
        var query = query(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard Keychain.copyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    private static func save(_ data: Data?, account: String) {
        Keychain.delete(query(account) as CFDictionary)
        guard let data else { return }
        var item = query(account)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        Keychain.add(item as CFDictionary, nil)
    }

    public static func token() -> String? {
        data("session").flatMap { String(data: $0, encoding: .utf8) }
    }

    public static func save(_ token: String?) {
        save(token.map { Data($0.utf8) }, account: "session")
    }

    public static func telegramLogin() -> AccountService.TelegramLogin? {
        data("telegram-login").flatMap { try? JSONDecoder().decode(AccountService.TelegramLogin.self, from: $0) }
    }

    public static func saveTelegramLogin(_ login: AccountService.TelegramLogin?) {
        save(login.flatMap { try? JSONEncoder().encode($0) }, account: "telegram-login")
    }
}
