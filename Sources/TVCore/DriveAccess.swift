import Foundation
import Observation

/// A cloud drive whose sign-in a source reads through `ENV` (`self.env` in Python, `ENV` in JavaScript and CatPaw
/// bundles). Sources ask by key (`DriveAccess.keys`); the viewer allows each drive for each subscription once.
public enum DriveKind: String, CaseIterable, Codable, Sendable, Comparable {
    case quark, uc, aliyun, baidu, pan115, tianyi, pan123, yun139
    /// The TV-app OAuth sign-ins used for original quality; granted separately from the web cookies.
    case ucTV, quarkTV
    /// Not a drive: the viewer's Yingxia account (`yingxia_*` keys, `YingxiaMember`), asked about the same way.
    case yingxia

    public static func < (lhs: Self, rhs: Self) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }

    public var name: String {
        switch self {
        case .quark: L10n.text("Quark")
        case .uc: "UC"
        case .aliyun: L10n.text("Aliyun Drive")
        case .baidu: L10n.text("Baidu Netdisk")
        case .pan115: L10n.text("115 Cloud")
        case .tianyi: L10n.text("Tianyi Cloud")
        case .pan123: L10n.text("123pan")
        case .yun139: L10n.text("China Mobile Cloud")
        case .ucTV: L10n.text("UC TV")
        case .quarkTV: L10n.text("Quark TV")
        case .yingxia: L10n.text("Yingxia Account")
        }
    }

    /// "Quark, UC and Baidu Netdisk" style list.
    public static func names(_ drives: [DriveKind]) -> String {
        let names = drives.sorted().map(\.name)
        guard names.count > 1 else { return names.first ?? "" }
        return L10n.text("%@ and %@", names.dropLast().joined(separator: L10n.text(", ")), names.last!)
    }
}

/// One `ENV` key a source reads a sign-in by. The names are drpy-node's where it has one (`quark_cookie`,
/// `uc_cookie`, `ali_token`, `baidu_cookie`), so its sources run unchanged. Keep in step with
/// Runtime/PythonHost/base/spider.py, Sources/TVCore/ScriptAssets/tvbox/prelude.js, Runtime/ScriptHost/host.mjs
/// and Runtime/NodeHost/worker.mjs.
public struct DriveKey: Sendable {
    public let name: String
    public let drive: DriveKind
    let read: @Sendable (CloudDriveAccounts) -> String
    /// How a refreshed value is kept; nil for a key a source can't update.
    let write: (@Sendable (inout CloudDriveAccounts, String) -> Void)?
    /// The cookie that names the account. A refreshed value is kept only when it still names the same one: a source
    /// may renew the sign-in it was given, but never swap in another account.
    let account: String?
    /// For a `yingxia_*` key: its value from the signed-in account, in place of `read`.
    let fromMember: (@Sendable (YingxiaMember) -> String)?
    /// For a TV-app OAuth key: read from `QuarkTV`, not from the `accounts.json` plugin file copy.
    let tvService: QuarkTV.Service?

    init(name: String, drive: DriveKind, read: @escaping @Sendable (CloudDriveAccounts) -> String,
         write: (@Sendable (inout CloudDriveAccounts, String) -> Void)?, account: String?) {
        self.name = name; self.drive = drive; self.read = read; self.write = write; self.account = account
        fromMember = nil; tvService = nil
    }

    init(member name: String, _ value: @escaping @Sendable (YingxiaMember) -> String) {
        self.name = name; drive = .yingxia; read = { _ in "" }; write = nil; account = nil; fromMember = value; tvService = nil
    }

    init(tv name: String, drive: DriveKind, service: QuarkTV.Service) {
        self.name = name; self.drive = drive; read = { _ in "" }; write = nil; account = nil
        fromMember = nil; tvService = service
    }

