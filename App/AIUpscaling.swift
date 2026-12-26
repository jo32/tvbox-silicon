import CoreGraphics
import CoreImage
import Metal
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import TVCore

/// What Sharper Picture upscales video with: Apple's own super resolution (VideoToolbox), or Anime4K or Waifu2x, made
/// for drawn pictures (anime, cartoons). Those two run on models downloaded from the CDN the first time they're chosen
/// (`AIUpscaleModels`); until then, Apple's scaler stands in where it can.
enum VideoUpscaler: String, CaseIterable, Identifiable, Sendable {
    case apple, anime4k, waifu2x

    static let key = "videoUpscaler"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .apple: L10n.text("Apple")
        case .anime4k: AIUpscaler.anime4k.title
        case .waifu2x: AIUpscaler.waifu2x.title
        }
    }

    /// Its tag over the seek bar while it upscales (#3646), as players write them: "SR" for Apple's super resolution.
    var tag: String {
        switch self {
        case .apple: "SR"
        case .anime4k: AIUpscaler.anime4k.title
        case .waifu2x: AIUpscaler.waifu2x.title
        }
    }

    var note: String {
        switch self {
        case .apple: L10n.text("Apple's super resolution, good for any video.")
        case .anime4k: L10n.text("Made for anime and cartoons: crisp lines, fast enough for HD video. Downloads a small model the first time.")
        case .waifu2x: L10n.text("The sharpest for anime, and it removes compression noise, but heavy: it upscales videos up to 540p, and Anime4K takes bigger ones. Downloads a model (about 1 MB) the first time.")
        }
    }

    /// The model chains to try, best first; the pipeline moves down the list when the device can't keep up.
    var chains: [[String]] {
        switch self {
        case .apple: []
        case .anime4k: [AIUpscaler.anime4k.models(for: .video)] + (AIUpscaler.anime4k.lighterVideoModels.map { [$0] } ?? [])
        case .waifu2x: [AIUpscaler.waifu2x.chosenModels(for: .video)] + VideoUpscaler.anime4k.chains
        }
    }

    /// Every model the choice needs, once each.
    var modelIDs: [String] {
        var seen = Set<String>()
        return chains.flatMap { $0 }.filter { seen.insert($0).inserted }
    }

    /// The choices this device has: Apple's only where its scaler runs.
    static var choices: [VideoUpscaler] {
        (VideoEnhancement.canUpscaleWithApple ? [.apple] : []) + (VideoEnhancement.canUpscaleWithAI ? [.anime4k, .waifu2x] : [])
    }

    static func stored(_ raw: String?) -> VideoUpscaler {
        if let raw, let chosen = VideoUpscaler(rawValue: raw), choices.contains(chosen) { return chosen }
        return choices.first ?? .apple
    }

    static var current: VideoUpscaler { stored(UserDefaults.standard.string(forKey: key)) }

    @MainActor private static var requested: Set<VideoUpscaler> = []

    /// Downloads the choice's models in the background, once per run unless `again` (a Try Again button).
    @MainActor static func download(_ upscaler: VideoUpscaler, again: Bool = false) {
        guard upscaler != .apple, again || requested.insert(upscaler).inserted else { return }
        Task { try? await AIUpscaleModels.shared.prepare(upscaler.modelIDs, retry: true) }
    }
}

/// How much JPEG noise Waifu2x removes while it upscales (#4462). The CDN already carries every level's model
/// (`waifu2x-art-scale2`, `waifu2x-art-noise1` … `noise3`), each about 1 MB, downloaded the first time it's chosen.
enum Waifu2xDenoise: String, CaseIterable, Identifiable, Sendable {
    case off, low, medium, high

    static let key = "waifu2x.denoise"
    var id: String { rawValue }

    var modelID: String {
        switch self {
        case .off: "waifu2x-art-scale2"
        case .low: "waifu2x-art-noise1"
        case .medium: "waifu2x-art-noise2"
        case .high: "waifu2x-art-noise3"
        }
    }

