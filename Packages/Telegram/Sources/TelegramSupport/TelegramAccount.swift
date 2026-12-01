import Foundation
import Combine
import Security
@preconcurrency import TDLibKit

public struct TelegramVideo: Identifiable, Sendable {
    public let chatID: Int64
    public let id: Int64
    public let title: String
    public let caption: String
    public let name: String
    public let fileID: Int
    public let size: Int64
    public let date: Foundation.Date
    public let duration: Int
    public let thumbnail: Data?
    public let thumbnailFileID: Int?

    public static func acceptsDocument(name: String, mime: String) -> Bool {
        mime.hasPrefix("video/") || ["mp4", "mkv", "mov", "m4v", "avi", "webm", "ts", "wmv"].contains((name as NSString).pathExtension.lowercased())
    }

    static func from(_ message: Message) -> Self? {
        let file: TDLibKit.File, caption: String, name: String, duration: Int, thumbnail: Data?
        let thumbnailFileID: Int?
        switch message.content {
        case .messageVideo(let content):
            file = content.video.video; caption = content.caption.text; name = content.video.fileName
            duration = content.video.duration; thumbnail = content.video.minithumbnail?.data
            thumbnailFileID = content.video.thumbnail?.file.id
        case .messageDocument(let content):
            let document = content.document
            guard acceptsDocument(name: document.fileName, mime: document.mimeType) else { return nil }
            file = document.document; caption = content.caption.text; name = document.fileName
            duration = 0; thumbnail = document.minithumbnail?.data
            thumbnailFileID = document.thumbnail?.file.id
        default: return nil
        }
        // Empty when the post has neither a caption nor a file name; the app shows its own "Telegram Video".
        let title = caption.split(separator: "\n").first.map(String.init) ?? name
        return Self(chatID: message.chatId, id: message.id, title: title,
                    caption: caption, name: name, fileID: file.id, size: file.size,
                    date: Foundation.Date(timeIntervalSince1970: TimeInterval(message.date)), duration: duration,
                    thumbnail: thumbnail, thumbnailFileID: thumbnailFileID)
    }
}

public struct TelegramPage: Sendable {
    public let videos: [TelegramVideo]
    public let nextMessageID: Int64
}

public enum TelegramLoginState: Equatable, Sendable {
    case stopped, starting, phone, code, password(String), qr(String), ready, closing, unavailable, other(String)
}

public enum TelegramFailure: LocalizedError, Sendable {
    case notSignedIn, invalidTarget, invalidFile, incompleteRange, closed, noAnswer
    /// An error Telegram sent back, by its code (PHONE_NUMBER_INVALID, ...).
    case telegram(String)
    public var errorDescription: String? {
        switch self {
        case .noAnswer: "Telegram did not answer. Check your connection and try again."
        case .telegram(let message): Self.describe(message)
        case .notSignedIn: "Sign in to Telegram under Settings → Accounts → Telegram."
        case .invalidTarget: "Enter the address of a public Telegram channel or supergroup."
        case .invalidFile: "This Telegram message has no available video."
        case .incompleteRange: "Telegram has not finished downloading the requested part. Retry playback."
        case .closed: "The Telegram video has been closed."
        }
    }

    /// Telegram's codes in words. Codes not listed here are shown as Telegram sent them.
    static func describe(_ message: String) -> String {
        let code = message.uppercased()
        if code.hasPrefix("FLOOD_WAIT") || code.contains("TOO MANY REQUESTS") || code.hasPrefix("PHONE_NUMBER_FLOOD") {
            return "Telegram has had too many sign-in attempts. Wait a while, then try again."
        }
        switch code {
        case "PHONE_NUMBER_INVALID": return "Telegram says this phone number is invalid. Enter it with the country code, starting with +."
        case "PHONE_NUMBER_BANNED": return "Telegram has banned this phone number."
        case "PHONE_CODE_INVALID", "PHONE_CODE_EMPTY": return "That login code is wrong. Check the code Telegram sent and try again."
        case "PHONE_CODE_EXPIRED": return "That login code has expired. Enter your phone number again to get a new one."
        case "PASSWORD_HASH_INVALID": return "That two-step verification password is wrong."
        case "API_ID_INVALID", "API_ID_PUBLISHED_FLOOD": return "Telegram rejected this build's app credentials."
        default: return "Telegram: \(message)"
        }
    }
}

