import Foundation

/// A cat source's packaged plugin can run past 20 MB (#5769, #5748, #5791). Keep reads, the
/// response's declared length and the streamed bytes on the same, larger ceiling.
private let pluginSizeLimit = 50_000_000

/// Awaits a shared task without holding the waiter to it: cancelling the waiter throws at once,
/// while the task itself runs on for whoever else is waiting on it. Awaiting `task.value` alone
/// ignores the waiter's cancellation, so a download nobody wanted any more kept the page that
/// asked for it spinning until it timed out (#11813).
func cancellableValue<Value: Sendable>(of task: Task<Value, Error>) async throws -> Value {
    final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Value, Error>?
        private var result: Result<Value, Error>?
        func wait(_ continuation: CheckedContinuation<Value, Error>) {
            lock.lock()
            if let result { lock.unlock(); continuation.resume(with: result); return }
            self.continuation = continuation
            lock.unlock()
        }
        func resume(with result: Result<Value, Error>) {
            lock.lock()
            guard self.result == nil else { lock.unlock(); return }
            self.result = result
            let continuation = self.continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume(with: result)
        }
    }
    let box = Box()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            box.wait(continuation)
            Task { box.resume(with: await task.result) }
        }
    } onCancel: {
        box.resume(with: .failure(CancellationError()))
    }
}

/// The check sees the newly downloaded script without publishing it to other requests.
public actor ImportScript {
    private var script: (URL, Data)?
    public init() {}
    func stage(_ data: Data, for url: URL) { script = (url, data) }

    public func probe(_ operation: @Sendable () async -> SubscriptionImportCheck.Report) async -> SubscriptionImportCheck.Report {
        await PluginDownloads.$preview.withValue(script) { await operation() }
    }

    public func accept() async {
        if let (url, data) = script { await PluginDownloads.shared.store(data, for: url) }
    }
}