    var title: String {
        switch self {
        case .off: L10n.text("Off")
        case .low: L10n.text("Low")
        case .medium: L10n.text("Medium")
        case .high: L10n.text("High")
        }
    }

    /// Level 1 by default, as before this choice existed: it removes JPEG and H.264 noise without flattening.
    static var current: Waifu2xDenoise {
        UserDefaults.standard.string(forKey: key).flatMap(Waifu2xDenoise.init(rawValue:)) ?? .low
    }

    @MainActor static func choose(_ denoise: Waifu2xDenoise) {
        UserDefaults.standard.set(denoise.rawValue, forKey: key)
        Task { try? await AIUpscaleModels.shared.prepare([denoise.modelID], retry: true) }
    }
}

extension AIUpscaler {
    /// `models(for:)`, with Waifu2x at the denoise level the user chose.
    func chosenModels(for use: AIUpscaleUse) -> [String] {
        self == .waifu2x ? [Waifu2xDenoise.current.modelID] : models(for: use)
    }
}

/// The Waifu2x denoise level, shown where Waifu2x is the chosen upscaler (reader menu, Settings, Apple TV row cycles it).
/// In Settings it is a row like the Upscaler row above it, led by its icon; in the reader's menu, a plain choice.
struct Waifu2xDenoisePicker: View {
    var settingsRow = false
    // A dotted key: `@StoredSetting`, so the choice shows at once on iOS 17 too.
    @StoredSetting(Waifu2xDenoise.key) private var stored = Waifu2xDenoise.low.rawValue

    var body: some View {
        let current = Waifu2xDenoise(rawValue: stored) ?? .low
        let selection = Binding(get: { current }, set: { Waifu2xDenoise.choose($0) })
        #if os(tvOS)
        plain(selection)
        #else
        if settingsRow {
            Picker(selection: selection) {
                ForEach(Waifu2xDenoise.allCases) { Text($0.title).tag($0) }
            } label: {
                FormLabel(symbol: "dial.medium", tint: .purple, title: L10n.text("Denoise"))
            }
        } else {
            plain(selection)
        }
        #endif
    }

    private func plain(_ selection: Binding<Waifu2xDenoise>) -> some View {
        Picker(L10n.text("Denoise"), selection: selection) {
            ForEach(Waifu2xDenoise.allCases) { Text($0.title).tag($0) }
        }
    }
}

/// Comic pages smaller than the screen upscaled with Anime4K or Waifu2x before they're shown (old scans read sharp).
enum MangaPageUpscaling: String, CaseIterable, Identifiable, Sendable {
    case off, anime4k, waifu2x

    static let key = "manga.upscalePages"
    var id: String { rawValue }

    var upscaler: AIUpscaler? {
        switch self {
        case .off: nil
        case .anime4k: .anime4k
        case .waifu2x: .waifu2x
        }
    }

    var title: String { upscaler?.title ?? L10n.text("Off") }

    static var current: MangaPageUpscaling {
        UserDefaults.standard.string(forKey: key).flatMap(MangaPageUpscaling.init(rawValue:)) ?? .off
    }

    /// What separates decoded pages in the reader's cache: the choice, and Waifu2x's denoise level with it.
    static var cacheTag: String {
        var base = current == .waifu2x ? "waifu2x-\(Waifu2xDenoise.current.rawValue)" : current.rawValue
        if MangaMosaicSmoothing.isOn { base += "-smooth" }
        if MangaPageColorizing.isOn { base += "-color" }
        return base
    }

    /// Any GPU at all: pictures don't need the video pipeline's OS 26.
    static let available: Bool = MTLCreateSystemDefaultDevice() != nil
}

/// Softens the hard square edges of mosaic censor blocks on comic pages. It only smooths: nothing under a
/// block is recovered, and the whole page softens a little with it, so it is off unless chosen.
enum MangaMosaicSmoothing {
    static let key = "manga.mosaicSmooth"
    static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }
}

