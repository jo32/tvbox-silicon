import Foundation
import Testing
@testable import TVCore

struct LocalVideoThumbnailsTests {
    @Test func eligibilityAndProfileIdentity() {
        let video = CloudFile(id: "/film.mp4", name: "film.mp4", isFolder: false)
        let first = LocalVideoThumbnails.Request(profileID: "a", folderID: "picked", file: video)
        #expect(first != nil)
        #expect(first != LocalVideoThumbnails.Request(profileID: "b", folderID: "picked", file: video))
        #expect(LocalVideoThumbnails.Request(profileID: "a", folderID: nil, file: video) == nil)
        let playlist = CloudFile(id: "/live.m3u8", name: "live.m3u8", isFolder: false)
        #expect(LocalVideoThumbnails.Request(profileID: "a", folderID: "picked", file: playlist) == nil)
        let artwork = CloudFile(id: video.id, name: video.name, isFolder: false, artwork: URL(string: "https://example.test/art"))
        #expect(LocalVideoThumbnails.Request(profileID: "a", folderID: "picked", file: artwork) == nil)
    }

    @Test func staysInsideSelectedFolder() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let root = base.appending(path: "picked")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let inside = root.appending(path: "inside.mp4")
        let outside = base.appending(path: "outside.mp4")
        try Data([1]).write(to: inside)
        try Data([1]).write(to: outside)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "escape.mp4"), withDestinationURL: outside)
        func file(_ id: String, name: String) -> CloudFile { CloudFile(id: id, name: name, isFolder: false) }
        #expect(LocalVideoThumbnails.videoURL(file("/inside.mp4", name: "inside.mp4"), in: root, singleFile: false)?.path == inside.resolvingSymlinksInPath().path)
        #expect(LocalVideoThumbnails.videoURL(file("/escape.mp4", name: "escape.mp4"), in: root, singleFile: false) == nil)
        #expect(LocalVideoThumbnails.videoURL(file("/../outside.mp4", name: "outside.mp4"), in: root, singleFile: false) == nil)
        #expect(LocalVideoThumbnails.videoURL(file("/inside.mp4", name: "inside.mp4"), in: inside, singleFile: true) != nil)
        #expect(LocalVideoThumbnails.videoURL(file("/outside.mp4", name: "outside.mp4"), in: inside, singleFile: true) == nil)
    }
}
