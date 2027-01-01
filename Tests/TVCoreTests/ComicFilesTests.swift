import Compression
import Foundation
import Testing
@testable import TVCore

/// Bytes in memory, read as a drive's file is.
struct MemoryBytes: RandomAccessBytes {
    let data: Data
    var size: Int64 { Int64(data.count) }
    func read(at offset: Int64, count: Int) async throws -> Data {
        guard offset >= 0, offset < size, count > 0 else { return Data() }
        let end = min(data.count, Int(offset) + count)
        return data.subdata(in: Int(offset)..<end)
    }
}

/// A ZIP archive made for the tests: stored or deflated files, names in UTF-8 or in another code page without the UTF-8
/// flag, and ZIP64 records on demand.
struct ZipMaker {
    struct File { var name: Data; var data: Data; var deflate: Bool; var utf8: Bool }
    var files: [File] = []

    mutating func add(_ name: String, _ data: Data, deflate: Bool = false, encoding: String.Encoding = .utf8) {
        files.append(File(name: name.data(using: encoding)!, data: data, deflate: deflate, utf8: encoding == .utf8))
    }

    static func deflate(_ data: Data) -> Data {
        var output = Data(count: data.count + 1024)
        let count = output.withUnsafeMutableBytes { target in
            data.withUnsafeBytes { source in
                compression_encode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, data.count + 1024,
                                          source.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        output.count = count
        return output
    }

    func make(zip64: Bool = false) -> Data {
        var archive = Data(), directory = Data()
        func u16(_ value: Int, _ into: inout Data) { into.append(contentsOf: [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)]) }
        func u32(_ value: Int, _ into: inout Data) { for shift in stride(from: 0, to: 32, by: 8) { into.append(UInt8(value >> shift & 0xFF)) } }
        func u64(_ value: Int, _ into: inout Data) { for shift in stride(from: 0, to: 64, by: 8) { into.append(UInt8(value >> shift & 0xFF)) } }
        for file in files {
            let stored = file.deflate ? Self.deflate(file.data) : file.data
            let offset = archive.count
            let flags = file.utf8 ? 0x800 : 0
            var local = Data()
            u32(0x0403_4B50, &local); u16(zip64 ? 45 : 20, &local); u16(flags, &local); u16(file.deflate ? 8 : 0, &local)
            u32(0, &local); u32(0, &local)
            u32(zip64 ? 0xFFFF_FFFF : stored.count, &local); u32(zip64 ? 0xFFFF_FFFF : file.data.count, &local)
            u16(file.name.count, &local); u16(zip64 ? 20 : 0, &local)
            local.append(file.name)
            if zip64 { u16(1, &local); u16(16, &local); u64(file.data.count, &local); u64(stored.count, &local) }
            archive.append(local); archive.append(stored)
            var central = Data()
            u32(0x0201_4B50, &central); u16(45, &central); u16(zip64 ? 45 : 20, &central); u16(flags, &central); u16(file.deflate ? 8 : 0, &central)
            u32(0, &central); u32(0, &central)
            u32(zip64 ? 0xFFFF_FFFF : stored.count, &central); u32(zip64 ? 0xFFFF_FFFF : file.data.count, &central)
            u16(file.name.count, &central); u16(zip64 ? 28 : 0, &central); u16(0, &central); u16(0, &central); u16(0, &central); u32(0, &central)
            u32(zip64 ? 0xFFFF_FFFF : offset, &central)
            central.append(file.name)
            if zip64 { u16(1, &central); u16(24, &central); u64(file.data.count, &central); u64(stored.count, &central); u64(offset, &central) }
            directory.append(central)
        }
        let directoryOffset = archive.count
        archive.append(directory)
        if zip64 {
            let recordOffset = archive.count
            var record = Data()
            u32(0x0606_4B50, &record); u64(44, &record); u16(45, &record); u16(45, &record); u32(0, &record); u32(0, &record)
            u64(files.count, &record); u64(files.count, &record); u64(directory.count, &record); u64(directoryOffset, &record)
            u32(0x0706_4B50, &record); u32(0, &record); u64(recordOffset, &record); u32(1, &record)
            archive.append(record)
        }
        var end = Data()
        u32(0x0605_4B50, &end); u16(0, &end); u16(0, &end)
        u16(zip64 ? 0xFFFF : files.count, &end); u16(zip64 ? 0xFFFF : files.count, &end)
        u32(zip64 ? 0xFFFF_FFFF : directory.count, &end); u32(zip64 ? 0xFFFF_FFFF : directoryOffset, &end); u16(0, &end)
        archive.append(end)
        return archive
    }
}

/// Bytes whose read never answers in time: a hung drive or server.
struct HangingBytes: RandomAccessBytes {
    var size: Int64 { 1 << 20 }
    func read(at offset: Int64, count: Int) async throws -> Data {
        try await Task.sleep(for: .seconds(60))
        return Data(count: count)
    }
}

struct ComicFilesTests {
    static func page(_ path: String) -> Data { Data(String(repeating: path + "\n", count: 300).utf8) }

