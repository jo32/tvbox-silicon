import Foundation
import Testing
@testable import TVCore

/// #9954: "第1集.pw" on Xunlei was dimmed, though it is a video under another ending.
@Suite struct RenamedVideosTests {
    private func file(_ name: String, size: Int64 = 900_000_000, folder: Bool = false) -> CloudFile { CloudFile(id: name, name: name, isFolder: folder, size: size) }
    private func head(_ start: [UInt8]) -> Data { Data(start + [UInt8](repeating: 0, count: 512 - start.count)) }

    @Test func onlyLargeFilesWithAnUnknownEndingAreLookedAt() {
        #expect(file("第1集.pw").mayBeVideo && file("第1集").mayBeVideo)
        #expect(!file("第1集.pw", size: 5_000).mayBeVideo && !file("第1集.pw", folder: true).mayBeVideo)
        for name in ["a.mp4", "a.mp3", "a.srt", "a.zip", "a.7Z", "a.apk", "a.epub", "a.jpg"] { #expect(!file(name).mayBeVideo, "\(name)") }
    }

    @Test func theFirstBytesNameTheContainer() {
        let mp4: [UInt8] = [0, 0, 0, 0x20] + Array("ftypisom".utf8)
        #expect(CloudFiles.container(head(mp4)) == "mp4")
        #expect(CloudFiles.container(head([0x1A, 0x45, 0xDF, 0xA3])) == "mkv")
        var stream = [UInt8](repeating: 0, count: 512)
        for at in [0, 188, 376] { stream[at] = 0x47 }
        #expect(CloudFiles.container(Data(stream)) == "ts")
        #expect(CloudFiles.container(head([0x47])) == nil)
        #expect(CloudFiles.container(head(Array("PK\u{3}\u{4}".utf8))) == nil)
        #expect(CloudFiles.container(head(Array("<html>".utf8))) == nil && CloudFiles.container(Data()) == nil)
    }

    @Test func theFoldersOtherEpisodesFollow() {
        let files = [file("第1集.pw"), file("第2集.PW"), file("花絮.mp4"), file("说明.pw", size: 100), file("字幕.zip")]
        let named = CloudFiles.renamed(files, like: "第1集.pw.mkv")
        #expect(named.map(\.name) == ["第1集.pw.mkv", "第2集.PW.mkv", "花絮.mp4", "说明.pw", "字幕.zip"])
        #expect(named.map(\.id) == files.map(\.id))
        #expect(named.filter { CloudFilesDrive.xunlei.plays($0) }.count == 3)
        // An ordinary episode leaves the folder as it is.
        #expect(CloudFiles.renamed(files, like: "花絮.mp4") == files)
    }

    @Test func onlyTheStartOfTheFileIsRead() async throws {
        let local = FileManager.default.temporaryDirectory.appending(path: "renamed-\(UUID().uuidString).pw")
        defer { try? FileManager.default.removeItem(at: local) }
        try Data([0x1A, 0x45, 0xDF, 0xA3] + [UInt8](repeating: 7, count: 4096)).write(to: local)
        let start = try await CloudFiles.head(CloudStreams.Source(url: local, headers: [:], length: 4100, name: "a.pw"))
        #expect(start.count == 512 && CloudFiles.container(start) == "mkv")
    }
}
