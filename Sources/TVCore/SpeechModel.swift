import Foundation
import Observation

/// The speech model of Generate Subtitles on this device: downloaded once from the app's CDN (the same `models.json` as
/// the upscaling and Kokoro models, entry `sense-voice-small-int8`, kind "speech"), file by file with each file's
/// SHA-256 checked, into Application Support. A file over the CDN's upload limit comes in parts that share a name, as
/// Kokoro's does. A download cut short keeps the files that arrived whole and goes on from there.
@MainActor @Observable public final class SpeechModel {
    public static let shared = SpeechModel()
    public nonisolated static let modelID = "sense-voice-small-int8"

    public enum State: Equatable, Sendable {
        case missing
        /// 0–1.
        case downloading(Double)
        case ready
        case failed(String)
    }

    public private(set) var state: State
    /// The download's size in bytes, once the catalog has been read.
    public private(set) var downloadSize: Int64?
    /// Bytes downloaded so far, while downloading.
    public private(set) var downloadedBytes: Int64 = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The CDN's `models.json` lists the model: `nil` until read. Generate Subtitles is offered only once the model is
    /// installed or listed, so publishing the model turns the feature on without an app update.
    public private(set) var isPublished: Bool?
    @ObservationIgnored private var checkedAt: Date?
    @ObservationIgnored private var checking = false

    /// The model is here, or the catalog lists it, so Generate Subtitles can be offered.
    public var isOffered: Bool { Self.installed != nil || isPublished == true }

    private init() { state = Self.installed != nil ? .ready : .missing }

    nonisolated static var root: URL { URL.applicationSupportDirectory.appending(path: "SpeechModels", directoryHint: .isDirectory) }
    nonisolated static var folder: URL { root.appending(path: modelID, directoryHint: .isDirectory) }
    nonisolated static var partial: URL { root.appending(path: modelID + ".partial", directoryHint: .isDirectory) }

    /// The catalog: the app's CDN. A debug build can be pointed at another one (`-qaSpeechModelCatalog <url>`), to test
    /// the download against a local copy before the model is published.
    nonisolated static var catalogURL: URL {
        #if DEBUG
        if let text = UserDefaults.standard.string(forKey: "qaSpeechModelCatalog"), let url = URL(string: text) { return url }
        #endif
        return AIUpscaleModels.catalogURL
    }

    /// The model's folder once every file is there.
    public nonisolated static var installed: URL? {
        FileManager.default.fileExists(atPath: folder.appending(path: ".complete").path) ? folder : nil
    }

    public var isReady: Bool { state == .ready }

    /// Starts the download, or does nothing while one runs or the model is here.
    public func download() {
        guard task == nil, Self.installed == nil else {
            if Self.installed != nil { state = .ready }
            return
        }
        state = .downloading(0)
        downloadedBytes = 0
        task = Task {
            defer { task = nil }
            do {
                try await Self.fetch { done, total in
                    Task { @MainActor in
                        // The one model of the app (`shared`), so it is never freed while this runs.
                        let model = SpeechModel.shared
                        guard case .downloading = model.state else { return }
                        model.downloadSize = total
                        model.downloadedBytes = done
                        model.state = .downloading(total > 0 ? min(1, Double(done) / Double(total)) : 0)
                    }
                }
                state = .ready
                Diagnostics.shared.record(.info, "speechsubs", "model downloaded")
            } catch is CancellationError {
                state = .missing
            } catch {
                state = .failed(error.localizedDescription)
                Diagnostics.shared.record(.warning, "speechsubs", "model not downloaded: \(Diagnostics.describe(error))")
            }
        }
    }

    public func cancel() {
        task?.cancel()
        task = nil
        if case .downloading = state { state = .missing }
    }

    /// Deletes the model (Settings › Storage).
    public func remove() {
        cancel()
        try? FileManager.default.removeItem(at: Self.root)
        state = .missing
    }

