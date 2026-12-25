import Foundation
import Testing
@testable import TVCore

// App Lock and Profile Lock (#2978, #3000): the passcode hash, the growing wait after wrong guesses, and when coming
// back to the app asks again.

@Test func appPasscodeTakesFourToSixDigitsOnly() {
    #expect(AppPasscode.isValid("1234") && AppPasscode.isValid("123456"))
    for code in ["", "123", "1234567", "12a4", "12 34", "１２３４", "١٢٣٤"] {
        #expect(!AppPasscode.isValid(code), "\(code)")
        #expect(AppPasscode(code: code, rounds: 10) == nil)
    }
}

@Test func appPasscodeKeepsOnlyASaltedHash() throws {
    let passcode = try #require(AppPasscode(code: "2580", rounds: 1_000))
    #expect(passcode.length == 4 && passcode.salt.count == 16 && passcode.hash.count == 32)
    #expect(passcode.matches("2580"))
    #expect(!passcode.matches("2581") && !passcode.matches("02580") && !passcode.matches("258"))
    // The same digits hash differently each time, so two devices' records say nothing about each other.
    let again = try #require(AppPasscode(code: "2580", rounds: 1_000))
    #expect(again.salt != passcode.salt && again.hash != passcode.hash && again.matches("2580"))
    // Nothing of the digits is stored.
    let saved = try JSONEncoder().encode(passcode)
    #expect(String(decoding: saved, as: UTF8.self).contains("2580") == false)
    let decoded = try JSONDecoder().decode(AppPasscode.self, from: saved)
    #expect(decoded == passcode && decoded.matches("2580"))
}

@Test func wrongPasscodesWaitLongerEachTime() {
    var attempts = PasscodeAttempts()
    let start = Date(timeIntervalSince1970: 1_000_000)
    for _ in 1...4 { attempts.recordFailure(now: start) }
    #expect(attempts.remainingWait(now: start) == 0)
    let waits: [TimeInterval] = [60, 300, 900, 900, 3600, 3600]
    for wait in waits {
        attempts.recordFailure(now: start)
        #expect(attempts.remainingWait(now: start) == wait)
    }
    #expect(attempts.failures == 10)
    // The wait runs down, then ends.
    #expect(attempts.remainingWait(now: start.addingTimeInterval(600)) == 3000)
    #expect(attempts.remainingWait(now: start.addingTimeInterval(3600)) == 0)
    #expect(attempts.waitUntil == nil && attempts.failures == 10)
    attempts.reset()
    #expect(attempts == PasscodeAttempts())
}

@Test func aClockSetBackCannotStretchTheWait() {
    var attempts = PasscodeAttempts()
    let now = Date(timeIntervalSince1970: 1_000_000)
    for _ in 1...5 { attempts.recordFailure(now: now) }
    let yearEarlier = now.addingTimeInterval(-365 * 86_400)
    #expect(attempts.remainingWait(now: yearEarlier) == 60)
    // From then on it runs from the earlier clock.
    #expect(attempts.remainingWait(now: yearEarlier.addingTimeInterval(30)) == 30)
    #expect(attempts.remainingWait(now: yearEarlier.addingTimeInterval(61)) == 0)
}

@Test func comingBackLocksAfterTheChosenDelay() {
    let left = Date(timeIntervalSince1970: 1_000_000)
    var session = AppLockSession(locked: false)
    // Immediately: any time away.
    session.left(at: left)
    session.returned(at: left, delay: .immediately, guarded: true)
    #expect(session.isLocked)
    session.unlock()
    // After 1 Minute: half a minute away stays open, a minute locks.
    session.left(at: left)
    session.returned(at: left.addingTimeInterval(30), delay: .oneMinute, guarded: true)
    #expect(!session.isLocked && session.leftAt == nil)
    session.left(at: left)
    // The Mac resigns, then sleeps: the first time counts.
    session.left(at: left.addingTimeInterval(50))
    session.returned(at: left.addingTimeInterval(60), delay: .oneMinute, guarded: true)
    #expect(session.isLocked)
    session.unlock()
    // Nothing locked: never.
    session.left(at: left)
    session.returned(at: left.addingTimeInterval(9_999), delay: .immediately, guarded: false)
    #expect(!session.isLocked)
    // A clock set back locks, whatever the delay.
    session.left(at: left)
    session.returned(at: left.addingTimeInterval(-5), delay: .fifteenMinutes, guarded: true)
    #expect(session.isLocked)
    // Back without having left (an alert, Control Center): nothing changes.
    var open = AppLockSession(locked: false)
    open.returned(at: left, delay: .immediately, guarded: true)
    #expect(!open.isLocked)
    #expect(AppLockSession(locked: true).isLocked)
}

/// Settings in their own defaults suite, removed again by `clean`.
@MainActor private struct LockSandbox {
    let name = "app-lock-test-" + UUID().uuidString
    let defaults: UserDefaults
    let keychain = MemoryAppPasscodeStore()
    init() { defaults = UserDefaults(suiteName: name)! }
    func settings() -> AppLockSettings { AppLockSettings(defaults: defaults, store: keychain) }
    func clean() { defaults.removePersistentDomain(forName: name) }
}

