import CommonCrypto
import Foundation
import Observation
import Security

// MARK: App Lock and Profile Lock (#2978, #3000)
// The passcode, how wrong guesses slow down, and when coming back asks again. The app draws the lock screen and asks
// for Face ID / Touch ID; everything here works, and is tested, without either.

/// How long Yingxia can be away before coming back asks again.
public enum AppLockDelay: Int, CaseIterable, Identifiable, Sendable {
    case immediately = 0
    case oneMinute = 60
    case fiveMinutes = 300
    case fifteenMinutes = 900

    public var id: Int { rawValue }
    public var title: String {
        switch self {
        case .immediately: L10n.text("Immediately")
        case .oneMinute: L10n.text("After 1 Minute")
        case .fiveMinutes: L10n.text("After 5 Minutes")
        case .fifteenMinutes: L10n.text("After 15 Minutes")
        }
    }
}

/// The app passcode: 4–6 digits, kept only as a salted PBKDF2-SHA256 hash.
public struct AppPasscode: Codable, Equatable, Sendable {
    public static let lengths = 4...6
    /// Enough to make each guess cost something, without a wait anyone notices on an Apple TV.
    public static let defaultRounds = 60_000
    public let salt: Data
    public let hash: Data
    public let rounds: Int
    /// How many digits it has: the lock screen checks as soon as that many are typed, as the system's does.
    public let length: Int

    public static func isValid(_ code: String) -> Bool {
        lengths.contains(code.count) && code.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// Nil for anything but 4–6 digits. Slow on purpose: make it off the main thread.
    public init?(code: String, rounds: Int = defaultRounds) {
        guard Self.isValid(code), rounds > 0 else { return nil }
        var salt = Data(count: 16)
        let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        guard status == errSecSuccess, let hash = Self.derive(code, salt: salt, rounds: rounds) else { return nil }
        self.salt = salt; self.hash = hash; self.rounds = rounds; length = code.count
    }

    /// Slow on purpose: call it off the main thread.
    public func matches(_ code: String) -> Bool {
        guard code.count == length, let candidate = Self.derive(code, salt: salt, rounds: rounds),
              candidate.count == hash.count else { return false }
        // Every byte is compared, so the time taken says nothing about how close a guess was.
        return zip(candidate, hash).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    static func derive(_ code: String, salt: Data, rounds: Int) -> Data? {
        var key = [UInt8](repeating: 0, count: 32)
        let status = salt.withUnsafeBytes { saltBytes in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), code, code.utf8.count,
                                 saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds), &key, key.count)
        }
        return status == Int32(kCCSuccess) ? Data(key) : nil
    }
}

/// Wrong passcodes in a row, and how long the next try waits: four free tries, then 1, 5, 15, 15 and 60 minutes, as
/// the system's own lock screen does. The right passcode, Face ID or Touch ID starts again.
public struct PasscodeAttempts: Codable, Equatable, Sendable {
    public private(set) var failures = 0
    public private(set) var waitUntil: Date?
    public init() {}

    public static func wait(afterFailures failures: Int) -> TimeInterval {
        switch failures {
        case ..<5: 0
        case 5: 60
        case 6: 300
        case 7, 8: 900
        default: 3600
        }
    }

    /// Seconds before the next try. A clock set back can't stretch the wait past the one the last mistake earned.
    public mutating func remainingWait(now: Date) -> TimeInterval {
        guard let waitUntil else { return 0 }
        let wait = Self.wait(afterFailures: failures), left = waitUntil.timeIntervalSince(now)
        if left <= 0 { self.waitUntil = nil; return 0 }
        if left > wait { self.waitUntil = now.addingTimeInterval(wait); return wait }
        return left
    }

    public mutating func recordFailure(now: Date) {
        failures += 1
        let wait = Self.wait(afterFailures: failures)
        waitUntil = wait > 0 ? now.addingTimeInterval(wait) : nil
    }

    public mutating func reset() { failures = 0; waitUntil = nil }
}

/// When the lock screen shows: at launch, and on coming back after the chosen delay, while something is locked.
public struct AppLockSession: Equatable, Sendable {
    public private(set) var isLocked: Bool
    /// When the app went to the background (on the Mac: when another app came to the front, or the screen slept).
    public private(set) var leftAt: Date?
    public init(locked: Bool) { isLocked = locked }

    /// The earliest time counts: the Mac can resign and then sleep.
    public mutating func left(at date: Date) {
        if leftAt == nil { leftAt = date }
    }

    /// Back in front. `guarded`: whether anything (the app, or the profile that is open) is locked now.
    public mutating func returned(at date: Date, delay: AppLockDelay, guarded: Bool) {
        defer { leftAt = nil }
        guard guarded, !isLocked, let leftAt else { return }
        let away = date.timeIntervalSince(leftAt)
        // A clock set back can't be trusted to mean "just now".
        if away < 0 || away >= TimeInterval(delay.rawValue) { isLocked = true }
    }

