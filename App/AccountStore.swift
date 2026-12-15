import AuthenticationServices
import StoreKit
import SwiftUI
import TVCore

/// The signed-in Yingxia account (Sources/TVCore/Account.swift), for Settings › Account and for whatever Pro unlocks:
/// ask `AccountStore.shared.isPro`. The last copy of the account is kept, so Pro holds offline and Settings shows the
/// name at once.
@MainActor @Observable final class AccountStore {
    static let shared = AccountStore()

    private(set) var account: Account?
    /// A Telegram sign-in waiting for the person to tap Start in the bot. Kept in the keychain (#5918): leaving the
    /// account page, or the app being reclaimed while the person is in Telegram, used to lose it — the bot said
    /// signed in and the app never claimed it.
    private(set) var telegramLogin: AccountService.TelegramLogin?
    private var waitingForTelegram = false
    private(set) var busy = false
    private var refreshed: Date?
    private var sandboxAppTransaction: Bool?

    private static let cacheKey = "account.cached"
    private static let ownsKeychainKey = "account.ownsKeychain"

    init() {
        // The keychain outlives the app on iPhone and Apple TV: an app installed again starts signed out.
        if !UserDefaults.standard.bool(forKey: Self.ownsKeychainKey) {
            AccountKeychain.save(nil)
            AccountKeychain.saveTelegramLogin(nil)
            UserDefaults.standard.set(true, forKey: Self.ownsKeychainKey)
        }
        #if DEBUG
        // `-qaAccountToken <session>` (with `-qaAccounts <url>`): QA runs start signed in, without Apple or Telegram.
        if let token = UserDefaults.standard.string(forKey: "qaAccountToken") { AccountKeychain.save(token) }
        #endif
        if AccountKeychain.token() != nil, let data = UserDefaults.standard.data(forKey: Self.cacheKey) {
            account = try? JSONDecoder().decode(Account.self, from: data)
        }
        // A sign-in started before the app went away, still within its expiry: `resumeTelegram` claims it.
        if let login = AccountKeychain.telegramLogin() {
            if Date().timeIntervalSince1970 <= login.expires { telegramLogin = login }
            else { AccountKeychain.saveTelegramLogin(nil) }
        }
        publishMember()
    }

    /// What Python and JavaScript sources may read of the account once the viewer allows their subscription
    /// (`yingxia_*` in `ENV`, `DriveAccess`). Pro and what was bought only where the app offers Pro.
    private func publishMember() {
        YingxiaMember.current = account.map { account in
            YingxiaMember(tier: isPro ? .pro : isCore ? .core : .normal, points: account.points?.total ?? 0,
                          telegramID: account.identities.first { $0.provider == "telegram" }?.subject,
                          skus: proAvailable ? account.skus ?? [] : [])
        }
    }

    private func setTelegramLogin(_ login: AccountService.TelegramLogin?) {
        telegramLogin = login
        AccountKeychain.saveTelegramLogin(login)
    }

    var signedIn: Bool { account != nil }

    /// TestFlight, the Mac download, and sideloaded builds support Pro and in-app code redemption.
    var proAvailable: Bool {
        !Distribution.isAppStore || Distribution.isTestFlight || sandboxAppTransaction == true
    }

    /// TestFlight can lack a receipt, so also check the verified StoreKit app transaction.
    func checkAppTransaction() async {
        #if APPSTORE
        guard !Distribution.isTestFlight, sandboxAppTransaction == nil,
              case .verified(let transaction)? = try? await AppTransaction.shared else { return }
        sandboxAppTransaction = transaction.environment == .sandbox
        publishMember()
        #endif
    }

    /// When Pro ends, from the signed entitlement.
    var proUntil: Date? {
        guard proAvailable, let account, let entitlement = account.entitlement,
              let until = ProEntitlement.until(entitlement, user: account.id), until > Date() else { return nil }
        return until
    }
    var isPro: Bool { proUntil != nil }
    var isLifetime: Bool { (proUntil?.timeIntervalSince1970 ?? 0) >= 253_402_300_799 }

