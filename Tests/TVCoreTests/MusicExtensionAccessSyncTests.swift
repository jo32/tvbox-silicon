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