    public mutating func lock() { isLocked = true }
    public mutating func unlock() { isLocked = false; leftAt = nil }
}

/// What reading the saved passcode found. `unreadable` (the Keychain refused, as before the first unlock after a
/// restart) must never count as "no passcode": that would open everything it guards.
public enum AppPasscodeLoad: Sendable {
    case found(AppPasscode)
    case missing
    case unreadable
}

public protocol AppPasscodeStore: Sendable {
    func load() -> AppPasscodeLoad
    /// Nil removes it.
    func save(_ passcode: AppPasscode?)
}

/// The Keychain, on this device only: never synced, and never restored from a backup onto another device.
public struct KeychainAppPasscodeStore: AppPasscodeStore {
    let service: String
    public init(service: String = "com.jo32.yingxia.app-lock") { self.service = service }

    public func load() -> AppPasscodeLoad {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = Keychain.copyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return .missing }
        guard status == errSecSuccess, let data = result as? Data else {
            Diagnostics.shared.record(.warning, "app-lock", "keychain read failed status=\(status)")
            return .unreadable
        }
        return (try? JSONDecoder().decode(AppPasscode.self, from: data)).map(AppPasscodeLoad.found) ?? .unreadable
    }

    public func save(_ passcode: AppPasscode?) {
        Keychain.delete(base as CFDictionary)
        guard let passcode, let data = try? JSONEncoder().encode(passcode) else { return }
        var item = base
        item[kSecValueData as String] = data
        // After the first unlock, so a launch in the background (a download, music) can still read it.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = Keychain.add(item as CFDictionary, nil)
        if status != errSecSuccess { Diagnostics.shared.record(.warning, "app-lock", "keychain save failed status=\(status)") }
    }

    private var base: [String: Any] {
        // On the Mac this is the login keychain: the data-protection one needs an entitlement Debug builds lack.
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "passcode",
         kSecAttrSynchronizable as String: false]
    }
}

/// A passcode held in memory, for tests.
public final class MemoryAppPasscodeStore: AppPasscodeStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: AppPasscode?
    /// Makes `load` answer `unreadable`, as a locked Keychain would.
    public var unreadable = false
    public init(_ passcode: AppPasscode? = nil) { stored = passcode }
    public func load() -> AppPasscodeLoad {
        lock.withLock { unreadable ? .unreadable : stored.map(AppPasscodeLoad.found) ?? .missing }
    }
    public func save(_ passcode: AppPasscode?) { lock.withLock { stored = passcode } }
}

/// What is locked, and the one passcode that opens it all. Kept in the main defaults (not a profile's) and never synced.
@MainActor @Observable public final class AppLockSettings {
    public static let shared = AppLockSettings()
    nonisolated static let enabledKey = "appLock.enabled"
    nonisolated static let delayKey = "appLock.delay"
    nonisolated static let profilesKey = "appLock.profiles"
    nonisolated static let cloudFilesKey = "appLock.cloudFiles"
    nonisolated static let lengthKey = "appLock.length"
    nonisolated static let attemptsKey = "appLock.attempts"

    /// Opening the app asks first.
    public private(set) var isAppLockOn: Bool
    public var delay: AppLockDelay {
        didSet { defaults.set(delay.rawValue, forKey: Self.delayKey) }
    }
    /// The ids of the profiles that ask before they open.
    public private(set) var lockedProfiles: Set<String>
    /// Cloud Files asks before it shows the drives (#2442).
    public private(set) var isCloudFilesLocked: Bool
    /// The passcode's number of digits; nil while there is none.
    public private(set) var passcodeLength: Int?
    public private(set) var attempts: PasscodeAttempts
    @ObservationIgnored private var passcode: AppPasscode?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let store: AppPasscodeStore

    public init(defaults: UserDefaults = .standard, store: AppPasscodeStore = KeychainAppPasscodeStore()) {
        self.defaults = defaults; self.store = store
        isAppLockOn = defaults.bool(forKey: Self.enabledKey)
        isCloudFilesLocked = defaults.bool(forKey: Self.cloudFilesKey)
        delay = AppLockDelay(rawValue: defaults.integer(forKey: Self.delayKey)) ?? .immediately
        lockedProfiles = Set(defaults.stringArray(forKey: Self.profilesKey) ?? [])
        attempts = defaults.data(forKey: Self.attemptsKey).flatMap { try? JSONDecoder().decode(PasscodeAttempts.self, from: $0) } ?? PasscodeAttempts()
        let length = defaults.integer(forKey: Self.lengthKey)
        passcodeLength = AppPasscode.lengths.contains(length) ? length : nil
        switch store.load() {
        case .found(let saved):
            passcode = saved
            passcodeLength = saved.length
            // A passcode with nothing locked is one an earlier install left in the Keychain, which outlives the app.
            if !guardsAnything { forgetPasscode() }
        case .missing:
            // Nothing can stay locked without its passcode.
            if guardsAnything || passcodeLength != nil { turnOffEverything() }
        case .unreadable:
            // Stays locked; `check` reads it again.
            if passcodeLength == nil, guardsAnything { passcodeLength = AppPasscode.lengths.upperBound }
        }
    }