/// The reader menu's switch for `MangaMosaicSmoothing`, under the Upscale Pages choice.
struct MangaMosaicSmoothingToggle: View {
    @StoredSetting(MangaMosaicSmoothing.key) private var smooth = false
    var body: some View {
        Toggle(isOn: $smooth) { Label(L10n.text("Smooth Mosaic Blocks"), menuIcon: "wand.and.sparkles") }
    }
}

/// Black-and-white pages coloured by ColorUNet-Manga before they're shown (`MangaColorizer`). Off unless
/// chosen: the model is a 63 MB download the first time, and colours are the model's guess, not the author's.
/// Not on Apple TV, which has no ONNX Runtime to run it on.
enum MangaPageColorizing {
    static let key = "manga.colorizePages"
    static var isOn: Bool { MangaColorizer.isAvailable && UserDefaults.standard.bool(forKey: key) }
}

/// The reader menu's switch for `MangaPageColorizing`, under the Upscale Pages choice. Turning it on starts
/// the model download; the reader's banner shows it and pages colour once it lands.
struct MangaPageColorizingToggle: View {
    @StoredSetting(MangaPageColorizing.key) private var colorize = false
    var body: some View {
        if MangaColorizer.isAvailable {
            Toggle(isOn: Binding(get: { colorize }, set: { colorize = $0; if $0 { prepare() } })) {
                Label(L10n.text("Colorize Pages"), menuIcon: "paintpalette")
            }
        }
    }

    private func prepare() {
        Task { try? await MangaColorizeModel.shared.prepare(retry: true) }
    }
}

/// The player's own Sharper Picture control: Off, or which upscaler (Apple, Anime4K, Waifu2x), the same two settings
/// as Settings › Picture. The pipeline reads them four times a second, so a choice applies to the video playing.
enum PlayerUpscaling {
    /// The upscaler in use; nil when Sharper Picture is off.
    static var current: VideoUpscaler? {
        UserDefaults.standard.bool(forKey: VideoEnhancement.upscaleKey) ? VideoUpscaler.current : nil
    }

    /// A choice of upscaler only where there is more than Apple's: elsewhere the control stays an on/off switch.
    static var offersChoice: Bool { VideoUpscaler.choices.count > 1 }

    @MainActor static func choose(_ upscaler: VideoUpscaler?) {
        if let upscaler {
            UserDefaults.standard.set(upscaler.rawValue, forKey: VideoUpscaler.key)
            // Anime4K and Waifu2x need their models: Apple's scaler stands in until they are here.
            VideoUpscaler.download(upscaler)
        }
        UserDefaults.standard.set(upscaler != nil, forKey: VideoEnhancement.upscaleKey)
    }

    #if canImport(UIKit)
    /// The UIKit players' Picture menu item: a submenu of Off and the upscalers, or the plain switch.
    @MainActor static func menuElement(_ upscale: Binding<Bool>) -> UIMenuElement {
        guard offersChoice else {
            return UIAction(title: L10n.text("Sharper Picture"), state: upscale.wrappedValue ? .on : .off) { _ in upscale.wrappedValue.toggle() }
        }
        let chosen = current
        let off = UIAction(title: L10n.text("Off"), state: chosen == nil ? .on : .off) { _ in choose(nil) }
        let choices = VideoUpscaler.choices.map { upscaler in
            UIAction(title: upscaler.title, state: chosen == upscaler ? .on : .off) { _ in choose(upscaler) }
        }
        return UIMenu(title: L10n.text("Sharper Picture"), subtitle: chosen?.title ?? L10n.text("Off"), image: MenuIcon.uiImage("wand.and.sparkles"),
                      options: .singleSelection, children: [off] + choices)
    }
    #endif
}

/// The SwiftUI players' Sharper Picture item (iPhone and iPad menu, Mac options menu): Off and the upscalers.
struct PlayerUpscalerMenu: View {
    @AppStorage(VideoEnhancement.upscaleKey) private var upscales = false
    @AppStorage(VideoUpscaler.key) private var stored = ""
    /// The choices alone, as a list on the player panel's page (`PlayerPanel`).
    var inline = false

