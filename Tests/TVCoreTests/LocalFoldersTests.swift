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

    @Test func aDamagedFolderListIsSetAsideNotOverwritten() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "local-folders-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "local-folders.json")
        let broken = Data("[{\"id\":".utf8)
        try broken.write(to: file)
        #expect(LocalFolders.load(from: file).isEmpty)
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path())
        let copy = try #require(left.first { $0.hasPrefix("local-folders.json.corrupt-") })
        #expect(try Data(contentsOf: folder.appending(path: copy)) == broken)
        // Picking a new folder writes a fresh list and keeps the recovery copy beside it.
        let kept = LocalFolder(name: "Films", path: "/Films", bookmark: nil)
        try LocalFolders.save([kept], to: file)
        #expect(LocalFolders.load(from: file) == [kept])
        #expect(DamagedFile.exists(beside: file))
        // The last folder can still be removed afterwards.
        try LocalFolders.save([], to: file)
        #expect(LocalFolders.load(from: file).isEmpty)
    }

}