    public var hasPasscode: Bool { passcodeLength != nil }
    /// Whether anything asks for the passcode: the app, one profile or more, or Cloud Files.
    public var guardsAnything: Bool { isAppLockOn || !lockedProfiles.isEmpty || isCloudFilesLocked }
    public func isLocked(_ profile: Profile) -> Bool { lockedProfiles.contains(profile.id) }
    /// Whether coming back to the app with this profile open asks first.
    public func guards(_ profile: Profile) -> Bool { isAppLockOn || isLocked(profile) }

    /// A new passcode: the first one, a change, or a reset after the device owner's authentication.
    @discardableResult public func setPasscode(_ code: String) async -> Bool {
        guard let new = await Task.detached(priority: .userInitiated, operation: { AppPasscode(code: code) }).value else { return false }
        setPasscode(new)
        return true
    }

    /// A passcode already hashed.
    public func setPasscode(_ new: AppPasscode) {
        store.save(new)
        passcode = new
        passcodeLength = new.length
        defaults.set(new.length, forKey: Self.lengthKey)
        attempts.reset(); saveAttempts()
    }

    public enum Check: Equatable, Sendable {
        case accepted
        /// Wrong; `remainingWait()` says whether the next try has to wait.
        case rejected
        /// Too many wrong tries: nothing is checked for this many seconds.
        case waiting(TimeInterval)
        /// The Keychain won't give the passcode back yet; no mistake is counted.
        case unavailable
    }

    public func check(_ code: String, now: Date = .now) async -> Check {
        let wait = remainingWait(now: now)
        if wait > 0 { return .waiting(wait) }
        if passcode == nil, case .found(let saved) = store.load() { passcode = saved }
        guard let passcode else { return .unavailable }
        let right = await Task.detached(priority: .userInitiated, operation: { passcode.matches(code) }).value
        if right { attempts.reset() } else { attempts.recordFailure(now: now) }
        saveAttempts()
        return right ? .accepted : .rejected
    }

    /// Seconds before the passcode can be tried again.
    public func remainingWait(now: Date = .now) -> TimeInterval {
        let before = attempts
        let wait = attempts.remainingWait(now: now)
        if attempts != before { saveAttempts() }
        return wait
    }

    /// Face ID, Touch ID or the device's own passcode said it's the owner: wrong guesses before don't count.
    public func ownerAuthenticated() {
        guard attempts != PasscodeAttempts() else { return }
        attempts.reset(); saveAttempts()
    }

    /// Turning it on needs a passcode first. Turning off the last lock forgets the passcode.
    public func setAppLock(_ on: Bool) {
        guard !on || hasPasscode else { return }
        isAppLockOn = on
        defaults.set(on, forKey: Self.enabledKey)
        if !guardsAnything { forgetPasscode() }
    }

    public func setLocked(_ locked: Bool, profile: Profile) {
        guard !locked || hasPasscode else { return }
        if locked { lockedProfiles.insert(profile.id) } else { lockedProfiles.remove(profile.id) }
        defaults.set(lockedProfiles.sorted(), forKey: Self.profilesKey)
        if !guardsAnything { forgetPasscode() }
    }

    public func setCloudFilesLocked(_ locked: Bool) {
        guard !locked || hasPasscode else { return }
        isCloudFilesLocked = locked
        defaults.set(locked, forKey: Self.cloudFilesKey)
        if !guardsAnything { forgetPasscode() }
    }

    private func turnOffEverything() {
        isAppLockOn = false
        isCloudFilesLocked = false
        defaults.removeObject(forKey: Self.cloudFilesKey)
        lockedProfiles = []
        defaults.removeObject(forKey: Self.enabledKey)
        defaults.removeObject(forKey: Self.profilesKey)
        forgetPasscode()
    }

    private func forgetPasscode() {
        store.save(nil)
        passcode = nil
        passcodeLength = nil
        defaults.removeObject(forKey: Self.lengthKey)
        attempts.reset(); saveAttempts()
    }

    private func saveAttempts() {
        if attempts == PasscodeAttempts() { defaults.removeObject(forKey: Self.attemptsKey) }
        else { defaults.set(try? JSONEncoder().encode(attempts), forKey: Self.attemptsKey) }
    }
}