@Test @MainActor func appLockNeedsAPasscodeAndForgetsItWithTheLastLock() async throws {
    let sandbox = LockSandbox()
    defer { sandbox.clean() }
    let settings = sandbox.settings()
    #expect(!settings.guardsAnything && !settings.hasPasscode)
    settings.setAppLock(true)
    #expect(!settings.isAppLockOn, "no passcode yet")
    #expect(await settings.setPasscode("12345"))
    settings.setAppLock(true)
    settings.delay = .fiveMinutes
    let kid = Profile(name: "Kid")
    settings.setLocked(true, profile: kid)
    #expect(settings.guards(kid) && settings.guards(.main) && settings.passcodeLength == 5)
    // All of it outlasts the app.
    let again = sandbox.settings()
    #expect(again.isAppLockOn && again.delay == .fiveMinutes && again.isLocked(kid) && !again.isLocked(.main))
    #expect(await again.check("12345") == .accepted)
    // The profile's lock keeps the passcode after App Lock goes off.
    again.setAppLock(false)
    #expect(again.hasPasscode && again.guards(kid) && !again.guards(.main))
    again.setLocked(false, profile: kid)
    #expect(!again.hasPasscode && !again.guardsAnything)
    guard case .missing = sandbox.keychain.load() else { Issue.record("passcode kept"); return }
}

/// Cloud Files' lock keeps the passcode while it needs it, and never outlives it (#2442).
@Test @MainActor func cloudFilesLockNeedsAPasscodeAndGoesWithIt() async throws {
    let sandbox = LockSandbox()
    defer { sandbox.clean() }
    let settings = sandbox.settings()
    settings.setCloudFilesLocked(true)
    #expect(!settings.isCloudFilesLocked, "no passcode yet")
    #expect(await settings.setPasscode("1234"))
    settings.setAppLock(true)
    settings.setCloudFilesLocked(true)
    // It is no lock on the app or a profile.
    settings.setAppLock(false)
    #expect(settings.hasPasscode && settings.isCloudFilesLocked && !settings.guards(.main))
    #expect(sandbox.settings().isCloudFilesLocked)
    // With the passcode gone from the Keychain, the drives open again.
    let passcode = sandbox.keychain.load()
    sandbox.keychain.save(nil)
    #expect(!sandbox.settings().isCloudFilesLocked)
    guard case .found(let saved) = passcode else { Issue.record("no passcode saved"); return }
    sandbox.keychain.save(saved)
    settings.setCloudFilesLocked(false)
    #expect(!settings.hasPasscode)
}

@Test @MainActor func wrongPasscodesAreCountedAndOutlastTheApp() async throws {
    let sandbox = LockSandbox()
    defer { sandbox.clean() }
    let settings = sandbox.settings()
    #expect(await settings.setPasscode("2468"))
    settings.setAppLock(true)
    let now = Date()
    for _ in 1...4 { #expect(await settings.check("1111", now: now) == .rejected) }
    #expect(settings.remainingWait(now: now) == 0)
    #expect(await settings.check("1111", now: now) == .rejected)
    #expect(settings.remainingWait(now: now) == 60)
    // Even the right passcode waits.
    #expect(await settings.check("2468", now: now) == .waiting(60))
    #expect(sandbox.settings().attempts.failures == 5)
    // Face ID or Touch ID clears the count.
    settings.ownerAuthenticated()
    #expect(settings.remainingWait(now: now) == 0 && sandbox.settings().attempts.failures == 0)
    #expect(await settings.check("2468", now: now) == .accepted)
}

@Test @MainActor func aLeftoverOrMissingPasscodeNeverOpensWhatItGuards() async throws {
    // A passcode an earlier install left in the Keychain, with nothing locked now, is dropped.
    let leftover = LockSandbox()
    defer { leftover.clean() }
    leftover.keychain.save(AppPasscode(code: "1234", rounds: 10))
    #expect(!leftover.settings().hasPasscode)
    guard case .missing = leftover.keychain.load() else { Issue.record("leftover kept"); return }

    // A Keychain that can't be read yet (before the first unlock) keeps everything locked.
    let sandbox = LockSandbox()
    defer { sandbox.clean() }
    let settings = sandbox.settings()
    #expect(await settings.setPasscode("1234"))
    settings.setAppLock(true)
    sandbox.keychain.unreadable = true
    let locked = sandbox.settings()
    #expect(locked.isAppLockOn && locked.hasPasscode)
    #expect(await locked.check("1234") == .unavailable && locked.attempts.failures == 0)
    sandbox.keychain.unreadable = false
    #expect(await locked.check("1234") == .accepted)

    // With the passcode really gone, nothing could ever unlock: the locks go too.
    sandbox.keychain.save(nil)
    let gone = sandbox.settings()
    #expect(!gone.guardsAnything && !gone.hasPasscode)
}
