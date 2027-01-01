import Foundation
import CryptoKit

/// One service's sign-in as Copy from iPhone or iPad carries it to another device: the value the service's own store
/// keeps, so the other device saves it as a sign-in there would. It never goes into a backup file, iCloud or WebDAV:
/// only sealed with the receiving screen's one-time key (`SignInTransfer.seal`).
public struct TransferSignIn: Codable, Sendable, Equatable, Identifiable {
    /// What it is: `drive.<drive>`, `drive-tv.<service>`, `server.<address> <folder>`, `account.<service>`,
    /// `source-account.<id>` or `source-variables`.
    public var id: String
    /// The service as the sending device names it, for its list.
    public var name: String
    public var value: JSONValue

    public init(id: String, name: String, value: JSONValue) { self.id = id; self.name = name; self.value = value }
}

/// Copy from iPhone or iPad's sign-ins (owner 12-18): the transfer is plain HTTP on the local network, so the sign-ins
/// travel sealed (ChaChaPoly) with a 256-bit key that only the receiving screen's QR code holds. The phone reads the key
/// from the scanned link, which it never sends anywhere; the six-digit code and the screen's address are the sealed box's
/// associated data, so a box made for another screen or code doesn't open. Not carried: the Yingxia account (each device
/// signs in on its own), the Apple ID, Trakt (its tokens are this device's only and turn over on each refresh), music
/// servers (their list isn't in a backup), comic sources' sign-ins and music channel keys (their stores keep what is
/// open in memory and would write it back), and what a plugin keeps in its own files.
public enum SignInTransfer {
    /// The key a posted backup carries the sealed sign-ins under. No backup has it, and `BackupScrubber` drops it.
    public static let field = "secrets"
    static let version = 1

    /// The cloud drives in `CloudDriveAccounts`, with the fields a sign-in to each writes.
    static let drives: [(id: String, name: String, fields: [String])] = [
        ("quark", "Quark", ["quarkCookie", "quarkServiceTicket"]),
        ("uc", "UC", ["ucCookie", "ucToken"]),
        ("aliyun", "Aliyun Drive", ["token"]),
        ("baidu", "Baidu Netdisk", ["baiduCookie"]),
        ("115", "115 Cloud", ["pan115Cookie"]),
        ("tianyi", "Tianyi Cloud", ["tianyiToken"]),
        ("123", "123pan", ["pan123Token"]),
        ("139", "China Mobile Cloud", ["yun139Authorization"]),
        ("guangya", "Guangya Cloud", ["guangya"]),
        ("xunlei", "Xunlei", ["xunlei"]),
        ("sources", "Drive Sign-Ins from Sources", ["wexPreferences"]),
    ]

    // MARK: Sealing

    /// A new one-time key for a receiving screen.
    public static func newKey() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    private struct Payload: Codable {
        var version: Int
        var signIns: [TransferSignIn]
        /// From 1.8.64 on; an older screen doesn't read it and downloads as before.
        var copies: TransferCopies?
    }

    /// The sign-ins sealed for the screen `link` names, as base64 text.
    public static func seal(_ items: [TransferSignIn], copies: TransferCopies = TransferCopies(), key: Data, link: BackupTransferLink) throws -> String {
        let plain = try JSONEncoder().encode(Payload(version: version, signIns: items, copies: copies.isEmpty ? nil : copies))
        return try ChaChaPoly.seal(plain, using: SymmetricKey(data: key), authenticating: link.associatedData).combined.base64EncodedString()
    }

    /// Opens what `seal` made; throws for another key, another screen or code, or a changed byte.
    public static func open(_ text: String, key: Data, link: BackupTransferLink) throws -> [TransferSignIn] {
        try openAll(text, key: key, link: link).signIns
    }