    var body: some View {
        if PlayerUpscaling.offersChoice {
            let chosen: VideoUpscaler? = upscales ? VideoUpscaler.stored(stored) : nil
            let picker = Picker(L10n.text("Sharper Picture"), selection: Binding(get: { chosen }, set: { PlayerUpscaling.choose($0) })) {
                Text(L10n.text("Off")).tag(VideoUpscaler?.none)
                ForEach(VideoUpscaler.choices) { Text($0.title).tag(Optional($0)) }
            }
            .pickerStyle(.inline)
            if inline { picker } else { Menu {
                picker
            } label: {
                Label {
                    Text(L10n.text("Sharper Picture"))
                    Text(chosen?.title ?? L10n.text("Off"))
                } icon: { MenuIcon.image("wand.and.sparkles") }
            } }
        } else {
            Toggle(isOn: $upscales) { Label(L10n.text("Sharper Picture"), menuIcon: "wand.and.sparkles") }
        }
    }
}

/// The worker owns the lazy engine and Core Image context. Its synchronous GPU work
/// leaves the queue free to handle cancellations and promote the page on screen.
actor MangaPageEnhancer {
    private static let worker = MangaPageEnhancer()
    static let shared = MangaEnhancementQueue(currentTag: { MangaPageUpscaling.cacheTag }) { image, width, tag, stage in
        await worker.run(image, width: width, tag: tag, stage: stage)
    }

    private lazy var context = CIContext()
    private var engine: AIUpscaleEngine?
    private var colorizer: MangaColorizerEngine?

    private func run(_ image: CGImage, width: CGFloat, tag: String, stage: MangaEnhancementQueue.Stage) async -> MangaEnhancementQueue.Output? {
        guard tag == MangaPageUpscaling.cacheTag, width > 0, image.width * image.height <= 3_000_000 else { return nil }
        // Smoothing first, so an upscaler sharpens the softened blocks instead of their hard edges. It runs
        // whether or not upscaling does, and on pages already screen-sized that upscaling would skip.
        var page = stage == .original && MangaMosaicSmoothing.isOn ? smoothed(image) ?? image : image
        // Colour next, at the decoded size, so an upscaler then sharpens the coloured page. It runs whether
        // or not upscaling does, and on pages already screen-sized that upscaling would skip. A page whose
        // model is still downloading, or whose run fails, is shown as it is; the banner says why.
        var colored = false
        if MangaPageColorizing.isOn, let result = await colorize(page, tag: tag) {
            page = result
            colored = true
        }
        guard tag == MangaPageUpscaling.cacheTag else { return nil }
        let fallback: MangaEnhancementQueue.Output? = colored ? (page, .colorized) : (page === image ? nil : (page, .smoothed))
        guard let upscaler = MangaPageUpscaling.current.upscaler,
              CGFloat(page.width) < width * 0.85 else {
            return fallback
        }
        let ids = upscaler.chosenModels(for: .pages)
        do {
            // The first page after choosing an upscaler waits for its model (shown as it is meanwhile); the pages
            // waiting with it share the one download.
            var files = ids.compactMap(AIUpscaleModels.installed)
            if files.count != ids.count { files = try await AIUpscaleModels.shared.prepare(ids) }
            guard tag == MangaPageUpscaling.cacheTag else { return nil }
            if engine == nil { engine = try AIUpscaleEngine() }
            guard let engine else { return nil }
            let start = ContinuousClock.now
            var result = try engine.upscale(page, models: files)
            // A page under half the screen's width (old 600 px scans on a 1290 px phone) goes through twice.
            if CGFloat(result.width) < width * 0.75, result.width * result.height <= 6_000_000 {
                result = try engine.upscale(result, models: files)
            }
            guard Self.looksAlike(result, page) else {
                Diagnostics.shared.record(.warning, "manga", "page upscaling with \(ids.joined(separator: "+")) gave a different picture, page kept as it is")
                return fallback
            }
            let shown = Self.scaled(result, toWidth: min(width, CGFloat(result.width)))
            Diagnostics.shared.record(.debug, "manga", "upscaled page \(page.width)x\(page.height) to \(result.width)x\(result.height) with \(ids.joined(separator: "+")) in \((ContinuousClock.now - start).formatted(.units(allowed: [.milliseconds])))")
            return shown.map { ($0, .upscaled) }
        } catch {
            Diagnostics.shared.record(.warning, "manga", "page upscaling failed: \(Diagnostics.describe(error))")
            return fallback
        }
    }

    /// The page in colour, or nil to keep it as it is: the model is still downloading (the first page after
    /// turning Colorize Pages on waits for it, shown meanwhile; pages waiting with it share the download),
    /// the choice changed under it, or the run failed.
    private func colorize(_ page: CGImage, tag: String) async -> CGImage? {
        do {
            let file = try await MangaColorizeModel.shared.prepare()
            guard tag == MangaPageUpscaling.cacheTag else { return nil }
            if colorizer == nil { colorizer = try MangaColorizerEngine(model: file) }
            guard let colorizer else { return nil }
            let start = ContinuousClock.now
            let result = try colorizer.colorize(page)
            Diagnostics.shared.record(.debug, "manga", "colorized page \(page.width)x\(page.height) in \((ContinuousClock.now - start).formatted(.units(allowed: [.milliseconds])))")
            return result
        } catch {
            Diagnostics.shared.record(.warning, "manga", "page colorizing failed: \(Diagnostics.describe(error))")
            return nil
        }
    }

    /// The page with mosaic block edges softened: edge-preserving noise reduction keeps lines and lettering,
    /// and a little gaussian blur blended over it takes the square corners off flat blocks. One Core Image
    /// pass at the decoded size, on the same one-at-a-time queue as upscaling, so turning pages waits no
    /// longer than it already does for a sharper page; the result is kept in the reader's decoded cache.
    private func smoothed(_ image: CGImage) -> CGImage? {
        let input = CIImage(cgImage: image)
        guard let reduced = CIFilter(name: "CINoiseReduction", parameters: [
            kCIInputImageKey: input, "inputNoiseLevel": 0.09, "inputSharpness": 0.35])?.outputImage,
              let blurred = CIFilter(name: "CIGaussianBlur", parameters: [
            kCIInputImageKey: reduced, kCIInputRadiusKey: min(6, max(2, Double(image.width) / 220))])?.outputImage,
              let blended = CIFilter(name: "CIDissolveTransition", parameters: [
            kCIInputImageKey: reduced, kCIInputTargetImageKey: blurred, kCIInputTimeKey: 0.35])?.outputImage
        else { return nil }
        return context.createCGImage(blended.cropped(to: input.extent), from: input.extent)
    }

    /// A result whose average colour is far from the page's is a failed run (a black page from a GPU or Neural Engine
    /// that returned nothing, as Waifu2x does in the Simulator), not a sharper page.
    private static func looksAlike(_ result: CGImage, _ page: CGImage) -> Bool {
        guard let a = average(result), let b = average(page) else { return false }
        return zip(a, b).allSatisfy { abs($0 - $1) < 24 }
    }

    /// Mean red, green and blue (0–255) of the picture shrunk to 32 x 32.
    private static func average(_ image: CGImage) -> [Double]? {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        return (0..<3).map { channel in
            Double(stride(from: channel, to: pixels.count, by: 4).reduce(0) { $0 + Int(pixels[$1]) }) / Double(side * side)
        }
    }

    /// Down to the width the reader decodes for: the extra pixels of a 2x result would only cost memory.
    private static func scaled(_ image: CGImage, toWidth width: CGFloat) -> CGImage? {
        let targetWidth = Int(width.rounded()), targetHeight = Int((CGFloat(image.height) * width / CGFloat(image.width)).rounded())
        guard targetWidth > 0, targetHeight > 0 else { return nil }
        if targetWidth == image.width { return image }
        guard let context = CGContext(data: nil, width: targetWidth, height: targetHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        return context.makeImage()
    }
}

/// Where an upscaler's models are: nothing once downloaded, a progress bar while downloading, Try Again after a failure.
struct AIModelStatus: View {
    let ids: [String]
    var body: some View {
        switch AIUpscaleModels.shared.state(of: ids) {
        case .ready:
            EmptyView()
        case .missing:
            Button(L10n.text("Download Model")) { Task { try? await AIUpscaleModels.shared.prepare(ids, retry: true) } }
        case .downloading(let done):
            HStack {
                Text(L10n.text("Downloading Model…")).foregroundStyle(.secondary)
                Spacer()
                ProgressView(value: done).frame(maxWidth: 120)
            }
        case .failed(let message):
            HStack {
                Text(message).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button(L10n.text("Try Again")) { Task { try? await AIUpscaleModels.shared.prepare(ids, retry: true) } }
            }
        }
    }
}

#if !os(tvOS)
/// Over the comic reader while Upscale Pages waits for its model: how far the download has got, why it failed with Try
/// Again, and for a moment once the model is here, that the pages are being upscaled with it. Before, a model that didn't
/// download only left pages as they were, and nothing said so.
struct MangaUpscaleModelBanner: View {
    @StoredSetting(MangaPageUpscaling.key) private var stored = MangaPageUpscaling.off.rawValue
    @State private var arrived = false
    /// The failure closed with its X: hidden until the state changes (Try Again from Settings, or another failure).
    @State private var dismissed = false

    var body: some View {
        if let upscaler = (MangaPageUpscaling(rawValue: stored) ?? .off).upscaler {
            let ids = upscaler.chosenModels(for: .pages)
            let state = AIUpscaleModels.shared.state(of: ids)
            Group {
                switch state {
                case .downloading(let done):
                    banner {
                        ZStack {
                            Circle().stroke(.white.opacity(0.25), lineWidth: 2.5)
                            Circle().trim(from: 0, to: max(done, 0.03)).stroke(.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                        .frame(width: 16, height: 16)
                        .animation(.linear(duration: 0.2), value: done)
                        Text(L10n.text("Downloading the %@ model… %@", upscaler.title, done.formatted(.percent.precision(.fractionLength(0)))))
                            .monospacedDigit()
                    }
                case .failed(let message) where !dismissed:
                    banner {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(L10n.text("Couldn't download the %@ model", upscaler.title))
                            Text(message).font(.caption2).foregroundStyle(.white.opacity(0.65)).lineLimit(2)
                        }
                        Button { retry(ids) } label: {
                            Label(L10n.text("Try Again"), systemImage: "arrow.clockwise").fixedSize()
                        }
                        .controlButton(prominent: true).appControlSize(.small)
                        Button { dismissed = true } label: {
                            Image(systemName: "xmark").font(.caption.weight(.bold))
                                .frame(width: 28, height: 28)
                                .background(.white.opacity(0.14), in: Circle())
                                .contentShape(Circle().inset(by: -8))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.text("Close"))
                    }
                default:
                    if arrived {
                        banner {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            Text(L10n.text("Upscaling pages with %@", upscaler.title))
                        }
                    }
                }
            }
            .transition(.opacity.combined(with: .move(edge: .bottom)))
            .animation(.smooth(duration: 0.3), value: state)
            .animation(.smooth(duration: 0.3), value: arrived)
            .animation(.smooth(duration: 0.3), value: dismissed)
            #if DEBUG
            // `-qaAIModelRetryAfter <seconds>` taps Try Again by itself, for the retry's screenshots.
            .task(id: state) {
                let after = UserDefaults.standard.double(forKey: "qaAIModelRetryAfter")
                guard after > 0, case .failed = state else { return }
                try? await Task.sleep(for: .seconds(after))
                if !Task.isCancelled { retry(ids) }
            }
            #endif
            .onChange(of: state) { old, new in
                dismissed = false
                // A download that finishes says so for a moment; a model already here says nothing.
                guard new == .ready, old != .ready else { return }
                arrived = true
                Task { try? await Task.sleep(for: .seconds(3)); arrived = false }
            }
        }
    }

    private func retry(_ ids: [String]) {
        Task { try? await AIUpscaleModels.shared.prepare(ids, retry: true) }
    }

    private func banner<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 10) { content() }
            .font(.footnote.weight(.semibold)).foregroundStyle(.white)
            .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8).frame(minHeight: 40)
            // Dark glass: white words stay readable over a white page.
            .glassOrFill(.regular.tint(.black.opacity(0.45)), Color.black.opacity(0.75), in: Capsule())
            .environment(\.colorScheme, .dark)
            .frame(maxWidth: 440)
            .padding(.horizontal, 16)
    }
}


