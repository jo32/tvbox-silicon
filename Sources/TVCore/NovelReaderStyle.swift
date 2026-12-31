import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// The direction mapping for taps in the paged novel reader.
public enum NovelTapTurnMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case standard
    case leftHanded = "left-handed"
    /// Both outer zones turn forward (#8684, #7644): one-handed reading never needs the far side,
    /// and going back stays on the swipe. The centre still wakes the controls.
    case bothSidesNext = "both-sides-next"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .standard: L10n.text("Standard")
        case .leftHanded: L10n.text("Left-Handed")
        case .bothSidesNext: L10n.text("Both Sides Next")
        }
    }
}

public enum NovelTapTurnDirection: Equatable, Sendable {
    case previous
    case next
}

public enum NovelTapTurnHitTest {
    /// Only the centre wakes the controls. The unused parts of each strip stay quiet.
    public static func wakesMenu(location: CGPoint, size: CGSize) -> Bool {
        guard size.width > 0, size.height > 0 else { return false }
        return (0.33...0.67).contains(location.x / size.width) && (0.33...0.67).contains(location.y / size.height)
    }

    public static func pagedDirection(location: CGPoint, size: CGSize, mode: NovelTapTurnMode) -> NovelTapTurnDirection? {
        guard size.width > 0, size.height > 0 else { return nil }
        if location.x < size.width * 0.3 {
            switch mode {
            case .standard: return .previous
            case .leftHanded, .bothSidesNext: return .next
            }
        }
        if location.x > size.width * 0.7 {
            switch mode {
            case .standard, .bothSidesNext: return .next
            case .leftHanded: return .previous
            }
        }
        return nil
    }

    public static func scrollDirection(location: CGPoint, size: CGSize) -> NovelTapTurnDirection? {
        guard size.width > 0, size.height > 0 else { return nil }
        if location.y < size.height * 0.3 { return .previous }
        if location.y > size.height * 0.7 { return .next }
        return nil
    }
}

/// A page-curl page set fixes what UIKit accepts in `setViewControllers` with the edge spine. A single-sided
/// page always takes one controller. A double-sided leaf takes one when the page is set without a turn (opening
/// the book, another chapter) and two for an animated turn: the front of the page turned to, then the back of the
/// leaf turning away; after the turn UIKit keeps the front alone. Any other count raises NSInvalidArgumentException
/// ("provided 2, required 1 for the requested spine location" without a turn, "provided 1, required 2 for the
/// requested transition" with one), which closed the reader on builds 95–97 (#7892, #8149). The reader keeps the
/// double-sided leaf with blank paper on the back (#7268), in every orientation.
public enum NovelCurlPageSet: Equatable, Sendable {
    case single
    case leafWithBack

    /// The reader's fixed choice: blank paper on the back, never the front mirrored through white.
    public static let reader = NovelCurlPageSet.leafWithBack

    /// How many controllers `setViewControllers` takes, with or without the turn played.
    public func viewControllerCount(animated: Bool) -> Int { self == .leafWithBack && animated ? 2 : 1 }
    public var isDoubleSided: Bool { self == .leafWithBack }
}

/// Simplified and Traditional Chinese in the novel reader (#1007): a chapter is shown in the script the reader picks,
/// converted once when it arrives, never while pages turn. ICU's transforms convert phrases (头发 → 頭髮, 乾杯 → 干杯),
/// about 2 ms for a 10,000-character chapter. The subtitle style keeps its choice with its other settings (#2725),
/// which is why it is `Codable` too.
public enum NovelScript: String, CaseIterable, Codable, Sendable {
    case original = "", traditional, simplified

    private var transform: StringTransform? {
        switch self {
        case .original: nil
        case .traditional: StringTransform("Hans-Hant")
        case .simplified: StringTransform("Hant-Hans")
        }
    }