/// Native account/session support delegates the protocol, authentication, networking,
/// file cache and response routing to TDLibKit/TDLib. No custom MTProto implementation.
@MainActor
public final class TelegramAccount: ObservableObject {
    public static let shared = TelegramAccount()
    @Published public private(set) var state: TelegramLoginState = .stopped
    @Published public private(set) var error: String?
    @Published public private(set) var savedAPIID: Int?
    @Published public private(set) var accountLabel: String?
    public var signedIn: Bool { state == .ready }
    /// Made on first sign-in or session restore, never at launch for everyone: TDLibKit's manager starts
    /// a thread that polls TDLib for as long as it lives.
    private var manager: TDLibClientManager?
    private var client: TDLibClient?
    private var parameters: (Int, String)?
    private var signingOut = false
    private var chats: [String: Int64] = [:]
    private var playbackFiles: [Int: Int] = [:]
    private var trimming: (UUID, Task<Void, Never>)?
    private var root: URL!
    private var files: URL!

    private init() {}

    private struct Credentials: Codable {
        let id: Int
        let hash: String
    }

    private static let credentialItem: [String: String] = [
        kSecClass as String: kSecClassGenericPassword as String,
        kSecAttrService as String: "Yingxia.Telegram.API",
        kSecAttrAccount as String: "user"
    ]

    private static func credentials() throws -> Credentials? {
        var item: CFTypeRef?
        var query: [String: Any] = credentialItem
        query[kSecReturnData as String] = true
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return try JSONDecoder().decode(Credentials.self, from: data)
    }

    public func saveCredentials(id rawID: String, hash rawHash: String) throws {
        guard client == nil else { return }
        let hash = rawHash.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = Int(rawID.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...Int(Int32.max)).contains(id),
              hash.range(of: "^[0-9a-fA-F]{32}$", options: .regularExpression) != nil else {
            throw TelegramFailure.telegram("Enter a valid Telegram API ID and API hash.")
        }
        let data = try JSONEncoder().encode(Credentials(id: id, hash: hash))
        let query = Self.credentialItem
        var item: [String: Any] = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let added = SecItemAdd(item as CFDictionary, nil)
        let status = added == errSecDuplicateItem
            ? SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            : added
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        savedAPIID = id
        error = nil
        state = .stopped
    }

