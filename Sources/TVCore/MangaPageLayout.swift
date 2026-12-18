import CoreGraphics
import Foundation

/// What one place in the paged reader shows of a page: all of it, or one half of a double-page spread split for a
/// portrait screen.
public struct MangaPiece: Hashable, Sendable {
    public enum Part: String, Codable, Hashable, Sendable {
        case whole, left, right
        /// The part of the page it shows, in fractions of the page's width and height.
        public var region: CGRect {
            switch self {
            case .whole: CGRect(x: 0, y: 0, width: 1, height: 1)
            case .left: CGRect(x: 0, y: 0, width: 0.5, height: 1)
            case .right: CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
            }
        }
    }
    /// The page's index in the chapter: what the page counter, the slider and the saved progress use.
    public var page: Int
    public var part: Part
    public init(_ page: Int, _ part: Part = .whole) { self.page = page; self.part = part }
}

extension MangaSpreads {
    /// A page this much wider than tall is two pages printed side by side. A little wider than square is more often one
    /// wide picture, which reads better whole.
    public static func isSpread(aspect: Double?) -> Bool { (aspect ?? 0) > 1.2 }

    /// What the paged reader shows at a time, in reading order. In a landscape view (`twoUp`) pages pair as in `spreads`,
    /// and a wide page stands alone whole. In a portrait view each page stands alone, and with `split` a double-page
    /// spread shows as its two halves one after the other: the right half first in a right-to-left comic, as it is read.
    /// `aspect` is a page's width over its height before any trimming, nil while unknown. Two pages never split: a spread
    /// shows whole there. `coverAlone` is `spreads`'.
    public static func screens(count: Int, twoUp: Bool, split: Bool, rightToLeft: Bool, coverAlone: Bool = true,
                               aspect: (Int) -> Double?) -> [[MangaPiece]] {
        if twoUp { return spreads(count: count, coverAlone: coverAlone) { isWide(aspect: aspect($0)) }.map { $0.map { MangaPiece($0) } } }
        let halves: [MangaPiece.Part] = rightToLeft ? [.right, .left] : [.left, .right]
        return (0..<max(count, 0)).flatMap { page -> [[MangaPiece]] in
            split && isSpread(aspect: aspect(page)) ? halves.map { [MangaPiece(page, $0)] } : [[MangaPiece(page)]]
        }
    }

    /// Which of `screens` shows `piece`: the one with that very piece, else the one with its page (split or joined since,
    /// as when the device turns), its first half or with `last` its second. Nil for a page past the last.
    public static func screen(showing piece: MangaPiece, in screens: [[MangaPiece]], last: Bool = false) -> Int? {
        if let exact = screens.firstIndex(where: { $0.contains(piece) }) { return exact }
        let holding = { (screen: [MangaPiece]) in screen.contains { $0.page == piece.page } }
        return last ? screens.lastIndex(where: holding) : screens.firstIndex(where: holding)
    }
}
