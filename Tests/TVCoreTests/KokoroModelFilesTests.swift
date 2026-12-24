import Foundation
import Testing
@testable import TVCore

@Test func kokoroModelJoinPreservesPartOrderAndChecksums() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    // Arbitrary fixture bytes, not model weights. The first part exceeds the join/hash chunk size.
    let first = folder.appendingPathComponent("part-z")
    let second = folder.appendingPathComponent("part-a")
    let destination = folder.appendingPathComponent("fixture")
    let prefix = Data(repeating: 0, count: (4 << 20) + 1)
    let suffix = Data([0x12, 0x34, 0x56])
    try prefix.write(to: first)
    try suffix.write(to: second)
    try Data([0xff]).write(to: destination)

    try KokoroModel.join([first, second], into: destination)

    #expect(try Data(contentsOf: destination) == prefix + suffix)
    #expect(!FileManager.default.fileExists(atPath: first.path))
    #expect(!FileManager.default.fileExists(atPath: second.path))
    #expect(!FileManager.default.fileExists(atPath: destination.appendingPathExtension("joining").path))
    #expect(try KokoroModel.sha256(of: destination) == "cc33651cfcbf42f4034bba304576efdd44ec92004c215cf14d1108dc6d9a0117")
}

@Test func kokoroModelIncompleteJoinKeepsPreviouslySavedParts() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    let first = folder.appendingPathComponent("first")
    let missing = folder.appendingPathComponent("missing")
    let destination = folder.appendingPathComponent("fixture")
    let firstBytes = Data([1, 2, 3])
    let previous = Data([4, 5, 6])
    try firstBytes.write(to: first)
    try previous.write(to: destination)

    #expect(throws: (any Error).self) { try KokoroModel.join([first, missing], into: destination) }
    #expect(try Data(contentsOf: destination) == previous)
    #expect(try Data(contentsOf: first) == firstBytes)
    #expect(!FileManager.default.fileExists(atPath: destination.appendingPathExtension("joining").path))
}
