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

    private func access(_ accounts: Box<CloudDriveAccounts>, asked: Box<[DriveAccessRequest]>, answer: Bool?,
                        variables: Box<[SourceVariable]> = Box([])) -> DriveAccess {
        let defaults = UserDefaults(suiteName: "DriveAccessTests-\(UUID().uuidString)")!
        return DriveAccess(defaults: defaults, storageKey: "grants",
                           loadAccounts: { accounts.value }, saveAccounts: { accounts.value = $0 },
                           ask: { request in asked.value.append(request); return answer },
                           loadVariables: { variables.value })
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

    @Test func ownValuesComeWithEveryCallAndReplaceSignIns() async {
        let accounts = Box(signedIn()), asked = Box<[DriveAccessRequest]>([])
        let variables = Box([SourceVariable(key: "bili_cookie", value: "SESSDATA=all", config: nil),
                             SourceVariable(key: "bili_cookie", value: "SESSDATA=one", config: config.absoluteString),
                             SourceVariable(key: "quark_cookie", value: "__pus=mine", config: nil)])
        let access = access(accounts, asked: asked, answer: true, variables: variables)
        await access.record(config: config.absoluteString, drives: [.quark, .uc], allowed: true)

        #expect(payload(await access.begin(config: config)) == ["bili_cookie": "SESSDATA=one", "quark_cookie": "__pus=mine", "uc_cookie": "__pus=uc"])
        #expect(payload(await access.begin(config: other)) == ["bili_cookie": "SESSDATA=all", "quark_cookie": "__pus=mine"])

        // Source Variables lists what is sent, and what another value replaces.
        let entries = await access.entries(config: config.absoluteString)
        #expect(entries.map(\.key) == ["quark_cookie", "uc_cookie", "bili_cookie", "quark_cookie", "bili_cookie"])
        #expect(entries.map(\.sent) == [false, true, false, true, true])
        #expect(await access.entries(config: other.absoluteString).filter(\.sent).map(\.key) == ["bili_cookie", "quark_cookie"])

        await access.set(config: config.absoluteString, drive: .uc, to: .asks)
        #expect(payload(await access.begin(config: config))["uc_cookie"] == nil)
        await access.set(config: config.absoluteString, drive: .uc, to: .denied)
        #expect(await access.grants().first?.denied == [.uc])
    }

    @Test func variableNamesAndMaskedValues() {
        #expect(SourceVariables.isValidKey("bili_cookie"))
        #expect(SourceVariables.isValidKey("site.token-2"))
        #expect(!SourceVariables.isValidKey(""))
        #expect(!SourceVariables.isValidKey("has space"))
        #expect(!SourceVariables.isValidKey("中文"))
        #expect(!SourceVariables.isValidKey(String(repeating: "a", count: 65)))
        #expect(SourceVariables.masked("short") == "•••••")
        #expect(SourceVariables.masked("__pus=0123456789abcdef") == "__pus=0123…")
        #expect(!SourceVariables.masked("__pus=0123456789abcdef").contains("abcdef"))
    }

    @Test func cookieValuesAreReadFromAHeader() {
        #expect(DriveAccess.cookie("__pus", in: "a=1; __pus=abc; b=2") == "abc")
        #expect(DriveAccess.cookie("__pus", in: "__puss=abc") == nil)
        #expect(DriveAccess.cookie("__pus", in: "__pus=") == nil)
    }
}
