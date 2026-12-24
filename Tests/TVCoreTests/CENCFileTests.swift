import Foundation
import Testing
@testable import TVCore

/// Structural metadata only. No media, keys, cryptography, files or network access.
struct CENCFileTests {
    @Test func integerWidthsAndSignedBounds() throws {
        let bytes = Data([0xff, 1, 2, 3, 4, 5, 6, 7, 8])
        for width in 1...8 {
            let expected = (1...width).reduce(0) { ($0 << 8) | $1 }
            #expect(try CENCBoxes.integer(bytes, 1, width) == expected)
        }
        #expect(try CENCBoxes.integer(Data([0x7f] + Array(repeating: 0xff, count: 7)), 0, 8) == Int.max)
        #expect(throws: CENCBoxes.Failure.self) {
            try CENCBoxes.integer(Data([0x80] + Array(repeating: 0, count: 7)), 0, 8)
        }
        for (offset, width) in [(-1, 1), (0, 0), (0, 9), (8, 2), (9, 1), (Int.max, 1)] {
            #expect(throws: CENCBoxes.Failure.self) { try CENCBoxes.integer(bytes, offset, width) }
        }
    }

    @Test func parsesNormalExtendedAndToEndBoxesWithinParent() throws {
        let regular = u32(10) + Data("free".utf8) + Data([1, 2])
        let extended = u32(1) + Data("skip".utf8) + u32(0) + u32(17) + Data([3])
        let toEnd = u32(0) + Data("tail".utf8) + Data([4, 5, 6])
        let parent = u32(8 + regular.count + extended.count + toEnd.count) + Data("test".utf8) + regular + extended + toEnd
        let sibling = u32(8) + Data("next".utf8)
        let data = parent + sibling
        let roots = try CENCBoxes.boxes(data, 0..<data.count)
        #expect(roots.map(\.type) == ["test", "next"])
        let root = try CENCBoxes.require(roots, "test")
        let entries = try CENCBoxes.children(data, root)
        #expect(entries.map(\.type) == ["free", "skip", "tail"])
        #expect(entries.map(\.start) == [8, 18, 35])
        #expect(entries.map(\.header) == [8, 16, 8])
        #expect(entries.map(\.body) == [16, 34, 43])
        #expect(entries.map(\.size) == [10, 17, 11])
        #expect(entries.map(\.end) == [18, 35, parent.count])
        let tail = try CENCBoxes.require(entries, "tail")
        #expect(Data(data[tail.body..<tail.end]) == Data([4, 5, 6]))
        #expect(throws: CENCBoxes.Failure.self) { try CENCBoxes.require(entries, "next") }
        #expect(try CENCBoxes.boxes(data, root.end..<root.end).isEmpty)
    }

    @Test func rejectsMalformedBoxLengthsAndInvalidRanges() {
        let type = Data("free".utf8)
        let invalid = [
            Data([0, 0, 0, 8]) + Data("fre".utf8),
            u32(7) + type,
            u32(12) + type,
            u32(1) + type + u32(0),
            u32(1) + type + u32(0) + u32(8),
            u32(1) + type + u32(0) + u32(17),
            u32(1) + type + Data(repeating: 0xff, count: 8),
        ]
        for data in invalid {
            #expect(throws: CENCBoxes.Failure.self) { try CENCBoxes.boxes(data, 0..<data.count) }
        }
        let data = u32(8) + type
        #expect(throws: CENCBoxes.Failure.self) { try CENCBoxes.boxes(data, -1..<data.count) }
        #expect(throws: CENCBoxes.Failure.self) { try CENCBoxes.boxes(data, 0..<data.count + 1) }
    }

    @Test func childBoxCannotConsumeBytesFromFollowingSibling() throws {
        let parent = u32(16) + Data("test".utf8) + u32(12) + Data("free".utf8)
        let sibling = u32(8) + Data("next".utf8)
        let data = parent + sibling
        let roots = try CENCBoxes.boxes(data, 0..<data.count)
        #expect(roots.map(\.type) == ["test", "next"])
        let root = try CENCBoxes.require(roots, "test")
        #expect(throws: CENCBoxes.Failure.self) { try CENCBoxes.children(data, root) }
    }

    private func u32(_ value: Int) -> Data {
        Data([24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) })
    }
}