    /// When Core ends: Pro's feedback perks, given by the developer. Only for someone who isn't Pro (Pro shows instead).
    var coreUntil: Date? {
        guard !isPro, let core = account?.core, core.active, let seconds = core.until else { return nil }
        let until = Date(timeIntervalSince1970: seconds)
        return until > Date() ? until : nil
    }
    var isCore: Bool { coreUntil != nil }
    var isCoreLifetime: Bool { (coreUntil?.timeIntervalSince1970 ?? 0) >= 253_402_300_799 }

    private func keep(_ account: Account?) {
        self.account = account
        publishMember()
        if let account, let data = try? JSONEncoder().encode(account) {
            UserDefaults.standard.set(data, forKey: Self.cacheKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.cacheKey)
        }
    }

    private func finish(_ signIn: AccountService.SignIn) {
        if let token = signIn.token { AccountKeychain.save(token) }
        keep(signIn.account)
        Task { await markActiveDay() }
    }

    private static let activeDayKey = "account.activeDay"

    /// Once a day while signed in (TVBoxApp calls it whenever the app becomes active): the day's point. The server
    /// counts each day once anyway; this only saves asking again. A day starts at midnight UTC+8, as on the server.
    func markActiveDay() async {
        guard let token = AccountKeychain.token(), let account else { return }
        let today = "\(account.id):\(Int((Date().timeIntervalSince1970 + 8 * 3600) / 86400))"
        guard UserDefaults.standard.string(forKey: Self.activeDayKey) != today else { return }
        do {
            keep(try await AccountService.markActiveDay(token: token))
            refreshed = Date()
            UserDefaults.standard.set(today, forKey: Self.activeDayKey)
        } catch AccountService.Failure.signedOut {
            signedOutLocally()
        } catch {
            // Offline: try again next time the app comes back.
        }
    }

    private func signedOutLocally() {
        AccountKeychain.save(nil)
        keep(nil)
        setTelegramLogin(nil)
    }

    /// Reads the account again; `force` even when it was read in the last few minutes. Signs out locally when the
    /// server no longer knows the session (deleted elsewhere, or expired).
    func refresh(force: Bool = false) async {
        guard let token = AccountKeychain.token() else {
            if account != nil { keep(nil) }
            return
        }
        if !force, let refreshed, Date().timeIntervalSince(refreshed) < 300 { return }
        do {
            keep(try await AccountService.account(token: token))
            refreshed = Date()
        } catch AccountService.Failure.signedOut {
            signedOutLocally()
        } catch {
            // Offline or the server is busy: keep the last copy.
        }
    }

    func signInWithApple(_ credential: AppleCredential) async throws {
        busy = true
        defer { busy = false }
        finish(try await AccountService.signInWithApple(identityToken: credential.identityToken, authorizationCode: credential.authorizationCode,
                                                         name: credential.name, token: AccountKeychain.token()))
        refreshed = Date()
    }

    /// Starts a Telegram sign-in (or adds Telegram to the account signed in), then waits for the bot to see it.
    func startTelegram() async throws {
        busy = true
        defer { busy = false }
        setTelegramLogin(try await AccountService.startTelegram(token: AccountKeychain.token()))
    }

    func cancelTelegram() { setTelegramLogin(nil) }

    /// Claims a pending sign-in without the account page: TVBoxApp calls it whenever the app becomes active, so a
    /// sign-in the bot confirmed while the app was away (or gone) still lands (#5918). The account page's own wait
    /// runs alongside; whichever sees the sign-in first finishes it, the other finds it claimed.
    func resumeTelegram() {
        guard telegramLogin != nil, !waitingForTelegram else { return }
        waitingForTelegram = true
        Task {
            defer { waitingForTelegram = false }
            try? await waitForTelegram()
        }
    }

