import Foundation
import Testing
@testable import TVCore

// Copy from iPhone or iPad carries sign-ins (owner 12-18) sealed with the receiving screen's one-time key, and lets the
// phone pick what to send: what isn't sent stays as it is on the other device, even on Replace.

private let key = Data((0..<32).map { UInt8($0) })
private let link = BackupTransferLink(page: URL(string: "http://192.168.1.5:51234/482913")!, key: key)!
private let quark = TransferSignIn(id: "drive.quark", name: "Quark", value: .object(["quarkCookie": .string("__pus=SECRET-COOKIE")]))

@Test func signInsOpenOnlyWithTheScreensKeyAndCode() throws {
    let sealed = try SignInTransfer.seal([quark], key: key, link: link)
    #expect(!sealed.contains("SECRET") && !(String(data: Data(base64Encoded: sealed)!, encoding: .utf8) ?? "").contains("SECRET"))
    #expect(try SignInTransfer.open(sealed, key: key, link: link) == [quark])
    // Sealed twice, never the same bytes: a new nonce each time.
    #expect(try SignInTransfer.seal([quark], key: key, link: link) != sealed)
    // Another key, another code or screen, or a changed byte: nothing opens.
    var other = key; other[0] ^= 1
    #expect(throws: (any Error).self) { try SignInTransfer.open(sealed, key: other, link: link) }
    let otherCode = BackupTransferLink(page: URL(string: "http://192.168.1.5:51234/482914")!, key: key)!
    #expect(throws: (any Error).self) { try SignInTransfer.open(sealed, key: key, link: otherCode) }
    let otherScreen = BackupTransferLink(page: URL(string: "http://192.168.1.6:51234/482913")!, key: key)!
    #expect(throws: (any Error).self) { try SignInTransfer.open(sealed, key: key, link: otherScreen) }
    var bytes = Data(base64Encoded: sealed)!
    bytes[bytes.count / 2] ^= 0x40
    #expect(throws: (any Error).self) { try SignInTransfer.open(bytes.base64EncodedString(), key: key, link: link) }
    #expect(throws: (any Error).self) { try SignInTransfer.open("not base64", key: key, link: link) }
    #expect(SignInTransfer.newKey().count == 32 && SignInTransfer.newKey() != SignInTransfer.newKey())
}

@Test func theKeyRidesInTheLinksFragmentOnly() throws {
    let url = link.url.absoluteString
    #expect(url.hasPrefix("yingxia://transfer?to=http://192.168.1.5:51234/482913#key="))
    let read = try #require(BackupTransferLink(link.url))
    #expect(read == link && read.key == key)
    // The key never reaches the page the backup is posted to.
    #expect(read.upload.absoluteString == "http://192.168.1.5:51234/482913/backup")
    // An older screen's code has no key: it still works, without sign-ins.
    let old = try #require(BackupTransferLink(URL(string: "yingxia://transfer?to=http://192.168.1.5:51234/482913")!))
    #expect(old.key == nil && !old.url.absoluteString.contains("#"))
    let short = try #require(BackupTransferLink(URL(string: "yingxia://transfer?to=http://192.168.1.5:51234/482913#key=AAAA")!))
    #expect(short.key == nil)
    // So does a link with no key: the backup goes alone.
    let document = BackupDocument(device: "Phone", appVersion: "1")
    let body = try SignInTransfer.body(document, signIns: [quark], link: old)
    #expect(SignInTransfer.sealed(in: body) == nil && !String(decoding: body, as: UTF8.self).contains("SECRET"))
}

