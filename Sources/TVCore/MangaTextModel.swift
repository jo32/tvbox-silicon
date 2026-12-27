import CoreGraphics
import Foundation
import OnnxRuntimeC

/// One line of words on a page: a row, or a column in vertical writing. Its box is in fractions of the page, from the top left.
public struct MangaTextLine: Equatable, Sendable {
    public var box: CGRect
    public var text: String
    public var vertical: Bool
    public init(box: CGRect, text: String, vertical: Bool) { self.box = box; self.text = text; self.vertical = vertical }
}

/// The words of a comic page read on the device, for Translate Page: PaddleOCR's text finder and reader (31 MB, downloaded
/// the first time by `AIUpscaleModels`). They read Chinese and Japanese, in columns too, which Vision doesn't see at all.
public actor MangaTextModel {
    public static let shared = MangaTextModel()
    public nonisolated static let modelID = "manga-text-ppocr"
    /// Beside the reader: what finds the lines, and the characters the reader knows.
    nonisolated static let finderName = "manga-text-ppocr-finder.onnx", charactersName = "manga-text-ppocr-characters.txt"

    private var finder: OpaquePointer?, reader: OpaquePointer?
    private var characters: [String] = []
    private var idle: Task<Void, Never>?
    /// The page's longer side as the finder sees it.
    private static let side = 1280.0
    /// Less sure than this is mostly drawing taken for letters.
    private static let sure: Float = 0.78

    /// The lines on `page`, one page at a time.
    public func lines(_ page: CGImage, model file: URL) throws -> [MangaTextLine] {
        try open(file)
        defer { rest() }
        guard let finder, let reader else { return [] }
        let scale = min(1, Self.side / Double(max(page.width, page.height)))
        let width = max(1, Int((Double(page.width) * scale / 32).rounded())) * 32, height = max(1, Int((Double(page.height) * scale / 32).rounded())) * 32
        guard let seen = Self.pixels(page, width, height, turned: false) else { return [] }
        let mask = try Self.run(finder, Self.planes(seen, mean: [0.406, 0.456, 0.485], spread: [0.225, 0.224, 0.229]), height, width, ["mask"])[0]
        guard mask.shape.count == 4 else { return [] }
        let across = mask.shape[3], down = mask.shape[2]
        var lines: [MangaTextLine] = []
        for spot in Self.spots(mask.values, width: across, height: down) {
            try Task.checkCancellation()
            // The finder marks the middle of a line: its letters reach further out.
            let edge = (Double(min(spot.width, spot.height)) * 0.45).rounded()
            let box = spot.insetBy(dx: -edge, dy: -edge).intersection(CGRect(x: 0, y: 0, width: across, height: down))
            let part = CGRect(x: box.minX * Double(page.width) / Double(across), y: box.minY * Double(page.height) / Double(down),
                              width: box.width * Double(page.width) / Double(across), height: box.height * Double(page.height) / Double(down)).integral
            guard let cut = page.cropping(to: part), let read = try Self.read(cut, reader, characters), read.sure >= Self.sure, Self.isWords(read.text) else { continue }
            lines.append(MangaTextLine(box: CGRect(x: box.minX / Double(across), y: box.minY / Double(down), width: box.width / Double(across), height: box.height / Double(down)),
                                       text: read.text, vertical: read.turned))
        }
        return lines
    }

    public func close() {
        idle?.cancel(); idle = nil
        YXImageModelClose(finder); YXImageModelClose(reader)
        finder = nil; reader = nil; characters = []
    }

    private func open(_ file: URL) throws {
        guard finder == nil || reader == nil else { return }
        close()
        let folder = file.deletingLastPathComponent()
        let known = try String(contentsOf: folder.appending(path: Self.charactersName), encoding: .utf8)
        characters = known.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        finder = try Self.opened(folder.appending(path: Self.finderName))
        reader = try Self.opened(file)
    }

    private func rest() {
        idle?.cancel()
        idle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled { await self?.close() }
        }
    }

    // MARK: The networks

    private struct Answer { let values: [Float], shape: [Int] }

    private static func opened(_ file: URL) throws -> OpaquePointer {
        var message = [CChar](repeating: 0, count: 512)
        guard let opened = YXImageModelOpen(file.path, Int32(min(4, max(1, ProcessInfo.processInfo.activeProcessorCount - 2))), &message, message.count) else { throw failure(message) }
        return opened
    }

    private static func run(_ model: OpaquePointer, _ input: [Float], _ height: Int, _ width: Int, _ names: [StaticString]) throws -> [Answer] {
        var message = [CChar](repeating: 0, count: 512)
        var outputs = names.map { name in
            var output = YXOutput()
            output.name = UnsafeRawPointer(name.utf8Start).assumingMemoryBound(to: CChar.self)
            return output
        }
        defer { for output in outputs { free(output.data) } }
        guard YXImageModelRead(model, "x", input, 3, Int64(height), Int64(width), &outputs, outputs.count, &message, message.count) == 0 else { throw failure(message) }
        return outputs.map { output in
            let shape = [output.shape.0, output.shape.1, output.shape.2, output.shape.3].prefix(output.rank).map(Int.init)
            return Answer(values: Array(UnsafeBufferPointer(start: output.data, count: shape.reduce(1, *))), shape: shape)
        }
    }

    private static func failure(_ message: [CChar]) -> AgentFailure {
        let text = String(decoding: message.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        Diagnostics.shared.record(.warning, "translate", "page text model failed: \(text)")
        return AgentFailure(.unavailable, text)
    }

    /// One line: a column is turned on its side first, which is how the reader learned them. One or two letters could be
    /// either, and are read both ways.
    private static func read(_ line: CGImage, _ model: OpaquePointer, _ characters: [String]) throws -> (text: String, sure: Float, turned: Bool)? {
        let shape = Double(line.height) / Double(max(1, line.width))
        var best: (text: String, sure: Float, turned: Bool)?
        for turned in shape > 1.5 ? [true] : shape > 1.1 ? [false, true] : [false] {
            let long = Double(turned ? line.height : line.width), short = Double(turned ? line.width : line.height)
            let width = min(3200, max(16, Int((long * 48 / max(1, short)).rounded())))
            guard let pixels = pixels(line, width, 48, turned: turned) else { continue }
            let answer = try run(model, planes(pixels, mean: [0.5, 0.5, 0.5], spread: [0.5, 0.5, 0.5]), 48, width, ["ids", "confs"])
            guard answer[0].values.count == answer[1].values.count else { continue }
            let found = text(answer[0].values.map { Int($0) }, answer[1].values, characters)
            // Which way up it stands is the box's to say unless the letters say otherwise.
            if !found.text.isEmpty, found.sure > best?.sure ?? 0 { best = (found.text, found.sure, turned || shape > 1.1) }
        }
        return best
    }

    /// The reader answers once every few pixels: a letter seen again without a gap is the same letter, and 0 is a gap.
    static func text(_ ids: [Int], _ sure: [Float], _ characters: [String]) -> (text: String, sure: Float) {
        var text = "", total: Float = 0, count: Float = 0, last = 0
        for (id, sure) in zip(ids, sure) {
            if id > 0, id != last { text += id <= characters.count ? characters[id - 1] : " "; total += sure; count += 1 }
            last = id
        }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), count > 0 ? total / count : 0)
    }

    /// Not a stray stroke read as "I", "W" or "1".
    static func isWords(_ text: String) -> Bool {
        if ["一", "ー", "丨", "三"].contains(text) { return false }
        return text.unicodeScalars.contains(where: MangaTextBubbles.isEastAsian) || text.filter(\.isLetter).count > 2
    }

    // MARK: Pixels

    /// `image` at `width` x `height`, four bytes a pixel; `turned` lays a column on its side, its top to the left.
    private static func pixels(_ image: CGImage, _ width: Int, _ height: Int, turned: Bool) -> [UInt8]? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        if turned {
            context.translateBy(x: CGFloat(width), y: 0)
            context.rotate(by: .pi / 2)
            context.draw(image, in: CGRect(x: 0, y: 0, width: height, height: width))
        } else {
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return context.data.map { Array(UnsafeBufferPointer(start: $0.assumingMemoryBound(to: UInt8.self), count: width * height * 4)) }
    }

    /// Blue, then green, then red, as these networks were taught.
    private static func planes(_ pixels: [UInt8], mean: [Float], spread: [Float]) -> [Float] {
        let count = pixels.count / 4
        var values = [Float](repeating: 0, count: count * 3)
        for channel in 0..<3 {
            for at in 0..<count { values[channel * count + at] = (Float(pixels[at * 4 + 2 - channel]) / 255 - mean[channel]) / spread[channel] }
        }
        return values
    }

    /// The boxes around each marked patch of the finder's answer, patches a few pixels small left out.
    static func spots(_ mask: [Float], width: Int, height: Int) -> [CGRect] {
        guard mask.count == width * height else { return [] }
        var left = mask.map { $0 > 0 }, boxes: [CGRect] = [], stack: [Int] = []
        for start in left.indices where left[start] {
            var minX = width, maxX = 0, minY = height, maxY = 0
            left[start] = false
            stack.append(start)
            while let at = stack.popLast() {
                let x = at % width, y = at / width
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && nx < width && ny >= 0 && ny < height && left[ny * width + nx] {
                    left[ny * width + nx] = false
                    stack.append(ny * width + nx)
                }
            }
            let box = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
            if min(box.width, box.height) >= 5 { boxes.append(box) }
        }
        return boxes
    }
}