    /// Asks every two seconds until the bot has seen the sign-in, it expires, or `cancelTelegram()`.
    func waitForTelegram() async throws {
        while let login = telegramLogin, !Task.isCancelled {
            if Date().timeIntervalSince1970 > login.expires { setTelegramLogin(nil); throw AccountService.Failure.expired }
            // A check that fails on the way (no network, or the app suspended while the person is in Telegram) isn't the
            // end: keep waiting until the code expires.
            let signIn: AccountService.SignIn?
            do {
                signIn = try await AccountService.pollTelegram(code: login.code, token: AccountKeychain.token())
            } catch AccountService.Failure.failed, AccountService.Failure.unavailable, AccountService.Failure.tooMany {
                try await Task.sleep(for: .seconds(2))
                continue
            }
            if let signIn {
                guard telegramLogin?.code == login.code else { return }
                setTelegramLogin(nil)
                finish(signIn)
                refreshed = Date()
                return
            }
            try await Task.sleep(for: .seconds(2))
        }
    }

    /// The Pro days the code gave (nil for lifetime).
    func redeem(_ code: String) async throws -> Int? {
        guard let token = AccountKeychain.token() else { throw AccountService.Failure.signedOut }
        busy = true
        defer { busy = false }
        do {
            let result = try await AccountService.redeem(code: code, token: token)
            keep(result.account)
            return result.days
        } catch AccountService.Failure.signedOut {
            signedOutLocally()
            throw AccountService.Failure.signedOut
        }
    }

    /// An ifdian order number: the Pro it paid for comes into this account. The order's other codes, if any.
    func attachOrder(_ order: String) async throws -> [String] {
        guard let token = AccountKeychain.token() else { throw AccountService.Failure.signedOut }
        busy = true
        defer { busy = false }
        do {
            let result = try await AccountService.attachOrder(order, token: token)
            keep(result.account)
            return result.gifts
        } catch AccountService.Failure.signedOut {
            signedOutLocally()
            throw AccountService.Failure.signedOut
        }
    }

    /// Settings › Account's switch for the Supporters list.
    func setSupporterShown(_ shown: Bool) async throws {
        guard let token = AccountKeychain.token() else { throw AccountService.Failure.signedOut }
        busy = true
        defer { busy = false }
        do {
            keep(try await AccountService.setSupporterShown(shown, token: token))
        } catch AccountService.Failure.signedOut {
            signedOutLocally()
            throw AccountService.Failure.signedOut
        }
        SupporterList.shared.forget()
    }

    /// Settings › Account's switch for the points leaderboards.
    func setLeaderboardShown(_ shown: Bool) async throws {
        keep(try await withSession { try await AccountService.setLeaderboardShown(shown, token: $0) })
    }

    // MARK: Audiences (yingxia-accounts src/social.ts)

    /// The picture picked on the member card goes to the server too, so others see it in titles' audiences.
    func uploadAvatar(_ jpeg: Data) async throws {
        keep(try await withSession(busy: false) { try await AccountService.uploadAvatar(jpeg, token: $0) })
    }

    func removeAvatar() async throws {
        keep(try await withSession(busy: false) { try await AccountService.removeAvatar(token: $0) })
    }

    /// Settings › Account's switch: share what you watch in titles' audiences; off also removes what was shared.
    func setSharing(_ sharing: Bool) async throws {
        keep(try await withSession { try await AccountService.setSharing(sharing, token: $0) })
    }

    func setHistoryShown(_ shown: Bool) async throws {
        keep(try await withSession { try await AccountService.setHistoryShown(shown, token: $0) })
    }

    /// Recommends a title with a note (on the profile, and at its own web page); again for the same title changes the
    /// note and keeps the link.
    func recommend(work: String, note: String) async throws -> Audience.Recommendation {
        try await withSession(busy: false) { try await AccountService.recommend(work: work, note: note, token: $0) }
    }

    func deleteRecommendation(_ id: String) async throws {
        try await withSession(busy: false) { try await AccountService.deleteRecommendation(id, token: $0) }
    }

    func reportRecommendation(_ id: String) async throws {
        try await withSession(busy: false) { try await AccountService.reportRecommendation(id, token: $0) }
    }

    // MARK: Yingxia Pro on TestFlight (Settings › Account › Join Yingxia Pro on TestFlight)

    /// Runs a call with the session; a session the server no longer knows signs out here too.
    private func withSession<T>(busy showsBusy: Bool = true, _ work: (String) async throws -> T) async throws -> T {
        guard let token = AccountKeychain.token() else { throw AccountService.Failure.signedOut }
        if showsBusy { busy = true }
        defer { if showsBusy { busy = false } }
        do {
            return try await work(token)
        } catch AccountService.Failure.signedOut {
            signedOutLocally()
            throw AccountService.Failure.signedOut
        }
    }

