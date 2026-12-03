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
    let first = root.appending(path: "first.mp4"), second = root.appending(path: "second.mp4")
    try Data("one".utf8).write(to: first)
    try Data("two".utf8).write(to: second)

    let export = try await CachedExportWriter.prepare([
        CachedExport(source: first, filename: "Same.mp4", archive: false),
        CachedExport(source: second, filename: "Same.mp4", archive: false),
    ])
    defer { export.cleanup() }
    #expect(export.urls.map(\.lastPathComponent) == ["Same.mp4", "Same (2).mp4"])
    #expect(try Data(contentsOf: export.urls[0]) == Data("one".utf8))
    #expect(try Data(contentsOf: export.urls[1]) == Data("two".utf8))
}

@Test func exportingIntoAFolderKeepsTheFilesAlreadyThere() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "cached-folder-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appending(path: "source.mp4")
    try Data("new".utf8).write(to: source)
    let destination = root.appending(path: "export", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    let existing = destination.appending(path: "Same.mp4")
    try Data("old".utf8).write(to: existing)

    try await CachedExportWriter.export([CachedExport(source: source, filename: "Same.mp4", archive: false)], into: destination)
    #expect(try Data(contentsOf: existing) == Data("old".utf8))
    #expect(try Data(contentsOf: destination.appending(path: "Same (2).mp4")) == Data("new".utf8))
}

@Test func aFolderIsExportedAsOneZIP() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "cached-zip-\(UUID().uuidString)")
    let folder = root.appending(path: "episode", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder.appending(path: "parts"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data("#EXTM3U\nparts/00000.ts\n".utf8).write(to: folder.appending(path: "index.m3u8"))
    try Data("segment".utf8).write(to: folder.appending(path: "parts/00000.ts"))

    let zip = root.appending(path: "Episode.zip")
    try await CachedExportWriter.export(CachedExport(source: folder, filename: "Episode.zip", archive: true), to: zip)
    let head = try Data(contentsOf: zip).prefix(2)
    #expect(head == Data("PK".utf8))
}
