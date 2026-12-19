import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// An AVURLAsset backed by a cache-aware, range-readable remux source.
///
/// AVAssetResourceLoader keeps its delegate weak. The loader is therefore retained by this wrapper for the
/// lifetime of the asset, and is closed explicitly when the asset is no longer used.
public final class MediaPlaybackAsset: @unchecked Sendable {
    public let asset: AVURLAsset
    private let loader: Loader

    private static let acceptedExtensions: Set<String> = ["mp4", "m4v", "mov"]
    private static let resourceScheme = "yingxia-cache"

    private init(url: URL, source: any RemuxSource) {
        let loader = Loader(source: source, fileExtension: url.pathExtension)
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.scheme = Self.resourceScheme
        let resourceURL = components?.url ?? url
        let asset = AVURLAsset(url: resourceURL)
        self.asset = asset
        self.loader = loader
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
    }

    /// Opens a remote MP4-like resource through Remux so AVPlayer can request byte ranges from the cache.
    /// A nil result deliberately lets the caller fall back to AVPlayer's normal URL loading path.
    public static func open(_ url: URL, headers: [String: String],
                            renewal: (@Sendable () async -> CloudStreams.Source?)? = nil) async -> MediaPlaybackAsset? {
        await MediaPlaybackCache.shared.prepare()
        guard MediaPlaybackCache.shared.enabled, MediaPlaybackCache.remote(url),
              acceptedExtensions.contains(url.pathExtension.lowercased()),
              URLComponents(url: url, resolvingAgainstBaseURL: false) != nil else { return nil }

        var source: (any RemuxSource)?
        do {
            try Task.checkCancellation()
            source = try await Remux.httpSource(url, headers: headers, renewal: renewal, cache: true)
            try Task.checkCancellation()
        } catch {
            if let source { await source.close() }
            return nil
        }
        guard let source else { return nil }
        if Task.isCancelled {
            await source.close()
            return nil
        }
        return MediaPlaybackAsset(url: url, source: source)
    }

    /// Stops pending AVFoundation requests and closes the underlying source once.
    public func close() { loader.close() }

    deinit { loader.close() }

    /// One loader belongs to one source. The source is retained here because the AVFoundation delegate is weak.
    private final class Loader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
        static let maxResponseBytes = 256 << 10

        let queue = DispatchQueue(label: "tvbox.media.playback.asset.loader")
        private let source: any RemuxSource
        private let contentType: String
        private let lock = NSLock()

        private final class Pending: @unchecked Sendable {
            let request: AVAssetResourceLoadingRequest
            var task: Task<Void, Never>?
            var operations = 0
            var closing = false
            var finishRequested = false
            var finishError: Error?

            init(request: AVAssetResourceLoadingRequest) { self.request = request }
        }

        private var pending: [ObjectIdentifier: Pending] = [:]
        private var closed = false

        init(source: any RemuxSource, fileExtension: String) {
            self.source = source
            self.contentType = UTType(filenameExtension: fileExtension.lowercased())?.identifier ?? UTType.mpeg4Movie.identifier
            super.init()
        }

        func resourceLoader(_ loader: AVAssetResourceLoader,
                            shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
            let id = ObjectIdentifier(request)
            let entry = Pending(request: request)
            let accepted = lock.withLock {
                guard !closed else { return false }
                pending[id] = entry
                return true
            }
            guard accepted else {
                if !request.isCancelled { request.finishLoading(with: CancellationError()) }
                return true
            }

            let dataRequest = request.dataRequest
            let requestedOffset = dataRequest?.requestedOffset
            let offset = dataRequest.map { max($0.requestedOffset, $0.currentOffset) }
            let length = dataRequest?.requestedLength ?? 0
            let toEnd = dataRequest?.requestsAllDataToEndOfResource ?? false
            let task = Task { [weak self] in
                guard let self else { return }
                await self.serve(id: id, requestedOffset: requestedOffset, offset: offset, length: length, toEnd: toEnd)
            }
            let shouldCancel = lock.withLock {
                guard let entry = pending[id], !closed else { return true }
                entry.task = task
                return false
            }
            if shouldCancel { task.cancel() }
            return true
        }

