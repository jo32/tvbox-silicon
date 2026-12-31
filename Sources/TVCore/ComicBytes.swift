import Foundation

/// A file read at any offset, a piece at a time: a comic archive on a drive, a NAS or this device, or an archive kept
/// inside another one. Comic archives are read this way so a multi-gigabyte ZIP or RAR opens from its directory and a
/// few pages, never downloaded or unpacked whole.
public protocol RandomAccessBytes: Sendable {
    var size: Int64 { get }
    /// Up to `count` bytes from `offset`; fewer only at the end of the file.
    func read(at offset: Int64, count: Int) async throws -> Data
}

extension RandomAccessBytes {
    /// `length` bytes from `offset` as a file of their own: an archive stored uncompressed inside another.
    func slice(_ offset: Int64, _ length: Int64) -> ByteSlice {
        ByteSlice(base: self, offset: offset, size: max(0, min(length, size - offset)))
    }

    /// Exactly `count` bytes from `offset`, or an error: the file ended first.
    func read(exactly count: Int, at offset: Int64) async throws -> Data {
        let data = try await read(at: offset, count: count)
        guard data.count == count else { throw ComicArchiveError.damaged }
        return data
    }
}

/// Part of another file.
struct ByteSlice: RandomAccessBytes {
    let base: any RandomAccessBytes
    let offset: Int64
    let size: Int64

    func read(at position: Int64, count: Int) async throws -> Data {
        guard position >= 0, position < size, count > 0 else { return Data() }
        return try await base.read(at: offset + position, count: Int(min(Int64(count), size - position)))
    }
}

/// Pieces of files read one after another as one: a RAR archive's head followed by one entry's block, so libarchive
/// unpacks that entry without walking every entry before it.
struct JoinedBytes: RandomAccessBytes {
    let parts: [ByteSlice]
    var size: Int64 { parts.reduce(0) { $0 + $1.size } }

    func read(at position: Int64, count: Int) async throws -> Data {
        var output = Data(), start: Int64 = 0, position = position
        for part in parts {
            let end = start + part.size
            while output.count < count, position >= start, position < end {
                let piece = try await part.read(at: position - start, count: count - output.count)
                guard !piece.isEmpty else { throw ComicArchiveError.damaged }
                output.append(piece)
                position += Int64(piece.count)
            }
            start = end
        }
        return output
    }
}

/// A file on this device: a local folder's, an iCloud Drive file Files keeps here, or an archive unpacked to the cache.
final class LocalFileBytes: RandomAccessBytes, @unchecked Sendable {
    let size: Int64
    private let descriptor: Int32

    init(_ url: URL) throws {
        descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else { throw TVError.unsupported(L10n.text("This file no longer exists.")) }
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { close(descriptor); throw ComicArchiveError.damaged }
        size = Int64(status.st_size)
    }

    deinit { close(descriptor) }

    func read(at offset: Int64, count: Int) async throws -> Data {
        guard offset >= 0, offset < size, count > 0 else { return Data() }
        let wanted = Int(min(Int64(count), size - offset))
        var data = Data(count: wanted)
        let done = data.withUnsafeMutableBytes { buffer -> Int in
            var done = 0
            while done < wanted {
                let got = pread(descriptor, buffer.baseAddress! + done, wanted - done, off_t(offset) + off_t(done))
                if got <= 0 { return got < 0 ? -1 : done }
                done += got
            }
            return done
        }
        guard done >= 0 else { throw ComicArchiveError.damaged }
        if done < wanted { data.count = done }
        return data
    }
}