/// Over the comic reader while Colorize Pages waits for its model: how far the 63 MB download has got, and
/// why it failed with Try Again. Pages stay black-and-white meanwhile; once the model lands they colour
/// (the page view's task watches the model's state, as it does the upscalers').
struct MangaColorizeModelBanner: View {
    @StoredSetting(MangaPageColorizing.key) private var colorize = false
    @State private var dismissed = false

    var body: some View {
        if colorize, MangaColorizer.isAvailable {
            let state = MangaColorizeModel.shared.state
            Group {
                switch state {
                case .downloading(let done):
                    banner {
                        ProgressView(value: done).frame(maxWidth: 90)
                        Text(L10n.text("Downloading the %@ model… %@", MangaColorizer.title,
                                       done.formatted(.percent.precision(.fractionLength(0)))))
                            .monospacedDigit()
                    }
                case .failed(let message) where !dismissed:
                    banner {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(L10n.text("Couldn't download the %@ model", MangaColorizer.title))
                            Text(message).font(.caption2).foregroundStyle(.white.opacity(0.65)).lineLimit(2)
                        }
                        Button { retry() } label: {
                            Label(L10n.text("Try Again"), systemImage: "arrow.clockwise").fixedSize()
                        }
                        .controlButton(prominent: true).appControlSize(.small)
                        Button { dismissed = true } label: {
                            Image(systemName: "xmark").font(.caption.weight(.bold))
                                .frame(width: 28, height: 28)
                                .background(.white.opacity(0.14), in: Circle())
                                .contentShape(Circle().inset(by: -8))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.text("Close"))
                    }
                default:
                    EmptyView()
                }
            }
            .transition(.opacity.combined(with: .move(edge: .bottom)))
            .onChange(of: state) { _, _ in dismissed = false }
        }
    }

    private func retry() {
        Task { try? await MangaColorizeModel.shared.prepare(retry: true) }
    }

    private func banner<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 10) { content() }
            .font(.footnote.weight(.semibold)).foregroundStyle(.white)
            .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8).frame(minHeight: 40)
            .glassOrFill(.regular.tint(.black.opacity(0.45)), Color.black.opacity(0.75), in: Capsule())
            .environment(\.colorScheme, .dark)
            .frame(maxWidth: 440)
            .padding(.horizontal, 16)
    }
}

