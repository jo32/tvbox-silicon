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

    @Test func namesSortAsReadersExpect() {
        #expect(ComicNames.sorted(["第10话", "第2话", "第1话"]) == ["第1话", "第2话", "第10话"])
        #expect(ComicNames.sorted(["page10.jpg", "page2.jpg", "Page1.jpg"]) == ["Page1.jpg", "page2.jpg", "page10.jpg"])
        #expect(ComicNames.sorted(["第１０話", "第２話"]) == ["第２話", "第１０話"])
        // A folder's files before the next folder's, whatever the names inside.
        #expect(ComicNames.sorted(["Vol 10/1.jpg", "Vol 2/9.jpg", "Vol 2/10.jpg", "Vol 2.jpg"]) == ["Vol 2/9.jpg", "Vol 2/10.jpg", "Vol 2.jpg", "Vol 10/1.jpg"])
        #expect(ComicNames.isImage("a/001.JPG") && !ComicNames.isImage("__MACOSX/a/._001.jpg") && ComicNames.isArchive("Vol 1.CBR"))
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

    @Test func aRarStoredPageIsReadByRangeAndAPasswordIsReported() async throws {
        let url = try #require(Bundle.module.url(forResource: "rar5-stored", withExtension: "cbr", subdirectory: "Fixtures/comics"))
        let index = try await ComicRar.index(try LocalFileBytes(url))
        #expect(index.format == .rar5 && !index.solid && index.entries.allSatisfy(\.isStored) && index.entries.count == 6)
        // libarchive has no solid RAR 4: its compressed pages say so.
        let solid = try #require(Bundle.module.url(forResource: "rar4-solid", withExtension: "cbr", subdirectory: "Fixtures/comics"))
        let (_, solidVolumes) = try await Self.volumes(try LocalFileBytes(solid), name: "solid.cbr")
        #expect(solidVolumes.count == 3)
        await #expect(throws: ComicArchiveError.solidRar4) { try await ComicFiles.data(try await ComicFiles.pages(solidVolumes[0].volume)[0]) }
        let locked = try #require(Bundle.module.url(forResource: "rar5-password", withExtension: "cbr", subdirectory: "Fixtures/comics"))
        let (_, volumes) = try await Self.volumes(try LocalFileBytes(locked), name: "locked.cbr")
        let pages = try await ComicFiles.pages(volumes[0].volume)
        await #expect(throws: ComicArchiveError.encrypted) { try await ComicFiles.data(pages[0]) }
    }

    @Test func archivesInsideArchivesBecomeVolumes() async throws {
        var stored = ZipMaker()
        // Vol 1.cbz wraps its folders in one named as it is: titles don't repeat it.
        stored.add("Vol 1/A/001.jpg", Self.page("stored-a"))
        stored.add("Vol 1/B/001.jpg", Self.page("stored-b"), deflate: true)
        var packed = ZipMaker()
        packed.add("002.jpg", Self.page("packed-2"), deflate: true)
        packed.add("001.jpg", Self.page("packed-1"), deflate: true)
        var outer = ZipMaker()
        outer.add("Set/Vol 2.zip", packed.make(), deflate: true)
        outer.add("Set/Vol 1.cbz", stored.make())
        outer.add("Set/cover.jpg", Self.page("cover"))
        let (_, volumes) = try await Self.volumes(MemoryBytes(data: outer.make()), name: "set.zip")
        #expect(volumes.map(\.title) == ["Set", "Set / Vol 1 / A", "Set / Vol 1 / B", "Set / Vol 2"])
        // The stored archive is read in place; the deflated one unpacked to the cache first.
        #expect(volumes[1].volume.location.inner == ["Set/Vol 1.cbz"] && volumes[3].volume.location.inner == ["Set/Vol 2.zip"])
        #expect(try await ComicFiles.data(try await ComicFiles.pages(volumes[2].volume)[0]) == Self.page("stored-b"))
        let pages = try await ComicFiles.pages(volumes[3].volume)
        #expect(try await ComicFiles.data(pages[0]) == Self.page("packed-1"))
        #expect(try await ComicFiles.data(pages[1]) == Self.page("packed-2"))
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

    @Test func epubSpineUsesExactAttributeNamesAndNotQuotedText() async throws {
        var maker = ZipMaker()
        maker.add("META-INF/container.xml", Data(#"<container><rootfile data-full-path="missing.opf" full-path = 'content.opf'/></container>"#.utf8))
        maker.add("content.opf", Data(#"""
            <package><manifest>
            <item data-id="unused" id = 'first' data-href="a.jpg" href = 'first.xhtml'/>
            <item id="second" href="second.xhtml"/>
            </manifest><spine><itemref data-idref="second" idref="first"/><itemref idref="second"/></spine></package>
            """#.utf8))
        maker.add("first.xhtml", Data(#"<html><img title='src="a.jpg"' data-src="a.jpg" src = 'b.jpg'/></html>"#.utf8))
        maker.add("second.xhtml", Data(#"<html><img src="a.jpg"/></html>"#.utf8))
        maker.add("a.jpg", Data([0x01]))
        maker.add("b.jpg", Data([0x02]))
        let bytes = MemoryBytes(data: maker.make())
        let index = try await ComicCache.freshIndex(bytes)
        let archive = OpenComicArchive(location: Self.location("synthetic.epub"), bytes: bytes, index: index)
        #expect(await ComicFiles.epubPages(archive, images: ["a.jpg", "b.jpg"]) == ["b.jpg", "a.jpg"])
    }

    /// A real 1x1 PNG, as a page that decodes.
    static var picture: Data {
        Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=")!
    }

    @Test func verifyReadableOpensTheStagedFileItself() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "comic-verify-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var good = ZipMaker()
        good.add("001.png", Self.picture)
        let staged = folder.appending(path: "staged.cbz")
        try good.make().write(to: staged)
        try await ComicFiles.verifyReadable(staged, name: "staged.cbz")
        // Plain text named as a page is not a picture, however readable its bytes are.
        var textPage = ZipMaker()
        textPage.add("001.jpg", Self.page("first"))
        try textPage.make().write(to: staged)
        await #expect(throws: ComicArchiveError.self) { try await ComicFiles.verifyReadable(staged, name: "staged.cbz") }
        // A bad first page does not condemn the archive when a later page decodes.
        var mixed = ZipMaker()
        mixed.add("001.jpg", Self.page("first"))
        mixed.add("002.png", Self.picture)
        try mixed.make().write(to: staged)
        try await ComicFiles.verifyReadable(staged, name: "staged.cbz")
        // A page that is there in the index but holds nothing does not pass, and neither
        // does an archive with no pictures at all: the old copy stays until one does.
        var empty = ZipMaker()
        empty.add("001.jpg", Data())
        try empty.make().write(to: staged)
        await #expect(throws: ComicArchiveError.self) { try await ComicFiles.verifyReadable(staged, name: "staged.cbz") }
        var text = ZipMaker()
        text.add("readme.txt", Self.page("text"))
        try text.make().write(to: staged)
        await #expect(throws: ComicArchiveError.self) { try await ComicFiles.verifyReadable(staged, name: "staged.cbz") }
    }

    /// A same-size replacement must not inherit the old copy's nested or unpacked folders:
    /// they are named from the copy itself, inner archives included, and forgotten with it.
    @Test func derivedCacheFoldersNameTheNestedAndUnpackedCaches() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "comic-derived-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var inner = ZipMaker()
        inner.add("001.png", Self.picture)
        var outer = ZipMaker()
        outer.add("Vol 1.cbz", inner.make(), deflate: true)
        outer.add("cover.png", Self.picture)
        let file = folder.appending(path: "set.cbz")
        let bytes = outer.make()
        try bytes.write(to: file)
        let source = MangaInstalledSource(key: "file.derived-test.cbz", name: "set", version: "",
                                          origin: nil, installed: Date(), revision: "", kind: "file")
        let location = ComicFiles.fileLocation(source)
        let innerLocation = location.entering("Vol 1.cbz")
        // An inner archive never read is not unpacked just to name what it would leave.
        let nested = ComicCache.folder("Nested", innerLocation.key + "|\(bytes.count)")
        #expect(await ComicFiles.derivedCacheFolders(location, file: file).contains(nested))
        #expect(!FileManager.default.fileExists(atPath: nested.path))
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let folders = await ComicFiles.derivedCacheFolders(location, file: file)
        #expect(folders.contains(ComicCache.folder("Nested", innerLocation.key + "|\(bytes.count)")))
        #expect(folders.contains(ComicCache.folder("Unpacked", location.key + "|\(bytes.count)")))
        #expect(folders.contains(ComicCache.folder("Index", innerLocation.key + "|\(inner.make().count)").appendingPathExtension("json")))
        // Planted as an earlier copy left them, they go when the file is forgotten.
        for folder in folders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("old".utf8).write(to: folder.appending(path: "archive"))
        }
        await ComicFiles.forgetFileCaches(source, sizes: [Int64(bytes.count)], folders: folders)
        for folder in folders {
            #expect(!FileManager.default.fileExists(atPath: folder.path))
        }
    }

    @Test func aKeptCoverIsFoundAgainUntilTheFileChanges() {
        let location = Self.location("kept-cover-" + UUID().uuidString + ".cbz")
        let comic = MangaComic(id: ComicFiles.token(location), sourceKey: ComicFiles.sourceKey, title: "Kept")
        let modified = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(ComicFiles.keptCover(of: comic, size: 123, modified: modified) == nil)
        ComicFiles.keepCover("first-page", of: comic, size: 123, modified: modified)
        #expect(ComicFiles.keptCover(of: comic, size: 123, modified: modified) == "first-page")
        // A file replaced under the same id, by size or by date, is not covered by the old page.
        #expect(ComicFiles.keptCover(of: comic, size: 456, modified: modified) == nil)
        #expect(ComicFiles.keptCover(of: comic, size: 123, modified: modified.addingTimeInterval(60)) == nil)
        // An unknown size or date vouches for nothing: a listing that stops
        // reporting either misses, and the cover is found and kept again.
        #expect(ComicFiles.keptCover(of: comic, size: 0, modified: nil) == nil)
        #expect(ComicFiles.keptCover(of: comic, size: 123, modified: nil) == nil)
        #expect(ComicFiles.keptCover(of: comic, size: 0, modified: modified) == nil)
        // Nor does a record kept without size or date, as details keeps it,
        // satisfy a card that knows both, however the file has changed since.
        ComicFiles.keepCover("first-page", of: comic, size: 0, modified: nil)
        #expect(ComicFiles.keptCover(of: comic, size: 123, modified: modified) == nil)
        #expect(ComicFiles.keptCover(of: comic, size: 456, modified: modified.addingTimeInterval(60)) == nil)
        // Only a drive that reports neither, asking after a record kept the
        // same way, still finds it: there is nothing to check it against.
        #expect(ComicFiles.keptCover(of: comic, size: 0, modified: nil) == "first-page")
    }
}