    /// A location of its own per test, on a "local." drive so its table of contents isn't cached on disk.
    static func location(_ name: String) -> ComicLocation {
        ComicLocation(drive: "local.test-" + UUID().uuidString, id: "/" + name, name: name, isFolder: false)
    }

    static func volumes(_ bytes: any RandomAccessBytes, name: String = "comic.cbz") async throws -> (ComicLocation, [(volume: ComicFiles.ComicVolume, title: String)]) {
        let location = location(name)
        await ComicArchives.shared.provide(bytes, for: location)
        return (location, try await ComicFiles.volumes(location))
    }

    /// An archive replaced on the drive under the same id, gaining a chapter (#11626): the
    /// remembered volumes answer until Refresh asks afresh, which reopens the archive instead
    /// of taking the copy already open and its remembered table of contents.
    @Test func freshVolumesReopenAReplacedArchive() async throws {
        var first = ZipMaker()
        first.add("第1话/001.jpg", Self.page("1-1"))
        let (location, volumes) = try await Self.volumes(MemoryBytes(data: first.make()))
        #expect(volumes.map(\.title) == ["第1话"])
        var second = ZipMaker()
        second.add("第1话/001.jpg", Self.page("1-1"))
        second.add("第2话/001.jpg", Self.page("2-1"))
        await ComicArchives.shared.provide(MemoryBytes(data: second.make()), for: location)
        #expect(try await ComicFiles.volumes(location).map(\.title) == ["第1话"])
        #expect(try await ComicFiles.volumes(location, fresh: true).map(\.title) == ["第1话", "第2话"])
    }

    @Test func aZipReadsFromItsDirectory() async throws {
        var maker = ZipMaker()
        maker.add("漫画/第2话/001.jpg", Self.page("2-1"), deflate: true)
        maker.add("漫画/第10话/001.jpg", Self.page("10-1"))
        maker.add("漫画/第1话/002.jpg", Self.page("1-2"), deflate: true)
        maker.add("漫画/第1话/001.jpg", Self.page("1-1"))
        maker.add("__MACOSX/漫画/._001.jpg", Data("x".utf8))
        maker.add("漫画/info.txt", Data("notes".utf8))
        let bytes = MemoryBytes(data: maker.make())
        let index = try await ComicZip.index(bytes)
        #expect(index.format == .zip && !index.solid && index.entries.count == 6)
        let (location, volumes) = try await Self.volumes(bytes)
        #expect(volumes.map(\.title) == ["第1话", "第2话", "第10话"])
        let pages = try await ComicFiles.pages(volumes[0].volume)
        #expect(pages.count == 2)
        #expect(try await ComicFiles.data(pages[0]) == Self.page("1-1"))
        #expect(try await ComicFiles.data(pages[1]) == Self.page("1-2"))
        // The comic: its volumes are chapters, its first page the cover.
        let details = try await ComicFiles.details(ComicFiles.token(location))
        #expect(details.chapters.map(\.title) == ["第1话", "第2话", "第10话"] && details.comic.cover == pages[0])
        #expect(try await ComicFiles.pages(comic: details.comic.id, chapter: details.chapters[2].id).count == 1)
    }