/// Settings › Picture, under Sharper Picture: which upscaler (iPhone, iPad, Mac).
struct VideoUpscalerPicker: View {
    @AppStorage(VideoUpscaler.key) private var stored = ""

    var body: some View {
        let current = VideoUpscaler.stored(stored)
        if VideoUpscaler.choices.count > 1 {
            Picker(selection: Binding(get: { current }, set: { stored = $0.rawValue; VideoUpscaler.download($0) })) {
                ForEach(VideoUpscaler.choices) { Text($0.title).tag($0) }
            } label: {
                FormLabel(symbol: "cpu", tint: .purple, title: L10n.text("Upscaler"), subtitle: current.note)
            }
            if current == .waifu2x { Waifu2xDenoisePicker(settingsRow: true) }
            if current != .apple { AIModelStatus(ids: current.modelIDs) }
        }
    }
}

#endif

/// The comic reader's choice of page upscaling, for its menu (iPhone, iPad, Mac) and Apple TV's Settings.
struct MangaPageUpscalingPicker: View {
    @StoredSetting(MangaPageUpscaling.key) private var stored = MangaPageUpscaling.off.rawValue

    var body: some View {
        let current = MangaPageUpscaling(rawValue: stored) ?? .off
        Picker(L10n.text("Upscale Pages"), selection: Binding(get: { current }, set: { stored = $0.rawValue; prepare($0) })) {
            ForEach(MangaPageUpscaling.allCases) { Text($0.title).tag($0) }
        }
        if current == .waifu2x { Waifu2xDenoisePicker() }
        MangaMosaicSmoothingToggle()
        MangaPageColorizingToggle()
    }

