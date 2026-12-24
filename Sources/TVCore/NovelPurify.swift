import Foundation

/// The reader's own purification rules (#3221, #8868): text a site wraps around its chapters —
/// an ad line, a "read the latest at …" footer — removed from every chapter as it is shown.
/// A rule is literal text, not a pattern: what the reader copied out of a chapter is what goes,
/// whole paragraphs that held nothing else go with it, and the saved chapter keeps its original
/// text, so deleting a rule brings the words back. A rule that would empty a chapter leaves it
/// as it was: a blank page explains nothing.
public struct NovelPurify: Equatable, Sendable {
    public var rules: [String]

    public init(rules: [String]) {
        self.rules = rules.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    public func apply(_ content: NovelContent) -> NovelContent {
        guard !rules.isEmpty else { return content }
        var paragraphs: [String] = []
        for paragraph in content.paragraphs {
            var text = paragraph
            for rule in rules { text = text.replacingOccurrences(of: rule, with: "") }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { paragraphs.append(text) }
        }
        guard !paragraphs.isEmpty else { return content }
        return NovelContent(title: content.title, paragraphs: paragraphs, images: content.images)
    }
}