    @Test func zip64RecordsAreRead() async throws {
        var maker = ZipMaker()
        maker.add("Vol 1/001.png", Self.page("a"))
        maker.add("Vol 1/002.png", Self.page("b"), deflate: true)
        let bytes = MemoryBytes(data: maker.make(zip64: true))
        let index = try await ComicZip.index(bytes)
        #expect(index.entries.map(\.path) == ["Vol 1/001.png", "Vol 1/002.png"])
        #expect(index.entries.map(\.size) == [Int64(Self.page("a").count), Int64(Self.page("b").count)])
        #expect(try await ComicZip.data(index.entries[1], in: bytes) == Self.page("b"))
        #expect(try await ComicZip.data(index.entries[0], in: bytes) == Self.page("a"))
    }

    /// Damaged or crafted archives fail, or leave the bad entries out: their 64-bit fields never trap a conversion or a
    /// sum, which would crash the app on a file from any drive.
    @Test func hugeSixtyFourBitFieldsDoNotCrash() async throws {
        var maker = ZipMaker()
        maker.add("001.png", Self.page("a"))
        let good = maker.make(zip64: true)
        func find(_ signature: [UInt8]) -> Int { good.withUnsafeBytes { raw in
            (0...(raw.count - 4)).first { at in (0..<4).allSatisfy { raw[at + $0] == signature[$0] } }! } }
        let ones = { (count: Int) in [UInt8](repeating: 0xFF, count: count) }
        // The directory entry's ZIP64 sizes and offset.
        var entry = good
        let extra = find([0x50, 0x4B, 0x01, 0x02]) + 46 + "001.png".utf8.count + 4
        entry.replaceSubrange(extra..<(extra + 24), with: ones(24))
        #expect(try await ComicZip.index(MemoryBytes(data: entry)).entries.isEmpty)
        // The ZIP64 end record's counts, directory size and offset.
        var record = good
        let recordAt = find([0x50, 0x4B, 0x06, 0x06])
        record.replaceSubrange((recordAt + 24)..<(recordAt + 56), with: ones(32))
        await #expect(throws: (any Error).self) { try await ComicZip.index(MemoryBytes(data: record)) }
        // The ZIP64 locator's record offset.
        var locator = good
        let locatorAt = find([0x50, 0x4B, 0x06, 0x07])
        locator.replaceSubrange((locatorAt + 8)..<(locatorAt + 16), with: ones(8))
        _ = try? await ComicZip.index(MemoryBytes(data: locator))
        // RAR 5: a file header whose data size is 2^64 - 1.
        let header: [UInt8] = [0x02, 0x02] + ones(9) + [0x01] + [UInt8](repeating: 0, count: 8)
        let rar = Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00, 0, 0, 0, 0, UInt8(header.count)] + header + [UInt8](repeating: 0, count: 64))
        await #expect(throws: (any Error).self) { try await ComicRar.index(MemoryBytes(data: rar)) }
    }

    /// A page past the limit is refused from its directory size, before it is read; the page beside it reads.
    @Test func aPagePastTheLimitIsRefused() async throws {
        var maker = ZipMaker()
        maker.add("001.jpg", Self.page("big"), deflate: true)
        maker.add("002.jpg", Self.page("small"))
        var archive = maker.make()
        // The first entry's unpacked size in the central directory, as a crafted archive would name it.
        let directory = archive.withUnsafeBytes { raw in
            (0...(raw.count - 4)).first { at in (0..<4).allSatisfy { raw[at + $0] == [0x50, 0x4B, 0x01, 0x02][$0] } }!
        }
        let size = 65 << 20
        archive.replaceSubrange((directory + 24)..<(directory + 28),
                                with: (0..<4).map { UInt8(size >> ($0 * 8) & 0xFF) })
        let (_, volumes) = try await Self.volumes(MemoryBytes(data: archive))
        let pages = try await ComicFiles.pages(volumes[0].volume)
        await #expect(throws: ComicArchiveError.pageTooLarge) { try await ComicFiles.data(pages[0]) }
        #expect(try await ComicFiles.data(pages[1]) == Self.page("small"))
    }

    @Test func namesWithoutTheUTF8FlagAreReadInTheirCodePage() async throws {
        let gbk = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        var chinese = ZipMaker()
        chinese.add("進擊的巨人/第1话/封面.jpg", Self.page("c"), encoding: gbk)
        chinese.add("进击的巨人/第2话/第01页.jpg", Self.page("d"), encoding: gbk)
        let names = try await ComicZip.index(MemoryBytes(data: chinese.make())).entries.map(\.path)
        #expect(names == ["進擊的巨人/第1话/封面.jpg", "进击的巨人/第2话/第01页.jpg"])
        var japanese = ZipMaker()
        japanese.add("進撃の巨人/第１話/ページ01.jpg", Self.page("e"), encoding: .shiftJIS)
        japanese.add("進撃の巨人/第２話/ひらがな.jpg", Self.page("f"), encoding: .shiftJIS)
        let kana = try await ComicZip.index(MemoryBytes(data: japanese.make())).entries.map(\.path)
        #expect(kana == ["進撃の巨人/第１話/ページ01.jpg", "進撃の巨人/第２話/ひらがな.jpg"])
    }

    @Test(arguments: ["rar5-stored", "rar5-compressed", "rar5-solid", "rar4-stored", "rar4-compressed", "rar4-solid-stored", "comic"])
    func rarAnd7zComicsRead(_ name: String) async throws {
        let ext = name == "comic" ? "cb7" : "cbr"
        let url = try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures/comics"))
        let (_, volumes) = try await Self.volumes(try LocalFileBytes(url), name: name + "." + ext)
        #expect(volumes.map(\.title) == ["第1话", "第2话", "第10话"])
        for (volume, count) in zip(volumes, [3, 2, 1]) {
            let pages = try await ComicFiles.pages(volume.volume)
            #expect(pages.count == count)
            // Read from the last: a solid archive unpacks up to it first.
            for (number, page) in pages.enumerated().reversed() {
                let path = "漫画/\(volume.title)/" + String(format: "%03d.jpg", number + 1)
                #expect(try await ComicFiles.data(page) == Self.page(path))
            }
        }
    }

    /// A RAR page declaring more than the in-memory bound is refused from its header, before a
    /// byte is read or reserved for it.
    @Test func aRarPagePastTheMemoryLimitIsRefusedBeforeReading() async {
        let entry = ComicArchiveEntry(path: "001.jpg", size: 600 << 20, packed: 1024, offset: 0,
                                      dataOffset: 0, method: 1, encrypted: false, ordinal: 0)
        let index = ComicArchiveIndex(format: .rar5, solid: false, entries: [entry])
        await #expect(throws: ComicArchiveError.tooLarge) {
            try await ComicLibArchive.unpackAlone(entry, of: index, in: MemoryBytes(data: Data(count: 2048)))
        }
    }

    /// Cancelling the reader stops an unpack whose read is hung, instead of waiting on it.
    @Test func cancellingAnUnpackStopsAHungRead() async {
        let task = Task { try await ComicLibArchive.index7z(HangingBytes()) }
        try? await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func aCBZOverHTTPReadsOnlyWhatItShows() async throws {
        // Thirty pages of 300 KB that don't compress: 9 MB, of which a page and the directory are read.
        var maker = ZipMaker()
        var generator = SystemRandomNumberGenerator()
        for number in 1...30 {
            maker.add(String(format: "Comic/%03d.jpg", number), Data((0..<300_000).map { _ in UInt8.random(in: 0...255, using: &generator) }))
        }
        let archive = maker.make()
        let folder = FileManager.default.temporaryDirectory.appending(path: "comic-http-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "comic.cbz")
        try archive.write(to: file)
        let server = LocalMediaServer()
        let address = try await server.address(of: file, root: folder)
        let source = CloudStreams.Source(url: address, headers: [:], length: 0, name: "comic.cbz")
        let link = RangedLink(source) { source }
        #expect(try await link.length() == Int64(archive.count))
        let bytes = CachedBytes(size: Int64(archive.count)) { try await link.read($0, $1) }
        let (_, volumes) = try await Self.volumes(bytes)
        let pages = try await ComicFiles.pages(volumes[0].volume)
        #expect(pages.count == 30)
        let entry = try await ComicZip.index(MemoryBytes(data: archive)).entries[11]
        #expect(try await ComicFiles.data(pages[11]) == archive.subdata(in: Int(entry.offset) + 30 + entry.nameLength..<Int(entry.offset) + 30 + entry.nameLength + 300_000))
        let fetched = await bytes.fetched
        #expect(fetched < 2_000_000, "read \(fetched) of \(archive.count) bytes")
    }

    /// A folder comic whose chapters are subfolders: past the old 80-folder budget every later chapter silently
    /// never existed, and a subfolder that wouldn't list was silently dropped from the chapters.
    @Test func aFolderComicKeepsChaptersPastEightyAndRetriesUnreadableOnes() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "comic-folder-" + UUID().uuidString)
        for number in 1...120 {
            let chapter = root.appending(path: "第\(number)话")
            try FileManager.default.createDirectory(at: chapter, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: chapter.appending(path: "001.jpg"))
        }
        let folder = try LocalFolders.add(root)
        defer {
            try? LocalFolders.remove(folder.id)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appending(path: "第2话").path)
            try? FileManager.default.removeItem(at: root)
        }
        let location = ComicLocation(drive: "local." + folder.id, id: "/", name: root.lastPathComponent, isFolder: true)
        let volumes = try await ComicFiles.volumes(location)
        #expect(volumes.count == 120 && volumes.first?.title == "第1话" && volumes.last?.title == "第120话")
        // An unreadable chapter folder leaves the others readable, and the short list isn't kept: once the folder reads
        // again, so does its chapter.
        await ComicMemo.shared.reset()
        let second = root.appending(path: "第2话").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: second)
        #expect(try await ComicFiles.volumes(location).count == 119)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: second)
        #expect(try await ComicFiles.volumes(location).count == 120)
    }

    @Test func anEpubReadsInSpineOrder() async throws {
        // A comic when added by itself; in a folder of Cloud Files it is as likely a novel.
        #expect(ComicNames.isComicFile("Vol 1.EPUB") && !ComicNames.isArchive("Vol 1.EPUB"))
        var maker = ZipMaker()
        maker.add("mimetype", Data("application/epub+zip".utf8))
        maker.add("META-INF/container.xml", Data(#"<container><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>"#.utf8))
        maker.add("OEBPS/content.opf", Data(#"""
            <package><manifest>
            <item id="p2" href="pages/002.xhtml"/><item id="p1" href="pages/001.xhtml"/>
            <item id="cover" href="images/cover.jpg"/>
            </manifest><spine><itemref idref="p1"/><itemref idref="p2"/></spine></package>
            """#.utf8))
        maker.add("OEBPS/pages/001.xhtml", Data(#"<html><body><img src="../images/b.jpg"/></body></html>"#.utf8))
        maker.add("OEBPS/pages/002.xhtml", Data(#"<html><body><img src="../images/a.jpg"/></body></html>"#.utf8))
        maker.add("OEBPS/images/a.jpg", Self.page("second"))
        maker.add("OEBPS/images/b.jpg", Self.page("first"))
        maker.add("OEBPS/images/cover.jpg", Self.page("cover"))
        let (_, volumes) = try await Self.volumes(MemoryBytes(data: maker.make()), name: "book.epub")
        #expect(volumes.count == 1)
        let pages = try await ComicFiles.pages(volumes[0].volume)
        #expect(pages.count == 3)
        #expect(try await ComicFiles.data(pages[0]) == Self.page("cover"))
        #expect(try await ComicFiles.data(pages[1]) == Self.page("first"))
        #expect(try await ComicFiles.data(pages[2]) == Self.page("second"))
    }

    /// A real 1x1 PNG, as a page that decodes.
    static var picture: Data {
        Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=")!
    }

}
