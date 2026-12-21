import Foundation
import Testing
@testable import TVCore

@Test func exportNamesAreSafeForEveryFilesystem() {
    #expect(CachedExport.name("Show: Episode 1/2") == "Show Episode 1 2")
    #expect(CachedExport.name("  .hidden.  ") == "hidden")
    #expect(CachedExport.name("A  B") == "A B")
    #expect(!CachedExport.name(String(repeating: "long ", count: 60)).isEmpty)
    #expect(CachedExport.name(String(repeating: "long ", count: 60)).count <= 120)
}

@Test func exportedFilesAreCopiedWithTheirOwnNames() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "cached-export-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let first = root.appending(path: "first.m4a"), second = root.appending(path: "second.m4a")
    try Data("one".utf8).write(to: first)
    try Data("two".utf8).write(to: second)

    let export = try await CachedExportWriter.prepare([
        CachedExport(source: first, filename: "Same.m4a"),
        CachedExport(source: second, filename: "Same.m4a"),
    ])
    defer { export.cleanup() }
    #expect(export.urls.map(\.lastPathComponent) == ["Same.m4a", "Same (2).m4a"])
    #expect(try Data(contentsOf: export.urls[0]) == Data("one".utf8))
    #expect(try Data(contentsOf: export.urls[1]) == Data("two".utf8))
}

@Test func exportingIntoAFolderKeepsTheFilesAlreadyThere() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "cached-folder-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appending(path: "source.m4a")
    try Data("new".utf8).write(to: source)
    let destination = root.appending(path: "export", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    let existing = destination.appending(path: "Same.m4a")
    try Data("old".utf8).write(to: existing)

    try await CachedExportWriter.export([CachedExport(source: source, filename: "Same.m4a")], into: destination)
    #expect(try Data(contentsOf: existing) == Data("old".utf8))
    #expect(try Data(contentsOf: destination.appending(path: "Same (2).m4a")) == Data("new".utf8))
}

/// Cached videos never leave the app (owner rule, 12-06): no export, share sheet, save panel or Files folder for them.
@Test func cachedVideosHaveNoWayOut() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let downloads = try String(contentsOf: root.appending(path: "App/DownloadsView.swift"), encoding: .utf8)
    for banned in ["CachedExport.videos", "ShareLink", "fileExporter", "activateFileViewerSelecting", "Show in Finder"] {
        #expect(!downloads.contains(banned), "App/DownloadsView.swift: \(banned)")
    }
    let export = try String(contentsOf: root.appending(path: "Sources/TVCore/CachedExport.swift"), encoding: .utf8)
    #expect(!export.contains("DownloadItem"))
    #expect(!export.contains(": DownloadLibrary"))
}

/// An ISO `ftyp` head carrying `major` and the given compatible brands.
private func ftyp(_ major: String, _ compatible: [String] = []) -> Data {
    var box = Data()
    let size = 16 + 4 * compatible.count
    for shift in [24, 16, 8, 0] { box.append(UInt8((size >> shift) & 0xFF)) }
    box.append(Data("ftyp".utf8)); box.append(Data(major.utf8)); box.append(Data([0, 0, 0, 0]))
    for brand in compatible { box.append(Data(brand.utf8)) }
    box.append(Data("page".utf8))
    return box
}

/// The stored entries of a CBZ read back the way a reader would: local headers in order, then the end of
/// central directory agreeing with them.
private func readCBZ(_ url: URL) throws -> [(name: String, data: Data)] {
    let bytes = [UInt8](try Data(contentsOf: url))
    func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
    func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
    var entries: [(name: String, data: Data)] = []
    var at = 0
    while at + 30 <= bytes.count, Array(bytes[at..<at + 4]) == [0x50, 0x4B, 0x03, 0x04] {
        let size = u32(at + 18), nameCount = u16(at + 26), extraCount = u16(at + 28)
        let name = String(decoding: bytes[at + 30..<at + 30 + nameCount], as: UTF8.self)
        let start = at + 30 + nameCount + extraCount
        entries.append((name, Data(bytes[start..<start + size])))
        at = start + size
    }
    // Central directory, then its end record: same count, pointing back at where the locals ended.
    let end = bytes.count - 22
    #expect(Array(bytes[end..<end + 4]) == [0x50, 0x4B, 0x05, 0x06])
    #expect(u16(end + 8) == entries.count && u16(end + 10) == entries.count)
    #expect(u32(end + 16) == at)
    #expect(u32(end + 12) == end - at)
    return entries
}

