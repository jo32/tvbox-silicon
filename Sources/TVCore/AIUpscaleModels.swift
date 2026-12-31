import CoreML
import CryptoKit
import Foundation
import Observation

/// The two machine-learning upscalers for drawn pictures (comic pages, anime): Anime4K, small convolutional networks run
/// as Metal compute passes, fast enough for video; and Waifu2x, a bigger Core ML network that also removes JPEG noise,
/// run on the Neural Engine where there is one. Neither ships in the app: each model is downloaded from the app's CDN
/// the first time it's used (`AIUpscaleModels`).
public enum AIUpscaler: String, CaseIterable, Codable, Sendable {
    case anime4k, waifu2x

    public var title: String {
        switch self {
        case .anime4k: "Anime4K"
        case .waifu2x: "Waifu2x"
        }
    }

    /// The models a picture goes through, in order, for comic pages or video.
    public func models(for use: AIUpscaleUse) -> [String] {
        switch (self, use) {
        // Scans: the large network, trained with noise, sharpens lines and smooths JPEG blocks.
        case (.anime4k, .pages): ["anime4k-upscale-denoise-L"]
        // Video: restore (sharpen the blur of compression and earlier scaling), then double; mpv's "Mode A (Fast)".
        case (.anime4k, .video): ["anime4k-restore-M", "anime4k-upscale-M"]
        // Mild denoising: scans and streams are JPEG and H.264, and level 1 removes their noise without flattening.
        case (.waifu2x, _): ["waifu2x-art-noise1"]
        }
    }

    /// A cheaper chain for a device that couldn't keep up with `models(for: .video)`.
    public var lighterVideoModels: [String]? { self == .anime4k ? ["anime4k-upscale-S"] : nil }
}

public enum AIUpscaleUse: Sendable { case pages, video }

/// Where the upscalers' models come from and where they are kept. The CDN lists them in `models.json`: each model is one
/// Anime4K weights file (`.a4k`, a few KB), or the files of a Core ML package (Waifu2x, about 1 MB) that is compiled
/// on the device once downloaded. Every file is checked against the SHA-256 the list gives. AI Coloring's network
/// (`MangaColorModel`, `.onnx`) is listed too: Hugging Face, where its maker publishes it, is blocked in mainland China.
@MainActor @Observable public final class AIUpscaleModels {
    public static let shared = AIUpscaleModels()
    public nonisolated static let catalogURL = URL(string: "https://download.getmegaportal.com/yingxia/models/v1/models.json")!

    public enum State: Equatable, Sendable {
        case missing
        /// 0–1.
        case downloading(Double)
        case ready
        case failed(String)
    }

    /// By model id; missing until asked about.
    public private(set) var states: [String: State] = [:]
    @ObservationIgnored private var tasks: [String: Task<URL, Error>] = [:]
    @ObservationIgnored private var catalog: Catalog?

    private init() { Self.excludeFromBackup() }

    nonisolated static var folder: URL {
        URL.keptFiles.appending(path: "AIUpscale", directoryHint: .isDirectory)
    }

    /// The models download again when needed, so their folder stays out of iCloud backup, as the speech and
    /// voice models' folders do. Models downloaded before this was set are covered when the shared instance
    /// starts or `installed` finds one; a fresh download sets it on the folder it creates, which `removeAll`
    /// may have deleted since the check ran, so that path forces it. Once set in a run it is not set again:
    /// `installed` is asked about on the way to every page.
    private nonisolated static let backupLock = NSLock()
    nonisolated(unsafe) private static var backupExcluded = false
    private nonisolated static func excludeFromBackup(force: Bool = false) {
        backupLock.withLock {
            guard force || !backupExcluded, FileManager.default.fileExists(atPath: folder.path) else { return }
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var excluded = folder
            if (try? excluded.setResourceValues(values)) != nil { backupExcluded = true }
        }
    }

