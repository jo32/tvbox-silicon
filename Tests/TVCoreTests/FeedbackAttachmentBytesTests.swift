import Foundation
import Testing
@testable import TVCore

/// Synthetic bytes only; never reads the diagnostic store or uploads any attachment.
struct FeedbackAttachmentBytesTests {
    @Test(arguments: [1, 257]) func gzipRoundTripsBinaryBytesAndWritesRFC1952Trailer(repetitions: Int) throws {
        let block = Data((0...255).map { UInt8($0) })
        var input = Data()
        for _ in 0..<repetitions { input.append(block) }
        let expectedCRC: UInt32 = repetitions == 1 ? 0x2905_8c73 : 0x6d4d_0c00
        #expect(Feedback.crc32(input) == expectedCRC)
        let gzip = try #require(Feedback.gzip(input))
        try #require(gzip.count > 18)
        // No optional file name, timestamp or metadata in the fixed gzip header.
        #expect(Data(gzip.prefix(10)) == Data([0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff]))
        let trailer = Data(gzip.suffix(8))
        #expect(littleEndianWord(trailer, at: 0) == expectedCRC)
        #expect(littleEndianWord(trailer, at: 4) == UInt32(input.count))
        let payload = Data(gzip.dropFirst(10).dropLast(8))
        let uncompressed = try (payload as NSData).decompressed(using: .zlib) as Data
        #expect(uncompressed == input)
    }

    @Test func attachmentMetadataCountsOnlyItsOwnSyntheticFile() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "feedback-metadata-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "fake.bin")
        let bytes = Data([0, 1, 2, 0xff])
        let thumbnail = Data([0x11, 0x22, 0x33, 0x44, 0x55])
        try bytes.write(to: file)
        let attachment = try Feedback.Attachment(kind: .image, file: file, type: "application/octet-stream", thumbnail: thumbnail)
        #expect(attachment.file == file)
        #expect(attachment.kind == .image)
        #expect(attachment.type == "application/octet-stream")
        #expect(attachment.size == Int64(bytes.count))
        #expect(attachment.thumbnail == thumbnail)
        #expect(try Data(contentsOf: file) == bytes)
    }

    private func littleEndianWord(_ bytes: Data, at offset: Int) -> UInt32 {
        (0..<4).reduce(0) { word, index in
            word | UInt32(bytes[offset + index]) << (8 * index)
        }
    }
}