@Test func cachedChapterPacksIntoACBZOfItsPages() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "cached-cbz-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let pages = (1...6).map { root.appending(path: String(format: "%04d", $0)) }
    try Data([0xFF, 0xD8, 0xFF, 0x01]).write(to: pages[0])
    try Data("page two".utf8).write(to: pages[1])
    try ftyp("heic", ["mif1"]).write(to: pages[2])
    try ftyp("avif").write(to: pages[3])
    try ftyp("mif1", ["heic"]).write(to: pages[4])
    try ftyp("mif1").write(to: pages[5])
    // HEIC and HEIF are told apart from AVIF by their brands, not lumped in with it.
    #expect(CachedExport.pageExtension(pages[0]) == "jpg")
    #expect(CachedExport.pageExtension(pages[2]) == "heic")
    #expect(CachedExport.pageExtension(pages[3]) == "avif")
    #expect(CachedExport.pageExtension(pages[4]) == "heic")
    #expect(CachedExport.pageExtension(pages[5]) == "heif")
    #expect(CachedExport.pageExtension(root.appending(path: "gone")) == "img")

    // Entries carry no extension: the writer names each page from its bytes.
    let item = CachedExport(source: root, filename: "Comic - Chapter 1.cbz", entries: pages.indices.map {
        .init(source: pages[$0], name: String(format: "%04d", $0 + 1))
    })
    let export = try await CachedExportWriter.prepare([item])
    defer { export.cleanup() }
    #expect(export.urls.map(\.lastPathComponent) == ["Comic - Chapter 1.cbz"])
    let entries = try readCBZ(export.urls[0])
    #expect(entries.map { $0.name } == ["0001.jpg", "0002.img", "0003.heic", "0004.avif", "0005.heic", "0006.heif"])
    #expect(entries[0].data == Data([0xFF, 0xD8, 0xFF, 0x01]))
    #expect(entries[1].data == Data("page two".utf8))
    #expect(entries[2].data == ftyp("heic", ["mif1"]))
}

@Test func packingFailsCleanlyOnZIP32OverflowAndLeavesTheTargetAlone() throws {
    // The narrowing itself: the ZIP64 markers and anything past them are refused, not wrapped.
    #expect(try CachedExportWriter.zip32(0xFFFF_FFFE) == 0xFFFF_FFFE)
    #expect(throws: CachedExportWriter.PackError.self) { try CachedExportWriter.zip32(0xFFFF_FFFF) }
    #expect(throws: CachedExportWriter.PackError.self) { try CachedExportWriter.zip32(UInt64.max) }
    #expect(try CachedExportWriter.zip32Count(0xFFFE) == 0xFFFE)
    #expect(throws: CachedExportWriter.PackError.self) { try CachedExportWriter.zip32Count(0xFFFF) }

    let root = FileManager.default.temporaryDirectory.appending(path: "cached-overflow-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let page = root.appending(path: "0001")
    try Data(repeating: 0xFF, count: 64).write(to: page)
    let target = root.appending(path: "Chapter.cbz")
    try Data("previous export".utf8).write(to: target)
    let entries = [CachedExport.Entry(source: page, name: "0001")]

    // A simulated overflow: the same checks, against a limit a small page can cross.
    #expect(throws: CachedExportWriter.PackError.self) {
        try CachedExportWriter.pack(entries, to: target, limit: 32)
    }
    // Nothing was swapped in and no scratch file was left behind.
    #expect(try Data(contentsOf: target) == Data("previous export".utf8))
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["0001", "Chapter.cbz"])

    // A page file that is gone fails the same way, in the writer.
    #expect(throws: CocoaError.self) {
        try CachedExportWriter.pack([.init(source: root.appending(path: "gone"), name: "0001")], to: target)
    }
    #expect(try Data(contentsOf: target) == Data("previous export".utf8))

    // And a pack that succeeds replaces the target whole.
    try CachedExportWriter.pack(entries, to: target)
    #expect(try readCBZ(target).map { $0.name } == ["0001.img"])
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["0001", "Chapter.cbz"])
}