/// Puts the lines of a speech bubble together: a sentence broken over four columns can't be translated a column at a time.
public enum MangaTextBubbles {
    public struct Bubble: Equatable, Sendable {
        public var box: CGRect
        public var text: String
        public var lines: Int
    }

    static func isEastAsian(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3041...0x30FF, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF66...0xFF9F, 0x20000...0x323AF: true
        default: false
        }
    }

    /// Korean, which the model doesn't know and Vision does.
    public static func isKorean(_ lines: [String]) -> Bool {
        let count = count(lines)
        return count.korean >= 4 && count.korean > count.eastAsian
    }

    /// Whether to keep Vision's reading over the model's: a page in an alphabet, whose words Vision spaces better. A page
    /// in columns with a line of credits in English is still the model's.
    public static func visionReads(_ vision: [String], model: [String]) -> Bool {
        let count = count(vision)
        return isKorean(vision) || count.alphabet > self.count(model).eastAsian * 3
    }

    private static func count(_ lines: [String]) -> (eastAsian: Int, korean: Int, alphabet: Int) {
        var eastAsian = 0, korean = 0, alphabet = 0
        for scalar in lines.joined().unicodeScalars {
            if isEastAsian(scalar) { eastAsian += 1 } else if (0xAC00...0xD7A3).contains(scalar.value) { korean += 1 } else if scalar.properties.isAlphabetic { alphabet += 1 }
        }
        return (eastAsian, korean, alphabet)
    }

    /// `aspect`: the page's width over its height, since boxes are in fractions of each.
    public static func bubbles(_ lines: [MangaTextLine], aspect: Double) -> [Bubble] {
        // In fractions of the page's height both ways.
        let boxes = lines.map { CGRect(x: $0.box.minX * aspect, y: $0.box.minY, width: $0.box.width * aspect, height: $0.box.height) }
        var group = Array(lines.indices)
        func root(_ at: Int) -> Int { var at = at; while group[at] != at { at = group[at] }; return at }
        for a in lines.indices {
            for b in lines.indices where b > a && lines[a].vertical == lines[b].vertical && together(boxes[a], boxes[b], vertical: lines[a].vertical) { group[root(b)] = root(a) }
        }
        let bubbles = Dictionary(grouping: lines.indices, by: root).values.map { members -> Bubble in
            // Columns go from the right, rows from the top.
            let order = members.sorted { lines[$0].vertical ? boxes[$0].midX > boxes[$1].midX : boxes[$0].midY < boxes[$1].midY }
            let text = order.dropFirst().reduce(lines[order[0]].text) { text, next in
                let line = lines[next].text
                let spaced = !(text.unicodeScalars.last.map { !$0.isASCII } ?? true) && !(line.unicodeScalars.first.map { !$0.isASCII } ?? true)
                return text + (spaced ? " " : "") + line
            }
            return Bubble(box: order.dropFirst().reduce(lines[order[0]].box) { $0.union(lines[$1].box) }, text: text, lines: order.count)
        }
        // As the page is read, near enough: from the top, and from the right.
        return bubbles.sorted { abs($0.box.minY - $1.box.minY) > 0.03 ? $0.box.minY < $1.box.minY : $0.box.minX > $1.box.minX }
    }

    /// Neighbours of one bubble: letters of a size, close side by side, and starting level or overlapping for most of the shorter one.
    private static func together(_ a: CGRect, _ b: CGRect, vertical: Bool) -> Bool {
        let sizes = vertical ? (a.width, b.width) : (a.height, b.height), size = min(sizes.0, sizes.1)
        guard size > 0, max(sizes.0, sizes.1) < size * 1.7 else { return false }
        let gap = vertical ? max(a.minX, b.minX) - min(a.maxX, b.maxX) : max(a.minY, b.minY) - min(a.maxY, b.maxY)
        let shared = vertical ? min(a.maxY, b.maxY) - max(a.minY, b.minY) : min(a.maxX, b.maxX) - max(a.minX, b.minX)
        // Rows stand further apart than columns do.
        return gap < size * (vertical ? 0.45 : 0.8) && shared > (vertical ? min(a.height, b.height) : min(a.width, b.width)) * 0.5
    }
}
