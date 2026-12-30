import Foundation

/// Kept outside disposable plugin caches; never included in subscription exports.
public struct CloudDriveAccounts: Codable, Sendable {
    public var quarkCookie = ""
    /// Quark's mobile service ticket is distinct from its web cookies; older saves omit it.
    public var quarkServiceTicket: String?
    public var ucCookie = ""
    public var ucToken = ""
    /// Aliyun Drive refresh token (32 characters); plugins read it as `token`.
    public var token = ""
    /// Baidu Netdisk sign-in cookies, "BDUSS=…; PTOKEN=…; STOKEN=…"; older saves omit it.
    public var baiduCookie: String?
    /// 115 sign-in cookies, "UID=…; CID=…; SEID=…; KID=…"; older saves omit it.
    public var pan115Cookie: String?
    /// Tianyi Cloud's access token from its TV app's code (`TianyiFiles`); older saves omit it.
    public var tianyiToken: String?
    /// 123pan's Bearer token from its web app's code (`Pan123Files`); older saves omit it.
    public var pan123Token: String?
    /// China Mobile Cloud's sign-in, base64 of "pc:<account>:<token>" from its web page (`Yun139Files`); older saves omit it.
    public var yun139Authorization: String?
    /// Guangya Cloud's tokens; older saves omit it.
    public var guangya: GuangyaAccount?
    /// Xunlei's sign-in (`XunleiSignIn`), which CatPawOpen bundles take; older saves omit it.
    public var xunlei: XunleiAccount?
    /// Wex-family preferences a sign-in through the plugin's own code wrote (OwnDriveSignIn.java), which
    /// every Wex source then gets (CloudDriveBridge.seedWexCookies); older saves omit it.
    public var wexPreferences: [String: String]?
    public init() {}

    /// Keeps a sign-in a plugin made through its own QR code (`baiduCookie`, `token`, `quarkCookie` with
    /// `quarkServiceTicket`, `ucCookie`) as the app's
    /// account for that drive, and a Wex sign-in's preferences (`wexPreferences`), so every source can
    /// use it. True when something changed.
    @discardableResult
    public static func adopt(_ offered: [String: Any]) -> Bool {
        // A saved copy that cannot be read is not an empty one: starting from empty and
        // saving would clear every other drive's sign-in.
        guard var accounts = try? load() else {
            Diagnostics.shared.record(.error, "cloud.signin", "saved accounts not read; plugin sign-in not adopted")
            return false
        }
        guard accounts.take(offered), (try? accounts.save()) != nil else { return false }
        Diagnostics.shared.record(.info, "cloud.signin", "saved a plugin sign-in for \(offered.keys.sorted().joined(separator: ","))")
        return true
    }
    /// Fetches the `__puus` a fresh Quark sign-in may lack, which plugins need to play anything (#9094): any answer of
    /// the drive's API sets it, and `QuarkFiles` keeps it in the saved cookie. Never fails or holds up the sign-in for long.
    public static func completeQuarkSignIn() async {
        _ = try? await AgentToolKit.withTimeout(8, "Completing sign-in") { try await QuarkFiles.quark.refreshCookies() }
    }
    /// Takes what `adopt` keeps from a plugin's offer. True when something changed.
    mutating func take(_ offered: [String: Any]) -> Bool {
        var changed = false
        // BDUSS without the drive's STOKEN looks signed in and asks for a code again (#9082); taking
        // it would replace a complete saved cookie with half of one.
        if let cookie = offered["baiduCookie"] as? String, cookie.contains("BDUSS="), cookie.contains("STOKEN=") || baiduCookie?.contains("STOKEN=") != true, baiduCookie != cookie {
            baiduCookie = cookie; changed = true
        }
        // A plugin's own Quark sign-in comes with both halves FTY needs (LoginPrompt.collectedAccount); UC's is a cookie.
        // Without `__puus` a plugin's Quark cookie plays nothing (#9094); taking it would replace a
        // complete saved cookie with half of one.
        if let cookie = offered["quarkCookie"] as? String, cookie.contains("__pus="),
           cookie.contains("__puus=") || !quarkCookie.contains("__puus="),
           let ticket = offered["quarkServiceTicket"] as? String, !ticket.isEmpty,
           quarkCookie != cookie || quarkServiceTicket != ticket {
            quarkCookie = cookie; quarkServiceTicket = ticket; changed = true
        }
        if let cookie = offered["ucCookie"] as? String, cookie.contains("__pus="), ucCookie != cookie {
            ucCookie = cookie; changed = true
        }
        if let token = offered["token"] as? String, token.count == 32, self.token != token {
            self.token = token; changed = true
        }
        if let preferences = offered["wexPreferences"] as? [String: String], !preferences.isEmpty {
            let merged = (wexPreferences ?? [:]).merging(preferences) { $1 }
            if merged != wexPreferences { wexPreferences = merged; changed = true }
        }
        return changed
    }
    /// The folder Cloud Files keeps its lists in (AList servers, local folders), and where the accounts were once saved.
    public static var folder: URL {
        #if os(tvOS)
        // tvOS only permits Caches.
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #else
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #endif
        return base.appendingPathComponent("com.tvbox.yingxia/CloudDrive", isDirectory: true)
    }
    /// The plugin hosts read the accounts from a file, so they get a copy: in Caches (no backup takes it), readable only
    /// by the app, written from the Keychain on each launch. With nothing saved there is no file.
    public static var pluginFileURL: URL { vault.copyURL() ?? copyFile }
    public static func load() throws -> Self {
        guard let data = try vault.read() else { return Self() }
        return try JSONDecoder().decode(Self.self, from: data)
    }
    /// The accounts, to change and save back. Throws when the Keychain can't be read, so a caller changing one drive
    /// never overwrites the others' sign-ins with an empty account. A copy that reads but is damaged is set aside and
    /// starts empty: throwing for it too would leave no way to sign in to, or out of, any drive again.
    public static func loadForChange() throws -> Self {
        guard let data = try vault.read() else { return Self() }
        do { return try JSONDecoder().decode(Self.self, from: data) } catch {
            Diagnostics.shared.record(.error, "cloud.signin", "saved accounts damaged, set aside: \(error)")
            vault.setAside(data)
            return Self()
        }
    }
    /// Changes one field of the saved accounts and saves them back (`loadForChange`). `mutate` returning false saves
    /// nothing.
    public static func update(_ mutate: (inout Self) -> Bool) throws {
        var accounts = try loadForChange()
        guard mutate(&accounts) else { return }
        try accounts.save()
    }
    public func save() throws {
        try Self.vault.write(JSONEncoder().encode(self))
        NotificationCenter.default.post(name: CloudFiles.drivesChanged, object: nil)
    }
    /// Changes whenever the saved accounts do; empty when nothing is saved.
    public static var revision: String {
        guard let data = try? vault.read(), !data.isEmpty else { return "" }
        return String(PluginChecksum.sha256(data).prefix(12))
    }