    public func removeCredentials() throws {
        guard client == nil else { return }
        let status = SecItemDelete(Self.credentialItem as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        savedAPIID = nil
        error = nil
        state = .unavailable
    }

    public func refreshConfiguration() {
        guard client == nil else { return }
        do {
            savedAPIID = try Self.credentials()?.id
            state = savedAPIID == nil ? .unavailable : .stopped
            error = nil
        } catch {
            savedAPIID = nil
            state = .unavailable
            self.error = error.localizedDescription
        }
    }

    public func cancelSignIn() {
        guard client != nil, !signedIn, state != .closing else { return }
        signingOut = true
        state = .closing
        close()
    }

    /// The session's database under Application Support, and TDLib's file cache (up to 2 GB of video) under
    /// Caches, where the system may reclaim it.
    nonisolated static func folders(_ bundle: Bundle = .main, apiID: Int) -> (root: URL, files: URL) {
        let name = bundle.bundleIdentifier ?? "Yingxia"
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return (support.appendingPathComponent(name).appendingPathComponent("TelegramUserAPI", isDirectory: true).appendingPathComponent(String(apiID), isDirectory: true),
                caches.appendingPathComponent(name).appendingPathComponent("TelegramUserAPI", isDirectory: true).appendingPathComponent(String(apiID), isDirectory: true))
    }

    /// At launch and for Telegram sources: restore the session of someone who signed in before. Nobody
    /// else starts TDLib or talks to Telegram until they open Settings › Telegram.
    public func resume(bundle: Bundle = .main) {
        guard client == nil, let credentials = try? Self.credentials(),
              FileManager.default.fileExists(atPath: Self.folders(bundle, apiID: credentials.id).root.appendingPathComponent("database").path) else { return }
        start(bundle: bundle)
    }

    public func cover(channel: String, messageID: Int64) async throws -> Data {
        let message = try await video(channel: channel, messageID: messageID)
        guard signedIn, let client, let id = message.thumbnailFileID else { throw TelegramFailure.invalidFile }
        let limit = 2 * 1024 * 1024
        let file = try await client.downloadFile(fileId: id, limit: Int64(limit), offset: 0, priority: 8, synchronous: true)
        guard file.local.isDownloadingCompleted, file.size > 0, file.size <= Int64(limit) else { throw TelegramFailure.invalidFile }
        return try await client.readFilePart(count: file.size, fileId: id, offset: 0).data
    }

    public func start(bundle: Bundle = .main) {
        guard client == nil else { return }
        let credentials: Credentials
        do {
            guard let stored = try Self.credentials() else { state = .unavailable; return }
            credentials = stored
        } catch {
            self.error = error.localizedDescription
            state = .unavailable
            return
        }
        parameters = (credentials.id, credentials.hash)
        savedAPIID = credentials.id
        (root, files) = Self.folders(bundle, apiID: credentials.id)
        state = .starting
        let manager = self.manager ?? TDLibClientManager()
        self.manager = manager
        client = manager.createClient { [weak self] data, _ in
            // File/message updates stay inside TDLib. Only auth state belongs on the UI actor.
            struct Header: Decodable {
                let type: String
                enum CodingKeys: String, CodingKey { case type = "@type" }
            }
            guard (try? JSONDecoder().decode(Header.self, from: data).type) == "updateAuthorizationState" else { return }
            Task { @MainActor in self?.update(data) }
        }
        if let client { _ = try? client.execute(query: DTO(SetLogVerbosityLevel(newVerbosityLevel: 0))) }
    }

    private func update(_ data: Data) {
        guard let update = try? client?.decoder.decode(Update.self, from: data),
              case .updateAuthorizationState(let change) = update else { return }
        switch change.authorizationState {
        case .authorizationStateWaitTdlibParameters:
            Task { await configure() }
        case .authorizationStateWaitPhoneNumber: state = .phone
        case .authorizationStateWaitCode: state = .code
        case .authorizationStateWaitPassword(let info): state = .password(info.passwordHint)
        case .authorizationStateWaitOtherDeviceConfirmation(let info): state = .qr(info.link)
        case .authorizationStateReady:
            state = .ready
            error = nil
            Task { await refreshAccountLabel() }
        case .authorizationStateLoggingOut, .authorizationStateClosing:
            accountLabel = nil
            state = .closing
        case .authorizationStateClosed:
            accountLabel = nil
            client = nil; chats.removeAll(); state = .stopped
            if signingOut {
                // Signed out: nothing is left to restore, so the next launch doesn't start TDLib again.
                signingOut = false
                try? FileManager.default.removeItem(at: root.appendingPathComponent("database"))
                try? FileManager.default.removeItem(at: files)
            }
        case .authorizationStateWaitEmailAddress, .authorizationStateWaitEmailCode:
            state = .other("This account requires email verification. Email sign-in is not supported yet.")
        case .authorizationStateWaitRegistration: state = .other("Use an existing Telegram account.")
        case .authorizationStateWaitPremiumPurchase: state = .other("Telegram requires a Premium login purchase for this account.")
        }
    }

    public func refreshAccountLabel() async {
        guard signedIn, accountLabel == nil, let client,
              let user = try? await client.getMe(), signedIn, self.client === client else { return }
        let name = [user.firstName, user.lastName].filter { !$0.isEmpty }.joined(separator: " ")
        let identifier: String
        if let username = user.usernames?.activeUsernames.first {
            identifier = "@\(username)"
        } else if user.phoneNumber.count >= 4 {
            identifier = "••••\(user.phoneNumber.suffix(4))"
        } else {
            identifier = "ID \(user.id)"
        }
        accountLabel = name.isEmpty ? identifier : "\(name) · \(identifier)"
    }

    private func configure() async {
        guard let client, let (id, hash) = parameters else { return }
        do {
            try prepareFolders()
            try await setParameters(client, id: id, hash: hash)
        } catch {
            // A database this device can't open (its key is kept on this device only, so a backup restored
            // elsewhere can't decrypt it): start a fresh session rather than stay at "starting" for good.
            try? FileManager.default.removeItem(at: root.appendingPathComponent("database"))
            do { try await telegram { try await setParameters(client, id: id, hash: hash) } }
            catch { self.error = error.localizedDescription }
        }
    }

    private func setParameters(_ client: TDLibClient, id: Int, hash: String) async throws {
        try await client.setTdlibParameters(apiHash: hash, apiId: id, applicationVersion: "Yingxia",
            databaseDirectory: root.appendingPathComponent("database").path,
            databaseEncryptionKey: databaseKey(), deviceModel: "Apple", filesDirectory: files.path,
            systemLanguageCode: Locale.current.language.languageCode?.identifier ?? "en", systemVersion: "",
            useChatInfoDatabase: true, useFileDatabase: true, useMessageDatabase: true,
            useSecretChats: false, useTestDc: false)
    }

    /// The session is bound to this device's key and the cache is video: neither belongs in a backup.
    private func prepareFolders() throws {
        for folder in [root!, files!] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            var url = folder
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        }
    }

