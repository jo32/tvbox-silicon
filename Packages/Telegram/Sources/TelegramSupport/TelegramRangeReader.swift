import Foundation

/// Lifecycle adapter around iDuanJu's unmodified TDStreamSession.
public actor TelegramRangeReader {
    public let length: Int64
    private let session: TDStreamSession
    private var closed = false
    private var requests: [UUID: Task<Data, Error>] = [:]

    public init(fileID: Int, length: Int64) {
        self.length = length
        session = TDStreamSession(ref: TDFileRef(id: Int32(fileID), size: Int(length)),
                                  source: TelegramStreamSource(), readAhead: 16 << 20)
    }
    public func read(at offset: Int64, count: Int) async throws -> Data {
        guard !closed else { throw TelegramFailure.closed }
        guard offset >= 0, count >= 0 else { throw TelegramFailure.invalidFile }
        guard offset < length, count > 0 else { return Data() }
        let id = UUID(), session = self.session
        let task = Task { try await session.read(Int(offset), min(count, 1 << 20)) }
        requests[id] = task
        defer { requests[id] = nil }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
    public func close() async {
        guard !closed else { return }
        closed = true
        for task in requests.values { task.cancel() }
        requests.removeAll()
        await session.cancel()
    }
}

/// TDLibKitEngine's five streaming operations, forwarded to the signed-in account.
private final class TelegramStreamSource: TDFileStreamSource {
    func fileState(_ id: Int32) async throws -> TDFileState { try await TelegramAccount.shared.streamFileState(id) }
    func requestDownload(_ id: Int32, offset: Int, limit: Int, priority: Int) async throws {
        try await TelegramAccount.shared.streamRequest(id, offset: offset, limit: limit, priority: priority)
    }
    func downloadedPrefix(_ id: Int32, offset: Int) async throws -> Int { try await TelegramAccount.shared.streamPrefix(id, offset: offset) }
    func readPart(_ id: Int32, offset: Int, count: Int) async throws -> Data { try await TelegramAccount.shared.streamRead(id, offset: offset, count: count) }
    func cancelDownload(_ id: Int32) async { await TelegramAccount.shared.streamCancel(id) }
}