/// Coalesces downloads and reuses verified disk artifacts across app launches.
actor PluginDownloads {
    @TaskLocal static var preview: (URL, Data)?
    static let shared = PluginDownloads(directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("com.tvbox.yingxia/PluginDownloads", isDirectory: true))
    typealias Update = @Sendable (PluginPreparation.Stage, Int64, Int64?) -> Void
    private struct Cached {
        let data: Data
        let expires: Date
        var used: Date
        let md5: String
    }
    private struct Metadata: Codable {
        let sha256: String
        /// The copy's MD5, so a stored bundle needn't be hashed again to name it or check it against
        /// the checksum its subscription declares. Absent in copies stored before it was kept.
        var md5: String? = nil
        let etag: String?
        let modified: String?
        var expires: Date
        /// The declared MD5 this copy came down under without matching (#3455): it isn't downloaded again for it.
        var mismatch: String? = nil
    }
    private struct Flight {
        let id = UUID()
        let task: Task<Data, Error>
        var observers: [UUID: Update]
        var latest: (PluginPreparation.Stage, Int64, Int64?) = (.checking, 0, nil)
    }
    private var cached: [URL: Cached] = [:]
    /// The declared MD5 each plugin's fresh download didn't match this launch (see `DeclaredChecksums`).
    private var mismatches: [URL: String] = [:]
    private var pending: [String: Flight] = [:]
    /// Bundles' settings files that didn't come down, and when to ask for them again (`settings(beside:)`).
    private var missingSettings: [URL: Date] = [:]
    private let lifetime: TimeInterval
    private let directory: URL?
    init(lifetime: TimeInterval = 300, directory: URL? = nil) { self.lifetime = lifetime; self.directory = directory }

    /// A script never starts with a tag, so one that does is the host's home or 404 page: some hosts answer every
    /// missing path with it. The script runtime would only say "SyntaxError: invalid syntax (<digest>.py, line 1)".
    static func refuseWebPageScript(_ data: Data) throws {
        if isWebPage(data) {
            throw TVError.unsupported(L10n.text("The plugin download returned a web page instead of a plugin. Its host may be offline."))
        }
    }

    static func isWebPage(_ data: Data) -> Bool {
        let start = String(decoding: data.prefix(64), as: UTF8.self)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))).lowercased()
        return start.hasPrefix("<!doctype") || start.hasPrefix("<html")
    }

    /// Whether the plugin runtime can open `data`: a ZIP archive, which may follow a picture, or a bare DEX file. As the
    /// runtime does, this looks for the archive's end record, so one cut short doesn't count.
    static func isArchive(_ data: Data) -> Bool {
        if data.starts(with: Data("dex\n".utf8)) { return true }
        return data.suffix(65_557).range(of: Data([0x50, 0x4B, 0x05, 0x06]), options: .backwards) != nil
    }

    /// Whether `fresh` can't be a new version of the working `old`: a host in trouble may answer 200 with a web page or
    /// an error text. Stored over the plugin, that broke every source that runs from it.
    static func spoils(_ old: Data, with fresh: Data) -> Bool {
        (isArchive(old) && !isArchive(fresh)) || (isWebPage(fresh) && !isWebPage(old))
    }

    func data(at url: URL, http: HTTPClient, progress: Update? = nil) async throws -> Data {
        try await plugin(at: url, http: http, progress: progress).data
    }

    /// The plugin and its MD5. A CatPawOpen bundle runs past 20 MB, and its hosts named the copy they
    /// run by hashing the whole bundle on every call; the MD5 is already known here, where the copy
    /// was checked against the checksum its subscription declares.
    func plugin(at url: URL, http: HTTPClient, progress: Update? = nil) async throws -> (data: Data, md5: String) {
        if let (address, data) = Self.preview, address == url { return (data, PluginChecksum.md5(data)) }
        if let data = try ImportedFiles.data(at: url) { return (data, PluginChecksum.md5(data)) }
        // `yingxia serve` (DeveloperServer): the developer's files change at any moment, so they are never reused.
        if DeveloperServer.shared.reports(url) {
            let data = try await download(url, http: http, key: nil, stored: nil, declared: nil)
            return (data, PluginChecksum.md5(data))
        }
        progress?(.checking, 0, nil)
        let declared = DeclaredChecksums.shared.md5(for: url)
        if var hit = cached[url], hit.expires > Date(), current(hit.md5, of: url, declared: declared) {
            hit.used = Date(); cached[url] = hit
            progress?(.reusing, 0, nil)
            return (hit.data, hit.md5)
        }
        let key = url.absoluteString
        let observer = UUID()
        if var flight = pending[key] {
            if let progress {
                flight.observers[observer] = progress; pending[key] = flight
                progress(flight.latest.0, flight.latest.1, flight.latest.2)
            }
            defer { pending[key]?.observers[observer] = nil }
            let data = try await cancellableValue(of: flight.task)
            return (data, PluginChecksum.md5(data))
        }
        let download = Task { try await self.fetch(url, http: http, key: key, declared: declared) }
        let flight = Flight(task: download, observers: progress.map { [observer: $0] } ?? [:])
        pending[key] = flight
        // The flight's own bookkeeping, whoever is still waiting when it lands: a waiter who
        // cancelled (#11813) must not clear the flight for the others, nor leave it pending
        // for ever with nobody left to cache what came down.
        Task {
            let result = await download.result
            await self.finishFlight(flight.id, key: key, url: url, result: result)
        }
        let data = try await cancellableValue(of: download)
        return (data, PluginChecksum.md5(data))
    }
    /// A flight landed: it stops being pending, and what came down is kept for its lifetime.
    private func finishFlight(_ id: UUID, key: String, url: URL, result: Result<Data, Error>) {
        guard pending[key]?.id == id else { return }
        pending[key] = nil
        guard case .success(let data) = result else { return }
        cached[url] = Cached(data: data, expires: Date().addingTimeInterval(lifetime), used: Date(), md5: PluginChecksum.md5(data))
        // Half of it where memory is short.
        let budget = ProcessInfo.processInfo.physicalMemory < 5_000_000_000 ? 40_000_000 : 80_000_000
        // The plugin just fetched always stays, even alone over the budget: one up to `pluginSizeLimit` would
        // otherwise be read from disk and hashed again on every request it serves. The budget holds
        // two such bundles (a subscription's plain and full CatPawOpen entries, each past 25 MB):
        // at 40 MB they evicted each other, and every call alternating between them read and hashed
        // a whole bundle from disk again.
        while cached.count > 8 || (cached.count > 1 && cached.values.reduce(0, { $0 + $1.data.count }) > budget) {
            guard let oldest = cached.filter({ $0.key != url }).min(by: { $0.value.used < $1.value.used })?.key else { break }
            cached[oldest] = nil
        }
    }
    /// The settings beside a CatPawOpen bundle (index.js -> index.config.js), which name the sites its sources read.
    /// They come down as the bundle does, with its GitHub mirrors and stored copy: Node asked their address alone, so
    /// where that was blocked the bundle arrived without them, and every source of it failed with "Cannot read
    /// properties of undefined (reading 'list')". Nil when the bundle has none or they can't be had now.
    func settings(beside bundle: URL, http: HTTPClient) async -> Data? {
        guard let url = Self.settingsURL(beside: bundle) else { return nil }
        if let again = missingSettings[url], again > Date() { return nil }
        do {
            let data = try await data(at: url, http: http)
            missingSettings[url] = nil
            return Self.isWebPage(data) || data.isEmpty ? nil : data
        } catch {
            if error is CancellationError || Task.isCancelled { return nil }
            // This is asked on every call to the bundle. A host's own answer (404: it has no settings) holds for a
            // lifetime; a host that couldn't be reached is asked again soon.
            var wait: TimeInterval = 30
            if case TVError.http = error { wait = lifetime }
            missingSettings[url] = Date().addingTimeInterval(wait)
            Diagnostics.shared.record(.warning, "jar.download", "catpaw settings host=\(url.host ?? "-") failed: \(error.localizedDescription)")
            return nil
        }
    }

    static func settingsURL(beside bundle: URL) -> URL? {
        guard ["http", "https"].contains(bundle.scheme?.lowercased() ?? "") else { return nil }
        let address = bundle.absoluteString
        guard let match = address.firstMatch(of: #/\.js(?=$|[?#])/#) else { return nil }
        return URL(string: address.replacingCharacters(in: match.range, with: ".config.js"))
    }

    /// The viewer just added the script at `url` again, and this is what came down for it: it is the plugin from now on.
    /// Without this, the next request ran the older stored copy first and only refreshed it for the time after (#1431).
    func store(_ data: Data, for url: URL) {
        guard !Task.isCancelled, ImportedFiles.file(for: url) == nil else { return }
        let meta = Metadata(sha256: PluginChecksum.sha256(data), md5: PluginChecksum.md5(data), etag: nil, modified: nil, expires: Date().addingTimeInterval(lifetime))
        save(data, metadata: meta, url: url)
        cached[url] = Cached(data: data, expires: meta.expires, used: Date(), md5: PluginChecksum.md5(data))
    }
    private func report(_ key: String, _ stage: PluginPreparation.Stage, _ received: Int64 = 0, _ expected: Int64? = nil) {
        guard var flight = pending[key] else { return }
        flight.latest = (stage, received, expected); pending[key] = flight
        for update in flight.observers.values { update(stage, received, expected) }
    }
    private func metadataURL(_ url: URL) -> URL? {
        directory?.appendingPathComponent(PluginChecksum.sha256(Data(url.absoluteString.utf8)) + ".json")
    }
    private func artifactURL(_ digest: String) -> URL? { directory?.appendingPathComponent(digest + ".bin") }
    private func read(_ url: URL) -> (Metadata, Data)? {
        guard let file = metadataURL(url), let encoded = try? Data(contentsOf: file),
              let metadata = try? JSONDecoder().decode(Metadata.self, from: encoded),
              metadata.sha256.count == 64, metadata.sha256.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let artifact = artifactURL(metadata.sha256),
              let size = try? artifact.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= pluginSizeLimit,
              let data = try? Data(contentsOf: artifact),
              PluginChecksum.sha256(data) == metadata.sha256 else { return nil }
        return (metadata, data)
    }
    private func save(_ data: Data, metadata: Metadata, url: URL) {
        guard let directory, let file = metadataURL(url), let artifact = artifactURL(metadata.sha256) else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Replace even an existing file: read() may have rejected a corrupt copy.
            try data.write(to: artifact, options: .atomic)
            try JSONEncoder().encode(metadata).write(to: file, options: .atomic)
            trimDisk(protecting: file)
        } catch {
            Diagnostics.shared.record(.warning, "jar.cache", "Could not persist plugin cache: \(error.localizedDescription)")
        }
    }
    private func trimDisk(protecting: URL) {
        guard let directory, let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { return }
        var manifests = files.filter { $0.pathExtension == "json" }.sorted {
            ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }
        manifests.removeAll { $0 == protecting }; manifests.insert(protecting, at: 0)
        var kept = Set<String>(); var total = 0; var count = 0
        for file in manifests {
            guard let bytes = try? Data(contentsOf: file), let meta = try? JSONDecoder().decode(Metadata.self, from: bytes),
                  let artifact = artifactURL(meta.sha256), let size = try? artifact.resourceValues(forKeys: [.fileSizeKey]).fileSize else { try? FileManager.default.removeItem(at: file); continue }
            let added = kept.contains(meta.sha256) ? 0 : size
            if count >= 16 || total + added > 80_000_000 { try? FileManager.default.removeItem(at: file); continue }
            kept.insert(meta.sha256); total += added; count += 1
        }
        for file in files where file.pathExtension == "bin" && !kept.contains(file.deletingPathExtension().lastPathComponent) { try? FileManager.default.removeItem(at: file) }
    }
    private var revalidating: Set<URL> = []

    /// The space the stored packages take (`PluginCache`).
    func diskBytes() -> Int64 {
        guard let directory else { return 0 }
        return PluginCache.allocatedBytes(in: directory)
    }

    /// Deletes the stored packages (`PluginCache`). No plugin runs from these files: the hosts copy what they are given.
    /// Those in memory stay for their few minutes; each comes down again once they lapse. On the actor, so no save is
    /// half written when the files go.
    func clearDisk() {
        guard let directory, let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for file in files { try? FileManager.default.removeItem(at: file) }
    }
    /// Whether a copy whose MD5 is `md5` is the plugin at `url`: no MD5 is declared for it, the copy matches, or a fresh
    /// download didn't match the declared one either (`DeclaredChecksums`).
    private func current(_ md5: String, of url: URL, declared: String?, mismatch: String? = nil) -> Bool {
        guard let declared else { return true }
        return md5 == declared || mismatches[url] == declared || mismatch == declared
    }
    private func fetch(_ url: URL, http: HTTPClient, key: String, declared: String?) async throws -> Data {
        let stored = read(url)
        if let (meta, data) = stored, !current(meta.md5 ?? PluginChecksum.md5(data), of: url, declared: declared, mismatch: meta.mismatch) {
            // The subscription names another version than the stored copy (#3455): download it before running one.
            Diagnostics.shared.record(.info, "jar.cache", "stored plugin from \(url.host ?? "local") doesn't match its declared MD5; downloading it again")
            do { return try await download(url, http: http, key: key, stored: nil, replacing: data, declared: declared) }
            catch {
                if error is CancellationError || Task.isCancelled { throw error }
                Diagnostics.shared.record(.warning, "jar.cache", "declared plugin download failed (\(error.localizedDescription)); using the stored copy")
                report(key, .reusing); return data
            }
        }
        if let (meta, data) = stored {
            // A verified copy is on disk. Revalidating first made every source wait on the plugin
            // server after five minutes, and a slow host (e.g. raw.githubusercontent.com on some
            // networks) left it on "Downloading plugin…". Use the copy; refresh it for next time.
            if meta.expires <= Date(), !revalidating.contains(url) {
                revalidating.insert(url)
                Task.detached(priority: .utility) { [self] in
                    let fresh = try? await self.download(url, http: http, key: nil, stored: stored, declared: declared)
                    await self.revalidated(url, fresh: fresh)
                }
            }
            report(key, .reusing); return data
        }
        return try await download(url, http: http, key: key, stored: nil, declared: declared)
    }
    /// The background refresh of `url` finished. The expired copy served meanwhile sits in memory for a whole lifetime:
    /// a plugin that changed replaces it now, or the refreshed copy stayed hidden for minutes after a subscription
    /// refresh (#5072). An unchanged or failed refresh keeps it, so a host that can't be reached is still asked only
    /// once a lifetime, not on every request.
    private func revalidated(_ url: URL, fresh: Data?) {
        revalidating.remove(url)
        if let fresh, let hit = cached[url], hit.data != fresh { cached[url] = nil }
    }
    /// Fetches the plugin, or confirms the stored copy with a conditional request. A nil key reports no progress.
    private func download(_ url: URL, http: HTTPClient, key: String?, stored: (Metadata, Data)?, replacing: Data? = nil, declared: String?) async throws -> Data {
        func report(_ key: String?, _ stage: PluginPreparation.Stage, _ received: Int64 = 0, _ expected: Int64? = nil) {
            if let key { self.report(key, stage, received, expected) }
        }
        let etag = stored?.0.etag, modified = stored?.0.modified, working = replacing ?? stored?.1
        report(key, .downloading)
        let (data, response) = try await http.mirrors.fetch(url, timeout: 25) { [http] address, timeout in
            var request = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
            request.setValue(HTTPClient.userAgent, forHTTPHeaderField: "User-Agent")
            if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
            if let modified { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
            let transfer = PluginTransfer(configuration: http.session.configuration) { received, total in
                if let key { Task { await self.report(key, .downloading, received, total) } }
            }
            let (data, response) = try await transfer.load(request)
            // Fail here, not after, so a mirror's error page moves on to the next mirror.
            guard (200..<300).contains(response.statusCode) || response.statusCode == 304 else { throw TVError.http(response.statusCode) }
            if response.statusCode != 304, let working, Self.spoils(working, with: data) {
                Diagnostics.shared.record(.warning, "jar.cache", "host=\(address.host ?? "-") answered with \(data.count) bytes that aren't a plugin; keeping the stored copy")
                throw TVError.unsupported(L10n.text("The plugin download isn't a plugin package. Its host may be offline."))
            }
            return (data, response)
        }
        if response.statusCode == 304, let (old, data) = stored {
            var meta = old; meta.expires = Date().addingTimeInterval(lifetime)
            save(data, metadata: meta, url: url); report(key, .reusing); return data
        }
        guard (200..<300).contains(response.statusCode) else { throw TVError.http(response.statusCode) }
        report(key, .downloading, Int64(data.count), response.expectedContentLength > 0 ? response.expectedContentLength : nil)
        report(key, .verifying)
        var meta = Metadata(sha256: PluginChecksum.sha256(data), md5: PluginChecksum.md5(data), etag: response.value(forHTTPHeaderField: "ETag"), modified: response.value(forHTTPHeaderField: "Last-Modified"), expires: Date().addingTimeInterval(lifetime))
        if let declared, let actual = meta.md5, actual != declared {
            // Run it as TVBox does: subscriptions often update a plugin but not the MD5 they declare for it.
            Diagnostics.shared.record(.warning, "jar.cache", "plugin from \(url.host ?? "local") doesn't match the MD5 its subscription declares (declared \(declared), got \(actual)); running it")
            mismatches[url] = declared; meta.mismatch = declared
        }
        save(data, metadata: meta, url: url)
        return data
    }
}

