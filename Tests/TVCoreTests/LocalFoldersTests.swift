import Foundation
import Testing
@testable import TVCore

struct LocalFoldersTests {
    /// A folder like one picked in Files: a season folder, videos, subtitles, what Finder hides, and a file iCloud
    /// Drive keeps only in the cloud.
    private func makeFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "local-folder-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appending(path: "Season 1"), withIntermediateDirectories: true)
        for name in ["E10.mp4", "E2.mkv", "E2.srt", ".DS_Store", ".Film.iso.icloud", "Season 1/S01E01.mkv"] {
            try Data("x".utf8).write(to: root.appending(path: name))
        }
        return root
    }

    /// Kept as a folder by an older version: it lists itself, instead of "Not a directory" each time it is opened.
    @Test func aFileKeptAsAFolderStillOpens() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mkv")
        try Data([1, 2, 3]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let kept = LocalFolder(name: url.lastPathComponent, path: url.path, bookmark: try LocalFolders.bookmarkData(url))
        let files = try await LocalFolders.list(kept, path: "/")
        #expect(files.map(\.name) == [url.lastPathComponent])
        #expect(files.first?.isFolder == false && files.first?.size == 3)
        let stream = try await LocalFolders.stream(kept, path: "/" + url.lastPathComponent, name: url.lastPathComponent)
        #expect(stream.lastPathComponent == url.lastPathComponent)
    }

    @Test func aFullDiskNamesOnlyWhatIsFree() {
        #expect(!TransferError.noSpace(needed: 0, available: 5_000_000).localizedDescription.contains("%@"))
        #expect(TransferError.noSpace(needed: 0, available: 5_000_000).localizedDescription
            != TransferError.noSpace(needed: 1, available: 5_000_000).localizedDescription)
    }

    @Test func aFolderListsAsTheOtherDrivesDo() throws {
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = CloudFile.arranged(try LocalFolders.list(root, path: "/"))
        #expect(files.map(\.name) == ["Season 1", "E2.mkv", "E2.srt", "E10.mp4", "Film.iso"])
        #expect(files.map(\.id) == ["/Season 1", "/E2.mkv", "/E2.srt", "/E10.mp4", "/Film.iso"])
        #expect(files[0].isFolder && !files[1].isFolder && files[1].size == 1)
        let season = try LocalFolders.list(root, path: "/Season 1")
        #expect(season.map(\.id) == ["/Season 1/S01E01.mkv"])
    }

    @Test func aPickedFileIsNotTakenForAFolder() throws {
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        // By the disk, whichever way the address is written.
        #expect(LocalFolders.isFolder(URL(filePath: root.path)))
        #expect(LocalFolders.isFolder(URL(filePath: root.path + "/Season 1", directoryHint: .notDirectory)))
        #expect(!LocalFolders.isFolder(root.appending(path: "E2.mkv")))
    }

    @Test func aPathNeverLeavesItsFolder() {
        let root = URL(filePath: "/Volumes/Films")
        #expect(LocalFolders.clean("../../etc/./passwd") == "/etc/passwd")
        #expect(LocalFolders.place("/../Season 1/../E1.mkv", in: root).path == "/Volumes/Films/Season 1/E1.mkv")
        #expect(LocalFolders.place("/", in: root) == root)
    }

    @Test func itsVideosPlayFromWhereTheyAre() async throws {
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = LocalFolder(name: "Films", path: root.path, bookmark: try root.bookmarkData())
        let drive = CloudFilesDrive.local(folder)
        #expect(drive.key == "local." + folder.id && drive.root == "/" && !drive.searches)
        // MKV and disc images go through Remux, as they do from a WebDAV share; HLS needs HTTP.
        for (name, plays) in [("a.mkv", true), ("a.iso", true), ("a.mp4", true), ("a.flac", true), ("a.m3u8", false), ("a.srt", false)] {
            #expect(drive.plays(CloudFile(id: "/" + name, name: name, isFolder: false)) == plays, "\(name)")
        }
        let address = try await CloudFiles.stream(drive, id: "/Season 1/S01E01.mkv", name: "S01E01.mkv")
        #expect(address.isFileURL && address.standardizedFileURL.path == root.appending(path: "Season 1/S01E01.mkv").standardizedFileURL.path)
        let subtitles = try await LocalFolders.source(folder, path: "/E2.srt", name: "E2.srt")
        #expect(subtitles.url.isFileURL && subtitles.length == 1)
        await #expect(throws: TVError.self) { try await CloudFiles.stream(drive, id: "/Gone.mp4", name: "Gone.mp4") }
        await #expect(throws: CloudFilesError.self) { try await CloudFiles.stream(drive, id: "/E2.srt", name: "E2.srt") }
    }

    @Test func anOpenedFileIsItsOwnFolder() async throws {
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let film = root.appending(path: "E10.mp4")
        let opened = LocalFolder(name: "E10.mp4", path: film.path, bookmark: try film.bookmarkData(), isFile: true)
        let files = try await CloudFiles.list(.local(opened), folder: "/")
        #expect(files.map(\.id) == ["/E10.mp4"])
        let address = try await CloudFiles.stream(.local(opened), id: "/E10.mp4", name: "E10.mp4")
        #expect(address.standardizedFileURL.path == film.standardizedFileURL.path)
    }
}
