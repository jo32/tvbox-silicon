import CoreGraphics
import Foundation
import TVMedia

/// A bitmap subtitle track (Blu-ray PGS, DVD VobSub) of a repackaged file (#576 M3). AVPlayer can't show these, so
/// the repackager offers each as an empty WebVTT rendition to choose it by, decodes its packets as it reads them,
/// and keeps the pictures here for the player to draw over the video. Safe to use from any thread.
public final class BitmapSubtitleTrack: @unchecked Sendable {
    public struct Picture: @unchecked Sendable {
        /// Where it goes on the cue's canvas, in the canvas's pixels.
        public let rect: CGRect
        /// Its premultiplied BGRA pixels, LZFSE-compressed: subtitle pictures are mostly transparent and a few
        /// colors, so a whole film's fit in the budget (#1383). Unpacked when drawn, once per change on screen.
        let packed: Data
        let compressed: Bool

        init(rect: CGRect, pixels: Data) {
            self.rect = rect
            let small = try? (pixels as NSData).compressed(using: .lzfse) as Data
            packed = small ?? pixels
            compressed = small != nil
        }

        public init?(rect: CGRect, image: CGImage) {
            guard image.bitsPerPixel == 32, image.bytesPerRow == image.width * 4, let data = image.dataProvider?.data as Data? else { return nil }
            self.init(rect: rect, pixels: data)
        }

        public var image: CGImage? {
            let pixels = compressed ? (try? (packed as NSData).decompressed(using: .lzfse) as Data) : packed
            guard let pixels, pixels.count == Int(rect.width) * Int(rect.height) * 4 else { return nil }
            return pixels.withUnsafeBytes { raw in
                raw.bindMemory(to: UInt8.self).baseAddress.flatMap { BitmapSubtitleTrack.image($0, width: Int(rect.width), height: Int(rect.height)) }
            }
        }
    }
    public struct Cue: @unchecked Sendable {
        /// Microseconds of the item's clock. `end` is nil until the stream says; the next cue ends it.
        public let start: Int64
        public let end: Int64?
        /// The frame the pictures are placed on: the stream's (PGS's presentation size, VobSub's), else the video's.
        public let canvas: CGSize
        /// None for a cue that clears the screen.
        public let pictures: [Picture]
        var bytes: Int { pictures.reduce(64) { $0 + $1.packed.count } }
    }

    /// The rendition's NAME in the master playlist.
    public let name: String
    /// Its place among the stream's subtitle renditions, in the master playlist's order.
    public let position: Int
    /// The video's size, for a stream that names no canvas.
    public let videoSize: CGSize
    let isPGS: Bool
    /// A cue with no known end shows at most this long.
    static let longest: Int64 = 10_000_000
    /// Pictures beyond this are let go, those farthest from the one on screen first; a segment made again brings
    /// them back.
    let budget: Int
    private let lock = NSLock()
    private var cues: [Cue] = []
    private var bytes = 0
    /// The time last asked for: where the player is.
    private var playhead: Int64?

    public init(name: String, position: Int = 0, videoSize: CGSize, isPGS: Bool = false, budget: Int = 96 << 20) {
        self.name = name; self.position = position; self.videoSize = videoSize; self.isPGS = isPGS; self.budget = budget
    }

    public var count: Int { lock.withLock { cues.count } }

    /// Keeps a cue in time order. A segment made again repeats its cues: kept once.
    public func add(_ cue: Cue) {
        lock.withLock {
            let index = cues.firstIndex { $0.start >= cue.start } ?? cues.count
            if index < cues.count, cues[index].start == cue.start { return }
            cues.insert(cue, at: index)
            bytes += cue.bytes
            // AVPlayer reads the subtitle renditions far ahead of the picture, so letting the earliest go threw away
            // the lines being watched, for good (#1383, #1381, #1566): the end farther from the playhead goes.
            while bytes > budget, cues.count > 1 {
                let behind = playhead.map { Self.distance($0, from: cues[0].start) } ?? .max
                let ahead = playhead.map { Self.distance(cues[cues.count - 1].start, from: $0) } ?? .min
                bytes -= (behind >= ahead ? cues.removeFirst() : cues.removeLast()).bytes
            }
        }
    }

    /// A signed time difference used only for ordering eviction candidates, never as a cue timestamp.
    private static func distance(_ time: Int64, from start: Int64) -> Int64 {
        let (difference, overflow) = time.subtractingReportingOverflow(start)
        return overflow ? (time >= start ? .max : .min) : difference
    }