/// A remote file read through a cache of 64 KB blocks: what was read stays (up to `capacity`), neighbouring blocks
/// come in one request, and reading straight on from the last read fetches the next blocks before they are asked for.
/// `fetch` asks the drive or server for a range.
actor CachedBytes: RandomAccessBytes {
    nonisolated let size: Int64
    private let fetch: @Sendable (Int64, Int) async throws -> Data
    static let blockSize: Int64 = 64 << 10
    /// Blocks fetched by one request at most: a long read becomes a few requests running side by side.
    static let runBlocks: Int64 = 32
    /// Blocks read ahead once reads go straight on.
    static let aheadBlocks: Int64 = 32
    private let capacity: Int
    private var blocks: [Int64: Data] = [:]
    private var uses: [Int64: UInt64] = [:]
    private var clock: UInt64 = 0
    private var loading: [Int64: Task<Void, Error>] = [:]
    private var lastEnd: Int64 = -1
    /// Bytes fetched so far (tests, diagnostics).
    private(set) var fetched: Int64 = 0
    private(set) var requests = 0

    init(size: Int64, capacity: Int = 48 << 20, fetch: @escaping @Sendable (Int64, Int) async throws -> Data) {
        self.size = size
        self.capacity = max(1, capacity / Int(Self.blockSize))
        self.fetch = fetch
    }

    func read(at offset: Int64, count: Int) async throws -> Data {
        guard offset >= 0, offset < size, count > 0 else { return Data() }
        let end = min(size, offset + Int64(count))
        // A read too large to keep (a huge page) goes straight to the drive.
        if (end - offset) / Self.blockSize >= Int64(capacity / 2) {
            requests += 1; fetched += end - offset
            return try await fetch(offset, Int(end - offset))
        }
        let first = offset / Self.blockSize, last = (end - 1) / Self.blockSize
        let onward = offset >= lastEnd - Self.blockSize && offset <= lastEnd + Self.blockSize && lastEnd >= 0
        lastEnd = end
        let tasks = load(first...last)
        if onward {
            let lastBlock = (size - 1) / Self.blockSize
            if last + 1 <= lastBlock { _ = load((last + 1)...min(lastBlock, last + Self.aheadBlocks)) }
        }
        for task in tasks { try await task.value }
        var output = Data(capacity: Int(end - offset))
        for block in first...last {
            // Evicted while waiting (another read filled the cache): fetched again.
            if blocks[block] == nil { for task in load(block...block) { try await task.value } }
            guard let data = blocks[block] else { throw ComicArchiveError.damaged }
            touch(block)
            let start = block * Self.blockSize
            let from = Int(max(offset, start) - start), to = Int(min(end, start + Int64(data.count)) - start)
            if from < to { output.append(data[data.startIndex + from..<data.startIndex + to]) }
        }
        return output
    }

    /// The tasks that bring `range`'s blocks in: those already loading, and new ones for runs of missing blocks.
    private func load(_ range: ClosedRange<Int64>) -> [Task<Void, Error>] {
        var tasks: [Task<Void, Error>] = []
        var block = range.lowerBound
        while block <= range.upperBound {
            if blocks[block] != nil { block += 1; continue }
            if let task = loading[block] { tasks.append(task); block += 1; continue }
            var stop = block
            while stop < range.upperBound, stop - block + 1 < Self.runBlocks, blocks[stop + 1] == nil, loading[stop + 1] == nil { stop += 1 }
            let start = block, last = stop
            let task = Task { try await self.fetchRun(start, last) }
            for index in start...last { loading[index] = task }
            tasks.append(task)
            block = stop + 1
        }
        return tasks
    }

    private func fetchRun(_ first: Int64, _ last: Int64) async throws {
        defer { for index in first...last { loading[index] = nil } }
        let offset = first * Self.blockSize, count = Int(min(size, (last + 1) * Self.blockSize) - offset)
        requests += 1
        let data = try await fetch(offset, count)
        fetched += Int64(data.count)
        guard data.count == count else { throw ComicArchiveError.damaged }
        for index in first...last {
            let from = Int((index - first) * Self.blockSize), to = min(data.count, from + Int(Self.blockSize))
            blocks[index] = data.subdata(in: from..<to)
            touch(index)
        }
        evict()
    }

    private func touch(_ block: Int64) {
        clock += 1
        uses[block] = clock
    }

    /// The least recently read quarter goes once the cache is full.
    private func evict() {
        guard blocks.count > capacity else { return }
        let oldest = uses.sorted { $0.value < $1.value }.prefix(max(1, blocks.count - capacity * 3 / 4))
        for (block, _) in oldest { blocks[block] = nil; uses[block] = nil }
    }
}

