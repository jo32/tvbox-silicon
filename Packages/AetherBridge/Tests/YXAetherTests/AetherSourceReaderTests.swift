import Foundation
import XCTest
@testable import YXAether

final class AetherSourceReaderTests: XCTestCase {
    private final class Source: NSObject, AetherByteSource {
        let length: Int64 = 64
        var beforeReturn: (() -> Void)?
        var cancelled: [Int] = []
        var offsets: [Int64] = []

        func read(at offset: Int64, count: Int, done: @escaping @Sendable (Data?) -> Void) -> Int {
            offsets.append(offset)
            beforeReturn?()
            // Even a synchronous callback after cancellation must not win or move the cursor.
            done(Data([0x42]))
            return 100 + offsets.count
        }

        func cancelRead(_ ticket: Int) { cancelled.append(ticket) }
    }

    func testCancelBeforeTicketIsReturnedCancelsExactlyOnceAndAllowsRetry() {
        let source = Source(), initial: UInt8 = 0x7f
        let reader = AetherSourceReader(source)
        source.beforeReturn = { [weak reader] in reader?.cancel(); reader?.cancel() }
        var byte = initial
        XCTAssertEqual(reader.read(&byte, size: 1), -5)
        XCTAssertEqual(source.cancelled, [101])
        XCTAssertEqual(byte, initial)
        source.beforeReturn = nil
        XCTAssertEqual(reader.read(&byte, size: 1), 1)
        XCTAssertEqual(byte, 0x42)
        XCTAssertEqual(source.offsets, [0, 0])
        XCTAssertEqual(source.cancelled, [101])
    }

    func testClosingBeforeTheTicketIsReturnedRejectsLaterReads() {
        let source = Source()
        let reader = AetherSourceReader(source)
        source.beforeReturn = { [weak reader] in reader?.close() }
        var byte: UInt8 = 0
        XCTAssertEqual(reader.read(&byte, size: 1), -5)
        reader.close()
        XCTAssertEqual(reader.read(&byte, size: 1), -5)
        XCTAssertEqual(source.cancelled, [101])
        XCTAssertEqual(source.offsets, [0])
    }
}