    /// Where a downloaded model is: an `.a4k` file or a compiled `.mlmodelc` folder; nil until downloaded.
    public nonisolated static func installed(_ id: String) -> URL? {
        for name in [id + ".a4k", id + ".mlmodelc", id + ".onnx"] {
            let url = folder.appending(path: name)
            if FileManager.default.fileExists(atPath: url.path) { excludeFromBackup(); return url }
        }
        return nil
    }

    public func state(_ id: String) -> State {
        if let state = states[id] { return state }
        return Self.installed(id) != nil ? .ready : .missing
    }

    /// Every model of `ids` ready: the slowest one's state otherwise (downloading shows the overall fraction).
    public func state(of ids: [String]) -> State {
        let each = ids.map(state)
        if each.allSatisfy({ $0 == .ready }) { return .ready }
        if let failed = each.first(where: { if case .failed = $0 { true } else { false } }) { return failed }
        if each.contains(where: { if case .downloading = $0 { true } else { false } }) {
            let parts = each.map { state -> Double in
                switch state { case .ready: 1; case .downloading(let done): done; default: 0 }
            }
            return .downloading(parts.reduce(0, +) / Double(max(1, parts.count)))
        }
        return .missing
    }

    /// Downloads every model of `ids` not on the device yet; returns their local files in order.
    /// `retry`: someone asked for it (chose the upscaler, tapped Try Again). Otherwise a model whose download failed
    /// stays failed for the run: every comic page asking for it downloaded it again, and failed again.
    @discardableResult public func prepare(_ ids: [String], retry: Bool = false) async throws -> [URL] {
        var urls: [URL] = []
        for id in ids { urls.append(try await prepare(id, retry: retry)) }
        return urls
    }

    @discardableResult public func prepare(_ id: String, retry: Bool = false) async throws -> URL {
        if let url = Self.installed(id) { states[id] = .ready; return url }
        if let task = tasks[id] { return try await task.value }
        if case .failed(let message) = states[id] {
            guard retry else { throw AIUpscaleError.model(message) }
            // The list again too: a retry after a changed model shouldn't check it against the old list's digest.
            catalog = nil
        }
        states[id] = .downloading(0)
        let task = Task { () throws -> URL in
            guard let model = try await self.loadCatalog().models.first(where: { $0.id == id }) else { throw AIUpscaleError.unknownModel(id) }
            return try await Self.download(model) { done in
                Task { @MainActor in if case .downloading = self.states[id] { self.states[id] = .downloading(done) } }
            }
        }
        tasks[id] = task
        defer { tasks[id] = nil }
        do {
            let url = try await task.value
            states[id] = .ready
            return url
        } catch where task.isCancelled {
            // Stopped in Settings, not failed: it can be asked for again.
            states[id] = .missing
            throw CancellationError()
        } catch {
            // In words for the reader's banner and Settings; the log has the type.
            states[id] = .failed(error.localizedDescription)
            Diagnostics.shared.record(.warning, "upscale", "\(id) not downloaded: \(Diagnostics.describe(error))")
            throw error
        }
    }

    /// Stops downloading `ids`; what they were for asks again when next used.
    public func cancel(_ ids: [String]) {
        for id in ids { tasks[id]?.cancel() }
    }

    /// Deletes the downloaded models whose names start with `family`, with the files that came beside them
    /// (Settings › AI Models).
    public func remove(family: String) {
        cancel(tasks.keys.filter { $0.hasPrefix(family) })
        for url in Self.files(family: family) { try? FileManager.default.removeItem(at: url) }
        for id in states.keys where id.hasPrefix(family) { states[id] = .missing }
    }

    /// Bytes the downloaded models whose names start with `family` take.
    public nonisolated static func size(family: String) -> Int64 { files(family: family).reduce(0) { $0 + bytes(at: $1) } }

