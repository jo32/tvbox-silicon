import Foundation
import Testing
@testable import TVCore

private func response(_ status: Int, _ fields: [String: String]) -> HTTPURLResponse {
    HTTPURLResponse(url: URL(string: "https://cdn.example.com/film.mkv")!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)!
}

@Test func fileSizeComesFromTheRangeAnswer() {
    // A one-byte range answered: the total after the slash.
    #expect(PlaybackFileSize.size(of: response(206, ["Content-Range": "bytes 0-0/12345678901", "Content-Type": "video/x-matroska"])) == 12_345_678_901)
    // A server that ignores ranges sends the whole file: its length.
    #expect(PlaybackFileSize.size(of: response(200, ["Content-Length": "4000000000", "Content-Type": "application/octet-stream"])) == 4_000_000_000)
    // Playlists, pages, refusals and tiny files are no video file.
    #expect(PlaybackFileSize.size(of: response(206, ["Content-Range": "bytes 0-0/5000000", "Content-Type": "application/vnd.apple.mpegurl"])) == nil)
    #expect(PlaybackFileSize.size(of: response(200, ["Content-Length": "3000000", "Content-Type": "text/html; charset=utf-8"])) == nil)
    #expect(PlaybackFileSize.size(of: response(206, ["Content-Range": "bytes 0-0/2048"])) == nil)
    #expect(PlaybackFileSize.size(of: response(403, ["Content-Length": "40000000"])) == nil)
    #expect(PlaybackFileSize.size(of: response(206, ["Content-Range": "bytes 0-0/*"])) == nil)
}

@Test func fileSizeAsksOnlyWebServersForFiles() {
    #expect(PlaybackFileSize.asks(URL(string: "https://cdn.example.com/film.mp4?sign=1")!))
    #expect(PlaybackFileSize.asks(URL(string: "http://example.com/play?id=3")!))
    #expect(!PlaybackFileSize.asks(URL(string: "https://cdn.example.com/index.m3u8")!))
    #expect(!PlaybackFileSize.asks(URL(string: "https://cdn.example.com/manifest.MPD")!))
    // This device's own servers: a plugin's proxy, the repackager.
    #expect(!PlaybackFileSize.asks(URL(string: "http://127.0.0.1:19981/chunk?id=1")!))
    #expect(!PlaybackFileSize.asks(URL(string: "http://localhost:8080/film.mp4")!))
    #expect(!PlaybackFileSize.asks(URL(string: "tvbox-cloud://stream/1")!))
    #expect(!PlaybackFileSize.asks(URL(fileURLWithPath: "/tmp/film.mp4")))
}

@Test func fileSizeOfAFileHere() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "filesize-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "film.mp4")
    try Data(count: 4096).write(to: file)
    #expect(PlaybackFileSize.known(file) == 4096)
    // A folder (a saved HLS video) has no single size; nor has a web address until asked.
    #expect(PlaybackFileSize.known(folder) == nil)
    #expect(PlaybackFileSize.known(URL(string: "https://cdn.example.com/film.mp4")!) == nil)
}