    public func convert(_ text: String) -> String {
        guard let transform, text.unicodeScalars.contains(where: { 0x3400...0x9FFF ~= $0.value || $0.value >= 0x20000 }) else { return text }
        // Titles and synopses are converted again on every redraw (`ContentText.display`), and matching
        // normalizes the same names over and over, so short texts are kept. A chapter is far past the
        // limit and is converted once when it arrives, as before. `NSCache` is thread-safe and drops
        // entries under memory pressure; the limits bound what it holds either way.
        guard text.utf8.count <= 6144 else { return text.applyingTransform(transform, reverse: false) ?? text }
        let cache = self == .traditional ? Self.traditionalCache : Self.simplifiedCache
        if let known = cache.object(forKey: text as NSString) { return known as String }
        let converted = text.applyingTransform(transform, reverse: false) ?? text
        cache.setObject(converted as NSString, forKey: text as NSString, cost: text.utf8.count)
        return converted
    }

    nonisolated(unsafe) private static let traditionalCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 4000
        cache.totalCostLimit = 2 << 20
        return cache
    }()
    nonisolated(unsafe) private static let simplifiedCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 4000
        cache.totalCostLimit = 2 << 20
        return cache
    }()

    /// Many short texts in one pass (a chapter's paragraphs, a book's chapter titles): one transform call is far cheaper
    /// than thousands. A text holding the separator is converted on its own.
    public func convert(_ texts: [String]) -> [String] {
        guard transform != nil, !texts.isEmpty else { return texts }
        let separator: Character = "\u{1E}"
        guard !texts.contains(where: { $0.contains(separator) }) else { return texts.map(convert) }
        let parts = convert(texts.joined(separator: String(separator))).split(separator: separator, omittingEmptySubsequences: false)
        return parts.count == texts.count ? parts.map(String.init) : texts.map(convert)
    }

    public func convert(_ content: NovelContent) -> NovelContent {
        guard transform != nil else { return content }
        let converted = convert([content.title] + content.paragraphs)
        // An imported EPUB's pictures stay with their markers (#6931).
        return NovelContent(title: converted[0], paragraphs: Array(converted.dropFirst()), images: content.images)
    }
}

/// The picture a reader can put behind the page (#1265), kept as one downscaled JPEG: a 48-megapixel photo would
/// otherwise be decoded at full size behind every page.
public enum NovelBackgroundImage {
    public static let maxPixels = 2048

    public static var file: URL { NovelLibrary.root.appending(path: "reader-background.jpg") }

    /// The picked image's data (JPEG, HEIC, PNG…) as a JPEG no larger than `maxPixels` on its longer side, upright.
    public static func prepare(_ data: Data, maxPixels: Int = maxPixels) -> Data? {
        guard let image = decode(data, maxPixels: maxPixels) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    /// Decodes image data at most `maxPixels` on its longer side, ready to draw (decoded now, not on first draw).
    public static func decode(_ data: Data, maxPixels: Int = maxPixels) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The saved picture, decoded; nil when none is set.
    public static func load() -> CGImage? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return decode(data)
    }

    public static func save(_ jpeg: Data) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try jpeg.write(to: file, options: .atomic)
    }

    public static func remove() { try? FileManager.default.removeItem(at: file) }
}

/// Text set apart from the theme, kept readable on the page set beside it (#5016): black text on a
/// black page (or white on white, grey on grey) left the chapter and its contents invisible, with
/// the settings that caused it on the page nobody could read. A pair under 3:1 — large text's
/// floor, and these are book-sized letters — reads in whichever of black or white stands further
/// from the page; the saved choices themselves are left alone, so picking a readable page brings
/// the chosen text colour back.
public enum NovelContrast {
    public static func luminance(_ hex: UInt32) -> Double {
        func channel(_ shift: UInt32) -> Double {
            let value = Double((hex >> shift) & 0xFF) / 255
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }

    public static func ratio(_ first: UInt32, _ second: UInt32) -> Double {
        let (high, low) = (max(luminance(first), luminance(second)), min(luminance(first), luminance(second)))
        return (high + 0.05) / (low + 0.05)
    }

    /// The text colour to draw: `text` itself while it can be read on `page`, else black or white.
    public static func readableText(page: UInt32, text: UInt32) -> UInt32 {
        guard ratio(page, text) < 3 else { return text }
        return ratio(page, 0x1A1A1A) >= ratio(page, 0xF2F2F2) ? 0x1A1A1A : 0xF2F2F2
    }
}