    /// Drive tokens and cookies are kept in the Keychain (#3782); before, they were a plain JSON file in Application
    /// Support (Caches and user defaults on tvOS), which device backups copied. The first launch moves that file in.
    /// Outside the app (tests, TVBoxProbe) they are kept in memory and the person's own files are left alone.
    static let vault = SecretVault(store: SecretStores.app, account: "cloud-drive-accounts",
                                   legacyFile: SecretStores.isApp ? folder.appendingPathComponent("accounts.json") : nil,
                                   legacyDefaults: legacyDefaults, copyFile: copyFile)
    private static var copyFile: URL {
        // Outside the app, a folder of this process's own: the app's copy is the app's.
        let folder = SecretStores.isApp
            ? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("com.tvbox.yingxia/PluginAccounts")
            : FileManager.default.temporaryDirectory.appendingPathComponent("yingxia-plugin-accounts-\(ProcessInfo.processInfo.processIdentifier)")
        return folder.appendingPathComponent("accounts.json")
    }
    private static var legacyDefaults: (defaults: UserDefaults, key: String)? {
        #if os(tvOS)
        SecretStores.isApp ? (.standard, "cloudDriveAccounts") : nil
        #else
        nil
        #endif
    }
}

/// The plugin tried to open an Android-only QR login flow whose code couldn't be read. Plugins sign in
/// to Quark, UC, Baidu and Aliyun themselves (PluginSignIn shows their code); this only reaches the viewer
/// when that didn't work.
public enum CloudDriveLoginRequired: String, LocalizedError, Sendable {
    case quark, uc, baidu, aliyun

    init?(envelope: [String: JSONValue]) {
        guard envelope["errorCode"]?.string == "cloud_login_required",
              let drive = envelope["drive"]?.string else { return nil }
        self.init(rawValue: drive)
    }

    public func message(language: String? = nil) -> String {
        let name = switch self {
        case .quark: "Quark"
        case .uc: "UC"
        case .baidu: "Baidu Netdisk"
        case .aliyun: "Aliyun Drive"
        }
        return L10n.text("This line plays from %@, but its sign-in code couldn't be shown. Choose another line.",
                         L10n.text(name, language: language), language: language)
    }
    public var errorDescription: String? { message() }
}