        private func serve(id: ObjectIdentifier, requestedOffset: Int64?, offset: Int64?, length: Int, toEnd: Bool) async {
            do {
                guard perform(id, { request in
                    request.contentInformationRequest?.contentType = contentType
                    request.contentInformationRequest?.contentLength = source.length
                    request.contentInformationRequest?.isByteRangeAccessSupported = true
                }) else { return }

                guard let requestedOffset, let offset else {
                    finish(id, error: nil)
                    return
                }
                let total = source.length
                guard total >= 0, requestedOffset >= 0, requestedOffset <= total,
                      offset >= requestedOffset, offset <= total, length >= 0 else {
                    throw TVError.unsupported("Invalid media byte range")
                }
                let requested = Int64(length)
                let end = toEnd ? total : requestedOffset + min(requested, total - requestedOffset)
                var at = offset
                while at < end {
                    try Task.checkCancellation()
                    let count = Int(min(Int64(Self.maxResponseBytes), end - at))
                    let bytes = try await source.read(at: at, count: count)
                    try Task.checkCancellation()
                    guard !bytes.isEmpty else {
                        throw TVError.unsupported("The media source returned no bytes before the requested end")
                    }
                    guard bytes.count <= count else {
                        throw TVError.unsupported("The media source returned too many bytes")
                    }

                    var piece = 0
                    while piece < bytes.count {
                        try Task.checkCancellation()
                        let next = min(bytes.count, piece + Self.maxResponseBytes)
                        guard perform(id, { $0.dataRequest?.respond(with: bytes.subdata(in: piece..<next)) }) else { return }
                        piece = next
                    }
                    // A short non-empty read is not EOF. Ask the source for the remaining range.
                    at += Int64(bytes.count)
                }
                finish(id, error: nil)
            } catch {
                finish(id, error: error)
            }
        }

        /// Reserve a request operation under the lock, then call AVFoundation outside it. Closing waits for any
        /// reserved callback to return before finishing, so finishLoading cannot race a response.
        private func perform(_ id: ObjectIdentifier, _ action: (AVAssetResourceLoadingRequest) -> Void) -> Bool {
            guard let entry = lock.withLock({ () -> Pending? in
                guard !closed, let entry = pending[id], !entry.closing else { return nil }
                entry.operations += 1
                return entry
            }) else { return false }

            let performed = !entry.request.isCancelled
            if performed { action(entry.request) }
            let terminal: (Pending, Error?)? = lock.withLock {
                guard pending[id] === entry else { return nil }
                entry.operations -= 1
                guard entry.operations == 0, entry.closing || entry.finishRequested else { return nil }
                pending.removeValue(forKey: id)
                let error: Error? = entry.closing ? CancellationError() : entry.finishError
                return (entry, error)
            }
            finish(terminal)
            return performed
        }

        private func finish(_ id: ObjectIdentifier, error: Error?) {
            let terminal: (Pending, Error?)? = lock.withLock {
                guard let entry = pending[id] else { return nil }
                if entry.operations > 0 {
                    entry.finishRequested = true
                    entry.finishError = error
                    return nil
                }
                pending.removeValue(forKey: id)
                let terminalError: Error? = entry.closing ? CancellationError() : error
                return (entry, terminalError)
            }
            finish(terminal)
        }

        private func finish(_ terminal: (Pending, Error?)?) {
            guard let (entry, error) = terminal, !entry.request.isCancelled else { return }
            if let error { entry.request.finishLoading(with: error) } else { entry.request.finishLoading() }
        }

        func resourceLoader(_ loader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
            lock.withLock { pending.removeValue(forKey: ObjectIdentifier(request)) }?.task?.cancel()
        }

        func close() {
            let result: (tasks: [Task<Void, Never>], stopped: [Pending])? = lock.withLock {
                guard !closed else { return nil }
                closed = true
                var tasks: [Task<Void, Never>] = []
                var stopped: [Pending] = []
                for id in Array(pending.keys) {
                    guard let entry = pending[id] else { continue }
                    entry.closing = true
                    if let task = entry.task { tasks.append(task) }
                    if entry.operations == 0 {
                        pending.removeValue(forKey: id)
                        stopped.append(entry)
                    }
                }
                return (tasks, stopped)
            }
            guard let result else { return }
            result.tasks.forEach { $0.cancel() }
            result.stopped.forEach { finish(($0, CancellationError())) }
            let source = self.source
            Task { await source.close() }
        }
    }
}
