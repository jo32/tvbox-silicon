#if os(macOS)
import Foundation
import Testing
@testable import TVCore

@Test func jarHostLeftoversOnlyListsUnownedSessionDirectories() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? manager.removeItem(at: root) }
    let running = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let abandoned = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    JarHostSessions.started(running)
    defer { JarHostSessions.ended(running) }
    for folder in [running, abandoned] {
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    let note = root.appendingPathComponent("example.txt")
    try Data("synthetic metadata".utf8).write(to: note)
    // Read-only inspection of the candidate list; actual cleanup is not invoked.
    #expect(JarHostSessions.leftovers(in: root).map(\.lastPathComponent) == [abandoned.lastPathComponent])
    #expect(try String(contentsOf: note, encoding: .utf8) == "synthetic metadata")
}
#endif
