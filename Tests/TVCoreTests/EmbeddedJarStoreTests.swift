import Foundation
import Testing
@testable import TVCore

/// `EmbeddedJarHost.store` keeps an archive as `Jars/<SHA-256>.jar`. It reads the stored file back only the first time
/// it sees it in a run; after that it trusts it while the file keeps its size and modification date.
@Test func storedArchiveIsKeptAndRepairedWhenItChanges() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let data = Data((0..<4096).map { UInt8($0 % 251) })
    let first = try EmbeddedJarHost.store(data, in: root)
    #expect(first.digest == PluginChecksum.sha256(data))
    #expect(try Data(contentsOf: first.file) == data)

    // Again: the same file, left alone.
    let date = try #require(try FileManager.default.attributesOfItem(atPath: first.file.path)[.modificationDate] as? Date)
    let second = try EmbeddedJarHost.store(data, in: root)
    #expect(second.file == first.file)
    #expect(try FileManager.default.attributesOfItem(atPath: first.file.path)[.modificationDate] as? Date == date)

    // Gone (the system purged Caches, or the viewer cleared it): written again.
    try FileManager.default.removeItem(at: first.file)
    _ = try EmbeddedJarHost.store(data, in: root)
    #expect(try Data(contentsOf: first.file) == data)

    // Cut short, or changed in place with the same size: written again from the bytes in hand.
    try Data(data.prefix(100)).write(to: first.file)
    _ = try EmbeddedJarHost.store(data, in: root)
    #expect(try Data(contentsOf: first.file) == data)
    var damaged = data
    damaged[0] ^= 0xFF
    try damaged.write(to: first.file)
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: first.file.path)
    _ = try EmbeddedJarHost.store(data, in: root)
    #expect(try Data(contentsOf: first.file) == data)
}