    private func prepare(_ choice: MangaPageUpscaling) {
        guard let upscaler = choice.upscaler else { return }
        Task { try? await AIUpscaleModels.shared.prepare(upscaler.chosenModels(for: .pages), retry: true) }
    }
}

#if os(tvOS)
/// Apple TV Settings › Picture, under Sharper Picture: which upscaler. Each press moves to the next choice, as the other
/// TV settings rows do.
struct TVUpscalerRows: View {
    @AppStorage(VideoUpscaler.key) private var video = ""

    static func busy(_ ids: [String]) -> Bool {
        if case .downloading = AIUpscaleModels.shared.state(of: ids) { return true }
        return false
    }

    var body: some View {
        if VideoUpscaler.choices.count > 1 {
            let current = VideoUpscaler.stored(video)
            TVSettingsAction(title: L10n.text("Upscaler"), value: current.title, busy: Self.busy(current.modelIDs)) {
                let choices = VideoUpscaler.choices
                let next = choices[((choices.firstIndex(of: current) ?? 0) + 1) % choices.count]
                video = next.rawValue
                VideoUpscaler.download(next)
            }
        }
    }
}

/// Sources › Comic Sources on Apple TV, whose reader has no menu: the page upscaling row.
struct TVMangaUpscalingRow: View {
    @StoredSetting(MangaPageUpscaling.key) private var pages = MangaPageUpscaling.off.rawValue

