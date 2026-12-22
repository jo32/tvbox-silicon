import Foundation
import TVCore
import XCTest
@testable import PlaybackHistoryQA

private final class RemuxSourceStub: RemuxSource, @unchecked Sendable {
    private let bytes: Data
    private let onClose: (@Sendable () -> Void)?
    private let lock = NSLock()
    private var closed = false
    private var reads = 0
    private var closes = 0

    init(_ bytes: Data, onClose: (@Sendable () -> Void)? = nil) {
        self.bytes = bytes
        self.onClose = onClose
    }

    var length: Int64 { Int64(bytes.count) }
    var transfer: (received: Int64, host: String?)? { nil }
    var isOnDevice: Bool { true }
    var readCount: Int { lock.withLock { reads } }
    var closeCount: Int { lock.withLock { closes } }

    func read(at offset: Int64, count: Int) async throws -> Data {
        try lock.withLock {
            reads += 1
            guard !closed, offset >= 0, offset <= Int64(bytes.count), count >= 0 else { throw ReadError.unavailable }
            let start = Int(offset)
            return bytes.subdata(in: start..<min(start + count, bytes.count))
        }
    }

    func close() async {
        let callback = lock.withLock {
            closes += 1
            closed = true
            return onClose
        }
        callback?()
    }

    private enum ReadError: Error { case unavailable }
}

private final class ReadProbe: @unchecked Sendable {
    private let lock = NSLock()
    private let expectation: XCTestExpectation
    private var result: Data?

    init(_ expectation: XCTestExpectation) { self.expectation = expectation }

    func finish(_ result: Data?) {
        lock.withLock { self.result = result }
        expectation.fulfill()
    }
    var value: Data? { lock.withLock { result } }
}

private final class CloseSignal: @unchecked Sendable {
    private let expectation: XCTestExpectation

    init(_ expectation: XCTestExpectation) { self.expectation = expectation }
    func signal() { expectation.fulfill() }
}

final class AetherRemuxSourceTests: XCTestCase {
    private func read(_ source: AetherRemuxSource, at offset: Int64, count: Int) async -> Data? {
        let completed = expectation(description: "Aether read completes")
        let probe = ReadProbe(completed)
        _ = source.read(at: offset, count: count) { data in
            probe.finish(data)
        }
        await fulfillment(of: [completed], timeout: 5)
        return probe.value
    }

    func testReadReturnsRequestedBytesAndClosesSource() async throws {
        #if DEBUG
        try XCTSkipIf(UserDefaults.standard.string(forKey: "qaAetherFail") == "read", "Aether read failure QA override is enabled")
        #endif
        let sourceClosed = expectation(description: "underlying source closes")
        let closeSignal = CloseSignal(sourceClosed)
        let stub = RemuxSourceStub(Data("abcdef".utf8), onClose: { closeSignal.signal() })
        let source = AetherRemuxSource(stub)

        let data = await read(source, at: 2, count: 3)
        XCTAssertEqual(data, Data("cde".utf8))
        XCTAssertEqual(stub.readCount, 1)
        source.close()
        await fulfillment(of: [sourceClosed], timeout: 5)
        XCTAssertEqual(stub.closeCount, 1)
    }

    func testCloseIsIdempotentAndRejectsLaterReads() async {
        let sourceClosed = expectation(description: "underlying source closes once")
        let closeSignal = CloseSignal(sourceClosed)
        let stub = RemuxSourceStub(Data("abc".utf8), onClose: { closeSignal.signal() })
        let source = AetherRemuxSource(stub)

        source.close()
        source.close()
        let data = await read(source, at: 0, count: 1)
        XCTAssertNil(data)
        await fulfillment(of: [sourceClosed], timeout: 5)
        XCTAssertEqual(stub.closeCount, 1)
        XCTAssertEqual(stub.readCount, 0)
    }
}
