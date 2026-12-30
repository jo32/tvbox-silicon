import Foundation
import Testing
@testable import TVCore

private func playlist(_ name: String, _ address: String) -> LiveSource { LiveSource(name: name, url: URL(string: address)!) }
private let huya = LiveSource(name: "Huya", url: URL(string: "huya://rooms")!)

@Test @MainActor func hiddenLiveSourcesPersistAndSync() throws {
    let suite = "hidden.live." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let news = playlist("News", "https://one.example/tv.m3u")
    let hidden = HiddenLiveSources(defaults: defaults)
    var changes = 0
    hidden.onChange = { changes += 1 }
    hidden.setHidden([huya, news], hidden: true)
    hidden.setHidden([huya], hidden: true)
    #expect(hidden.contains(huya) && hidden.contains(news))
    // Known by address: the same playlist under another name (a subscription's title) is the same one.
    #expect(hidden.contains(playlist("My list", "https://one.example/tv.m3u")))
    #expect(HiddenLiveSources(defaults: defaults).contains(huya))
    #expect(changes == 1)
    hidden.setHidden([huya], hidden: false)
    #expect(!hidden.contains(huya) && hidden.savedKeys == ["https://one.example/tv.m3u"])
    // Another device's list replaces this one's without being sent back.
    hidden.adopt(["huya://rooms"])
    #expect(hidden.contains(huya) && !hidden.contains(news) && changes == 2)
}

@Test @MainActor func smallImportedFilesSyncAndLargeOnesStay() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let tag = UUID().uuidString.prefix(8)
    let small = folder.appending(path: "live-\(tag).m3u"), large = folder.appending(path: "big-\(tag).txt")
    let binary = folder.appending(path: "bin-\(tag).json")
    try Data("#EXTM3U\n#EXTINF:-1,News\nhttps://tv.example/news.m3u8\n".utf8).write(to: small)
    // Random text doesn't compress, so it can't fit the budget.
    try Data((0..<300_000).map { _ in UInt8.random(in: 0...255) }).base64EncodedData().write(to: large)
    try Data([0xff, 0xfe, 0x00, 0xd8]).write(to: binary)
    let addresses = try [large, small, binary].map { try ImportedFiles.add($0).absoluteString }
    defer { addresses.forEach(ImportedFiles.remove) }
    let texts = ImportedFiles.syncedTexts(for: addresses + ["https://web.example/tv.m3u"])
    #expect(Array(texts.keys) == [small.lastPathComponent])

    // Another device: the file arrives and its address loads.
    ImportedFiles.remove(addresses[1])
    #expect(ImportedFiles.isMissing(addresses[1]))
    #expect(ImportedFiles.adopt(texts))
    #expect(!ImportedFiles.adopt(texts))
    #expect(try ImportedFiles.data(at: URL(string: addresses[1])!) == Data(texts[small.lastPathComponent]!.utf8))
    // Names that would leave the folder are not written.
    #expect(!ImportedFiles.adopt(["../x.m3u": "x", ".hidden": "x", "": "x"]))
}

/// Imported files take what iCloud's room leaves, 160 KB to 512 KB compressed in 64 KB steps, so a file too large for
/// the old fixed share now goes, and Settings names the ones that still don't.
@Test @MainActor func importedFilesTakeTheRoomICloudLeaves() throws {
    #expect(ImportedFiles.syncBudget(room: nil) == 160 * 1024)
    #expect(ImportedFiles.syncBudget(room: 10_000) == 160 * 1024)
    #expect(ImportedFiles.syncBudget(room: 300 * 1024 + 5) == 256 * 1024)
    #expect(ImportedFiles.syncBudget(room: 2_000_000) == 512 * 1024)

    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let tag = UUID().uuidString.prefix(8)
    let large = folder.appending(path: "large-\(tag).js"), binary = folder.appending(path: "bin-\(tag).json")
    // About 300 KB compressed: over the old 160 KB, within 512 KB.
    try Data((0..<300_000).map { _ in UInt8.random(in: 0...255) }).base64EncodedData().write(to: large)
    try Data([0xff, 0xfe, 0x00, 0xd8]).write(to: binary)
    let addresses = try [large, binary].map { try ImportedFiles.add($0).absoluteString }
    defer { addresses.forEach(ImportedFiles.remove) }
    #expect(ImportedFiles.syncedTexts(for: addresses).isEmpty)
    #expect(ImportedFiles.unsyncedNames(for: addresses) == [large.lastPathComponent, binary.lastPathComponent])
    let texts = ImportedFiles.syncedTexts(for: addresses, budget: ImportedFiles.largestSyncBudget)
    #expect(Array(texts.keys) == [large.lastPathComponent])
    #expect(ImportedFiles.unsyncedNames(for: addresses + ["https://web.example/tv.m3u"], budget: ImportedFiles.largestSyncBudget)
            == [binary.lastPathComponent])
}

/// A swipe up on a bare live picture opens the lines panel (#11197); otherwise the swipe stays AVKit's.
@Test func liveSwipeUpOpensPanelOnlyWhenBare() {
    #expect(LiveChannelZap.swipeUpOpensPanel(live: true, lineCount: 2, hasChannels: false, controlsShown: false, presenting: false))
    #expect(LiveChannelZap.swipeUpOpensPanel(live: true, lineCount: 1, hasChannels: true, controlsShown: false, presenting: false))
    #expect(!LiveChannelZap.swipeUpOpensPanel(live: true, lineCount: 1, hasChannels: false, controlsShown: false, presenting: false))
    #expect(!LiveChannelZap.swipeUpOpensPanel(live: false, lineCount: 2, hasChannels: true, controlsShown: false, presenting: false))
    #expect(!LiveChannelZap.swipeUpOpensPanel(live: true, lineCount: 2, hasChannels: true, controlsShown: true, presenting: false))
    #expect(!LiveChannelZap.swipeUpOpensPanel(live: true, lineCount: 2, hasChannels: true, controlsShown: false, presenting: true))
}