    public func phone(_ value: String) async throws {
        // TDLib takes no phone number while a QR code waits to be scanned, and has no call to cancel one.
        if case .qr = state { try await startOver() }
        guard let client else { throw TelegramFailure.notSignedIn }
        let number = Self.phoneNumber(value)
        try await telegram { try await client.setAuthenticationPhoneNumber(phoneNumber: number, settings: nil) }
    }
    public func code(_ value: String) async throws {
        guard let client else { throw TelegramFailure.notSignedIn }
        let code = value.filter(\.isNumber)
        try await telegram { try await client.checkAuthenticationCode(code: code.isEmpty ? value : code) }
    }
    public func password(_ value: String) async throws {
        guard let client else { throw TelegramFailure.notSignedIn }
        try await telegram { try await client.checkAuthenticationPassword(password: value) }
    }
    public func qr() async throws {
        guard let client else { throw TelegramFailure.notSignedIn }
        try await telegram { try await client.requestQrCodeAuthentication(otherUserIds: []) }
    }

    /// International format: digits after a +. People often leave the + out or type spaces and dashes.
    nonisolated static func phoneNumber(_ value: String) -> String {
        "+" + value.filter(\.isNumber)
    }

    /// Drops the unfinished sign-in (nothing is signed in yet, so nothing is lost) and waits for a fresh one.
    private func startOver() async throws {
        if client != nil {
            signingOut = true
            close()
            try await wait { $0 == .stopped }
        }
        start()
        try await wait { $0 == .phone }
    }

    private func wait(_ reached: (TelegramLoginState) -> Bool) async throws {
        for _ in 0..<100 {
            if reached(state) { return }
            try await Task.sleep(for: .milliseconds(150))
        }
        throw TelegramFailure.noAnswer
    }

    /// TDLibKit's error bridges to "TDLibKit.Error error 1"; keep Telegram's own reason instead.
    private func telegram<T>(_ request: () async throws -> T) async throws -> T {
        do { return try await request() }
        catch let failure as TDLibKit.Error { throw TelegramFailure.telegram(failure.message) }
    }
    public func signOut() async throws {
        guard let client else { return }
        signingOut = true
        try await telegram { try await client.logOut() }
    }
    public func close() {
        guard let client else { return }
        // The manager continues receiving until authorizationStateClosed; no blocking main-thread loop.
        try? client.close(completion: { _ in })
    }

    public func retainPlayback(fileID: Int) async {
        if let job = trimming {
            await job.1.value
            if trimming?.0 == job.0 { trimming = nil }
        }
        playbackFiles[fileID, default: 0] += 1
    }
    public func releasePlayback(fileID: Int) async {
        if let count = playbackFiles[fileID], count > 1 { playbackFiles[fileID] = count - 1 }
        else { playbackFiles[fileID] = nil }
        guard playbackFiles.isEmpty, signedIn, let client else { return }
        // Reuse TDLib's eviction policy, like TelegramVideoTV; never trim an active stream.
        let owner = UUID()
        let task = Task { @MainActor in
            _ = try? await client.optimizeStorage(chatIds: [], chatLimit: 0, count: -1,
                excludeChatIds: [], fileTypes: [], immunityDelay: 60, returnDeletedFileStatistics: false,
                size: 2 << 30, ttl: -1)
        }
        trimming = (owner, task)
        await task.value
        if trimming?.0 == owner { trimming = nil }
    }

    public func resolve(_ username: String) async throws -> Int64 {
        guard signedIn, let client else { throw TelegramFailure.notSignedIn }
        let key = username.lowercased()
        if let id = chats[key] { return id }
        let chat = try await client.searchPublicChat(username: username)
        guard case .chatTypeSupergroup = chat.type else { throw TelegramFailure.invalidTarget }
        _ = try? await client.openChat(chatId: chat.id)
        chats[key] = chat.id
        return chat.id
    }

