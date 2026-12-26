import CoreGraphics
import CryptoKit
import Foundation
import Observation
#if canImport(SherpaOnnxC) && arch(arm64)
import SherpaOnnxC
#endif

/// AI colour for black-and-white comic pages (PianoNic/ColorUNet-Manga-61M, MIT): a single-pass network that
/// predicts colour from the page shrunk to a 768 px long side and merges it onto the page's own lightness, so
/// line art, screentones and lettering stay as drawn. It runs on the ONNX Runtime already in the app for Read
/// Aloud (`Scripts/sherpa-onnx-extras/yingxia-colorizer.h`); Apple TV has no ONNX Runtime, so Colorize Pages
/// is offered on iPhone, iPad and Apple silicon Macs only. The model (about 63 MB) isn't shipped in the app:
/// it is downloaded from its Hugging Face repository the first time the reader turns the switch on, and every
/// byte is checked against the size and SHA-256 below before it is kept (`MangaColorizeModel`).
public enum MangaColorizer {
    public static var isAvailable: Bool {
        #if canImport(SherpaOnnxC) && arch(arm64)
        true
        #else
        false
        #endif
    }

    /// The one model file: the fp16 graph without a cover reference (`onnx/colorizer-fp16.onnx` upstream).
    /// Inputs `gray` [1, 1, H, W] and `small` [1, 1, h, w], output `rgb` [1, 3, H, W], all float32 in [0, 1].
    static let fileName = "colorizer-fp16.onnx"
    static let downloadURL = URL(string: "https://huggingface.co/PianoNic/ColorUNet-Manga-61M/resolve/main/onnx/colorizer-fp16.onnx")!
    static let size = 66_146_262
    static let sha256 = "6635a423146e10d3e253fd15c118b187c159a7916fa29b8c2c49ccc1c472a552"
    /// What the reader's banner and Settings call it.
    public static let title = "ColorUNet-Manga"

    /// The page shrunk for the network: a 768 px long side (never grown), padded to a multiple of 32.
    static func smallSize(width: Int, height: Int) -> (width: Int, height: Int, paddedWidth: Int, paddedHeight: Int) {
        let scale = min(1, 768 / Double(max(width, height)))
        let smallWidth = max(1, Int((Double(width) * scale).rounded()))
        let smallHeight = max(1, Int((Double(height) * scale).rounded()))
        func padded(_ value: Int) -> Int { (value + 31) / 32 * 32 }
        return (smallWidth, smallHeight, padded(smallWidth), padded(smallHeight))
    }
}

/// Where the colorizer model comes from and where it is kept (`Application Support/MangaColorize`), in the
/// shape of `AIUpscaleModels`: a state the reader's banner and Settings can show, one download shared by
/// every page that asks, and a failed download that stays failed until someone taps Try Again.
@MainActor @Observable public final class MangaColorizeModel {
    public static let shared = MangaColorizeModel()

    public enum State: Equatable, Sendable {
        case missing
        /// 0–1.
        case downloading(Double)
        case ready
        case failed(String)
    }

    public private(set) var state: State = MangaColorizeModel.installed() != nil ? .ready : .missing
    @ObservationIgnored private var task: Task<URL, Error>?

    nonisolated static var folder: URL {
        URL.applicationSupportDirectory.appending(path: "MangaColorize", directoryHint: .isDirectory)
    }

    /// The downloaded model, when it is here and whole; nil until then. A file of the wrong size (a cut-off
    /// copy from an interrupted install) counts as missing and is downloaded again.
    public nonisolated static func installed() -> URL? {
        let url = folder.appending(path: MangaColorizer.fileName)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil
        return size == MangaColorizer.size ? url : nil
    }

