import Foundation
import Testing
@testable import TVCore

/// Each music extension's Allow answer (#7304) travels with it through iCloud sync and backups.

@Test @MainActor func musicExtensionAnswersTravelWithTheirExtension() async throws {
    let cloud = SourceSyncCloud(), phone = SourceSyncDevice(cloud), mac = SourceSyncDevice(cloud)
    defer { phone.clean(); mac.clean() }
    let radio = phone.addExtension("电台", origin: "https://example.com/allfm.js")
    let local = phone.addExtension("我的扩展", script: "/*!\n * @name 我的扩展\n */\nfunction getSongInfo() {}\n")
    phone.addExtension("没回答", origin: "https://example.com/other.js")
    await phone.access.set(radio.id, to: .allowed)
    await phone.access.set(local.id, to: .denied)
    phone.sync.flush()
    mac.sync.flush()
    let macRadio = try #require(mac.extensions.extensions.first { $0.name == "电台" })
    let macLocal = try #require(mac.extensions.extensions.first { $0.name == "我的扩展" })
    let macOther = try #require(mac.extensions.extensions.first { $0.name == "没回答" })
    #expect(await mac.access.answer(for: macRadio.id) == .allowed)
    #expect(await mac.access.answer(for: macLocal.id) == .denied)
    #expect(await mac.access.answer(for: macOther.id) == .asks)
    // Ask First on the Mac: the phone asks again too.
    await mac.access.set(macRadio.id, to: .asks)
    mac.sync.flush()
    phone.sync.flush()
    #expect(await phone.access.answer(for: radio.id) == .asks)
    #expect(await phone.access.answer(for: local.id) == .denied)
    // Removing an extension forgets its answer everywhere.
    await phone.access.forget(local.id)
    phone.extensions.update { $0.removeAll { $0.id == local.id } }
    phone.sync.flush()
    mac.sync.flush()
    #expect(mac.access.answers().isEmpty)
}

@Test @MainActor func anAnswerThatArrivesBeforeItsExtensionWaitsForIt() async throws {
    let cloud = SourceSyncCloud(), phone = SourceSyncDevice(cloud)
    defer { phone.clean() }
    phone.extensions.adoptAccess([CloudSyncItem(id: "url:https://example.com/allfm.js", value: true, stamp: Date())], access: phone.access)
    #expect(phone.access.answers().isEmpty)
    #expect(phone.extensions.accessSyncValues(phone.access) == ["url:https://example.com/allfm.js": true])
    let radio = phone.addExtension("电台", origin: "https://example.com/allfm.js")
    #expect(phone.extensions.accessSyncValues(phone.access) == ["url:https://example.com/allfm.js": true])
    #expect(await phone.access.answer(for: radio.id) == .allowed)
    #expect(phone.access.pendingAnswers().isEmpty)
}

@Test func backupsCarryEachExtensionsAnswer() async throws {
    let access = MusicExtensionAccess(defaults: try #require(UserDefaults(suiteName: "music-access-\(UUID().uuidString)")),
                                      ask: { _ in nil }, loadVariables: { [] }, loadCookies: { [] })
    // Merge keeps an answer given here; Replace takes the backup's.
    await access.set("a", to: .denied)
    await BackupSources.restoreAccess(true, to: "a", mode: .merge, version: BackupDocument.currentVersion, access: access)
    await BackupSources.restoreAccess(true, to: "b", mode: .merge, version: BackupDocument.currentVersion, access: access)
    #expect(access.answers() == ["a": false, "b": true])
    await BackupSources.restoreAccess(true, to: "a", mode: .replace, version: BackupDocument.currentVersion, access: access)
    #expect(access.answers()["a"] == true)
    // No answer: Replace asks first again, unless the backup is older than answers in backups.
    await BackupSources.restoreAccess(nil, to: "a", mode: .replace, version: 4, access: access)
    #expect(access.answers()["a"] == true)
    await BackupSources.restoreAccess(nil, to: "a", mode: .replace, version: BackupDocument.currentVersion, access: access)
    #expect(access.answers()["a"] == nil)

    // The answer is a new key: an older backup reads without it, and an answer only goes in when there is one.
    let old = try JSONDecoder().decode(BackupScript.self, from: Data(#"{"name":"电台","enabled":true}"#.utf8))
    #expect(old.access == nil)
    let asks = String(decoding: try JSONEncoder().encode(BackupScript(name: "电台", origin: nil, script: nil)), as: UTF8.self)
    #expect(!asks.contains("access"))
    let allowed = try JSONEncoder().encode(BackupScript(name: "电台", origin: nil, script: nil, access: true))
    #expect(try JSONDecoder().decode(BackupScript.self, from: allowed).access == true)
}