    func proTestFlight() async throws -> ProTestFlight {
        try await withSession(busy: false) { try await AccountService.proTestFlight(token: $0) }
    }

    func sendTestFlightCode(_ email: String) async throws -> ProTestFlight {
        try await withSession { try await AccountService.sendTestFlightCode(email: email, token: $0) }
    }

    func confirmTestFlight(_ code: String) async throws -> (invited: String, previous: String?, status: ProTestFlight) {
        try await withSession { try await AccountService.confirmTestFlight(code: code, token: $0) }
    }

    func signOut() async {
        if let token = AccountKeychain.token() { await AccountService.signOut(token: token) }
        signedOutLocally()
    }

    func delete() async throws {
        guard let token = AccountKeychain.token() else { return signedOutLocally() }
        busy = true
        defer { busy = false }
        do {
            try await AccountService.delete(token: token)
        } catch AccountService.Failure.signedOut {
            // Already gone on the server.
        }
        signedOutLocally()
    }
}

/// What Sign in with Apple gave, as the accounts server takes it.
struct AppleCredential: Sendable {
    let identityToken: String
    let authorizationCode: String?
    /// Only the first time someone signs in to the app.
    let name: String?

    init?(_ authorization: ASAuthorization) {
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let token = credential.identityToken.flatMap({ String(data: $0, encoding: .utf8) }) else { return nil }
        identityToken = token
        authorizationCode = credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
        name = credential.fullName.map { PersonNameComponentsFormatter().string(from: $0) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Cancelling Apple's sheet isn't a failure.
    static func cancelled(_ error: Error) -> Bool {
        (error as? ASAuthorizationError)?.code == .canceled
    }
}

/// Whether this build can sign in with Apple. It needs the entitlement, which builds get with APPLE_SIGN_IN=YES
/// (Info.plist `YingxiaAppleSignIn`) once the App IDs and profiles have the capability. A build someone re-signed with
/// their own profile (sideloaded) loses it, so the embedded profile must allow it too; Telegram works everywhere.
enum AppleSignInSupport {
    static let available: Bool = {
        guard (Bundle.main.object(forInfoDictionaryKey: "YingxiaAppleSignIn") as? String)?.uppercased() == "YES" else { return false }
        #if os(macOS)
        let profile = Bundle.main.bundleURL.appending(path: "Contents/embedded.provisionprofile")
        #else
        let profile = Bundle.main.bundleURL.appending(path: "embedded.mobileprovision")
        #endif
        // App Store and TestFlight builds carry no profile: their entitlements are the ones they were archived with.
        guard let data = try? Data(contentsOf: profile) else { return true }
        guard let start = data.range(of: Data("<?xml".utf8)), let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any] else { return false }
        return entitlements["com.apple.developer.applesignin"] != nil
    }()
}

/// Sign in with Apple without Apple's button: Settings draws its own (Apple TV rows can't use Apple's, and on iPhone,
/// iPad and Mac the Apple and Telegram buttons share one look). On Apple TV the system asks on the TV or a nearby iPhone.
@MainActor final class AppleSignInRequest: NSObject {
    private var continuation: CheckedContinuation<AppleCredential, Error>?
    private var controller: ASAuthorizationController?

    func run() async throws -> AppleCredential {
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = [.fullName, .email]
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        self.controller = controller
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            controller.performRequests()
        }
    }

    fileprivate func complete(_ result: Result<AppleCredential, Error>) {
        continuation?.resume(with: result)
        continuation = nil
        controller = nil
    }
}

extension AppleSignInRequest: @preconcurrency ASAuthorizationControllerDelegate, @preconcurrency ASAuthorizationControllerPresentationContextProviding {
    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        complete(AppleCredential(authorization).map { .success($0) } ?? .failure(AccountService.Failure.rejected))
    }
    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        complete(.failure(error))
    }
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        #if os(macOS)
        NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first ?? ASPresentationAnchor()
        #else
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        #endif
    }
}
