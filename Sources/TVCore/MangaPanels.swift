import CoreGraphics
import Foundation

/// Finds the panels of a comic page, in reading order, for reading panel by panel. No model: a page is cut along its
/// gutters (rows and columns of bare paper), again inside each piece, then a piece whose gutters are slanted or crossed
/// by a figure is told apart by its frames. Run on a small copy of the page.
public enum MangaPanels {
    /// The copy's longer side.
    static let side: CGFloat = 720
    /// Smaller pieces (a page number, a stray word) join a neighbour or go.
    static let smallest = 0.018
    /// More pieces than this is noise, not a page anyone drew.
    static let most = 16

    /// The panels in fractions of the page (origin at the top left), in reading order. Empty when the page reads best
    /// whole: one picture, or nothing that looks like panels.
    public static func find(_ image: CGImage, rightToLeft: Bool) -> [CGRect] {
        let scale = min(1, side / CGFloat(max(image.width, image.height)))
        let width = max(1, Int(CGFloat(image.width) * scale)), height = max(1, Int(CGFloat(image.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return [] }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let small = context.makeImage(), let gray = MangaMargins.Gray(small) else { return [] }
        return find(gray, rightToLeft: rightToLeft)
    }

    public static func find(_ gray: MangaMargins.Gray, rightToLeft: Bool) -> [CGRect] {
        guard gray.width >= 60, gray.height >= 60 else { return [] }
        let page = Page(gray)
        let whole = Box(x0: 0, y0: 0, x1: gray.width, y1: gray.height)
        guard let content = page.trimmed(whole) else { return [] }
        var boxes = page.cut(content, rightToLeft: rightToLeft, depth: 0)
        boxes = tidy(boxes, area: whole.area)
        guard boxes.count >= 2, boxes.count <= most else { return [] }
        let grow = max(2, gray.width / 160)
        return boxes.map { box in
            let x0 = max(0, box.x0 - grow), y0 = max(0, box.y0 - grow)
            let x1 = min(gray.width, box.x1 + grow), y1 = min(gray.height, box.y1 + grow)
            return CGRect(x: Double(x0) / Double(gray.width), y: Double(y0) / Double(gray.height),
                          width: Double(x1 - x0) / Double(gray.width), height: Double(y1 - y0) / Double(gray.height))
        }
    }

    struct Box: Equatable {
        var x0: Int, y0: Int, x1: Int, y1: Int
        var width: Int { max(0, x1 - x0) }
        var height: Int { max(0, y1 - y0) }
        var area: Int { width * height }
        func union(_ other: Box) -> Box { Box(x0: min(x0, other.x0), y0: min(y0, other.y0), x1: max(x1, other.x1), y1: max(y1, other.y1)) }
        func overlap(_ other: Box) -> Int {
            max(0, min(x1, other.x1) - max(x0, other.x0)) * max(0, min(y1, other.y1) - max(y0, other.y0))
        }
        /// The bare distance between two boxes.
        func distance(_ other: Box) -> Int {
            max(max(x0, other.x0) - min(x1, other.x1), max(y0, other.y0) - min(y1, other.y1), 0)
        }
    }

    /// Small pieces join the nearest panel when they touch it, else they go; a piece inside another goes.
    static func tidy(_ boxes: [Box], area: Int) -> [Box] {
        let least = Int(Double(area) * smallest)
        var kept = boxes.filter { $0.area >= least }
        for small in boxes where small.area < least && small.area > least / 8 {
            guard let near = kept.indices.min(by: { kept[$0].distance(small) < kept[$1].distance(small) }),
                  kept[near].distance(small) <= 6 else { continue }
            let joined = kept[near].union(small)
            // Joining must not swallow another panel.
            if !kept.indices.contains(where: { $0 != near && kept[$0].overlap(joined) > kept[$0].area / 5 }) { kept[near] = joined }
        }
        return kept.enumerated().filter { index, box in
            !kept.enumerated().contains { other, bigger in
                other != index && bigger.area > box.area && bigger.overlap(box) > box.area * 85 / 100
            }
        }.map(\.element)
    }

    /// The page as ink on paper, with running sums so a strip's ink is one subtraction away.
    struct Page {
        let width: Int, height: Int
        private let ink: [Bool]
        private let sums: [Int32]

        init(_ gray: MangaMargins.Gray) {
            width = gray.width; height = gray.height
            // Black gutters: a page whose edge is mostly black has its paper dark.
            var dark = 0, edge = 0
            for x in stride(from: 0, to: gray.width, by: 2) {
                for y in [0, 1, gray.height - 2, gray.height - 1] { edge += 1; if gray[x, y] < 48 { dark += 1 } }
            }
            for y in stride(from: 0, to: gray.height, by: 2) {
                for x in [0, 1, gray.width - 2, gray.width - 1] { edge += 1; if gray[x, y] < 48 { dark += 1 } }
            }
            let black = dark * 10 > edge * 7
            let ink = black ? gray.pixels.map { $0 > 44 } : gray.pixels.map { $0 < 222 }
            var sums = [Int32](repeating: 0, count: (gray.width + 1) * (gray.height + 1))
            let step = gray.width + 1
            for y in 0..<gray.height {
                var row: Int32 = 0
                for x in 0..<gray.width {
                    if ink[y * gray.width + x] { row += 1 }
                    sums[(y + 1) * step + x + 1] = sums[y * step + x + 1] + row
                }
            }
            self.ink = ink
            self.sums = sums
        }

        func count(_ box: Box) -> Int {
            let step = width + 1
            return Int(sums[box.y1 * step + box.x1] - sums[box.y0 * step + box.x1] - sums[box.y1 * step + box.x0] + sums[box.y0 * step + box.x0])
        }

        /// Ink in one line of `box`: a row, or a column.
        private func line(_ box: Box, _ at: Int, rows: Bool) -> Int {
            rows ? count(Box(x0: box.x0, y0: at, x1: box.x1, y1: at + 1)) : count(Box(x0: at, y0: box.y0, x1: at + 1, y1: box.y1))
        }

        /// `box` without the bare paper around its picture; nil when there is none.
        func trimmed(_ box: Box) -> Box? {
            var box = box
            let across = max(1, box.width / 250), down = max(1, box.height / 250)
            while box.y0 < box.y1, line(box, box.y0, rows: true) <= across { box.y0 += 1 }
            while box.y1 > box.y0, line(box, box.y1 - 1, rows: true) <= across { box.y1 -= 1 }
            while box.x0 < box.x1, line(box, box.x0, rows: false) <= down { box.x0 += 1 }
            while box.x1 > box.x0, line(box, box.x1 - 1, rows: false) <= down { box.x1 -= 1 }
            return box.width > 4 && box.height > 4 ? box : nil
        }

        /// Cuts `box` along its gutters: rows first, as pages are read, then columns from the side reading starts at.
        func cut(_ box: Box, rightToLeft: Bool, depth: Int) -> [Box] {
            guard depth < 6, box.width > width / 12, box.height > height / 24 else { return [box] }
            for bounded in [false, true] {
                for rows in [true, false] {
                    var pieces = split(box, rows: rows, bounded: bounded)
                    guard pieces.count > 1 else { continue }
                    if !rows, rightToLeft { pieces.reverse() }
                    return pieces.flatMap { cut($0, rightToLeft: rightToLeft, depth: depth + 1) }
                }
            }
            let frames = framed(box)
            guard frames.count > 1 else { return [box] }
            return Self.ordered(frames, rightToLeft: rightToLeft)
        }

        /// The pieces between `box`'s gutters one way. A bare gutter has next to no ink. A `bounded` one may be crossed by
        /// a figure or a word, and counts only between two drawn frame edges, so white inside a panel isn't one.
        private func split(_ box: Box, rows: Bool, bounded: Bool) -> [Box] {
            let from = rows ? box.y0 : box.x0, to = rows ? box.y1 : box.x1
            let length = rows ? box.width : box.height
            let allowed = bounded ? max(3, length * 16 / 100) : max(1, length / 300)
            let thick = max(2, (rows ? width : height) / 240)
            let least = (rows ? height : width) / 18
            var cuts: [(Int, Int)] = []
            var at = from
            while at < to {
                guard line(box, at, rows: rows) <= allowed else { at += 1; continue }
                var end = at + 1
                while end < to, line(box, end, rows: rows) <= allowed { end += 1 }
                if at > from, end < to, end - at >= thick, !bounded || edged(box, at, end, rows: rows, length: length) { cuts.append((at, end)) }
                at = end
            }
            guard !cuts.isEmpty else { return [box] }
            var pieces: [Box] = []
            var start = from
            for (low, high) in cuts + [(to, to)] {
                // A sliver between two gutters stays with what follows.
                if low - start < least, low != to { continue }
                var piece = box
                if rows { piece.y0 = start; piece.y1 = low } else { piece.x0 = start; piece.x1 = low }
                if let piece = trimmed(piece) {
                    if (rows ? piece.height : piece.width) < least, let last = pieces.popLast() { pieces.append(last.union(piece)) }
                    else { pieces.append(piece) }
                }
                start = high
            }
            return pieces
        }

        /// Whether a strip has a drawn frame edge close by on both sides.
        private func edged(_ box: Box, _ low: Int, _ high: Int, rows: Bool, length: Int) -> Bool {
            let near = 4, strong = length * 58 / 100
            let from = rows ? box.y0 : box.x0, to = rows ? box.y1 : box.x1
            let before = (max(from, low - near)..<low).contains { line(box, $0, rows: rows) >= strong }
            let after = (high..<min(to, high + near)).contains { line(box, $0, rows: rows) >= strong }
            return before && after
        }

        /// The framed pictures in `box` when paper runs between them at a slant: what the paper reached from the edge
        /// doesn't touch, by connected pieces. Nothing when they don't fill the box or lie over one another.
        private func framed(_ box: Box) -> [Box] {
            let wide = box.width + 2, high = box.height + 2
            // 0 unseen paper, 1 ink, 2 paper reached from outside, 3 a counted piece.
            var cells = [UInt8](repeating: 0, count: wide * high)
            for y in 0..<box.height {
                for x in 0..<box.width where ink[(box.y0 + y) * width + box.x0 + x] { cells[(y + 1) * wide + x + 1] = 1 }
            }
            var stack = [0]
            cells[0] = 2
            while let cell = stack.popLast() {
                let x = cell % wide, y = cell / wide
                if x > 0, cells[cell - 1] == 0 { cells[cell - 1] = 2; stack.append(cell - 1) }
                if x < wide - 1, cells[cell + 1] == 0 { cells[cell + 1] = 2; stack.append(cell + 1) }
                if y > 0, cells[cell - wide] == 0 { cells[cell - wide] = 2; stack.append(cell - wide) }
                if y < high - 1, cells[cell + wide] == 0 { cells[cell + wide] = 2; stack.append(cell + wide) }
            }
            var pieces: [Box] = []
            for start in cells.indices where cells[start] < 2 {
                var piece = Box(x0: Int.max, y0: Int.max, x1: 0, y1: 0)
                cells[start] = 3
                stack = [start]
                while let cell = stack.popLast() {
                    let x = cell % wide, y = cell / wide
                    piece.x0 = min(piece.x0, x); piece.y0 = min(piece.y0, y); piece.x1 = max(piece.x1, x + 1); piece.y1 = max(piece.y1, y + 1)
                    for next in [x > 0 ? cell - 1 : -1, x < wide - 1 ? cell + 1 : -1, y > 0 ? cell - wide : -1, y < high - 1 ? cell + wide : -1]
                    where next >= 0 && cells[next] < 2 { cells[next] = 3; stack.append(next) }
                }
                pieces.append(Box(x0: piece.x0 - 1 + box.x0, y0: piece.y0 - 1 + box.y0, x1: piece.x1 - 1 + box.x0, y1: piece.y1 - 1 + box.y0))
            }
            let large = pieces.filter { $0.area > box.area / 12 && $0.width > width / 10 && $0.height > height / 20 }
            guard large.count > 1, large.count <= 8 else { return [] }
            for (index, one) in large.enumerated() {
                for other in large.dropFirst(index + 1) where one.overlap(other) * 100 > min(one.area, other.area) * 35 { return [] }
            }
            guard large.reduce(0, { $0 + $1.area }) > box.area * 6 / 10 else { return [] }
            return large
        }

        /// Slanted panels in reading order: those side by side for most of their height are one row.
        static func ordered(_ boxes: [Box], rightToLeft: Bool) -> [Box] {
            var rows: [[Box]] = []
            for box in boxes.sorted(by: { $0.y0 + $0.y1 < $1.y0 + $1.y1 }) {
                if let last = rows.last, last.contains(where: { min($0.y1, box.y1) - max($0.y0, box.y0) > min($0.height, box.height) / 2 }) {
                    rows[rows.count - 1].append(box)
                } else { rows.append([box]) }
            }
            return rows.flatMap { row in row.sorted { rightToLeft ? $0.x0 + $0.x1 > $1.x0 + $1.x1 : $0.x0 + $0.x1 < $1.x0 + $1.x1 } }
        }
    }

    /// How far to magnify and move a page shown at `page` (its frame in a screen of `screen`) so `panel` (fractions of
    /// the page) sits in the middle, as large as it fits with a little of what is around it.
    public static func camera(panel: CGRect?, page: CGRect, screen: CGSize, room: CGFloat = 0.94, limit: CGFloat = 4) -> (scale: CGFloat, offset: CGSize) {
        guard let panel, page.width > 0, page.height > 0, panel.width > 0, panel.height > 0 else { return (1, .zero) }
        let width = panel.width * page.width, height = panel.height * page.height
        let scale = max(1, min(limit, screen.width * room / width, screen.height * room / height))
        let centre = CGPoint(x: page.minX + panel.midX * page.width, y: page.minY + panel.midY * page.height)
        return (scale, CGSize(width: (screen.width / 2 - centre.x) * scale, height: (screen.height / 2 - centre.y) * scale))
    }
}