    /// What the app holds under this key; '' for none (signed out, no sign-in for that drive).
    func value(_ accounts: CloudDriveAccounts, _ member: YingxiaMember?,
               _ loadTV: @Sendable (QuarkTV.Service) -> String?) -> String {
        let value = fromMember.map { from in member.map(from) ?? "" }
            ?? tvService.map { loadTV($0) ?? "" }
            ?? read(accounts)
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The signed-in Yingxia account as a source may see it, under the `yingxia_*` keys, once the viewer allows the
/// subscription (`DriveKind.yingxia`). The app's AccountStore keeps `current` up to date; nil while signed out, when
/// the keys read '' and nothing is asked. Values are what the app knows, so a source can't treat them as proof.
public struct YingxiaMember: Sendable, Equatable {
    public enum Tier: String, Sendable {
        case pro, core, normal
    }
    public var tier: Tier
    public var points: Int
    /// The numeric Telegram user ID, when Telegram is linked.
    public var telegramID: String?
    /// The SKU IDs of the Pro bought (yingxia-accounts src/skus.ts): `ifdian-pro-1`, `ifdian-pro-2`, `telegram-stars`.
    public var skus: [String]

    public init(tier: Tier, points: Int, telegramID: String?, skus: [String]) {
        self.tier = tier; self.points = points; self.telegramID = telegramID; self.skus = skus
    }

    private final class Holder: @unchecked Sendable {
        let lock = NSLock()
        var member: YingxiaMember?
    }
    private static let holder = Holder()
    public static var current: YingxiaMember? {
        get { holder.lock.lock(); defer { holder.lock.unlock() }; return holder.member }
        set { holder.lock.lock(); defer { holder.lock.unlock() }; holder.member = newValue }
    }
}

/// A subscription's answer for one drive.
public enum DriveAnswer: String, CaseIterable, Sendable {
    case allowed, denied
    /// No answer yet: the source's first read asks.
    case asks
}

/// One value `ENV` holds for a subscription (Source Variables).
public struct SourceVariableEntry: Identifiable, Sendable {
    public enum Origin: Sendable {
        case drive(DriveKind, DriveAnswer)
        case custom(SourceVariable)
    }
    public let key: String
    public let value: String
    public let origin: Origin
    /// Whether sources get it: an allowed sign-in or the viewer's own value that no other value replaces.
    public let sent: Bool
    public var id: String {
        switch origin {
        case .drive: "drive:" + key
        case .custom(let variable): variable.id.uuidString
        }
    }
}

/// A subscription's answers: the drives its sources may read, and the ones the viewer refused.
public struct DriveGrant: Codable, Hashable, Identifiable, Sendable {
    /// The subscription's address.
    public var config: String
    /// Its name when the viewer answered, for Settings.
    public var name: String
    public var allowed: Set<DriveKind>
    public var denied: Set<DriveKind>
    public var id: String { config }
}

/// What a source read and wrote through `ENV` during one call. `Catalog` starts one for each call of a Python or
/// JavaScript source; the hosts pass its `payload` with the call and hand the answer's report to `absorb`.
public final class DriveCall: @unchecked Sendable {
    public let config: String
    let values: [String: String]
    private let lock = NSLock()
    private var requested: Set<String> = []
    private var updates: [String: String] = [:]

    init(config: String, values: [String: String]) {
        self.config = config
        self.values = values
    }

    /// The sign-ins this subscription may read, by key: all the source gets.
    public var payload: JSONValue { .object(values.mapValues(JSONValue.string)) }

    /// Takes `driveRequests` (keys read without a value) and `driveUpdates` (keys written) from a host's answer.
    public func absorb(_ envelope: [String: JSONValue]) {
        lock.lock(); defer { lock.unlock() }
        if case .array(let keys)? = envelope["driveRequests"] {
            for case .string(let key) in keys where DriveAccess.key(key) != nil { requested.insert(key) }
        }
        if case .object(let fields)? = envelope["driveUpdates"] {
            for (key, value) in fields where DriveAccess.key(key) != nil {
                if case .string(let text) = value { updates[key] = text }
            }
        }
    }

    var report: (requested: Set<String>, updates: [String: String]) {
        lock.lock(); defer { lock.unlock() }
        return (requested, updates)
    }
}

/// The question the app shows when a source first reads a drive's sign-in.
public struct DriveAccessRequest: Identifiable, Equatable, Sendable {
    public let id: String
    /// The subscription's address and name.
    public let config: String
    public let name: String
    /// The source that asked.
    public let source: String
    public let drives: [DriveKind]
    /// The question about a music extension (`MusicExtensionAccess`): `config` is its ID, `name` its name, and it asks
    /// for the viewer's Source Variables and cookies for all subscriptions, not a drive.
    public var isMusicExtension = false
    /// The question about the Yingxia account (`yingxia_*` keys), which is asked on its own.
    public var isAccount: Bool { drives == [.yingxia] }
}

/// Which subscriptions may read the app's cloud-drive sign-ins (Settings › Cloud Drive Accounts).
///
/// A Python or JavaScript source asks for a sign-in by key, and gets only those its subscription was allowed: each
/// call carries just those values, never the accounts file. A key read without an answer comes back with the call;
/// the app then asks the viewer once for that subscription and drive, keeps the answer, and runs the call again when
/// the drive was allowed. JAR and CatPaw sources keep their own sign-ins as before (`CloudDriveBridge`, the bundles'
/// config centers); `ENV` is there for them too, under the same answers, and a granted `uc_tv_token` / `quark_tv_token`
/// is additionally given to JAR sources as their profile's `external/TVBox` token file (`TVTokenShare`).
public actor DriveAccess {
    public static let shared = DriveAccess()
    /// The call under way in this task: the hosts read it to pass the sign-ins and report what the source asked for.
    @TaskLocal public static var call: DriveCall?
    /// Posted when an answer is kept or revoked.
    public static let changed = Notification.Name("DriveAccessChanged")

    public static let keys: [DriveKey] = [
        DriveKey(name: "quark_cookie", drive: .quark, read: { $0.quarkCookie }, write: { $0.quarkCookie = $1 }, account: "__pus"),
        DriveKey(name: "quark_service_ticket", drive: .quark, read: { $0.quarkServiceTicket ?? "" }, write: nil, account: nil),
        DriveKey(name: "uc_cookie", drive: .uc, read: { $0.ucCookie }, write: { $0.ucCookie = $1 }, account: "__pus"),
        DriveKey(name: "uc_token", drive: .uc, read: { $0.ucToken }, write: nil, account: nil),
        DriveKey(name: "ali_token", drive: .aliyun, read: { $0.token }, write: nil, account: nil),
        DriveKey(name: "baidu_cookie", drive: .baidu, read: { $0.baiduCookie ?? "" }, write: { $0.baiduCookie = $1 }, account: "BDUSS"),
        DriveKey(name: "pan115_cookie", drive: .pan115, read: { $0.pan115Cookie ?? "" }, write: { $0.pan115Cookie = $1 }, account: "UID"),
        DriveKey(name: "tianyi_token", drive: .tianyi, read: { $0.tianyiToken ?? "" }, write: nil, account: nil),
        DriveKey(name: "pan123_token", drive: .pan123, read: { $0.pan123Token ?? "" }, write: nil, account: nil),
        DriveKey(name: "yun139_authorization", drive: .yun139, read: { $0.yun139Authorization ?? "" }, write: nil, account: nil),
        // Original-quality TV OAuth tokens: read-only, kept in their own Keychain item and granted per subscription.
        DriveKey(tv: "uc_tv_token", drive: .ucTV, service: .uc),
        DriveKey(tv: "quark_tv_token", drive: .quarkTV, service: .quark),
        // The Yingxia account: one question covers all four. Read-only; the viewer's own values can't stand in for them.
        DriveKey(member: "yingxia_tier") { $0.tier.rawValue },
        DriveKey(member: "yingxia_points") { String($0.points) },
        DriveKey(member: "yingxia_telegram_id") { $0.telegramID ?? "" },
        DriveKey(member: "yingxia_skus") { $0.skus.joined(separator: ",") },
    ]
    public static func key(_ name: String) -> DriveKey? { keys.first { $0.name == name } }

    /// Python and JavaScript sources from subscriptions read sign-ins through this. Yingxia's own sources are the
    /// app's code; JAR sources keep their own sign-ins.
    public static func applies(to site: Site) -> Bool {
        !site.isBuiltIn && (site.runtime == .python || site.runtime == .javascript)
    }

    private let defaults: UserDefaults
    private let storageKey: String
    private let loadAccounts: @Sendable () -> CloudDriveAccounts
    private let saveAccounts: @Sendable (CloudDriveAccounts) throws -> Void
    private let ask: @Sendable (DriveAccessRequest) async -> Bool?
    private let loadVariables: @Sendable () -> [SourceVariable]
    private let loadCookies: @Sendable () -> [SourceCookie]
    private let loadMember: @Sendable () -> YingxiaMember?
    private let loadTV: @Sendable (QuarkTV.Service) -> String?
    private var cache: [String: DriveGrant]?
    private var asking: [String: Task<Bool?, Never>] = [:]

    init(defaults: UserDefaults = .standard, storageKey: String = "driveAccessGrants",
         loadAccounts: @escaping @Sendable () -> CloudDriveAccounts = { (try? CloudDriveAccounts.load()) ?? CloudDriveAccounts() },
         saveAccounts: @escaping @Sendable (CloudDriveAccounts) throws -> Void = { try $0.save() },
         ask: @escaping @Sendable (DriveAccessRequest) async -> Bool? = { await DriveAccessPrompt.ask($0) },
         loadVariables: @escaping @Sendable () -> [SourceVariable] = { (try? SourceVariables.load()) ?? [] },
         loadCookies: @escaping @Sendable () -> [SourceCookie] = { (try? SourceCookies.load()) ?? [] },
         loadMember: @escaping @Sendable () -> YingxiaMember? = { YingxiaMember.current },
         loadTV: @escaping @Sendable (QuarkTV.Service) -> String? = { QuarkTV.exportOAuthJSON($0) }) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.loadAccounts = loadAccounts
        self.saveAccounts = saveAccounts
        self.ask = ask
        self.loadVariables = loadVariables
        self.loadCookies = loadCookies
        self.loadMember = loadMember
        self.loadTV = loadTV
    }

    /// Every subscription the viewer answered for, by name.
    public func grants() -> [DriveGrant] {
        stored().values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Forgets a subscription's answers: its sources ask again the next time they read a sign-in.
    public func revoke(config: String) {
        var all = stored()
        guard all.removeValue(forKey: config) != nil else { return }
        store(all)
    }

    /// Forgets several subscriptions' answers at once, as removing them does.
    public func revoke(configs: Set<String>) {
        var all = stored()
        let before = all.count
        for config in configs { all.removeValue(forKey: config) }
        if all.count != before { store(all) }
    }

    /// Forgets one drive's answer for a subscription.
    public func revoke(config: String, drive: DriveKind) {
        var all = stored()
        guard var grant = all[config] else { return }
        grant.allowed.remove(drive); grant.denied.remove(drive)
        all[config] = grant.allowed.isEmpty && grant.denied.isEmpty ? nil : grant
        store(all)
    }

    /// Starts a call for a source of the subscription at `config`, with the sign-ins it may read.
    /// The viewer's own values (Source Variables) come with them, over a drive sign-in of the same key, and the viewer's
    /// cookies for the hosts to send (`SourceCookies.payloadKey`).
    public func begin(config: URL) -> DriveCall {
        let address = config.absoluteString
        // A friend's, for one room: nothing of the viewer's goes to it, not even the values meant for every subscription.
        if LentSubscriptions.shared.contains(config) { return DriveCall(config: address, values: [:]) }
        var values: [String: String] = [:]
        if let allowed = stored()[address]?.allowed, !allowed.isEmpty {
            let accounts = loadAccounts(), member = allowed.contains(.yingxia) ? loadMember() : nil
            for key in Self.keys where allowed.contains(key.drive) {
                let value = key.value(accounts, member, loadTV)
                if !value.isEmpty { values[key.name] = value }
            }
        }
        values.merge(SourceVariables.values(for: address, in: loadVariables()).filter { !Self.isAccountKey($0.key) }) { _, own in own }
        values[SourceCookies.payloadKey] = SourceCookies.payload(for: address, in: loadCookies())
        return DriveCall(config: address, values: values)
    }

    /// Everything `ENV` holds for the subscription at `config`, for Source Variables: each drive sign-in the app has,
    /// whether it is sent, and the viewer's own values. `sent` is false for a value another one replaces.
    public func entries(config: String) -> [SourceVariableEntry] {
        let grant = stored()[config]
        let accounts = loadAccounts(), member = loadMember()
        let variables = loadVariables().filter { !Self.isAccountKey($0.key) }
        let own = variables.filter { $0.config == config && !$0.value.isEmpty }
        let shared = variables.filter { $0.config == nil && !$0.value.isEmpty }
        let ownKeys = Set(own.map(\.key)), customKeys = ownKeys.union(shared.map(\.key))
        var entries: [SourceVariableEntry] = []
        for key in Self.keys {
            let value = key.value(accounts, member, loadTV)
            guard !value.isEmpty else { continue }
            let state: DriveAnswer = grant?.allowed.contains(key.drive) == true ? .allowed : grant?.denied.contains(key.drive) == true ? .denied : .asks
            entries.append(SourceVariableEntry(key: key.name, value: value, origin: .drive(key.drive, state),
                                               sent: state == .allowed && !customKeys.contains(key.name)))
        }
        for variable in shared.sorted(by: { $0.key < $1.key }) {
            entries.append(SourceVariableEntry(key: variable.key, value: variable.value, origin: .custom(variable), sent: !ownKeys.contains(variable.key)))
        }
        for variable in own.sorted(by: { $0.key < $1.key }) {
            entries.append(SourceVariableEntry(key: variable.key, value: variable.value, origin: .custom(variable), sent: true))
        }
        return entries
    }

    /// Sets a subscription's answer for a drive from Source Variables; `.asks` forgets it, so a source asks again.
    public func set(config: String, drive: DriveKind, to answer: DriveAnswer) {
        switch answer {
        case .allowed: record(config: config, drives: [drive], allowed: true)
        case .denied: record(config: config, drives: [drive], allowed: false)
        case .asks: revoke(config: config, drive: drive)
        }
    }

    /// Ends a call: keeps the sign-ins the source renewed for drives it may read, and, when `asking`, asks the viewer
    /// about drives it read without an answer. True when the viewer allowed one: the call should run again.
    public func finish(_ call: DriveCall, source: String, asking: Bool = true) async -> Bool {
        if LentSubscriptions.shared.contains(URL(string: call.config)) { return false }
        let (requested, updates) = call.report
        if requested.isEmpty && updates.isEmpty { return false }
        let grant = stored()[call.config]
        let accounts = loadAccounts()
        if !updates.isEmpty { keep(updates, allowed: grant?.allowed ?? [], accounts: accounts) }
        guard asking else { return false }
        // Only drives the app holds a sign-in for: there is nothing to allow for the others.
        let member = loadMember()
        let read = requested.compactMap(Self.key).filter { !$0.value(accounts, member, loadTV).isEmpty }
        let undecided = Set(read.map(\.drive)).subtracting(grant?.allowed ?? []).subtracting(grant?.denied ?? []).sorted()
        guard !undecided.isEmpty else { return false }
        // The Yingxia account isn't a drive sign-in: it gets a question of its own, after the drives'.
        var allowed = false
        for drives in [undecided.filter { $0 != .yingxia }, undecided.filter { $0 == .yingxia }] where !drives.isEmpty {
            if await question(config: call.config, drives: drives, source: source) { allowed = true }
        }
        return allowed
    }

    /// Asks the viewer about `drives` for a subscription and keeps the answer. True when allowed.
    private func question(config: String, drives undecided: [DriveKind], source: String) async -> Bool {
        // Sources of one subscription asking at once (a search) share one question.
        let id = config + "|" + undecided.map(\.rawValue).joined(separator: ",")
        let task: Task<Bool?, Never>
        if let pending = self.asking[id] { task = pending }
        else {
            let request = DriveAccessRequest(id: UUID().uuidString, config: config, name: Self.title(config), source: source, drives: undecided)
            let ask = self.ask
            task = Task { await ask(request) }
            self.asking[id] = task
        }
        let answer = await task.value
        if self.asking[id] == task { self.asking[id] = nil }
        guard let answer else { return false }
        record(config: config, drives: undecided, allowed: answer)
        return answer
    }

    /// A `yingxia_*` key: only the app sets it, never a Source Variable.
    public static func isAccountKey(_ name: String) -> Bool { key(name)?.drive == .yingxia }

    func record(config: String, drives: [DriveKind], allowed: Bool) {
        var all = stored()
        var grant = all[config] ?? DriveGrant(config: config, name: Self.title(config), allowed: [], denied: [])
        for drive in drives {
            if allowed { grant.allowed.insert(drive); grant.denied.remove(drive) }
            else { grant.denied.insert(drive); grant.allowed.remove(drive) }
        }
        grant.name = Self.title(config)
        all[config] = grant
        store(all)
    }

    /// Keeps renewed sign-ins: only for drives the subscription may read, only for keys a source can update, and only
    /// when the value still names the account the app holds.
    private func keep(_ updates: [String: String], allowed: Set<DriveKind>, accounts: CloudDriveAccounts) {
        var changed = accounts, renewed = false
        for (name, value) in updates.sorted(by: { $0.key < $1.key }) {
            let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let key = Self.key(name), allowed.contains(key.drive), let write = key.write, let account = key.account,
                  !value.isEmpty, value != key.read(changed) else { continue }
            let held = Self.cookie(account, in: key.read(changed))
            guard let held, held == Self.cookie(account, in: value) else {
                Diagnostics.shared.record(.warning, "drive.env", "\(name) update refused: not the signed-in account")
                continue
            }
            write(&changed, value)
            renewed = true
        }
        guard renewed else { return }
        do { try saveAccounts(changed) } catch {
            Diagnostics.shared.record(.error, "drive.env", "saving a renewed sign-in failed: \(error.localizedDescription)")
        }
    }

    /// One cookie's value in a Cookie header's text; nil when absent or empty.
    static func cookie(_ name: String, in header: String) -> String? {
        for part in header.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2, pair[0] == name, !pair[1].isEmpty { return pair[1] }
        }
        return nil
    }

    /// The subscription's name as the viewer gave it, else from its address.
    public static func title(_ config: String) -> String {
        // BackupLibrary.savedSubscriptions, which is main-actor bound.
        let saved = UserDefaults.standard.data(forKey: "subscriptions").flatMap { try? JSONDecoder().decode([SubscriptionEntry].self, from: $0) } ?? []
        return saved.first { $0.address == config }?.title ?? SubscriptionEntry(address: config).title
    }

    private func stored() -> [String: DriveGrant] {
        if let cache { return cache }
        let grants = (defaults.data(forKey: storageKey)).flatMap { try? JSONDecoder().decode([DriveGrant].self, from: $0) } ?? []
        let all = Dictionary(grants.map { ($0.config, $0) }, uniquingKeysWith: { $1 })
        cache = all
        return all
    }

    /// The TV sign-ins any subscription may use.
    func allowedTV() -> Set<DriveKind> {
        Set(stored().values.flatMap(\.allowed)).intersection([.ucTV, .quarkTV])
    }

    /// The TV sign-ins the subscription at `config` may use.
    func allowedTV(config: URL) -> Set<DriveKind> {
        LentSubscriptions.shared.contains(config) ? [] : (stored()[config.absoluteString]?.allowed ?? []).intersection([.ucTV, .quarkTV])
    }

    private func store(_ all: [String: DriveGrant]) {
        cache = all
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        defaults.set(try? encoder.encode(all.values.sorted { $0.config < $1.config }), forKey: storageKey)
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}

/// The original-quality TV sign-ins as a JAR plugin reads them: `TVBox/uc_token.txt` and `quark_token.txt` in its
/// profile's shared storage, for subscriptions the viewer allowed (#10496). The host writes them as the plugin starts.
enum TVTokenShare {
    static let files: [(service: QuarkTV.Service, drive: DriveKind, key: String, name: String)] = [
        (.uc, .ucTV, "uc_tv_token", "uc_token.txt"), (.quark, .quarkTV, "quark_tv_token", "quark_token.txt"),
    ]

    /// What the plugin with `profile` gets, by `ENV` key, and a mark that changes with it. The plugin's own newer
    /// renewal is taken over first: each renewal ends the one before it. Not allowed (any more), the app's sign-in is
    /// removed from the profile; the plugin's own, on another device ID, stays. One archive has one profile whichever
    /// subscription lists it, so while another subscription may still use the sign-in (`elsewhere`) the file stays.
    static func prepare(profile: URL, allowed: Set<DriveKind>, elsewhere: Set<DriveKind> = [],
                        account: (QuarkTV.Service) -> QuarkTVAccount? = { QuarkTV.account($0) },
                        adopt: (QuarkTV.Service, String) -> Void = { QuarkTV.adoptOAuthJSON($0, $1) }) -> (tokens: [String: String], revision: String) {
        var tokens: [String: String] = [:], marks: [String] = []
        for file in files {
            let address = profile.appendingPathComponent("external/TVBox").appendingPathComponent(file.name)
            let saved = try? String(contentsOf: address, encoding: .utf8)
            if allowed.contains(file.drive) {
                if let saved { adopt(file.service, saved) }
                guard let account = account(file.service), let json = QuarkTV.exportOAuthJSON(account) else { continue }
                tokens[file.key] = json
                marks.append(account.deviceID + account.refreshToken + account.accessToken)
            } else if !elsewhere.contains(file.drive), let saved, let account = account(file.service), !account.deviceID.isEmpty, saved.contains(account.deviceID) {
                try? FileManager.default.removeItem(at: address)
            }
        }
        return (tokens, marks.isEmpty ? "" : String(PluginChecksum.sha256(Data(marks.joined(separator: "|").utf8)).prefix(12)))
    }
}

/// The app shows `request` as a dialog and answers it. One question at a time; the others wait their turn.
@MainActor @Observable public final class DriveAccessPrompt {
    public static let shared = DriveAccessPrompt()
    /// Set by the app once it can show the question. Without it (tests, the CLI) nothing is asked and no answer kept.
    public var available = false
    public private(set) var request: DriveAccessRequest?
    @ObservationIgnored private var current: CheckedContinuation<Bool?, Never>?
    @ObservationIgnored private var waiting: [(DriveAccessRequest, CheckedContinuation<Bool?, Never>)] = []

    /// Nil when the viewer closed the question without answering, or it couldn't be shown in time.
    nonisolated static func ask(_ request: DriveAccessRequest) async -> Bool? {
        await shared.enqueue(request)
    }

    private func enqueue(_ request: DriveAccessRequest) async -> Bool? {
        guard available else { return nil }
        return await withCheckedContinuation { continuation in
            waiting.append((request, continuation))
            showNext()
        }
    }

    /// The viewer's answer: true to allow, false to refuse, nil to close without answering (asked again later).
    public func answer(_ allowed: Bool?) {
        guard let continuation = current else { return }
        current = nil
        request = nil
        continuation.resume(returning: allowed)
        // The closing dialog first: a new one presented in the same update doesn't show. This also lets the
        // dialog's own `isPresented = false` land on nothing.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            self.showNext()
        }
    }

    private func showNext() {
        guard current == nil, !waiting.isEmpty else { return }
        let (next, continuation) = waiting.removeFirst()
        current = continuation
        request = next
        // A dialog that can't come forward (another one is up) mustn't hold the source's call for ever.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(120))
            if self.request?.id == next.id { self.answer(nil) }
        }
    }

