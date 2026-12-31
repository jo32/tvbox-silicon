import Foundation
import Testing
@testable import TVCore

private let fileScript = "/*!\n * @name 本地音源\n * @version 1.0\n */\nlx.on('request', () => ({}))\n"

@Test @MainActor func musicSourcesFollowTheirOrderSwitchesAndRemovals() throws {
    let cloud = SourceSyncCloud(), phone = SourceSyncDevice(cloud), pad = SourceSyncDevice(cloud)
    defer { phone.clean(); pad.clean() }
    phone.addLX("网络音源", origin: "https://example.com/lx/source.js")
    let local = phone.addLX("本地音源", script: fileScript)
    phone.sync.flush()
    pad.sync.flush()
    #expect(pad.lx.sources.map(\.info.name) == ["网络音源", "本地音源"])
    #expect(pad.lx.sources.first?.origin?.absoluteString == "https://example.com/lx/source.js")
    // A source with an address is fetched from it when first played; one imported from a file brings its text.
    #expect(!FileManager.default.fileExists(atPath: pad.lx.file(pad.lx.sources[0].id).path))
    let copied = try #require(pad.lx.sources.last)
    #expect(try String(contentsOf: pad.lx.file(copied.id), encoding: .utf8) == fileScript)
    #expect(pad.lx.sources.allSatisfy { $0.sources == ["kw": ["128k", "320k"], "tx": ["128k"]] })

    pad.lx.moveToTop(copied.id)
    pad.lx.setEnabled(pad.lx.sources[1].id, false)
    pad.sync.flush()
    phone.sync.flush()
    #expect(phone.lx.sources.map(\.info.name) == ["本地音源", "网络音源"])
    #expect(phone.lx.sources.map(\.enabled) == [true, false])

    // Removed on the phone: gone from the pad with its file, and the removal keeps it from coming back.
    phone.lx.remove(local.id)
    phone.sync.flush()
    pad.sync.flush()
    phone.sync.flush()
    pad.sync.flush()
    #expect(pad.lx.sources.map(\.info.name) == ["网络音源"])
    #expect(phone.lx.sources.map(\.info.name) == ["网络音源"])
    #expect(!FileManager.default.fileExists(atPath: pad.lx.file(copied.id).path))
}

@Test @MainActor func musicExtensionsTravelWithTheirSwitchAndScript() throws {
    let cloud = SourceSyncCloud(), phone = SourceSyncDevice(cloud), mac = SourceSyncDevice(cloud)
    defer { phone.clean(); mac.clean() }
    phone.addExtension("电台", origin: "https://example.com/allfm.js")
    let local = phone.addExtension("我的扩展", script: "/*!\n * @name 我的扩展\n */\nfunction getSongInfo() {}\n")
    phone.sync.flush()
    mac.sync.flush()
    #expect(mac.extensions.extensions.map(\.name) == ["电台", "我的扩展"])
    #expect(mac.extensions.extensions.first?.functions == ["getConfig", "search", "getSongInfo"])
    let copied = try #require(mac.extensions.extensions.last)
    #expect(try String(contentsOf: mac.extensions.file(copied.id), encoding: .utf8).contains("getSongInfo"))
    mac.extensions.setEnabled(copied.id, false)
    mac.sync.flush()
    phone.sync.flush()
    #expect(phone.extensions.item(local.id)?.enabled == false)
    phone.extensions.remove(local.id)
    phone.sync.flush()
    mac.sync.flush()
    #expect(mac.extensions.extensions.map(\.name) == ["电台"])
}