    /// Everything in the folder that belongs to `family`: a model's other files are named after it.
    nonisolated static func files(family: String, in folder: URL = AIUpscaleModels.folder) -> [URL] {
        guard !family.isEmpty else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasPrefix(family) }
    }

    private nonisolated static func bytes(at url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isDirectoryKey]
        guard let values = try? url.resourceValues(forKeys: keys), values.isDirectory == true else {
            return Int64((try? url.resourceValues(forKeys: keys).fileSize) ?? 0)
        }
        guard let inside = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in inside { total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return total
    }

    /// What each listed model downloads, once the list has been read.
    public private(set) var downloadSizes: [String: Int64] = [:]

    /// What downloading the ones of `ids` that aren't here takes; nil until the list has been read.
    public func downloadSize(of ids: [String]) -> Int64? {
        let missing = ids.filter { Self.installed($0) == nil }
        let known = missing.compactMap { downloadSizes[$0] }
        return known.count == missing.count && !missing.isEmpty ? known.reduce(0, +) : nil
    }

    /// Reads the list for the sizes, to show before downloading.
    public func loadSizes() async {
        guard downloadSizes.isEmpty, let models = try? await loadCatalog().models else { return }
        downloadSizes = Dictionary(models.map { ($0.id, $0.files.reduce(Int64(0)) { $0 + Int64($1.size) }) }, uniquingKeysWith: { first, _ in first })
    }

    /// Deletes every downloaded model (Settings › Storage).
    public func removeAll() {
        try? FileManager.default.removeItem(at: Self.folder)
        states = [:]
    }

    public nonisolated static func size() -> Int64 {
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files { total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return total
    }

    // MARK: Catalog

    struct Catalog: Decodable {
        struct File: Decodable { let path: String; let name: String; let size: Int; let sha256: String }
        struct Model: Decodable { let id: String; let kind: String; let files: [File] }
        let version: Int
        let models: [Model]
    }

    private func loadCatalog() async throws -> Catalog {
        if let catalog { return catalog }
        var request = URLRequest(url: Self.catalogURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AIUpscaleError.download(Self.catalogURL.lastPathComponent) }
        let decoded = try JSONDecoder().decode(Catalog.self, from: data)
        catalog = decoded
        return decoded
    }

    #if DEBUG
    private nonisolated(unsafe) static var qaFailed = false
    #endif

    /// A file name from the list stays inside the folder it is laid out in: relative, with no ".." or "." parts.
    /// Checked on the name, not on paths: standardizing drops `/private` from an iPhone's `/private/var/...` temporary
    /// folder only where the path already exists, so the folder and a file not yet written in it never shared a prefix
    /// and every download read as damaged.
    nonisolated static func isInside(_ name: String) -> Bool {
        guard !name.isEmpty, !name.hasPrefix("/"), !name.contains("\\") else { return false }
        return name.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != ".." && $0 != "." }
    }

    private nonisolated static func download(_ model: Catalog.Model, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        excludeFromBackup(force: true)
        let staging = manager.temporaryDirectory.appending(path: "aiupscale-" + UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        let total = max(1, model.files.reduce(0) { $0 + $1.size })
        #if DEBUG
        // `-qaAIModelSlow <seconds>` holds each download that long first; `-qaAIModelFailOnce 1` fails the first one, as
        // a damaged download would (the reader's banner and its Try Again).
        let hold = UserDefaults.standard.double(forKey: "qaAIModelSlow")
        if hold > 0 { progress(0.02); try await Task.sleep(for: .seconds(hold)); progress(0.4) }
        if UserDefaults.standard.bool(forKey: "qaAIModelFailOnce"), !qaFailed {
            qaFailed = true
            throw AIUpscaleError.corrupt(model.files.first?.name ?? model.id)
        }
        #endif
        var done = 0
        for file in model.files {
            guard let url = URL(string: file.path, relativeTo: catalogURL)?.absoluteURL else { throw AIUpscaleError.download(file.name) }
            // Never from the URL cache: the files are served as immutable, so a copy cached before a model was replaced
            // would fail its digest for good.
            let (temporary, response) = try await URLSession.shared.download(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                                                                         timeoutInterval: 60),
                                                                              delegate: Progress { [done] part in progress((Double(done) + part * Double(file.size)) / Double(total)) })
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AIUpscaleError.download(file.name) }
            let data = try Data(contentsOf: temporary)
            try? manager.removeItem(at: temporary)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard data.count == file.size, digest == file.sha256 else {
                // What arrived instead, for a report: a proxy's page, a cut-off file, or an older model.
                let head = data.prefix(16).map { String(format: "%02x", $0) }.joined()
                let type = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? "-"
                Diagnostics.shared.record(.warning, "upscale", "\(file.name) from \(url.host() ?? "-"): got \(data.count) bytes sha256 \(digest.prefix(12)) type \(type) head \(head), expected \(file.size) bytes sha256 \(file.sha256.prefix(12))")
                throw AIUpscaleError.corrupt(file.name)
            }
            // `name` is the file's place in the model: "upscale-M.a4k", or "Data/com.apple.CoreML/model.mlmodel" in a package.
            let destination = staging.appending(path: file.name)
            guard isInside(file.name) else {
                Diagnostics.shared.record(.warning, "upscale", "\(model.id): refused file name \(file.name)")
                throw AIUpscaleError.corrupt(file.name)
            }
            try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: destination)
            done += file.size
            progress(Double(done) / Double(total))
        }
        switch model.kind {
        case "onnx":
            guard let file = model.files.first else { throw AIUpscaleError.corrupt(model.id) }
            // Its other files first, under their own names beside it: the network being here means they are too.
            for file in model.files.dropFirst() {
                let target = folder.appending(path: file.name)
                try? manager.removeItem(at: target)
                try manager.moveItem(at: staging.appending(path: file.name), to: target)
            }
            let target = folder.appending(path: model.id + ".onnx")
            try? manager.removeItem(at: target)
            try manager.moveItem(at: staging.appending(path: file.name), to: target)
            return target
        case "anime4k":
            guard let file = model.files.first else { throw AIUpscaleError.corrupt(model.id) }
            let target = folder.appending(path: model.id + ".a4k")
            _ = try Anime4KNetwork.Description(data: Data(contentsOf: staging.appending(path: file.name)))
            try? manager.removeItem(at: target)
            try manager.moveItem(at: staging.appending(path: file.name), to: target)
            return target
        case "coreml":
            // The package's files are laid out as they were, then compiled for this device once.
            let package = staging.appending(path: model.id + ".mlpackage", directoryHint: .isDirectory)
            try manager.createDirectory(at: package, withIntermediateDirectories: true)
            for file in model.files {
                let destination = package.appending(path: file.name)
                try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.moveItem(at: staging.appending(path: file.name), to: destination)
            }
            let compiled = try await MLModel.compileModel(at: package)
            let target = folder.appending(path: model.id + ".mlmodelc", directoryHint: .isDirectory)
            try? manager.removeItem(at: target)
            try manager.moveItem(at: compiled, to: target)
            return target
        default:
            throw AIUpscaleError.unknownModel(model.id)
        }
    }
}

/// How far one file has got: a large model would otherwise stand at 0% until it was here.
private final class Progress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    private var watch: NSKeyValueObservation?
    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        watch = task.progress.observe(\.fractionCompleted) { [report] progress, _ in report(progress.fractionCompleted) }
    }
}

public enum AIUpscaleError: LocalizedError, Sendable {
    case unknownModel(String), download(String), corrupt(String), model(String), gpu

    public var errorDescription: String? {
        switch self {
        case .unknownModel(let id): L10n.text("The upscaling model %@ isn't available.", id)
        case .download(let name): L10n.text("Couldn't download %@.", name)
        case .corrupt(let name): L10n.text("The download of %@ was damaged.", name)
        case .model(let detail): detail
        case .gpu: L10n.text("This device's graphics processor can't run the upscaler.")
        }
    }
}