@Test func sealedSignInsNeverReachABackupFile() throws {
    var document = BackupDocument(device: "Phone", appVersion: "1")
    document.danmakuServers = ["https://d.example/api"]
    let body = try SignInTransfer.body(document, signIns: [quark], link: link)
    let text = String(decoding: body, as: UTF8.self)
    #expect(text.contains("\"secrets\"") && !text.contains("SECRET-COOKIE"))
    // The screen takes the backup and the sealed sign-ins apart.
    let request = LANDrop.Request(method: "POST", path: "/482913/backup", query: [:], headers: ["content-type": "application/json"], body: body)
    let (response, event) = LANDrop.respond(to: request, code: "482913", status: .idle, purpose: .backup)
    #expect(response.status == 200)
    guard case .backup(let received, let sealed?) = event else { Issue.record("no sign-ins: \(String(describing: event))"); return }
    #expect(try SignInTransfer.open(sealed, key: key, link: link) == [quark])
    #expect(received.danmakuServers == document.danmakuServers)
    // Export Backup, WebDAV and automatic backups write `encoded()`: no `secrets`, even from a document read from a body.
    let file = String(decoding: try received.encoded(), as: UTF8.self)
    #expect(!file.contains("secrets") && !file.contains("SECRET"))
    #expect(BackupScrubber.isSecret(SignInTransfer.field))
    // A backup without sign-ins is taken as before.
    let plain = LANDrop.Request(method: "POST", path: "/482913/backup", query: [:], headers: ["content-type": "application/json"],
                                body: try document.encoded())
    #expect(LANDrop.respond(to: plain, code: "482913", status: .idle, purpose: .backup).1 == .backup(document, sealed: nil))
}

@Test func driveSignInsMergeOrReplacePerDrive() {
    let fields = ["ucCookie", "ucToken"]
    let theirs: [String: JSONValue] = ["ucCookie": .string("theirs"), "ucToken": .string(""), "quarkCookie": .string("not uc")]
    // Not signed in here: Merge takes theirs, only that drive's fields that have something.
    let empty: [String: JSONValue] = ["ucCookie": .string(""), "ucToken": .string(""), "quarkCookie": .string("mine")]
    let merged = SignInTransfer.takeDrive(fields, ours: empty, theirs: theirs, replace: false)
    #expect(merged == ["ucCookie": .string("theirs"), "ucToken": .string(""), "quarkCookie": .string("mine")])
    // Signed in here: Merge keeps this device's, Replace takes theirs and keeps a field they didn't send.
    let mine: [String: JSONValue] = ["ucCookie": .string("mine"), "ucToken": .string("my token"), "quarkCookie": .string("mine")]
    #expect(SignInTransfer.takeDrive(fields, ours: mine, theirs: theirs, replace: false) == nil)
    #expect(SignInTransfer.takeDrive(fields, ours: mine, theirs: theirs, replace: true)
            == ["ucCookie": .string("theirs"), "ucToken": .string("my token"), "quarkCookie": .string("mine")])
    // The same sign-in on both is no change.
    #expect(SignInTransfer.takeDrive(fields, ours: merged!, theirs: theirs, replace: true) == nil)
}

@Test func everyDriveAccountFieldHasADrive() {
    let fields = Set(Mirror(reflecting: CloudDriveAccounts()).children.compactMap(\.label))
    let covered = Set(SignInTransfer.drives.flatMap(\.fields))
    #expect(fields == covered, "a new CloudDriveAccounts field needs a drive in SignInTransfer.drives")
}

@Test func sourceVariablesAddUpByNameAndSubscription() {
    let mine = [SourceVariable(key: "token", value: "mine", config: nil), SourceVariable(key: "other", value: "x", config: "a")]
    let theirs = [SourceVariable(key: "token", value: "theirs", config: nil), SourceVariable(key: "new", value: "y", config: nil)]
    let merged = SignInTransfer.mergeList(mine, theirs, replace: false) { "\($0.config ?? "")\n\($0.key)" }
    #expect(merged.map(\.value) == ["mine", "x", "y"])
    let replaced = SignInTransfer.mergeList(mine, theirs, replace: true) { "\($0.config ?? "")\n\($0.key)" }
    #expect(replaced.map(\.value) == ["theirs", "x", "y"] && replaced[0].id == mine[0].id)
}

