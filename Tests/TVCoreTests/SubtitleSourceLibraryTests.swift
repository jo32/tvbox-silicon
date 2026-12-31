import Foundation
import Testing
@testable import TVCore

struct SubtitleSourceLibraryTests {
    @Test func damagedListIsSetAside() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "subdamaged-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bad = Data("not json".utf8)
        try bad.write(to: folder.appendingPathComponent("sources.json"))
        #expect(SubtitleSourceLibrary.saved(in: folder).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("sources.json").path))
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names.filter { $0.hasPrefix("sources.json.corrupt-") }.count == 1)
        // A readable list returns as-is and leaves no copy.
        try Data("[]".utf8).write(to: folder.appendingPathComponent("sources.json"))
        #expect(SubtitleSourceLibrary.saved(in: folder).isEmpty)
        let after = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(after.filter { $0.hasPrefix("sources.json.corrupt-") }.count == 1)
    }
}
