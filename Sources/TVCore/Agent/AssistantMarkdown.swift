import Foundation

/// Markdown for chat answers, drawn by the assistant panel (App/Agent/AssistantPanel.swift): paragraphs, headings (`#`
/// and underlined), bullet, numbered and task lists with nesting, quotes, rules, fenced code and GitHub's pipe tables,
/// with inline emphasis, strikethrough, code and links from `AttributedString(markdown:)`. Not drawn: images, HTML (but
/// `<br>` in a table cell) and math.
public enum AssistantMarkdown {
    public enum Block: Equatable, Sendable {
        case paragraph(String)
        /// 1 to 6, as many as the `#`s.
        case heading(level: Int, String)
        /// A list item; `depth` 0 is the outer list.
        case bullet(marker: String, String, depth: Int)
        case task(done: Bool, String, depth: Int)
        case quote([Block])
        case rule
        case code(language: String?, String)
        case table(Table)
    }

    /// A pipe table: the header's cells, each column's alignment, and the rows, every row as wide as the header.
    public struct Table: Equatable, Sendable {
        public enum Alignment: Equatable, Sendable { case leading, center, trailing }
        public var header: [String]
        public var alignments: [Alignment]
        public var rows: [[String]]
        public init(header: [String], alignments: [Alignment], rows: [[String]]) {
            self.header = header; self.alignments = alignments; self.rows = rows
        }
        public var columns: Int { header.count }
    }

    /// The bullet at each depth of a list.
    static let bullets = ["•", "◦", "▪", "▫"]

    public static func blocks(_ text: String) -> [Block] {
        var result: [Block] = []
        var paragraph: [String] = []
        var quote: [String]?
        var code: (fence: String, language: String?, lines: [String])?
        var table: Table?
        /// The indents of the list items above, outermost first: where this item sits among them is its depth.
        var listIndents: [Int] = []
        func flush() {
            if !paragraph.isEmpty { result.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
            if let lines = quote { result.append(.quote(AssistantMarkdown.blocks(lines.joined(separator: "\n")))); quote = nil }
            if let done = table { result.append(.table(done)); table = nil }
        }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let open = code {
                if line.hasPrefix(open.fence), line.allSatisfy({ $0 == open.fence.first }) {
                    result.append(.code(language: open.language, open.lines.joined(separator: "\n"))); code = nil
                } else {
                    code?.lines.append(raw)
                }
                continue
            }
            if let fence = openingFence(line) {
                flush(); listIndents = []
                let info = line.dropFirst(fence.count).trimmingCharacters(in: .whitespaces)
                code = (fence, info.split(separator: " ").first.map(String.init), [])
                continue
            }
            // A table goes on while its lines start with a pipe.
            if var open = table, line.hasPrefix("|") {
                open.rows.append(fitted(cells(line), to: open.columns)); table = open
                continue
            }
            // A table starts where a line of pipes is followed by the separator line (|---|:---:|): the line before it,
            // kept as the paragraph's last line until now, is the header.
            if let alignments = separator(line), let last = paragraph.last, last.contains("|") {
                let header = cells(last)
                if header.count == alignments.count || (last.hasPrefix("|") && header.count > 1) {
                    paragraph.removeLast()
                    flush(); listIndents = []
                    table = Table(header: header, alignments: fitted(alignments, to: header.count), rows: [])
                    continue
                }
            }
            if line.isEmpty { flush(); continue }
            if table != nil { flush() }
            if line.hasPrefix(">") {
                if quote == nil { flush() }
                var rest = line.dropFirst()
                if rest.first == " " { rest = rest.dropFirst() }
                quote = (quote ?? []) + [String(rest)]
                listIndents = []
                continue
            }
            if quote != nil { flush() }
            if let level = headingLevel(line) {
                flush(); listIndents = []
                result.append(.heading(level: level, String(line.dropFirst(level)).trimmingCharacters(in: .whitespaces)))
                continue
            }
            if let mark = ruleMark(line) {
                // Under a paragraph, === or --- makes it a heading.
                if !paragraph.isEmpty, mark == "=" || mark == "-", !line.contains(" ") {
                    let title = paragraph.joined(separator: " "); paragraph = []
                    result.append(.heading(level: mark == "=" ? 1 : 2, title)); listIndents = []
                    continue
                }
                if mark != "=" { flush(); result.append(.rule); listIndents = []; continue }
            }
            if let item = listItem(line) {
                flush()
                let indent = leadingIndent(raw)
                while let last = listIndents.last, last > indent { listIndents.removeLast() }
                if listIndents.last.map({ $0 < indent }) ?? true { listIndents.append(indent) }
                let depth = min(listIndents.count - 1, bullets.count - 1)
                if item.number == nil, let task = task(item.text) {
                    result.append(.task(done: task.done, task.text, depth: depth))
                } else {
                    result.append(.bullet(marker: item.number ?? bullets[depth], item.text, depth: depth))
                }
                continue
            }
            // An indented line under a list item goes on with that item.
            if paragraph.isEmpty, !listIndents.isEmpty, leadingIndent(raw) > 0, let last = result.last {
                switch last {
                case .bullet(let marker, let text, let depth):
                    result[result.count - 1] = .bullet(marker: marker, text + "\n" + line, depth: depth); continue
                case .task(let done, let text, let depth):
                    result[result.count - 1] = .task(done: done, text + "\n" + line, depth: depth); continue
                default: break
                }
            }
            listIndents = []
            paragraph.append(line)
        }
        // An unclosed fence while the answer streams is still code.
        if let open = code { result.append(.code(language: open.language, open.lines.joined(separator: "\n"))) }
        flush()
        return result
    }