/// A drive's or server's link read a range at a time. A link that stops working (it expired, or the drive wants it
/// asked for again) is asked for afresh once per read.
///
/// A server that ignores Range and answers the first request with `200` and the whole file (some WebDAV and NAS
/// servers do) is read from a temporary copy instead of being refused: the answer is streamed to a file, never held
/// in memory (eight open archives at the limit would otherwise pin gigabytes), and later reads go through
/// `LocalFileBytes`. The copy is capped at `wholeFileLimit` — a declared or actual size over it is refused with
/// `noRanges`, as before — and the file is deleted when the copy fails or this link is let go (the archive was
/// evicted). Concurrent first reads share the one probe, so the whole file is downloaded once however many pages
/// ask at once.
actor RangedLink {
    private var source: CloudStreams.Source
    private let refresh: @Sendable () async throws -> CloudStreams.Source
    private let session: URLSession
    private let wholeFileLimit: Int64
    static let defaultWholeFileLimit: Int64 = 256 << 20
    /// The temporary copy of a whole file a Range-ignoring server sent, once it is all here.
    private var wholeFile: WholeFile?
    /// The server has answered a range as asked, so reads go straight out without sharing a probe.
    private var ranged = false
    /// The first request, while it is out: every read that arrives meanwhile waits on this one answer.
    private var probe: Task<Answer, Error>?

    init(_ source: CloudStreams.Source, session: URLSession = CloudByteStream.session,
         wholeFileLimit: Int64 = RangedLink.defaultWholeFileLimit,
         refresh: @escaping @Sendable () async throws -> CloudStreams.Source) {
        self.source = source; self.session = session; self.refresh = refresh
        self.wholeFileLimit = max(0, wholeFileLimit)
    }

    /// The file's length: the drive's, or the one a first range answer gives.
    func length() async throws -> Int64 {
        if let wholeFile { return wholeFile.bytes.size }
        if source.length > 0 { return Int64(source.length) }
        let answer = try await get(offset: 0, count: 1)
        if let wholeFile { return wholeFile.bytes.size }
        guard let total = answer.total else { throw ComicArchiveError.noRanges }
        return total
    }

    func read(_ offset: Int64, _ count: Int) async throws -> Data {
        if let wholeFile { return try await wholeFile.bytes.read(at: offset, count: count) }
        do {
            return try await get(offset: offset, count: count).data
        } catch let failure as LinkFailure {
            Diagnostics.shared.record(.info, "comics", "range \(failure) again with a fresh link")
            if case .busy = failure { try await Task.sleep(for: .milliseconds(600)) }
            else {
                // A 403 can be the drive refusing one connection too many (115 past two), not a dead link:
                // pause so the burst drains, then ask afresh and retry once.
                if case .status(403) = failure { try await Task.sleep(for: .milliseconds(600)) }
                source = try await refresh()
            }
            do { return try await get(offset: offset, count: count).data } catch let failure as LinkFailure {
                if case .status(let code) = failure { throw TVError.http(code) }
                throw ComicArchiveError.unreachable
            }
        }
    }

    /// The whole file in one request: a picture in a folder of pictures. Past `limit` it is refused:
    /// from the size the drive declared, where it declared one, and from the bytes that arrived where
    /// it didn't (those are held once, then let go, rather than decoded or kept).
    func whole(limit: Int64 = .max) async throws -> Data {
        if let probe { _ = try? await probe.value }
        if let wholeFile {
            guard wholeFile.bytes.size <= limit else { throw ComicArchiveError.pageTooLarge }
            return try await wholeFile.bytes.read(at: 0, count: Int(wholeFile.bytes.size))
        }
        guard Int64(source.length) <= limit else { throw ComicArchiveError.pageTooLarge }
        func get() async throws -> Data {
            if let cap = source.maxConnections { await RangeGate.shared.acquire(cap) }
            defer { if source.maxConnections != nil { Task { await RangeGate.shared.release() } } }
            var request = URLRequest(url: source.url, timeoutInterval: 30)
            for (field, value) in source.headers { request.setValue(value, forHTTPHeaderField: field) }
            for (field, value) in source.freshHeaders?(source.url) ?? [:] { request.setValue(value, forHTTPHeaderField: field) }
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { throw TVError.http(status) }
            guard Int64(data.count) <= limit else { throw ComicArchiveError.pageTooLarge }
            return data
        }
        do { return try await get() } catch is CancellationError { throw CancellationError() }
        catch let error as ComicArchiveError where error == .pageTooLarge { throw error } catch {
            source = try await refresh()
            return try await get()
        }
    }

    enum LinkFailure: Error { case status(Int), busy, network }

    /// One range answer: the bytes asked for, and the file's whole length when the answer said it.
    private struct Answer: Sendable {
        let data: Data
        let total: Int64?
    }

    /// The temporary whole-file copy and the file under it: letting go of this deletes the file, so an evicted
    /// archive leaves nothing behind.
    private final class WholeFile: @unchecked Sendable {
        let bytes: LocalFileBytes
        private let url: URL

        init(_ url: URL) throws {
            self.url = url
            do { bytes = try LocalFileBytes(url) } catch {
                try? FileManager.default.removeItem(at: url)
                throw error
            }
        }

        deinit { try? FileManager.default.removeItem(at: url) }
    }

    /// `count` bytes from `offset`, sharing the first probe across concurrent reads: the read that starts it gets
    /// its answer, the rest wait for it and then read from the temporary copy it made or ask for their own range.
    private func get(offset: Int64, count: Int) async throws -> Answer {
        if let wholeFile {
            return Answer(data: try await wholeFile.bytes.read(at: offset, count: count), total: wholeFile.bytes.size)
        }
        guard count > 0 else { return Answer(data: Data(), total: nil) }
        if ranged { return try await fetch(offset: offset, count: count) }
        if let probe {
            _ = try await probe.value
            return try await get(offset: offset, count: count)
        }
        let task = Task { try await self.probeFetch(offset: offset, count: count) }
        probe = task
        return try await task.value
    }

    private func probeFetch(offset: Int64, count: Int) async throws -> Answer {
        defer { probe = nil }
        return try await fetch(offset: offset, count: count)
    }

    /// One range request, streamed: a `206` is collected (at most the bytes asked for), a `200` whole file is
    /// written to its temporary copy chunk by chunk. Either way nothing larger than the request is held in memory.
    private func fetch(offset: Int64, count: Int) async throws -> Answer {
        if let cap = source.maxConnections { await RangeGate.shared.acquire(cap) }
        defer { if source.maxConnections != nil { Task { await RangeGate.shared.release() } } }
        var request = URLRequest(url: source.url, timeoutInterval: 30)
        for (field, value) in source.headers { request.setValue(value, forHTTPHeaderField: field) }
        for (field, value) in source.freshHeaders?(source.url) ?? [:] { request.setValue(value, forHTTPHeaderField: field) }
        request.setValue("bytes=\(offset)-\(offset + Int64(count) - 1)", forHTTPHeaderField: "Range")
        // Byte ranges are of the file itself, not of a compressed form of it.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let task = session.dataTask(with: request)
        let outcome = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<RangedFetch.Outcome, Error>) in
                task.delegate = RangedFetch(offset: offset, count: count, wholeFileLimit: wholeFileLimit,
                                            continuation: continuation)
                task.resume()
            }
        } onCancel: { task.cancel() }
        switch outcome {
        case .ranged(let data, let total):
            ranged = true
            return Answer(data: data, total: total)
        case .empty(let total):
            ranged = true
            return Answer(data: Data(), total: total)
        case .whole(let file, let size):
            // A read that ran alongside this one may have made the copy already; this one is let go.
            if let wholeFile {
                try? FileManager.default.removeItem(at: file)
                return Answer(data: try await wholeFile.bytes.read(at: offset, count: count),
                              total: wholeFile.bytes.size)
            }
            let copy = try WholeFile(file)
            wholeFile = copy
            return Answer(data: try await copy.bytes.read(at: offset, count: count), total: size)
        }
    }
}

