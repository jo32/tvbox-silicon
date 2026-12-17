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