    #if DEBUG
    /// Shows a made-up question, for QA screenshots.
    public func showSample(name: String, source: String, drives: [DriveKind], musicExtension: Bool = false) {
        let sample = DriveAccessRequest(id: UUID().uuidString, config: "https://example.com/qa.json", name: name, source: source, drives: drives,
                                        isMusicExtension: musicExtension)
        Task { _ = await enqueue(sample) }
    }
    #endif
}

/// How a subscription's video sources obtain cloud drive sign-ins (#9204).
public enum SubscriptionAuthMode: Equatable, Sendable {
    /// Python and JavaScript sources read Yingxia's unified cloud drive sign-ins and Source Variables (`ENV`).
    case unified
    /// CatPawOpen sources, or JAR sources that come with one, manage drive sign-ins through their own Config Center.
    case configCenter
    /// The subscription contains both `ENV`-based sources and Config Center sources.
    case mixed

    /// Classifies a subscription's non-built-in sources, or nil when none use script/plugin drive sign-ins.
    public static func mode(for sites: [Site]) -> Self? {
        var hasUnified = false
        var hasConfigCenter = false
        // Most JAR sources have no drives and no Config Center: only one that is listed says where to sign in.
        let listsConfigCenter = configCenterSite(in: sites) != nil
        for site in sites where !site.isBuiltIn {
            if site.isCatPawOpen || (site.runtime == .jar && listsConfigCenter) {
                hasConfigCenter = true
            } else if DriveAccess.applies(to: site) {
                hasUnified = true
            }
            if hasUnified && hasConfigCenter { return .mixed }
        }
        if hasUnified { return .unified }
        if hasConfigCenter { return .configCenter }
        return nil
    }

    /// The subscription's dedicated Config Center source when it lists one explicitly (e.g. `catpaw_config` or a
    /// JAR/CatPawOpen entry named for 配置中心), so the UI can jump straight to it (#9204).
    public static func configCenterSite(in sites: [Site]) -> Site? {
        let candidates = sites.filter { !$0.isBuiltIn && ($0.isCatPawOpen || $0.runtime == .jar) }
        if let catPaw = candidates.first(where: { $0.key == "catpaw_config" }) { return catPaw }
        return candidates.first(where: { $0.name.contains("配置") })
    }
}