    /// The sign-ins and the copies beside them.
    public static func openAll(_ text: String, key: Data, link: BackupTransferLink) throws -> (signIns: [TransferSignIn], copies: TransferCopies) {
        guard key.count == 32, let data = Data(base64Encoded: text) else { throw CryptoKitError.authenticationFailure }
        let plain = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: data), using: SymmetricKey(data: key), authenticating: link.associatedData)
        let payload = try JSONDecoder().decode(Payload.self, from: plain)
        return (payload.signIns, payload.copies ?? TransferCopies())
    }

    /// What the sending device posts: the backup's bytes, with the sign-ins and copies sealed beside it when there are any
    /// and the link has a key (an older receiving screen's has none, and gets none). Copies that would make it larger than
    /// the screen takes stay behind: it downloads those itself.
    public static func body(_ document: BackupDocument, signIns: [TransferSignIn], copies: TransferCopies = TransferCopies(),
                            link: BackupTransferLink) throws -> Data {
        try body(document, signIns: signIns, copies: copies, link: link, limit: LANDrop.backupLimit)
    }

    static func body(_ document: BackupDocument, signIns: [TransferSignIn], copies: TransferCopies, link: BackupTransferLink, limit: Int) throws -> Data {
        guard let key = link.key, !signIns.isEmpty || !copies.isEmpty else { return try document.encoded() }
        // The scrubbed value itself, not the finished bytes decoded back: encoding this document and then
        // re-reading it to add one field was two whole passes over a file that can hold every profile.
        guard case .object(var fields) = try document.scrubbedValue() else { throw BackupError.notABackup }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        fields[field] = .string(try seal(signIns, copies: copies, key: key, link: link))
        let whole = try encoder.encode(JSONValue.object(fields))
        guard whole.count > limit, !copies.isEmpty else { return whole }
        // Too large with the copies: they stay behind and the receiving screen downloads those itself.
        // Sealed again without them on the same fields, instead of starting the document over.
        guard !signIns.isEmpty else {
            fields[field] = nil
            return try encoder.encode(JSONValue.object(fields))
        }
        fields[field] = .string(try seal(signIns, copies: TransferCopies(), key: key, link: link))
        return try encoder.encode(JSONValue.object(fields))
    }

    /// The sealed sign-ins in a posted backup, if it has them.
    public static func sealed(in body: Data) -> String? {
        struct Probe: Decodable { var secrets: String? }
        return (try? JSONDecoder().decode(Probe.self, from: body))?.secrets.flatMap { $0.isEmpty ? nil : $0 }
    }

    // MARK: This device's sign-ins

    /// Every sign-in on this device that can go, in the order the sending page lists them. `sourceAccounts` are the
    /// recommended sources that sign in with a code (`SourceSignIn.all`), by account and name.
    public static func collect(sourceAccounts: [(id: String, name: String)] = []) -> [TransferSignIn] {
        var items: [TransferSignIn] = []
        if let accounts = try? CloudDriveAccounts.load(), case .object(let fields)? = json(accounts) {
            for drive in drives {
                let taken = fields.filter { drive.fields.contains($0.key) && present($0.value) }
                guard !taken.isEmpty else { continue }
                items.append(TransferSignIn(id: "drive." + drive.id, name: title(drive.name), value: .object(taken)))
            }
        }
        for service in QuarkTV.Service.allCases {
            guard let account = QuarkTV.account(service), !account.refreshToken.isEmpty, let value = json(account) else { continue }
            items.append(TransferSignIn(id: "drive-tv." + service.rawValue, name: tvTitle(service), value: value))
        }
        for server in AListServers.load() where !server.password.isEmpty || !server.folderPassword.isEmpty {
            guard let value = json(server) else { continue }
            items.append(TransferSignIn(id: "server." + serverKey(server), name: server.name.isEmpty ? server.address : server.name, value: value))
        }
        let bilibili = BilibiliAccount.load()
        if bilibili.signedIn, let value = json(bilibili) { items.append(TransferSignIn(id: "account.bilibili", name: L10n.text("Bilibili"), value: value)) }
        let douyin = DouyinAccount.load()
        if douyin.signedIn, let value = json(douyin) { items.append(TransferSignIn(id: "account.douyin", name: L10n.text("Douyin"), value: value)) }
        var seen = Set<String>()
        for source in sourceAccounts where SourceAccount.valid(source.id) && !["bilibili", "douyin"].contains(source.id.lowercased()) {
            guard seen.insert(SourceAccount.folderName(source.id)).inserted else { continue }
            let account = SourceAccount.load(source.id)
            guard account.signedIn, let value = json(account) else { continue }
            items.append(TransferSignIn(id: "source-account." + source.id, name: source.name, value: value))
        }
        let variables = (try? SourceVariables.load()) ?? [], cookies = (try? SourceCookies.load()) ?? []
        if !variables.isEmpty || !cookies.isEmpty, let v = json(variables), let c = json(cookies) {
            items.append(TransferSignIn(id: "source-variables", name: L10n.text("Source Variables"), value: .object(["variables": v, "cookies": c])))
        }
        return items
    }

    // MARK: Saving them here

    public struct Outcome: Sendable, Equatable {
        /// Sign-ins saved here: new ones, or on Replace ones that took the other device's.
        public var added = 0
        /// Cloud Files servers that got their passwords with them.
        public var serverPasswords = 0
    }

    /// Saves each sign-in in its own store, as signing in here would. Merge keeps a service this device is already
    /// signed in to and adds the others; Replace takes the other device's for each service it sent. Neither signs this
    /// device out of a service the other one didn't send.
    @discardableResult
    public static func apply(_ items: [TransferSignIn], mode: BackupMode) -> Outcome {
        var outcome = Outcome()
        let replace = mode == .replace
        var accounts = (try? CloudDriveAccounts.load()).flatMap { json($0) }
        var driveSignIns = 0
        // A saved copy that cannot be read is not an empty list: its servers would be
        // dropped by the save below, so none are taken then.
        let savedServers = try? AListServers.loadOrThrow()
        var servers = savedServers ?? []
        var serversChanged = false
        for item in items {
            let parts = item.id.split(separator: ".", maxSplits: 1).map(String.init)
            let kind = parts[0], name = parts.count > 1 ? parts[1] : ""
            switch kind {
            case "drive":
                guard let drive = drives.first(where: { $0.id == name }), case .object(let theirs) = item.value,
                      case .object(let ours)? = accounts,
                      let next = takeDrive(drive.fields, ours: ours, theirs: theirs, replace: replace) else { continue }
                accounts = .object(next); driveSignIns += 1
            case "drive-tv":
                guard let service = QuarkTV.Service(rawValue: name), let account = decode(QuarkTVAccount.self, item.value),
                      !account.refreshToken.isEmpty, replace || !QuarkTV.isSignedIn(service) else { continue }
                if save({ try QuarkTV.save(account, for: service) }) { outcome.added += 1 }
            case "server":
                guard savedServers != nil, var server = decode(AListServer.self, item.value), !server.password.isEmpty || !server.folderPassword.isEmpty else { continue }
                if let index = servers.firstIndex(where: { serverKey($0) == serverKey(server) }) {
                    let here = servers[index]
                    guard replace || (here.password.isEmpty && here.folderPassword.isEmpty) else { continue }
                    var next = here
                    next.address = server.address; next.username = server.username
                    next.password = server.password; next.folderPassword = server.folderPassword
                    guard next != here else { continue }
                    servers[index] = next
                } else {
                    if servers.contains(where: { $0.id == server.id }) { server.id = UUID().uuidString }
                    servers.append(server)
                }
                serversChanged = true; outcome.added += 1; outcome.serverPasswords += 1
            case "account" where name == "bilibili":
                guard let account = decode(BilibiliAccount.self, item.value), account.signedIn, replace || !BilibiliAccount.load().signedIn else { continue }
                if save({ try account.save() }) { outcome.added += 1 }
            case "account" where name == "douyin":
                guard let account = decode(DouyinAccount.self, item.value), account.signedIn, replace || !DouyinAccount.load().signedIn else { continue }
                if save({ try account.save() }) { outcome.added += 1 }
            case "source-account":
                guard SourceAccount.valid(name), let account = decode(SourceAccount.self, item.value), account.signedIn,
                      replace || !SourceAccount.load(name).signedIn else { continue }
                if save({ try account.save(name) }) { outcome.added += 1 }
            case "source-variables":
                if applyVariables(item.value, replace: replace) { outcome.added += 1 }
            default: continue
            }
        }
        if driveSignIns > 0, let accounts, let saved = decode(CloudDriveAccounts.self, accounts), save({ try saved.save() }) {
            outcome.added += driveSignIns
        }
        if serversChanged {
            if save({ try AListServers.save(servers) }) {
                NotificationCenter.default.post(name: AListServers.changed, object: nil)
            } else {
                outcome.added = max(0, outcome.added - outcome.serverPasswords); outcome.serverPasswords = 0
            }
        }
        // Counts only: never a name, address or value.
        Diagnostics.shared.record(.info, "backup", "sign-ins from another device: sent=\(items.count) saved=\(outcome.added) mode=\(mode.rawValue)")
        return outcome
    }

    /// Source Variables and pasted cookies: one of the same name (and site) for the same subscription is this device's
    /// on Merge and the other device's on Replace; every other one is kept, and the other device's new ones are added.
    private static func applyVariables(_ value: JSONValue, replace: Bool) -> Bool {
        guard case .object(let fields) = value else { return false }
        var changed = false
        if let theirs = fields["variables"].flatMap({ decode([SourceVariable].self, $0) }), !theirs.isEmpty,
           let ours = try? SourceVariables.load() {
            let next = mergeList(ours, theirs, replace: replace) { "\($0.config ?? "")\n\($0.key)" }
            if next != ours, save({ try SourceVariables.save(next) }) { changed = true }
        }
        if let theirs = fields["cookies"].flatMap({ decode([SourceCookie].self, $0) }), !theirs.isEmpty,
           let ours = try? SourceCookies.load() {
            let next = mergeList(ours, theirs, replace: replace) { "\($0.config ?? "")\n\($0.domain)\n\($0.name)" }
            if next != ours, save({ try SourceCookies.save(next) }) { changed = true }
        }
        return changed
    }

    static func mergeList<T: Identifiable & TransferIdentified>(_ ours: [T], _ theirs: [T], replace: Bool, key: (T) -> String) -> [T]
        where T.ID == UUID {
        var next = ours
        for item in theirs {
            if let index = next.firstIndex(where: { key($0) == key(item) }) {
                if replace { var taken = item; taken.setID(next[index].id); next[index] = taken }
            } else {
                var added = item
                if next.contains(where: { $0.id == item.id }) { added.setID(UUID()) }
                next.append(added)
            }
        }
        return next
    }

    // MARK: Helpers

    /// One drive's sign-in from the other device into this device's accounts (their JSON fields): Merge only when this
    /// device isn't signed in to it, Replace always; only the fields the other device has are written. Nil: no change.
    static func takeDrive(_ fields: [String], ours: [String: JSONValue], theirs: [String: JSONValue], replace: Bool) -> [String: JSONValue]? {
        guard replace || !fields.contains(where: { ours[$0].map(present) ?? false }) else { return nil }
        let taken = theirs.filter { fields.contains($0.key) && present($0.value) }
        let next = ours.merging(taken) { $1 }
        return taken.isEmpty || next == ours ? nil : next
    }

    /// The same server on both devices: its address without a user name and password in it, and its folder.
    static func serverKey(_ server: AListServer) -> String { BackupScrubber.withoutAccount(server.address) + " " + server.root }

    static func title(_ name: String) -> String { name == "UC" ? name : L10n.text(name) }
    static func tvTitle(_ service: QuarkTV.Service) -> String {
        service == .quark ? L10n.text("Quark TV Sign-In") : L10n.text("UC TV Sign-In")
    }

    static func present(_ value: JSONValue) -> Bool {
        switch value {
        case .null: false
        case .string(let text): !text.isEmpty
        case .object(let fields): !fields.isEmpty
        case .array(let items): !items.isEmpty
        case .number, .bool: true
        }
    }

    static func json<T: Encodable>(_ value: T) -> JSONValue? {
        (try? JSONEncoder().encode(value)).flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
    }

    static func decode<T: Decodable>(_ type: T.Type, _ value: JSONValue) -> T? {
        (try? JSONEncoder().encode(value)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    /// Runs a store's save; false when it refused (a locked Keychain), noted without the value.
    private static func save(_ body: () throws -> Void) -> Bool {
        do { try body(); return true } catch {
            Diagnostics.shared.record(.warning, "backup", "a sign-in from another device wasn't saved: \(type(of: error))")
            return false
        }
    }
}

/// Lists merged by `SignInTransfer.mergeList` keep this device's id for an item both have.
protocol TransferIdentified { mutating func setID(_ id: UUID) }
extension SourceVariable: TransferIdentified { mutating func setID(_ id: UUID) { self.id = id } }
extension SourceCookie: TransferIdentified { mutating func setID(_ id: UUID) { self.id = id } }
