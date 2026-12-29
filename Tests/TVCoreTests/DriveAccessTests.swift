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
                        variables: Box<[SourceVariable]> = Box([]), cookies: Box<[SourceCookie]> = Box([]),
                        member: Box<YingxiaMember?> = Box(nil)) -> DriveAccess {
        let defaults = UserDefaults(suiteName: "DriveAccessTests-\(UUID().uuidString)")!
        return DriveAccess(defaults: defaults, storageKey: "grants",
                           loadAccounts: { accounts.value }, saveAccounts: { accounts.value = $0 },
                           ask: { request in asked.value.append(request); return answer },
                           loadVariables: { variables.value }, loadCookies: { cookies.value }, loadMember: { member.value })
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

    @Test func theYingxiaAccountIsItsOwnQuestion() async {
        let accounts = Box(signedIn()), asked = Box<[DriveAccessRequest]>([])
        let member = Box<YingxiaMember?>(YingxiaMember(tier: .pro, points: 1234, telegramID: "777", skus: ["ifdian-pro-1", "ifdian-pro-2"]))
        let variables = Box([SourceVariable(key: "yingxia_tier", value: "pro", config: nil)])
        let access = access(accounts, asked: asked, answer: true, variables: variables, member: member)
        let call = await access.begin(config: config)
        // A viewer's own value can't stand in for the account's.
        #expect(payload(call).isEmpty)
        call.absorb(["driveRequests": .array([.string("quark_cookie"), .string("yingxia_tier"), .string("yingxia_skus")])])
        #expect(await access.finish(call, source: "Spider"))
        #expect(asked.value.map(\.drives) == [[.quark], [.yingxia]])
        #expect(asked.value.map(\.isAccount) == [false, true])

        let again = payload(await access.begin(config: config))
        #expect(again["yingxia_tier"] == "pro" && again["yingxia_points"] == "1234" && again["yingxia_telegram_id"] == "777")
        #expect(again["yingxia_skus"] == "ifdian-pro-1,ifdian-pro-2")
        #expect(again["quark_cookie"] != nil)
        // Only for that subscription; and the account can't be renewed through `ENV.set`.
        #expect(payload(await access.begin(config: other)).isEmpty)
        let renew = await access.begin(config: config)
        renew.absorb(["driveUpdates": .object(["yingxia_tier": .string("normal")])])
        _ = await access.finish(renew, source: "Spider")
        #expect(payload(await access.begin(config: config))["yingxia_tier"] == "pro")

        // A normal member with nothing bought and no Telegram: those keys aren't sent, and reading them asks nothing.
        member.value = YingxiaMember(tier: .normal, points: 0, telegramID: nil, skus: [])
        let plain = await access.begin(config: config)
        #expect(payload(plain)["yingxia_tier"] == "normal" && payload(plain)["yingxia_points"] == "0")
        #expect(payload(plain)["yingxia_telegram_id"] == nil && payload(plain)["yingxia_skus"] == nil)
    }

    @Test func signedOutTheAccountKeysAskNothing() async {
        let accounts = Box(CloudDriveAccounts()), asked = Box<[DriveAccessRequest]>([])
        let access = access(accounts, asked: asked, answer: true)
        let call = await access.begin(config: config)
        call.absorb(["driveRequests": .array([.string("yingxia_tier")])])
        #expect(await access.finish(call, source: "Spider") == false)
        #expect(asked.value.isEmpty)
        #expect(DriveAccess.isAccountKey("yingxia_points") && !DriveAccess.isAccountKey("quark_cookie") && !DriveAccess.isAccountKey("yingxia"))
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

    @Test func revokingConfigsForgetsOnlyThoseSubscriptions() async {
        let accounts = Box(signedIn()), asked = Box<[DriveAccessRequest]>([])
        let access = access(accounts, asked: asked, answer: true)
        for url in [config, other] {
            let call = await access.begin(config: url)
            call.absorb(["driveRequests": .array([.string("quark_cookie")])])
            _ = await access.finish(call, source: "Spider")
        }
        #expect(await access.grants().count == 2)
        await access.revoke(configs: [config.absoluteString])
        #expect(await access.grants().map(\.config) == [other.absoluteString])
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

    @Test func pastedCookiesAreReadInEveryShape() throws {
        func pairs(_ cookies: [PastedCookie]) -> [String] { cookies.map { "\($0.domain) \($0.name)=\($0.value)" } }
        // Pairs split by ; and new lines, a Cookie header, the site from an address.
        #expect(pairs(try SourceCookies.parse("Cookie: a=1; b=2\nc=3", site: "https://www.Haijiao.com/home")) ==
                ["haijiao.com a=1", "haijiao.com b=2", "haijiao.com c=3"])
        // A line's own site; attributes aren't cookies; a later value of a name wins.
        #expect(pairs(try SourceCookies.parse("api.example.org token=x; Path=/\nSet-Cookie: sid=9; Path=/; HttpOnly\nsid=10", site: "example.com")) ==
                ["api.example.org token=x", "example.com sid=10"])
        // cookies.txt, HttpOnly lines included.
        let file = "# Netscape HTTP Cookie File\n.bilibili.com\tTRUE\t/\tFALSE\t1767225600\tSESSDATA\tabc\n#HttpOnly_.bilibili.com\tTRUE\t/\tTRUE\t0\tbili_jct\tdef"
        #expect(pairs(try SourceCookies.parse(file, site: nil)) == ["bilibili.com SESSDATA=abc", "bilibili.com bili_jct=def"])
        // Browser extension exports: a list with domains, or names to values.
        #expect(pairs(try SourceCookies.parse(#"[{"name":"uid","value":"1","domain":".haijiao.com"},{"name":"n","value":2}]"#, site: "x.com")) ==
                ["haijiao.com uid=1", "x.com n=2"])
        #expect(pairs(try SourceCookies.parse(#"{"b":"2","a":"1"}"#, site: "x.com")) == ["x.com a=1", "x.com b=2"])
        #expect(throws: SourceCookieInputError.noSite) { try SourceCookies.parse("a=1", site: "") }
        #expect(throws: SourceCookieInputError.noCookies) { try SourceCookies.parse("hello", site: "x.com") }

        #expect(SourceCookies.domain("https://www.haijiao.com:8443/a?b") == "haijiao.com")
        #expect(SourceCookies.domain(".bilibili.com") == "bilibili.com")
        #expect(SourceCookies.domain("www.com") == "www.com")
        #expect(SourceCookies.domain("127.0.0.1") == "127.0.0.1")
        #expect(SourceCookies.domain("not a site") == nil)
    }

    @Test func pastingMergesAndEveryCallCarriesTheCookies() async throws {
        var saved = SourceCookies.merge(try SourceCookies.parse("a=1; b=2", site: "haijiao.com"), into: [], config: nil)
        saved = SourceCookies.merge(try SourceCookies.parse("b=3; c=4", site: "haijiao.com"), into: saved, config: nil)
        #expect(saved.map { "\($0.name)=\($0.value)" } == ["a=1", "b=3", "c=4"])
        saved = SourceCookies.merge(try SourceCookies.parse("a=own\napi.haijiao.com a=api", site: "haijiao.com"), into: saved, config: config.absoluteString)
        #expect(saved.count == 5)
        #expect(SourceCookies.sites(in: saved, config: nil) == ["haijiao.com"])
        #expect(SourceCookies.sites(in: saved, config: config.absoluteString) == ["api.haijiao.com", "haijiao.com"])

        let asked = Box<[DriveAccessRequest]>([])
        let access = access(Box(CloudDriveAccounts()), asked: asked, answer: nil, cookies: Box(saved))
        func sent(_ config: URL) async throws -> [[String]] {
            let packed = try #require(payload(await access.begin(config: config))[SourceCookies.payloadKey])
            return try #require(try JSONSerialization.jsonObject(with: Data(packed.utf8)) as? [[String]])
        }
        // The subscription's own cookie over the one for all; a site before its subdomains.
        #expect(try await sent(config) == [["haijiao.com", "a", "own"], ["haijiao.com", "b", "3"], ["haijiao.com", "c", "4"], ["api.haijiao.com", "a", "api"]])
        #expect(try await sent(other) == [["haijiao.com", "a", "1"], ["haijiao.com", "b", "3"], ["haijiao.com", "c", "4"]])
        #expect(asked.value.isEmpty)
        // Not a Source Variable: Source Variables doesn't list it.
        #expect(await access.entries(config: config.absoluteString).isEmpty)
    }

    @Test func subscriptionAuthModeClassifiesUnifiedConfigCenterAndMixed() {
        let js = Site(key: "js", name: "JS Source", type: 3, api: "spider.js", raw: [:])
        let py = Site(key: "py", name: "Py Source", type: 3, api: "spider.py", raw: [:])
        let jar = Site(key: "jar", name: "JAR Source", type: 3, api: "csp_Demo", raw: [:])
        let jarConfig = Site(key: "jar_cfg", name: "我的云盘┃配置中心", type: 3, api: "csp_Config", raw: [:])
        let catPaw = Site(key: "cat", name: "CatPaw Source", type: 3, api: "https://example.com/index.js", raw: ["catPawOpen": .string("/spider/demo/3")])
        let catPawConfig = Site(key: "catpaw_config", name: "CatPawOpen", type: 3, api: "https://example.com/index.js", raw: ["catPawOpen": .string("")])
        let api = Site(key: "api", name: "API Source", type: 1, api: "https://example.com/api", raw: [:])
        let builtIn = Site(key: "builtin.files.demo", name: "Cloud Files", type: 3, api: "cloudFiles", raw: [:])

        #expect(SubscriptionAuthMode.mode(for: []) == nil)
        #expect(SubscriptionAuthMode.mode(for: [api, builtIn]) == nil)
        #expect(SubscriptionAuthMode.mode(for: [js, py, api]) == .unified)
        #expect(SubscriptionAuthMode.mode(for: [jar, jarConfig]) == .configCenter)
        #expect(SubscriptionAuthMode.mode(for: [catPaw, catPawConfig]) == .configCenter)
        #expect(SubscriptionAuthMode.mode(for: [js, jar, jarConfig]) == .mixed)
        // JAR sources without a Config Center have none to send the viewer to.
        #expect(SubscriptionAuthMode.mode(for: [jar]) == nil)
        #expect(SubscriptionAuthMode.mode(for: [js, jar]) == .unified)
        #expect(SubscriptionAuthMode.mode(for: [py, catPaw]) == .mixed)

        #expect(SubscriptionAuthMode.configCenterSite(in: [catPaw, catPawConfig])?.key == "catpaw_config")
        #expect(SubscriptionAuthMode.configCenterSite(in: [jar, jarConfig])?.key == "jar_cfg")
        #expect(SubscriptionAuthMode.configCenterSite(in: [js, py, jar]) == nil)
    }

    @Test func tvTokensAreGrantedPerSubscriptionAndReadOnly() async {
        let tvJSON = #"{"access_token":"a","refresh_token":"r","device_id":"d","start_time":1,"expires_in":604800}"#
        let defaults = UserDefaults(suiteName: "DriveAccessTests-\(UUID().uuidString)")!
        let asked = Box<[DriveAccessRequest]>([])
        let access = DriveAccess(defaults: defaults, storageKey: "grants",
                                 loadAccounts: { CloudDriveAccounts() }, saveAccounts: { _ in },
                                 ask: { request in asked.value.append(request); return true },
                                 loadTV: { $0 == .uc ? tvJSON : nil })
        let call = await access.begin(config: config)
        #expect(payload(call).isEmpty)
        call.absorb(["driveRequests": .array([.string("uc_tv_token")])])
        #expect(await access.finish(call, source: "Spider"))
        #expect(asked.value.map(\.drives) == [[.ucTV]])
        #expect(payload(await access.begin(config: config))["uc_tv_token"] == tvJSON)
        #expect(payload(await access.begin(config: other)).isEmpty)
        // A source cannot overwrite the TV sign-in through ENV.set; its refresh token rotates in Keychain only.
        let renew = await access.begin(config: config)
        renew.absorb(["driveUpdates": .object(["uc_tv_token": .string("stolen")])])
        _ = await access.finish(renew, source: "Spider")
        #expect(payload(await access.begin(config: config))["uc_tv_token"] == tvJSON)
        await access.revoke(config: config.absoluteString, drive: .ucTV)
        #expect(payload(await access.begin(config: config))["uc_tv_token"] == nil)
    }
}
