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
actor RangedLink {
    private var source: CloudStreams.Source
    private let refresh: @Sendable () async throws -> CloudStreams.Source
    private let session: URLSession
    /// The whole file, kept when a server ignores Range and sends it all at once: the bytes are already here, so
    /// reads are sliced from them instead of the archive being refused. Only up to `wholeFileLimit`; a bigger
    /// archive still needs a server that can send part of a file.
    private var wholeFile: Data?
    static let wholeFileLimit = 256 << 20

    init(_ source: CloudStreams.Source, session: URLSession = CloudByteStream.session,
         refresh: @escaping @Sendable () async throws -> CloudStreams.Source) {
        self.source = source; self.session = session; self.refresh = refresh
    }

    /// The file's length: the drive's, or the one a first range answer gives.
    func length() async throws -> Int64 {
        if let wholeFile { return Int64(wholeFile.count) }
        if source.length > 0 { return Int64(source.length) }
        let (_, response) = try await get(source, offset: 0, count: 1)
        if let wholeFile { return Int64(wholeFile.count) }
        guard let total = Self.total(response) else { throw ComicArchiveError.noRanges }
        return total
    }

    func read(_ offset: Int64, _ count: Int) async throws -> Data {
        if let wholeFile { return Self.slice(wholeFile, offset: offset, count: count) }
        do {
            return try await get(source, offset: offset, count: count).data
        } catch let failure as LinkFailure {
            Diagnostics.shared.record(.info, "comics", "range \(failure) again with a fresh link")
            if case .busy = failure { try await Task.sleep(for: .milliseconds(600)) } else { source = try await refresh() }
            do { return try await get(source, offset: offset, count: count).data } catch let failure as LinkFailure {
                if case .status(let code) = failure { throw TVError.http(code) }
                throw ComicArchiveError.unreachable
            }
        }
    }

    /// The whole file in one request: a picture in a folder of pictures.
    func whole() async throws -> Data {
        if let wholeFile { return wholeFile }
        func get() async throws -> Data {
            var request = URLRequest(url: source.url, timeoutInterval: 30)
            for (field, value) in source.headers { request.setValue(value, forHTTPHeaderField: field) }
            for (field, value) in source.freshHeaders?(source.url) ?? [:] { request.setValue(value, forHTTPHeaderField: field) }
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { throw TVError.http(status) }
            return data
        }
        do { return try await get() } catch is CancellationError { throw CancellationError() } catch {
            source = try await refresh()
            return try await get()
        }
    }

    enum LinkFailure: Error { case status(Int), busy, network }

    private func get(_ source: CloudStreams.Source, offset: Int64, count: Int) async throws -> (data: Data, response: HTTPURLResponse) {
        var request = URLRequest(url: source.url, timeoutInterval: 30)
        for (field, value) in source.headers { request.setValue(value, forHTTPHeaderField: field) }
        for (field, value) in source.freshHeaders?(source.url) ?? [:] { request.setValue(value, forHTTPHeaderField: field) }
        request.setValue("bytes=\(offset)-\(offset + Int64(count) - 1)", forHTTPHeaderField: "Range")
        let data: Data, answer: URLResponse
        do { (data, answer) = try await session.data(for: request) } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw LinkFailure.network
        }
        guard let response = answer as? HTTPURLResponse else { throw LinkFailure.network }
        switch response.statusCode {
        case 206:
            // A server that answers another range than asked can't be read piecemeal.
            if let range = response.value(forHTTPHeaderField: "Content-Range"), !range.contains("bytes \(offset)-") { throw ComicArchiveError.noRanges }
            return (data, response)
        case 200:
            // The whole file, Range ignored. It has already been downloaded, so keep it and slice reads from it
            // rather than throwing it away and refusing the archive; only a file too large to keep is refused.
            guard data.count <= Self.wholeFileLimit else { throw ComicArchiveError.noRanges }
            // A read that ran alongside this one may have kept the file already.
            if let wholeFile { return (Self.slice(wholeFile, offset: offset, count: count), response) }
            wholeFile = data
            return (Self.slice(data, offset: offset, count: count), response)
        case 416: return (Data(), response)
        case 429, 500...599: throw LinkFailure.busy
        default: throw LinkFailure.status(response.statusCode)
        }
    }

    /// `count` bytes of a kept whole file from `offset`; fewer only at its end, none past it.
    private static func slice(_ data: Data, offset: Int64, count: Int) -> Data {
        guard offset >= 0, offset < Int64(data.count), count > 0 else { return Data() }
        let end = min(data.count, Int(offset) + count)
        return data.subdata(in: Int(offset)..<end)
    }

    private static func total(_ response: HTTPURLResponse) -> Int64? {
        if let range = response.value(forHTTPHeaderField: "Content-Range"), let slash = range.lastIndex(of: "/") {
            return Int64(range[range.index(after: slash)...].trimmingCharacters(in: .whitespaces))
        }
        return response.statusCode == 200 && response.expectedContentLength > 0 ? response.expectedContentLength : nil
    }
}
