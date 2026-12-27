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

    nonisolated static var folder: URL {
        URL.keptFiles.appending(path: "AIUpscale", directoryHint: .isDirectory)
    }

    /// Where a downloaded model is: an `.a4k` file or a compiled `.mlmodelc` folder; nil until downloaded.
    public nonisolated static func installed(_ id: String) -> URL? {
        for name in [id + ".a4k", id + ".mlmodelc", id + ".onnx"] {
            let url = folder.appending(path: name)
            if FileManager.default.fileExists(atPath: url.path) { return url }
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
        } catch {
            // In words for the reader's banner and Settings; the log has the type.
            states[id] = .failed(error.localizedDescription)
            Diagnostics.shared.record(.warning, "upscale", "\(id) not downloaded: \(Diagnostics.describe(error))")
            throw error
        }
    }

    /// Every model Settings › AI Models lists, downloaded or not: the picture models and AI Coloring (already
    /// downloaded on first use, never bundled) and the music reconstruction network (about 107 MB, so it is only
    /// fetched when asked for there or by switching AI Enhance on).
    public nonisolated static let known: [(id: String, title: String)] = [
        ("anime4k-upscale-denoise-L", "Anime4K (comic pages)"),
        ("anime4k-restore-M", "Anime4K Restore (video)"),
        ("anime4k-upscale-M", "Anime4K (video)"),
        ("anime4k-upscale-S", "Anime4K (video, light)"),
        ("waifu2x-art-noise1", "Waifu2x"),
        (MangaColorModel.modelID, "AI Coloring"),
        (AudioEnhanceModel.modelID, "Music AI Enhance"),
    ]

    /// Bytes one downloaded model takes; 0 when it isn't here.
    public nonisolated static func size(_ id: String) -> Int64 {
        guard let url = installed(id) else { return 0 }
        if let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize { return Int64(bytes) }
        guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files { total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return total
    }

    /// Deletes one downloaded model (Settings › AI Models); it downloads again when next needed.
    public func remove(_ id: String) {
        if let url = Self.installed(id) { try? FileManager.default.removeItem(at: url) }
        states[id] = .missing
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
        /// `path` is on the app's CDN (relative to the list); `mirrors` are the same file elsewhere (the maker's own
        /// release page), tried in order when the CDN can't be reached or answers damaged. Every source is checked
        /// against the same size and SHA-256, so a mirror can never substitute a different model.
        struct File: Decodable { let path: String; let name: String; let size: Int; let sha256: String; let mirrors: [String]? }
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
            // The CDN first (it answers where GitHub and Hugging Face are blocked), then each mirror the list
            // gives (for where the CDN is the one that can't be reached). A source that fails or answers damaged
            // falls through to the next; only when every source has failed does the download fail.
            let sources = ([file.path] + (file.mirrors ?? [])).compactMap { URL(string: $0, relativeTo: catalogURL)?.absoluteURL }
                .filter { $0.scheme == "https" }
            guard !sources.isEmpty else { throw AIUpscaleError.download(file.name) }
            var data: Data?
            var lastError: Error = AIUpscaleError.download(file.name)
            for url in sources {
                do {
                    // Never from the URL cache: the files are served as immutable, so a copy cached before a model
                    // was replaced would fail its digest for good. A large model (the music network) gets longer.
                    let (temporary, response) = try await URLSession.shared.download(
                        for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 300),
                        delegate: Progress { [done] part in progress((Double(done) + part * Double(file.size)) / Double(total)) })
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AIUpscaleError.download(file.name) }
                    let arrived = try Data(contentsOf: temporary)
                    try? manager.removeItem(at: temporary)
                    let digest = SHA256.hash(data: arrived).map { String(format: "%02x", $0) }.joined()
                    guard arrived.count == file.size, digest == file.sha256 else {
                        // What arrived instead, for a report: a proxy's page, a cut-off file, or an older model.
                        let head = arrived.prefix(16).map { String(format: "%02x", $0) }.joined()
                        let type = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? "-"
                        Diagnostics.shared.record(.warning, "upscale", "\(file.name) from \(url.host() ?? "-"): got \(arrived.count) bytes sha256 \(digest.prefix(12)) type \(type) head \(head), expected \(file.size) bytes sha256 \(file.sha256.prefix(12))")
                        throw AIUpscaleError.corrupt(file.name)
                    }
                    data = arrived
                    break
                } catch {
                    lastError = error
                    Diagnostics.shared.record(.warning, "upscale", "\(file.name) from \(url.host() ?? "-") failed: \(Diagnostics.describe(error))")
                }
            }
            guard let data else { throw lastError }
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
