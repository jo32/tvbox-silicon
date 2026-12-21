import Foundation
import Testing

/// Content never leaves the app (owner rule: videos 12-06, every kind 12-21): cached videos, songs, comics and
/// books are watched, heard and read in Yingxia only. No export, share sheet, save panel, Photos or Files way out.
@Test func cachedContentHasNoWayOut() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: "Sources/TVCore/CachedExport.swift").path))
    let pages = ["DownloadsView", "MusicDownloadsView", "ComicDownloadsView", "MusicView", "MusicMacBrowse",
                 "MangaReaderView", "NovelReaderView"]
    let banned = ["CachedExport", "ShareLink", "fileExporter", "NSSavePanel", "UIActivityViewController",
                  "PHPhotoLibrary", "activateFileViewerSelecting", "Show in Finder", "\"Export\"", "\"Save Page\""]
    for page in pages {
        let source = try String(contentsOf: root.appending(path: "App/\(page).swift"), encoding: .utf8)
        for word in banned { #expect(!source.contains(word), "App/\(page).swift: \(word)") }
    }
}