    /// The cues on screen at `time`, by start: a cue lasts to its end, else to the next cue, else `longest`.
    public func cues(at time: Int64) -> [Cue] {
        lock.withLock {
            playhead = time
            let after = cues.firstIndex { $0.start > time } ?? cues.count
            var showing: [Cue] = []
            for index in cues[..<after].indices.reversed() {
                let cue = cues[index]
                let next = index + 1 < cues.count ? cues[index + 1].start : nil
                let capped = min(cue.start, Int64.max - Self.longest) + Self.longest
                let end = cue.end ?? min(next ?? .max, capped)
                if time < end, !cue.pictures.isEmpty { showing.insert(cue, at: 0) }
                // A cue with no end of its own is over once another starts: nothing before it still shows.
                if cue.end == nil { break }
            }
            return showing
        }
    }

    /// A decoded packet, on the item's clock (`offset` is where that starts on the file's: the picture's first frame).
    func add(_ subtitle: TVMBitmapSubtitle, offset: Int64) {
        // An unrepresentable timestamp relative to the item's clock is not a usable cue.
        let (start, startOverflow) = subtitle.start.subtractingReportingOverflow(offset)
        guard !startOverflow else { return }
        let end: Int64?
        if subtitle.end >= 0 {
            let (value, overflow) = subtitle.end.subtractingReportingOverflow(offset)
            guard !overflow else { return }
            end = value
        } else { end = nil }
        var subtitle = subtitle
        let canvas = subtitle.canvasWidth > 0 && subtitle.canvasHeight > 0
            ? CGSize(width: Int(subtitle.canvasWidth), height: Int(subtitle.canvasHeight)) : videoSize
        let pictures = withUnsafeBytes(of: &subtitle.rects) { raw in
            raw.bindMemory(to: TVMBitmapRect.self).prefix(Int(subtitle.count)).compactMap { rect -> Picture? in
                guard let pixels = rect.pixels, rect.width > 0, rect.height > 0 else { return nil }
                return Picture(rect: CGRect(x: Int(rect.x), y: Int(rect.y), width: Int(rect.width), height: Int(rect.height)),
                               pixels: Data(bytes: pixels, count: Int(rect.width) * Int(rect.height) * 4))
            }
        }
        add(Cue(start: start, end: end, canvas: canvas, pictures: pictures))
    }

    static func image(_ pixels: UnsafePointer<UInt8>, width: Int, height: Int) -> CGImage? {
        let data = Data(bytes: pixels, count: width * height * 4) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Draws a bitmap subtitle track: the pictures on screen at a moment, as one image on their canvas, which the
/// overlay stretches over the video's rect. Draws only when the cues on screen change.
public final class BitmapSubtitleRenderer: StyledSubtitleSource, @unchecked Sendable {
    private let track: BitmapSubtitleTrack
    private let lock = NSLock()
    private var shown: [Int64]?

    public init(track: BitmapSubtitleTrack) { self.track = track }

    public func render(at time: Int64, size: CGSize, video: CGSize) -> StyledSubtitleFrame? {
        let cues = track.cues(at: time)
        let starts = cues.map(\.start)
        let changed = lock.withLock { () -> Bool in
            guard starts != shown else { return false }
            shown = starts
            return true
        }
        guard changed else { return nil }
        let canvas = cues.last?.canvas ?? track.videoSize
        let pictures = cues.flatMap(\.pictures)
        guard let first = pictures.first, canvas.width > 0, canvas.height > 0 else {
            return StyledSubtitleFrame(image: nil, rect: .zero, size: canvas)
        }
        let union = pictures.dropFirst().reduce(first.rect) { $0.union($1.rect) }
        if pictures.count == 1 { return StyledSubtitleFrame(image: first.image, rect: union, size: canvas, fitsCanvas: track.isPGS) }
        guard let context = CGContext(data: nil, width: Int(union.width), height: Int(union.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        for picture in pictures {
            guard let image = picture.image else { continue }
            // Core Graphics counts from the bottom.
            let rect = CGRect(x: picture.rect.minX - union.minX, y: union.maxY - picture.rect.maxY, width: picture.rect.width, height: picture.rect.height)
            context.draw(image, in: rect)
        }
        return StyledSubtitleFrame(image: context.makeImage(), rect: union, size: canvas, fitsCanvas: track.isPGS)
    }
}

extension Remux {
    /// The bitmap subtitle tracks of the file repackaged at `url`, which the player draws itself while one is chosen.
    public static func bitmapSubtitles(_ url: URL) -> [BitmapSubtitleTrack] { session(url)?.bitmapSubtitles ?? [] }
}
