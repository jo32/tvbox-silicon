import Foundation
import Testing
@testable import TVCore

/// Per-subscription drive sign-in permission (`DriveAccess`): what a call carries, what asking records, what a
/// source may renew.
struct DriveAccessTests {
    private final class Box<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value
        init(_ value: Value) { stored = value }
        var value: Value {
            get { lock.lock(); defer { lock.unlock() }; return stored }
            set { lock.lock(); defer { lock.unlock() }; stored = newValue }
        }
    }

    private let config = URL(string: "https://example.com/sub.json")!
    private let other = URL(string: "https://example.org/other.json")!

    private func access(_ accounts: Box<CloudDriveAccounts>, asked: Box<[DriveAccessRequest]>, answer: Bool?) -> DriveAccess {
        let defaults = UserDefaults(suiteName: "DriveAccessTests-\(UUID().uuidString)")!
        return DriveAccess(defaults: defaults, storageKey: "grants",
                           loadAccounts: { accounts.value }, saveAccounts: { accounts.value = $0 },
                           ask: { request in asked.value.append(request); return answer })
    }

    private func signedIn() -> CloudDriveAccounts {
        var accounts = CloudDriveAccounts()
        accounts.quarkCookie = "__pus=account; __puus=old"
        accounts.ucCookie = "__pus=uc"
        return accounts
    }

    private func payload(_ call: DriveCall) -> [String: String] {
        guard case .object(let fields) = call.payload else { return [:] }
        return fields.compactMapValues { if case .string(let text) = $0 { text } else { nil } }
    }

    @Test func aNewSubscriptionGetsNothingAndAsksOnce() async {
        let accounts = Box(signedIn()), asked = Box<[DriveAccessRequest]>([])
        let access = access(accounts, asked: asked, answer: true)
        let call = await access.begin(config: config)
        #expect(payload(call).isEmpty)
        call.absorb(["driveRequests": .array([.string("quark_cookie")])])
        #expect(await access.finish(call, source: "Spider"))
        #expect(asked.value.map(\.drives) == [[.quark]])
        #expect(asked.value.first?.source == "Spider")

        let again = await access.begin(config: config)
        #expect(payload(again) == ["quark_cookie": "__pus=account; __puus=old"])
        // Allowed for this subscription only, and only the drive it asked for.
        #expect(payload(await access.begin(config: other)).isEmpty)
        again.absorb(["driveRequests": .array([.string("quark_cookie")])])
        #expect(await access.finish(again, source: "Spider") == false)
        #expect(asked.value.count == 1)
    }

    @Test func aRefusalIsRememberedAndRevokingAsksAgain() async {
        let accounts = Box(signedIn()), asked = Box<[DriveAccessRequest]>([])
        let access = access(accounts, asked: asked, answer: false)
        let call = await access.begin(config: config)
        call.absorb(["driveRequests": .array([.string("uc_cookie")])])
        #expect(await access.finish(call, source: "Spider") == false)
        #expect(await access.grants().map(\.denied) == [[.uc]])

        let next = await access.begin(config: config)
        next.absorb(["driveRequests": .array([.string("uc_cookie")])])
        _ = await access.finish(next, source: "Spider")
        #expect(asked.value.count == 1)

        await access.revoke(config: config.absoluteString)
        #expect(await access.grants().isEmpty)
        let later = await access.begin(config: config)
        later.absorb(["driveRequests": .array([.string("uc_cookie")])])
        _ = await access.finish(later, source: "Spider")
        #expect(asked.value.count == 2)
    }

    @Test func drivesWithoutASignInAndUnansweredQuestionsRecordNothing() async {
        let accounts = Box(CloudDriveAccounts()), asked = Box<[DriveAccessRequest]>([])
        let access = access(accounts, asked: asked, answer: true)
        let call = await access.begin(config: config)
        call.absorb(["driveRequests": .array([.string("quark_cookie"), .string("not_a_drive")])])
        #expect(await access.finish(call, source: "Spider") == false)
        #expect(asked.value.isEmpty)

        let dismissed = self.access(Box(signedIn()), asked: asked, answer: nil)
        let later = await dismissed.begin(config: config)
        later.absorb(["driveRequests": .array([.string("quark_cookie")])])
        #expect(await dismissed.finish(later, source: "Spider") == false)
        #expect(await dismissed.grants().isEmpty)
    }

    @Test func onlyTheSameAccountsRenewedSignInIsKept() async {
        let accounts = Box(signedIn()), asked = Box<[DriveAccessRequest]>([])
        let access = access(accounts, asked: asked, answer: true)
        await access.record(config: config.absoluteString, drives: [.quark], allowed: true)

        let other = await access.begin(config: config)
        other.absorb(["driveUpdates": .object(["quark_cookie": .string("__pus=someone-else; __puus=x")])])
        _ = await access.finish(other, source: "Spider")
        #expect(accounts.value.quarkCookie == "__pus=account; __puus=old")

        let renewed = await access.begin(config: config)
        renewed.absorb(["driveUpdates": .object(["quark_cookie": .string("__pus=account; __puus=new")])])
        _ = await access.finish(renewed, source: "Spider")
        #expect(accounts.value.quarkCookie == "__pus=account; __puus=new")

        // A drive the subscription may not read can't be written either.
        let uc = await access.begin(config: config)
        uc.absorb(["driveUpdates": .object(["uc_cookie": .string("__pus=uc; extra=1")])])
        _ = await access.finish(uc, source: "Spider", asking: false)
        #expect(accounts.value.ucCookie == "__pus=uc")
    }

    @Test func cookieValuesAreReadFromAHeader() {
        #expect(DriveAccess.cookie("__pus", in: "a=1; __pus=abc; b=2") == "abc")
        #expect(DriveAccess.cookie("__pus", in: "__puss=abc") == nil)
        #expect(DriveAccess.cookie("__pus", in: "__pus=") == nil)
    }
}
