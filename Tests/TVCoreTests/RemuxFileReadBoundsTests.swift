import Foundation
import Testing
@testable import TVCore

@Test func remuxLocalFileSourceBoundsTheRequestedByteSpan() async throws {
    // A few synthetic bytes, not a playable file or an actual remux operation.
    let url = FileManager.default.temporaryDirectory.appending(path: "remux-bounds-\(UUID().uuidString).bin")
    try Data([0x10, 0x20, 0x30, 0x40]).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let source = try Remux.fileSource(url)
    do {
        let negative = try await source.read(at: -1, count: 2)
        let negativeCount = try await source.read(at: 0, count: -1)
        let empty = try await source.read(at: 0, count: 0)
        let eof = try await source.read(at: 4, count: 1)
        let past = try await source.read(at: Int64.max, count: 1)
        let large = try await source.read(at: 1, count: Int.max)
        let ordinary = try await source.read(at: 0, count: 2)
        #expect(negative.isEmpty && negativeCount.isEmpty && empty.isEmpty && eof.isEmpty && past.isEmpty)
        #expect(large == Data([0x20, 0x30, 0x40]))
        #expect(ordinary == Data([0x10, 0x20]))
        await source.close()
    } catch {
        await source.close()
        throw error
    }
}