    // MARK: Lines

    /// ``` or ~~~ (three or more) opening a code block.
    static func openingFence(_ line: String) -> String? {
        guard let mark = line.first, mark == "`" || mark == "~" else { return nil }
        let count = line.prefix(while: { $0 == mark }).count
        return count >= 3 ? String(repeating: mark, count: count) : nil
    }

    /// The level of a `#` heading: one to six `#`s, then a space or nothing.
    static func headingLevel(_ line: String) -> Int? {
        let count = line.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(count) else { return nil }
        let rest = line.dropFirst(count)
        return rest.isEmpty || rest.first == " " ? count : nil
    }

    /// The character of a rule (---, * * *, ___) or a heading's underline (===), at least three of it and nothing else.
    static func ruleMark(_ line: String) -> Character? {
        let marks = line.filter { $0 != " " }
        guard let mark = marks.first, "-*_=".contains(mark), marks.count >= 3, marks.allSatisfy({ $0 == mark }) else { return nil }
        return mark
    }

    /// A list item's text, and for a numbered one its number as written (“1.”, “2)”).
    static func listItem(_ line: String) -> (number: String?, text: String)? {
        for marker in ["- ", "* ", "+ ", "• "] where line.hasPrefix(marker) {
            return (nil, String(line.dropFirst(marker.count)))
        }
        let digits = line.prefix(while: { $0.isASCII && $0.isNumber })
        guard (1...9).contains(digits.count) else { return nil }
        let rest = line.dropFirst(digits.count)
        guard let mark = rest.first, mark == "." || mark == ")", rest.dropFirst().first == " " else { return nil }
        return (String(digits) + String(mark), String(rest.dropFirst(2)))
    }

    /// A task item's box, ticked or not, and its words.
    static func task(_ text: String) -> (done: Bool, text: String)? {
        for (box, done) in [("[ ]", false), ("[x]", true), ("[X]", true)] where text == box || text.hasPrefix(box + " ") {
            return (done, String(text.dropFirst(box.count)).trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    static func leadingIndent(_ raw: String) -> Int {
        raw.prefix(while: { $0 == " " || $0 == "\t" }).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
    }

    public static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    // MARK: Tables

    /// A row's cells: split at pipes, but not at `\|` (a pipe in a cell, which stays as `|`), without the outer pipes.
    static func cells(_ line: String) -> [String] {
        var cells: [String] = [], current = ""
        var escaped = false
        for character in line {
            if escaped {
                current.append(character == "|" ? "|" : "\\\(character)")
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "|" {
                cells.append(current); current = ""
            } else {
                current.append(character)
            }
        }
        if escaped { current.append("\\") }
        cells.append(current)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|"), !cells.isEmpty { cells.removeFirst() }
        if trimmed.hasSuffix("|"), !trimmed.hasSuffix("\\|"), cells.count > 0 { cells.removeLast() }
        return cells.map { cell in
            var cell = cell.trimmingCharacters(in: .whitespaces)
            for tag in ["<br>", "<br/>", "<br />"] { cell = cell.replacingOccurrences(of: tag, with: "\n") }
            return cell
        }
    }

    /// The column alignments a separator line sets (`|---|:--:|--:|`), or nil for any other line.
    static func separator(_ line: String) -> [Table.Alignment]? {
        guard line.contains("-"), line.contains("|") else { return nil }
        let parts = cells(line)
        guard !parts.isEmpty else { return nil }
        var alignments: [Table.Alignment] = []
        for part in parts {
            let dashes = part.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" }) else { return nil }
            switch (part.hasPrefix(":"), part.hasSuffix(":")) {
            case (true, true): alignments.append(.center)
            case (false, true): alignments.append(.trailing)
            default: alignments.append(.leading)
            }
        }
        return alignments
    }

    /// A row as wide as the header. A row with more cells most often has a pipe the writer didn't escape (a source named
    /// “A|4K”), in its last and widest column: the extra cells go back into that one, pipes and all. A short row is padded.
    static func fitted(_ row: [String], to count: Int) -> [String] {
        guard count > 0 else { return row }
        if row.count > count { return Array(row.prefix(count - 1)) + [row.dropFirst(count - 1).joined(separator: "|")] }
        return row + Array(repeating: "", count: count - row.count)
    }

    private static func fitted(_ alignments: [Table.Alignment], to count: Int) -> [Table.Alignment] {
        alignments.count >= count ? Array(alignments.prefix(count)) : alignments + Array(repeating: .leading, count: count - alignments.count)
    }
}