    public nonisolated static func size() -> Int64 {
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files { total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return total
    }

    /// Reads the catalog once to learn whether it lists the model (again at most every 30 minutes while it doesn't).
    public func checkPublished() async {
        guard Self.installed == nil, isPublished != true, !checking else { return }
        if let checkedAt, Date().timeIntervalSince(checkedAt) < 30 * 60 { return }
        checking = true
        defer { checking = false }
        do {
            var request = URLRequest(url: Self.catalogURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await BoundedHTTPData.load(request, session: URLSession.shared, maximumBytes: 4_000_000)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw SpeechSubtitleError.download(Self.catalogURL.lastPathComponent) }
            isPublished = Self.lists(data)
            if isPublished == false { Diagnostics.shared.record(.info, "speechsubs", "model not in the catalog yet: Generate Subtitles hidden") }
        } catch {
            // Unknown: stays hidden, asked again later.
        }
        checkedAt = Date()
    }

    /// The catalog lists this model as a speech model.
    nonisolated static func lists(_ catalog: Data) -> Bool {
        (try? JSONDecoder().decode(Listing.self, from: catalog))?.models.contains { $0.id == modelID && $0.kind == "speech" } ?? false
    }

    /// Reads the catalog's size for the model, to show before downloading.
    public func loadSize() async {
        guard downloadSize == nil, let model = try? await Self.catalogEntry() else { return }
        downloadSize = model.files.reduce(0) { $0 + Int64($1.size) }
    }

    // MARK: Downloading

    struct Catalog: Decodable {
        struct File: Decodable { let path: String; let name: String; let size: Int; let sha256: String }
        struct Model: Decodable { let id: String; let kind: String; let files: [File] }
        let models: [Model]
    }

    /// Only what `lists(_:)` needs, so another model's entry with other fields doesn't hide this one.
    private struct Listing: Decodable {
        struct Model: Decodable { let id: String; let kind: String? }
        let models: [Model]
    }

    private nonisolated static func catalogEntry() async throws -> Catalog.Model {
        var request = URLRequest(url: catalogURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await BoundedHTTPData.load(request, session: URLSession.shared, maximumBytes: 4_000_000)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw SpeechSubtitleError.download(catalogURL.lastPathComponent) }
        guard let model = try JSONDecoder().decode(Catalog.self, from: data).models.first(where: { $0.id == modelID && $0.kind == "speech" }) else {
            throw SpeechSubtitleError.unavailable
        }
        return model
    }

    private nonisolated static func fetch(progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        let model = try await catalogEntry()
        let manager = FileManager.default
        try manager.createDirectory(at: partial, withIntermediateDirectories: true)
        let total = model.files.reduce(Int64(0)) { $0 + Int64($1.size) }
        var done: Int64 = 0
        progress(0, total)
        for file in model.files {
            let staged = (file.path as NSString).lastPathComponent
            guard AIUpscaleModels.isInside(file.name), !file.name.contains("/"), !staged.isEmpty, staged != ".complete" else {
                throw SpeechSubtitleError.corrupt(file.name)
            }
            let destination = partial.appending(path: staged)
            // Whole files from an earlier try stay.
            if let size = (try? destination.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size == file.size,
               (try? KokoroModel.sha256(of: destination)) == file.sha256 {
                done += Int64(file.size)
                progress(done, total)
                continue
            }
            try? manager.removeItem(at: destination)
            guard let url = URL(string: file.path, relativeTo: catalogURL)?.absoluteURL else { throw SpeechSubtitleError.download(file.name) }
            let base = done
            let temporary = try await FileDownload.run(url) { written in progress(base + written, total) }
            defer { try? manager.removeItem(at: temporary) }
            try Task.checkCancellation()
            let size = (try? temporary.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? -1
            let digest = try KokoroModel.sha256(of: temporary)
            guard size == file.size, digest == file.sha256 else {
                Diagnostics.shared.record(.warning, "speechsubs", "\(staged): got \(size) bytes sha256 \(digest.prefix(12)), expected \(file.size) bytes sha256 \(file.sha256.prefix(12))")
                throw SpeechSubtitleError.corrupt(file.name)
            }
            try manager.moveItem(at: temporary, to: destination)
            done += Int64(file.size)
            progress(done, total)
        }
        var names: [String] = []
        for file in model.files where !names.contains(file.name) { names.append(file.name) }
        for name in names {
            let parts = model.files.filter { $0.name == name }.map { ($0.path as NSString).lastPathComponent }
            guard parts != [name] else { continue }
            try KokoroModel.join(parts.map { partial.appending(path: $0) }, into: partial.appending(path: name))
        }
        for name in SpeechRecognition.files where !manager.fileExists(atPath: partial.appending(path: name).path) {
            throw SpeechSubtitleError.corrupt(name)
        }
        try Data().write(to: partial.appending(path: ".complete"))
        try? manager.removeItem(at: folder)
        try manager.moveItem(at: partial, to: folder)
        // Not backed up: it downloads again.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var excluded = root
        try? excluded.setResourceValues(values)
    }
}