    /// The model ready, downloading it first when it isn't here. `retry`: someone asked for it (turned the
    /// switch on, tapped Try Again); otherwise a failed download stays failed for the run, so every page
    /// doesn't download 63 MB again and fail again.
    @discardableResult public func prepare(retry: Bool = false) async throws -> URL {
        if let url = Self.installed() { state = .ready; return url }
        if let task { return try await task.value }
        if case .failed(let message) = state {
            guard retry else { throw MangaColorizeError.model(message) }
        }
        state = .downloading(0)
        let task = Task { () throws -> URL in
            try await Self.download { done in
                Task { @MainActor in if case .downloading = self.state { self.state = .downloading(done) } }
            }
        }
        self.task = task
        defer { self.task = nil }
        do {
            let url = try await task.value
            state = .ready
            return url
        } catch {
            state = .failed(error.localizedDescription)
            Diagnostics.shared.record(.warning, "manga", "colorizer model not downloaded: \(Diagnostics.describe(error))")
            throw error
        }
    }

    /// Deletes the downloaded model (Settings › Storage, with the upscalers').
    public func removeAll() {
        try? FileManager.default.removeItem(at: Self.folder)
        if task == nil { state = .missing }
    }

    public nonisolated static func storedSize() -> Int64 {
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files { total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return total
    }

    private nonisolated static func download(progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        var request = URLRequest(url: MangaColorizer.downloadURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        let (temporary, response) = try await ModelDownload.run(request, expectedBytes: Int64(MangaColorizer.size), progress: progress)
        defer { try? manager.removeItem(at: temporary) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw MangaColorizeError.download(MangaColorizer.fileName)
        }
        let size = (try? temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil
        let digest = try sha256(of: temporary)
        guard size == MangaColorizer.size, digest == MangaColorizer.sha256 else {
            // What arrived instead, for a report: a proxy's page, a cut-off file, or a newer model upstream.
            let type = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? "-"
            Diagnostics.shared.record(.warning, "manga", "\(MangaColorizer.fileName) from \(MangaColorizer.downloadURL.host() ?? "-"): got \(size ?? -1) bytes sha256 \(digest.prefix(12)) type \(type), expected \(MangaColorizer.size) bytes sha256 \(MangaColorizer.sha256.prefix(12))")
            throw MangaColorizeError.corrupt(MangaColorizer.fileName)
        }
        let target = folder.appending(path: MangaColorizer.fileName)
        try? manager.removeItem(at: target)
        try manager.moveItem(at: temporary, to: target)
        return target
    }

    /// SHA-256 of a file, read in pieces: the model is 63 MB and needn't sit in memory whole to be checked.
    nonisolated static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// One model download with byte progress (the upscalers' files are small enough not to need it; this one is
/// 63 MB, and the reader's banner shows how far it has got).
private final class ModelDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private let expectedBytes: Int64
    private let progress: @Sendable (Double) -> Void
    private var session: URLSession?

    private init(expectedBytes: Int64, progress: @escaping @Sendable (Double) -> Void) {
        self.expectedBytes = expectedBytes
        self.progress = progress
    }

    static func run(_ request: URLRequest, expectedBytes: Int64,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> (URL, URLResponse) {
        let download = ModelDownload(expectedBytes: expectedBytes, progress: progress)
        return try await withCheckedThrowingContinuation { continuation in
            download.continuation = continuation
            let session = URLSession(configuration: .default, delegate: download, delegateQueue: nil)
            download.session = session
            session.downloadTask(with: request).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedBytes
        progress(min(1, Double(totalBytesWritten) / Double(max(1, expected))))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temporary file goes away when this returns; move it somewhere the caller owns first.
        let kept = FileManager.default.temporaryDirectory.appending(path: "colorizer-" + UUID().uuidString + ".onnx")
        do {
            try FileManager.default.moveItem(at: location, to: kept)
            finish(.success((kept, downloadTask.response ?? URLResponse())))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
    }

    private func finish(_ result: Result<(URL, URLResponse), Error>) {
        guard let continuation else { return }
        self.continuation = nil
        session?.finishTasksAndInvalidate()
        session = nil
        continuation.resume(with: result)
    }
}

public enum MangaColorizeError: LocalizedError, Sendable {
    case download(String), corrupt(String), model(String), unavailable

    public var errorDescription: String? {
        switch self {
        case .download(let name): L10n.text("Couldn't download %@.", name)
        case .corrupt(let name): L10n.text("The download of %@ was damaged.", name)
        case .model(let detail): detail
        case .unavailable: L10n.text("Colorize Pages isn't available on this device.")
        }
    }
}

#if canImport(SherpaOnnxC) && arch(arm64)
/// One loaded colorizer model. Loading reads 63 MB of weights; a page runs one at a time on the caller's
/// thread, so callers keep it off the main thread (the reader's enhancement queue does).
public final class MangaColorizerEngine: @unchecked Sendable {
    private let colorizer: UnsafeMutableRawPointer
    private let lock = NSLock()

    public init(model: URL) throws {
        var error = [CChar](repeating: 0, count: 256)
        guard let colorizer = YingxiaColorizerCreate(model.path, &error, Int32(error.count)) else {
            throw MangaColorizeError.model(String(cString: error))
        }
        self.colorizer = colorizer
    }

    deinit { YingxiaColorizerDestroy(colorizer) }

    /// The page in colour, at the page's own size: the network sees it shrunk, the colour is merged back
    /// onto its full-size lightness by the graph itself.
    public func colorize(_ page: CGImage) throws -> CGImage {
        lock.lock()
        defer { lock.unlock() }
        let width = page.width, height = page.height
        guard width > 0, height > 0, let gray = Self.lightness(page, width: width, height: height) else {
            throw MangaColorizeError.unavailable
        }
        let small = MangaColorizer.smallSize(width: width, height: height)
        guard let shrunk = Self.lightness(page, width: small.width, height: small.height,
                                          paddedWidth: small.paddedWidth, paddedHeight: small.paddedHeight) else {
            throw MangaColorizeError.unavailable
        }
        var rgb = [Float](repeating: 0, count: 3 * width * height)
        var error = [CChar](repeating: 0, count: 256)
        let code = gray.withUnsafeBufferPointer { grayBuffer in
            shrunk.withUnsafeBufferPointer { smallBuffer in
                rgb.withUnsafeMutableBufferPointer { rgbBuffer in
                    YingxiaColorizerRun(colorizer, grayBuffer.baseAddress, Int32(width), Int32(height),
                                        smallBuffer.baseAddress, Int32(small.paddedWidth), Int32(small.paddedHeight),
                                        rgbBuffer.baseAddress, &error, Int32(error.count))
                }
            }
        }
        guard code == 0 else { throw MangaColorizeError.model(String(cString: error)) }
        return try Self.image(rgb: rgb, width: width, height: height)
    }

    /// The page's lightness in [0, 1], drawn at `width` x `height` into the top-left of a white
    /// `paddedWidth` x `paddedHeight` canvas (the network's padding is paper, not black bars).
    private static func lightness(_ page: CGImage, width: Int, height: Int,
                                  paddedWidth: Int? = nil, paddedHeight: Int? = nil) -> [Float]? {
        let canvasWidth = paddedWidth ?? width, canvasHeight = paddedHeight ?? height
        var pixels = [UInt8](repeating: 255, count: canvasWidth * canvasHeight)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: canvasWidth, height: canvasHeight,
                                          bitsPerComponent: 8, bytesPerRow: canvasWidth,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            context.interpolationQuality = .high
            // Top-left in the buffer: the context's origin is bottom-left, so the padding goes under the page.
            context.draw(page, in: CGRect(x: 0, y: canvasHeight - height, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        return pixels.map { Float($0) / 255 }
    }

    /// Planar [0, 1] floats back into a picture.
    private static func image(rgb: [Float], width: Int, height: Int) throws -> CGImage {
        let plane = width * height
        var pixels = [UInt8](repeating: 255, count: plane * 4)
        for index in 0..<plane {
            for channel in 0..<3 {
                pixels[index * 4 + channel] = UInt8((min(1, max(0, rgb[channel * plane + index])) * 255).rounded())
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)
        guard let provider,
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw MangaColorizeError.unavailable }
        return image
    }
}
#endif

#if !(canImport(SherpaOnnxC) && arch(arm64))
/// Apple TV and Intel Macs have no ONNX Runtime for this: the switch is never offered there
/// (`MangaColorizer.isAvailable`), and this stub only keeps the reader's code one shape on every platform.
public final class MangaColorizerEngine: @unchecked Sendable {
    public init(model: URL) throws { throw MangaColorizeError.unavailable }
    public func colorize(_ page: CGImage) throws -> CGImage { throw MangaColorizeError.unavailable }
}
#endif