    /// Give an existing local session time to restore before falling back to web preview.
    public func availableForSource() async throws -> Bool {
        resume()
        for _ in 0..<100 {
            if state != .starting || error != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        return signedIn
    }

    public func page(channel: String, before: Int64 = 0, query: String = "") async throws -> TelegramPage {
        let chat = try await resolve(channel)
        guard let client else { throw TelegramFailure.notSignedIn }
        // TDLib's video filter excludes videos posted as documents. Read both and map
        // their actual content, as VideoMapper does in TelegramVideoTV.
        let result: [Message]
        if query.isEmpty {
            var history = try await client.getChatHistory(chatId: chat, fromMessageId: before, limit: 100,
                                                         offset: 0, onlyLocal: false).messages ?? []
            // Same cold-cache handling as iDuanJu: the first response can contain
            // just one local message while remote history is being populated.
            for _ in 0..<2 where history.count < 5 {
                try await Task.sleep(for: .milliseconds(150))
                let refreshed = try await client.getChatHistory(chatId: chat, fromMessageId: before,
                    limit: 100, offset: 0, onlyLocal: false).messages ?? []
                if refreshed.count > history.count { history = refreshed }
            }
            result = history
        } else {
            result = try await client.searchChatMessages(chatId: chat, filter: nil, fromMessageId: before,
                limit: 100, offset: 0, query: query, senderId: nil, topicId: nil).messages
        }
        let fresh = result.filter { before == 0 || $0.id < before }
        return TelegramPage(videos: fresh.compactMap(TelegramVideo.from), nextMessageID: fresh.last?.id ?? 0)
    }

    public func video(channel: String, messageID: Int64) async throws -> TelegramVideo {
        let chat = try await resolve(channel)
        guard let client else { throw TelegramFailure.notSignedIn }
        let message = try await client.getMessage(chatId: chat, messageId: messageID)
        guard let video = TelegramVideo.from(message) else { throw TelegramFailure.invalidFile }
        return video
    }

    /// Web preview favorites contain public post IDs, which aren't TDLib message IDs.
    /// Let TDLib resolve the public link; do not guess shifts or reinterpret a numeric ID.
    public func videoLink(channel: String, postID: Int64) async throws -> TelegramVideo {
        let chat = try await resolve(channel)
        guard let client else { throw TelegramFailure.notSignedIn }
        let link = try await client.getMessageLinkInfo(url: "https://t.me/\(channel)/\(postID)")
        guard link.isPublic, link.chatId == chat, let message = link.message,
              let video = TelegramVideo.from(message) else { throw TelegramFailure.invalidFile }
        return video
    }

    // TDLibKitEngine's streaming adapter, ported from iDuanJu.
    func streamFileState(_ id: Int32) async throws -> TDFileState {
        guard signedIn, let client else { throw TelegramFailure.notSignedIn }
        var file = try await client.getFile(fileId: Int(id))
        // Simulator reinstalls can move the app container while TDLib retains an
        // absolute cache path. Invalidate only that missing cached download.
        if !file.local.path.isEmpty, file.local.downloadedSize > 0,
           !FileManager.default.fileExists(atPath: file.local.path) {
            _ = try await client.deleteFile(fileId: Int(id))
            file = try await client.getFile(fileId: Int(id))
        }
        return TDFileState(size: Int(file.size), expectedSize: Int(file.expectedSize),
                           completed: file.local.isDownloadingCompleted, path: file.local.path)
    }
    func streamRequest(_ id: Int32, offset: Int, limit: Int, priority: Int) async throws {
        guard signedIn, let client else { throw TelegramFailure.notSignedIn }
        _ = try await client.downloadFile(fileId: Int(id), limit: Int64(limit), offset: Int64(offset), priority: priority, synchronous: false)
    }
    func streamPrefix(_ id: Int32, offset: Int) async throws -> Int {
        guard signedIn, let client else { throw TelegramFailure.notSignedIn }
        return Int(try await client.getFileDownloadedPrefixSize(fileId: Int(id), offset: Int64(offset)).size)
    }
    func streamRead(_ id: Int32, offset: Int, count: Int) async throws -> Data {
        guard signedIn, let client else { throw TelegramFailure.notSignedIn }
        return try await client.readFilePart(count: Int64(count), fileId: Int(id), offset: Int64(offset)).data
    }
    func streamCancel(_ id: Int32) async {
        _ = try? await client?.cancelDownloadFile(fileId: Int(id), onlyIfPending: false)
    }

    private func databaseKey() throws -> Data {
        #if targetEnvironment(simulator)
        // The isolated unsigned Simulator QA target has no Keychain entitlement.
        // Keep its key inside its own private sandbox; device builds use Keychain below.
        let path = root.appendingPathComponent("simulator-database.key")
        if FileManager.default.fileExists(atPath: path.path) {
            let saved = try Data(contentsOf: path)
            guard saved.count == 32 else { throw TelegramFailure.invalidFile }
            return saved
        }
        var key = Data(count: 32)
        let status = key.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        try key.write(to: path, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
        return key
        #else
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Yingxia.Telegram.Database", kSecAttrAccount as String: "key"]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data { return data }
        guard status == errSecItemNotFound else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        var data = Data(count: 32)
        let random = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard random == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(random)) }
        let addition = query.merging([kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 }
        let saved = SecItemAdd(addition as CFDictionary, nil)
        guard saved == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(saved)) }
        return data
        #endif
    }
}
