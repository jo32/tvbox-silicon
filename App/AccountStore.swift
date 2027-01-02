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
    /// Sign in with Apple on Apple's web page (builds without the system's sheet, #6649), waiting for the person to
    /// finish there: in the web sheet on iPhone, iPad and Mac, or on a phone that scanned the Apple TV's code.
    private(set) var appleWebLogin: AccountService.PendingLogin?
    /// Whether the server offers that web sign-in. The last answer is kept, so the button doesn't pop in.
    private(set) var appleWebAvailable = UserDefaults.standard.bool(forKey: AccountStore.appleWebKey)
    private(set) var busy = false
    private var refreshed: Date?
    private var sandboxAppTransaction: Bool?

    private static let cacheKey = "account.cached"
    /// The Apple user ID this device signed in with, so its credential state can be asked again (#10080).
    /// The server keeps its own copy; this one never leaves the device.
    private static let appleUserKey = "account.appleUserID"
    private static let ownsKeychainKey = "account.ownsKeychain"
    private static let appleWebKey = "account.appleWeb"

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
        // Revoking Sign in with Apple in the system's Settings while the app is around (#10080).
        NotificationCenter.default.addObserver(forName: ASAuthorizationAppleIDProvider.credentialRevokedNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.checkAppleCredential(told: true) }
        }
    }

    /// Sign in with Apple was revoked for this app: an account whose one way in was Apple signs out here
    /// instead of still showing as signed in with Apple (#10080).
    private func appleRevoked() {
        UserDefaults.standard.removeObject(forKey: Self.appleUserKey)
        if account?.appleRevocationSignsOut == true { signedOutLocally() }
    }

    /// Asks Apple whether the credential this device signed in with still stands, as Apple asks apps to on
    /// launch: revoked signs an Apple-only account out (#10080). Only revoked: "not found" is also the answer while the
    /// device is signed out of iCloud, and "transferred" when the app changes teams. No answer changes nothing.
    /// `told`: Apple said a credential was revoked, which is all there is to go by for a sign-in from before its ID
    /// was kept.
    private func checkAppleCredential(told: Bool = false) async {
        guard AppleSignInSupport.native, account?.has("apple") == true else { return }
        guard let userID = UserDefaults.standard.string(forKey: Self.appleUserKey), !userID.isEmpty else {
            if told { appleRevoked() }
            return
        }
        guard let state = try? await ASAuthorizationAppleIDProvider().credentialState(forUserID: userID) else { return }
        if state == .revoked { appleRevoked() }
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
        UserDefaults.standard.removeObject(forKey: Self.appleUserKey)
        AccountKeychain.save(nil)
        keep(nil)
        setTelegramLogin(nil)
        appleWebLogin = nil
    }

    /// Reads the account again; `force` even when it was read in the last few minutes. Signs out locally when the
    /// server no longer knows the session (deleted elsewhere, or expired).
    func refresh(force: Bool = false) async {
        guard let token = AccountKeychain.token() else {
            if account != nil { keep(nil) }
            return
        }
        await checkAppleCredential()
        guard AccountKeychain.token() != nil else { return }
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
        UserDefaults.standard.set(credential.userID, forKey: Self.appleUserKey)
        refreshed = Date()
    }

    // MARK: Sign in with Apple on the web (yingxia-accounts src/appleweb.ts)

    /// How Settings signs in with Apple: the system's sheet where the build has the entitlement; else Apple's web page
    /// when the server offers it (the Mac download, sideloaded and Debug builds: #6649, Telegram needs a VPN in
    /// mainland China); else not at all.
    var appleSignIn: AppleSignInPath {
        if AppleSignInSupport.native { return .native }
        return appleWebAvailable ? .web : .none
    }
    var offersApple: Bool { appleSignIn != .none }

    /// Asks the server whether it offers the web sign-in (only builds without the system's sheet need to know).
    func checkAppleWeb() async {
        guard !AppleSignInSupport.native, let available = try? await AccountService.appleWebAvailable() else { return }
        appleWebAvailable = available
        UserDefaults.standard.set(available, forKey: Self.appleWebKey)
    }

    /// Starts Sign in with Apple on Apple's web page (or adds Apple to the account signed in); `appleWebLogin.url` is
    /// the page to open or show as a QR code, then `waitForAppleWeb` waits for it.
    func startAppleWeb() async throws {
        busy = true
        defer { busy = false }
        appleWebLogin = try await AccountService.startAppleWeb(token: AccountKeychain.token())
    }

    func cancelAppleWeb() { appleWebLogin = nil }

    /// Asks every two seconds until the person signed in on Apple's page, the code expires, or `cancelAppleWeb()`.
    func waitForAppleWeb() async throws {
        while let login = appleWebLogin, !Task.isCancelled {
            if Date().timeIntervalSince1970 > login.expires { appleWebLogin = nil; throw AccountService.Failure.expired }
            let signIn: AccountService.SignIn?
            do {
                signIn = try await AccountService.pollAppleWeb(code: login.code, token: AccountKeychain.token())
            } catch AccountService.Failure.failed, AccountService.Failure.unavailable, AccountService.Failure.tooMany {
                // No network for a moment: keep waiting until the code expires.
                try await Task.sleep(for: .seconds(2))
                continue
            } catch {
                // Expired, or the Apple ID belongs to another account: this sign-in is over.
                if appleWebLogin?.code == login.code { appleWebLogin = nil }
                throw error
            }
            if let signIn {
                guard appleWebLogin?.code == login.code else { return }
                appleWebLogin = nil
                finish(signIn)
                refreshed = Date()
                return
            }
            try await Task.sleep(for: .seconds(2))
        }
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

    func setName(_ name: String) async throws {
        keep(try await withSession { try await AccountService.setName(name, token: $0) })
    }

    func setHistoryShown(_ shown: Bool) async throws {
        keep(try await withSession { try await AccountService.setHistoryShown(shown, token: $0) })
    }

    func setShelfShown(_ shown: Bool) async throws {
        keep(try await withSession { try await AccountService.setShelfShown(shown, token: $0) })
    }

    /// Recommends a title with a note (on the profile, and at its own web page); again for the same title changes the
    /// note and keeps the link.
    func recommend(work: String, note: String) async throws -> Audience.Recommendation {
        try await withSession(busy: false) { try await AccountService.recommend(work: work, note: note, token: $0) }
    }

    // Recaps shared as web pages (Recap.swift).
    func recaps() async throws -> [Recap.Page] { try await withSession(busy: false) { try await Recap.mine(token: $0) } }
    func myLayouts() async throws -> LayoutStore.Mine { try await withSession(busy: false) { try await LayoutStore.mine(token: $0) } }
    func publishLayout(_ project: LayoutProject, local: String, _ listing: LayoutStore.Listing, step: @escaping @Sendable (LayoutStore.Step) -> Void) async throws -> LayoutStore.Layout { try await withSession(busy: false) { try await LayoutStore.publish(project, local: local, listing, token: $0, step: step) } }
    func editLayout(_ id: String, price: Int, pro: Bool, copies: Bool) async throws { try await withSession(busy: false) { try await LayoutStore.edit(id, price: price, pro: pro, copies: copies, token: $0) } }
    func removeLayout(_ id: String) async throws { try await withSession(busy: false) { try await LayoutStore.remove(id, token: $0) } }
    func likeLayout(_ id: String, _ on: Bool) async throws { try await withSession(busy: false) { try await LayoutStore.like(id, on, token: $0) } }
    /// Pays for a layout; the account then says what is left.
    func buyLayout(_ id: String, price: Int) async throws { _ = try await withSession(busy: false) { try await LayoutStore.buy(id, price: price, token: $0) }; await refresh() }
    func usedLayout(_ id: String) async throws { try await withSession(busy: false) { try await LayoutStore.used(id, token: $0) } }
    func reportLayout(_ id: String, _ reason: String) async throws { try await withSession(busy: false) { try await LayoutStore.report(id, reason, token: $0) } }
    func shareRecap(_ body: Recap.Body) async throws -> Recap.Page { try await withSession(busy: false) { try await Recap.share(body, token: $0) } }
    func removeRecap(_ id: String) async throws { try await withSession(busy: false) { try await Recap.remove(id, token: $0) } }

    // Danmaku viewers send each other (ViewerDanmaku.swift).
    func sendDanmaku(_ text: String, at time: Double, color: UInt32, to video: ViewerDanmaku.Video) async throws -> ViewerDanmaku.Comment {
        try await withSession(busy: false) { try await ViewerDanmaku.send(text, at: time, color: color, to: video, token: $0) }
    }
    func deleteDanmaku(_ id: String) async throws { try await withSession(busy: false) { try await ViewerDanmaku.delete(id, token: $0) } }
    func reportDanmaku(_ id: String) async throws { try await withSession(busy: false) { try await ViewerDanmaku.report(id, token: $0) } }

    func deleteRecommendation(_ id: String) async throws {
        try await withSession(busy: false) { try await AccountService.deleteRecommendation(id, token: $0) }
        goneNotes.insert(id)
    }

    func reportRecommendation(_ id: String) async throws {
        try await withSession(busy: false) { try await AccountService.reportRecommendation(id, token: $0) }
        goneNotes.insert(id)
    }
    /// Notes reported or deleted here since the app opened: a layout's page doesn't show them either, whatever it was answered before.
    private(set) var goneNotes: Set<String> = []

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
    /// Apple's user ID for this person and app, kept to ask its credential state again (#10080).
    let userID: String
    let identityToken: String
    let authorizationCode: String?
    /// Only the first time someone signs in to the app.
    let name: String?

    init?(_ authorization: ASAuthorization) {
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let token = credential.identityToken.flatMap({ String(data: $0, encoding: .utf8) }) else { return nil }
        userID = credential.user
        identityToken = token
        authorizationCode = credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
        name = credential.fullName.map { PersonNameComponentsFormatter().string(from: $0) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Cancelling Apple's sheet isn't a failure.
    static func cancelled(_ error: Error) -> Bool {
        (error as? ASAuthorizationError)?.code == .canceled
    }
}

/// How Settings › Account signs in with Apple (`AccountStore.appleSignIn`).
enum AppleSignInPath { case native, web, none }

/// Whether this build can show the system's Sign in with Apple sheet. It needs the entitlement, which builds get with
/// APPLE_SIGN_IN=YES (Info.plist `YingxiaAppleSignIn`) once the App IDs and profiles have the capability. A build
/// someone re-signed with their own profile (sideloaded) loses it, so the embedded profile must allow it too. Builds
/// without it sign in on Apple's web page instead (`AppleWebSignInSheet`, or a QR code on Apple TV).
enum AppleSignInSupport {
    static let native: Bool = {
        #if DEBUG
        // `-qaAppleWeb 1`: Apple's web page even where the system's sheet works.
        if UserDefaults.standard.bool(forKey: "qaAppleWeb") { return false }
        #endif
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

#if !os(tvOS)
/// Sign in with Apple on Apple's web page (yingxia-accounts src/appleweb.ts) in the system's web sign-in sheet, for
/// builds without the entitlement. The sheet never finishes by itself: Apple posts its answer to the server, not to the
/// app (no URL scheme to lose when someone re-signs the app). Settings › Account asks the server meanwhile and closes
/// the sheet once signed in. Closed by hand, the page keeps waiting, with its code to scan on another device.
@MainActor final class AppleWebSignInSheet: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    /// Counts the sheets shown, so an earlier one going away doesn't forget the one open now.
    private var shown = 0

    func open(_ url: URL) {
        close()
        shown += 1
        let mine = shown
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "yingxia-apple") { [weak self] _, error in
            #if DEBUG
            NSLog("Apple web sign-in sheet closed: %@", String(describing: error))
            #endif
            Task { @MainActor in
                guard let self, self.shown == mine else { return }
                self.session = nil
            }
        }
        // A private page: no "Wants to Use … to Sign In" alert naming the accounts server before Apple's page (it reads
        // as if Yingxia, not Apple, asked for the Apple ID), and nothing left in Safari. Apple's page asks for the Apple ID.
        session.prefersEphemeralWebBrowserSession = true
        session.presentationContextProvider = self
        self.session = session
        // Refused (no window to show it on): the page still shows the code to scan and Open Sign-In Page.
        let started = session.start()
        #if DEBUG
        NSLog("Apple web sign-in sheet started: %d", started ? 1 : 0)
        #endif
    }

    func close() {
        let open = session
        session = nil
        open?.cancel()
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            #if os(macOS)
            NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible } ?? ASPresentationAnchor()
            #else
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
            #endif
        }
    }
}
#endif