/// A session delegate receives real data events. The async download convenience
/// API does not forward byte progress through its per-task delegate on all SDKs.
private final class PluginTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let configuration: URLSessionConfiguration
    private let update: @Sendable (Int64, Int64?) -> Void
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>?
    private var response: HTTPURLResponse?
    private var bytes = Data()
    private var failure: Error?
    private var cancelled = false
    private var last = Date.distantPast
    init(configuration: URLSessionConfiguration, update: @escaping @Sendable (Int64, Int64?) -> Void) {
        self.configuration = configuration; self.update = update
    }
    func load(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                guard !cancelled else { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
                self.continuation = continuation
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                self.session = session
                let task = session.dataTask(with: request); self.task = task
                task.resume()
                lock.unlock()
            }
        } onCancel: {
            self.lock.lock(); self.cancelled = true; let task = self.task; self.lock.unlock()
            task?.cancel()
        }
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        self.response = response as? HTTPURLResponse
        let tooLarge = response.expectedContentLength > Int64(pluginSizeLimit)
        if tooLarge { failure = TVError.unsupported(L10n.text("The file is larger than %lld MB.", pluginSizeLimit / 1_000_000)) }
        lock.unlock()
        completionHandler(tooLarge ? .cancel : .allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if bytes.count + data.count > pluginSizeLimit {
            failure = TVError.unsupported(L10n.text("The file is larger than %lld MB.", pluginSizeLimit / 1_000_000))
            lock.unlock(); dataTask.cancel(); return
        }
        bytes.append(data)
        let received = Int64(bytes.count)
        let total = response?.expectedContentLength ?? -1
        let publish = Date().timeIntervalSince(last) >= 0.1 || received == total
        if publish { last = Date() }
        lock.unlock()
        if publish { update(received, total > 0 ? total : nil) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let continuation = self.continuation; self.continuation = nil
        let result: Result<(Data, HTTPURLResponse), Error>
        if let error = failure ?? error { result = .failure(error) }
        else if let response { result = .success((bytes, response)) }
        else { result = .failure(TVError.invalidConfiguration) }
        self.task = nil; self.session = nil
        lock.unlock()
        session.finishTasksAndInvalidate()
        continuation?.resume(with: result)
    }
}