@Test func aSourceAccountIsSavedAsASignInWouldSaveIt() throws {
    let id = "xfer" + String(UInt32.random(in: 0...UInt32.max))
    defer { SourceAccount.signOut(id) }
    let theirs = TransferSignIn(id: "source-account." + id, name: "Site", value: SignInTransfer.json(SourceAccount(cookie: "theirs=1", name: "T"))!)
    // Not signed in here: added on Merge.
    #expect(SignInTransfer.apply([theirs], mode: .merge).added == 1)
    #expect(SourceAccount.load(id).cookie == "theirs=1")
    // Signed in here: Merge keeps this device's, Replace takes the other device's.
    try SourceAccount(cookie: "mine=1", name: "M").save(id)
    #expect(SignInTransfer.apply([theirs], mode: .merge).added == 0)
    #expect(SourceAccount.load(id).cookie == "mine=1")
    #expect(SignInTransfer.apply([theirs], mode: .replace).added == 1)
    #expect(SourceAccount.load(id).cookie == "theirs=1")
    // Something this build doesn't know is skipped.
    #expect(SignInTransfer.apply([TransferSignIn(id: "future.thing", name: "", value: .null)], mode: .replace).added == 0)
}

// MARK: Picking what to send

@MainActor @Test func replaceLeavesWhatWasntSentAlone() throws {
    let defaults = UserDefaults(suiteName: "xfer." + UUID().uuidString)!
    let history = PlaybackHistory(file: FileManager.default.temporaryDirectory.appending(path: "xfer-\(UUID().uuidString).json"), defaults: defaults)
    let here = BackupLibrary(defaults: defaults, playback: defaults, history: history)
    here.pinned.adopt(["origin|z"])
    here.defaults.set(true, forKey: "autoPlayNextEpisode")
    let mine = [SubscriptionEntry(address: "https://mine.example/s.json")]

    var profile = ProfileBackup(id: Profile.mainID, name: "")
    profile.subscriptions = [SubscriptionEntry(address: "https://theirs.example/s.json")]
    profile.pinnedSources = ["origin|a"]
    profile.settings = ["autoPlayNextEpisode": .bool(false)]
    profile.settingsKeys = BackupSettings.profileKeys.keys.sorted()
    var document = BackupDocument(device: "Phone", appVersion: "1")
    document.profiles = [profile, ProfileBackup(id: "kids", name: "Kids")]
    document.danmakuServers = ["https://d.example/api"]
    document.settings = ["colorTheme": .string("ocean")]

    // Every part picked is the whole backup, as before.
    #expect(document.only(Set(BackupPart.allCases)) == document)
    #expect(document.includedParts == Set(BackupPart.allCases))

    // Only Subscriptions: the rest is left out and named as left out.
    let sent = try BackupDocument.decode(document.only([.subscriptions]).encoded())
    #expect(sent.parts == ["subscriptions"] && sent.includedParts == [.subscriptions])
    #expect(sent.profiles.map(\.id) == [Profile.mainID])
    #expect(sent.profiles[0].pinnedSources.isEmpty && sent.profiles[0].settings.isEmpty && sent.danmakuServers.isEmpty && sent.settings.isEmpty)
    #expect(sent.count(.subscriptions) == 1 && sent.count(.sourceSettings) == 0)
    // Replace takes the subscriptions and leaves the pinned sources and preferences here as they were.
    let list = here.restore(sent.profiles[0], subscriptions: mine, mode: .replace, parts: sent.includedParts)
    #expect(list.map(\.address) == ["https://theirs.example/s.json"])
    #expect(here.pinned.savedKeys == ["origin|z"])
    #expect(here.defaults.bool(forKey: "autoPlayNextEpisode"))

    // Only Video Source Settings: the subscriptions here stay, the pinned sources are the backup's.
    let choices = try BackupDocument.decode(document.only([.sourceSettings, .profiles]).encoded())
    #expect(choices.profiles.map(\.id) == [Profile.mainID, "kids"] && choices.profiles[0].subscriptions.isEmpty)
    let kept = here.restore(choices.profiles[0], subscriptions: mine, mode: .replace, parts: choices.includedParts)
    #expect(kept == mine)
    #expect(here.pinned.savedKeys == ["origin|a"])
    #expect(here.defaults.bool(forKey: "autoPlayNextEpisode"))
    // A file from before parts could be picked holds every part.
    let old = try BackupDocument.decode(Data(#"{"format":"yingxia-backup","version":5}"#.utf8))
    #expect(old.parts == nil && old.includes(.servers))
}