/// The connections a drive serves at once, across every link of it: a comic library asks for each card's cover
/// at once, each its own archive and link, and 115 answers 403 past two connections — every cover blank and the
/// comic itself refused. Capped links queue here instead; uncapped drives never wait.
actor RangeGate {
    static let shared = RangeGate()
    private var limit = Int.max
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire(_ cap: Int) async {
        limit = min(limit, max(1, cap))
        if active < limit { active += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { active = max(0, active - 1) } else { waiters.removeFirst().resume() }
    }
}

/// One range request's answer, taken chunk by chunk on the session's delegate queue: the delegate writes a `200`
/// whole file to its temporary copy as it arrives and stops the transfer the moment the declared or actual size
/// passes the limit, so the file is never in memory and never over the cap on disk either. A failed or refused
/// copy is deleted before the failure is handed back.
private final class RangedFetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Outcome: Sendable {
        case ranged(Data, Int64?)
        case empty(Int64?)
        case whole(URL, Int64)
    }

    private let offset: Int64
    private let count: Int
    private let wholeFileLimit: Int64
    private let continuation: CheckedContinuation<Outcome, Error>
    private var resumed = false
    private var mode: Mode = .waiting
    private var total: Int64?
    private var data = Data()
    private var file: URL?
    private var handle: FileHandle?
    private var written: Int64 = 0

    private enum Mode { case waiting, ranged, whole, done }

    init(offset: Int64, count: Int, wholeFileLimit: Int64, continuation: CheckedContinuation<Outcome, Error>) {
        self.offset = offset
        self.count = count
        self.wholeFileLimit = wholeFileLimit
        self.continuation = continuation
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        completionHandler(.allow)
        guard mode == .waiting else { return }
        guard let response = response as? HTTPURLResponse else {
            return fail(RangedLink.LinkFailure.network, dataTask)
        }
        total = Self.total(response)
        switch response.statusCode {
        case 206:
            // A server that answers another range than asked can't be read piecemeal.
            if let range = response.value(forHTTPHeaderField: "Content-Range"), !range.contains("bytes \(offset)-") {
                return fail(ComicArchiveError.noRanges, dataTask)
            }
            mode = .ranged
            data.reserveCapacity(min(count, 1 << 20))
        case 200:
            // The whole file, Range ignored: kept as a temporary copy, only up to the limit. The declared size
            // is judged at the headers, so an archive too large to keep is refused before its bytes arrive.
            guard response.expectedContentLength <= wholeFileLimit else {
                return fail(ComicArchiveError.noRanges, dataTask)
            }
            let file = URL.temporaryDirectory.appending(path: "yingxia-comic-\(UUID().uuidString).tmp")
            guard FileManager.default.createFile(atPath: file.path, contents: nil),
                  let handle = try? FileHandle(forWritingTo: file) else {
                try? FileManager.default.removeItem(at: file)
                return fail(ComicArchiveError.unreachable, dataTask)
            }
            self.file = file
            self.handle = handle
            mode = .whole
        case 416:
            succeed(.empty(total), dataTask)
        case 429, 500...599:
            fail(RangedLink.LinkFailure.busy, dataTask)
        default:
            fail(RangedLink.LinkFailure.status(response.statusCode), dataTask)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        switch mode {
        case .waiting, .done:
            return
        case .ranged:
            // At most the bytes asked for, however much the server sends.
            data.append(chunk.prefix(count - data.count))
            if data.count >= count { succeed(.ranged(data, total), dataTask) }
        case .whole:
            written += Int64(chunk.count)
            // The actual size is judged as it arrives: a server that declared less (or nothing) than it sends
            // is stopped at the limit, and the part copy is deleted.
            guard written <= wholeFileLimit, let handle else {
                return fail(ComicArchiveError.noRanges, dataTask)
            }
            do { try handle.write(contentsOf: chunk) } catch {
                fail(ComicArchiveError.unreachable, dataTask)
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !resumed else { return }
        if let error {
            discardCopy()
            resumed = true
            mode = .done
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                continuation.resume(throwing: CancellationError())
            } else {
                continuation.resume(throwing: RangedLink.LinkFailure.network)
            }
            return
        }
        switch mode {
        case .ranged:
            succeed(.ranged(data, total), nil)
        case .whole:
            guard let file else { return fail(ComicArchiveError.unreachable, nil) }
            try? handle?.close()
            handle = nil
            self.file = nil
            succeed(.whole(file, written), nil)
        case .waiting, .done:
            fail(RangedLink.LinkFailure.network, nil)
        }
    }

    /// Hands the outcome back and stops the transfer: the answer is already decided, the rest of the body (an
    /// error page, bytes past the range asked for) is not wanted.
    private func succeed(_ outcome: Outcome, _ task: URLSessionTask?) {
        guard !resumed else { return }
        resumed = true
        mode = .done
        task?.cancel()
        continuation.resume(returning: outcome)
    }

    private func fail(_ error: Error, _ task: URLSessionTask?) {
        guard !resumed else { return }
        discardCopy()
        resumed = true
        mode = .done
        task?.cancel()
        continuation.resume(throwing: error)
    }

    /// Closes and deletes a part-made temporary copy: a failed download leaves no file behind.
    private func discardCopy() {
        try? handle?.close()
        handle = nil
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
    }

    private static func total(_ response: HTTPURLResponse) -> Int64? {
        if let range = response.value(forHTTPHeaderField: "Content-Range"), let slash = range.lastIndex(of: "/") {
            return Int64(range[range.index(after: slash)...].trimmingCharacters(in: .whitespaces))
        }
        return response.statusCode == 200 && response.expectedContentLength > 0 ? response.expectedContentLength : nil
    }
}