    var body: some View {
        if MangaPageUpscaling.available {
            let current = MangaPageUpscaling(rawValue: pages) ?? .off
            TVSettingsAction(title: L10n.text("Upscale Pages"), value: current.title,
                             busy: current.upscaler.map { TVUpscalerRows.busy($0.chosenModels(for: .pages)) } ?? false) {
                let all = MangaPageUpscaling.allCases
                let next = all[((all.firstIndex(of: current) ?? 0) + 1) % all.count]
                pages = next.rawValue
                if let upscaler = next.upscaler { Task { try? await AIUpscaleModels.shared.prepare(upscaler.chosenModels(for: .pages), retry: true) } }
            }
            if current == .waifu2x { TVWaifu2xDenoiseRow() }
        }
    }
}

/// The Waifu2x denoise level on Apple TV: each press moves to the next level, as the other TV settings rows do.
struct TVWaifu2xDenoiseRow: View {
    @StoredSetting(Waifu2xDenoise.key) private var stored = Waifu2xDenoise.low.rawValue

    var body: some View {
        let current = Waifu2xDenoise(rawValue: stored) ?? .low
        TVSettingsAction(title: L10n.text("Denoise"), value: current.title,
                         busy: TVUpscalerRows.busy([current.modelID])) {
            let all = Waifu2xDenoise.allCases
            Waifu2xDenoise.choose(all[((all.firstIndex(of: current) ?? 0) + 1) % all.count])
        }
    }
}
#endif
