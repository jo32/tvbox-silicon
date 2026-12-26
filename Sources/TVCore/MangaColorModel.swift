import CoreGraphics
import Foundation
import OnnxRuntimeC
import os
#if canImport(UIKit)
import UIKit
#endif

/// AI Coloring on the device: a small network (32 MB, downloaded the first time by `AIUpscaleModels`) that guesses a page's
/// colours at a reduced size. Only the colours are taken from it, as from a service's answer (`MangaColoring.apply`), so
/// lines and letters stay the page's own. iPhone, iPad and Mac: ONNX Runtime, which runs it, has no Apple TV build.
public actor MangaColorModel {
    public static let shared = MangaColorModel()
    public nonisolated static let modelID = "manga-colorizer-int8"
    #if os(tvOS)
    public nonisolated static let available = false
    #else
    public nonisolated static let available = true
    #endif

    private var model: OpaquePointer?
    private var idle: Task<Void, Never>?

    /// The page's longer side as the network sees it: more tells small panels apart better, and takes more memory (measured
    /// with everything around it: 0.72 GB at 576, 0.41 GB at 384), so by what the app may still use.
    public nonisolated static func longSide(free: Int = MangaColorModel.free) -> Int { free > 1600 << 20 ? 576 : free > 800 << 20 ? 384 : 288 }
    public nonisolated static var free: Int {
        #if os(iOS)
        // Zero where it isn't known, as in the simulator.
        let left = os_proc_available_memory()
        return left > 0 ? left : 1200 << 20
        #else
        return Int(ProcessInfo.processInfo.physicalMemory / 4)
        #endif
    }

    /// `page` in colour, one page at a time. Nil for a strip too long to be seen whole.
    public func color(_ page: CGImage, model file: URL, longSide: Int = MangaColorModel.longSide()) throws -> CGImage {
        guard let shape = Self.shape(width: page.width, height: page.height, longSide: longSide) else {
            throw AgentFailure(.unsupported, L10n.text("This page is too long to color."))
        }
        try Task.checkCancellation()
        let started = Date()
        let model = try open(file)
        guard var input = Self.input(page, shape) else { throw AgentFailure(.unsupported, L10n.text("This page could not be shown.")) }
        var output = [Float](repeating: 0, count: 3 * shape.height * shape.width), message = [CChar](repeating: 0, count: 512)
        let failed = YXImageModelRun(model, "sketch_and_hints", &input, 5, "rgb", &output, 3, Int64(shape.height), Int64(shape.width), &message, message.count)
        rest()
        guard failed == 0, let colored = Self.picture(output, shape), let result = MangaColoring.apply(colored, to: page) else {
            throw Self.failure(message)
        }
        Diagnostics.shared.record(.info, "manga", "colored page \(page.width)x\(page.height) on device at \(shape.width)x\(shape.height) \(AgentHTTP.elapsed(started))")
        return result
    }

    /// Lets the network go (32 MB and its working memory): the reader closed, or memory is short.
    public func close() {
        idle?.cancel(); idle = nil
        YXImageModelClose(model); model = nil
    }

    private func open(_ file: URL) throws -> OpaquePointer {
        if let model { return model }
        var message = [CChar](repeating: 0, count: 512)
        guard let opened = YXImageModelOpen(file.path, Int32(min(4, max(1, ProcessInfo.processInfo.activeProcessorCount - 2))), &message, message.count) else {
            throw Self.failure(message)
        }
        model = opened
        return opened
    }

    /// Between pages it stays open for a while: opening takes longer than turning a page.
    private func rest() {
        idle?.cancel()
        idle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled { await self?.close() }
        }
    }

    private static func failure(_ message: [CChar]) -> AgentFailure {
        let text = String(decoding: message.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        Diagnostics.shared.record(.warning, "manga", "page coloring on device failed: \(text)")
        return AgentFailure(.unavailable, L10n.text("This page couldn't be colored on this device."))
    }

    // MARK: The network's picture

    struct Shape: Equatable { var width: Int, height: Int, contentWidth: Int, contentHeight: Int }

    /// The page scaled to `longSide`, then widened and lengthened with white to multiples of 32, which the network needs.
    static func shape(width: Int, height: Int, longSide: Int) -> Shape? {
        guard width > 0, height > 0, Double(max(width, height)) / Double(min(width, height)) < 2.5 else { return nil }
        let scale = Double(longSide) / Double(max(width, height))
        let w = max(1, Int((Double(width) * scale).rounded())), h = max(1, Int((Double(height) * scale).rounded()))
        return Shape(width: (w + 31) / 32 * 32, height: (h + 31) / 32 * 32, contentWidth: w, contentHeight: h)
    }

    /// Grey 0–1 with white around it, then four empty channels where a person could have hinted at colours.
    static func input(_ page: CGImage, _ shape: Shape) -> [Float]? {
        let count = shape.width * shape.height
        guard let context = CGContext(data: nil, width: shape.width, height: shape.height, bitsPerComponent: 8, bytesPerRow: shape.width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: shape.width, height: shape.height))
        context.interpolationQuality = .high
        context.draw(page, in: CGRect(x: 0, y: shape.height - shape.contentHeight, width: shape.contentWidth, height: shape.contentHeight))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var input = [Float](repeating: 0, count: count * 5)
        for at in 0..<count { input[at] = Float(data[at]) / 255 }
        return input
    }

    /// The answer, -1–1 a channel, without the white around it.
    static func picture(_ output: [Float], _ shape: Shape) -> CGImage? {
        let plane = shape.width * shape.height
        guard output.count == plane * 3 else { return nil }
        var bytes = [UInt8](repeating: 255, count: shape.contentWidth * shape.contentHeight * 4)
        for y in 0..<shape.contentHeight {
            for x in 0..<shape.contentWidth {
                for channel in 0..<3 {
                    let value = output[channel * plane + y * shape.width + x]
                    guard value.isFinite else { return nil }
                    bytes[(y * shape.contentWidth + x) * 4 + channel] = UInt8(min(255, max(0, (value * 0.5 + 0.5) * 255)).rounded())
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: shape.contentWidth, height: shape.contentHeight, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: shape.contentWidth * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
