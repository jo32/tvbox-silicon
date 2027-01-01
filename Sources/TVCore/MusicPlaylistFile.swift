import Foundation

/// Songs read from a file the listener picks in Import Playlist (#8533): an Excel workbook (.xlsx), a CSV or
/// tab-separated table (.csv, .tsv), or a plain list (.txt). Table rows are joined into tab-separated lines, so the
/// pasted list's own reading — headings, lengths, "song - artist" — applies unchanged (MusicPlaylistText).
public enum MusicPlaylistFile {
    public enum Failure: Error, Equatable {
        /// The file can't be read as what its extension says: a broken workbook or text in no known encoding.
        case unreadable
        /// Read, but nothing in it looks like a song.
        case noSongs
        /// Larger than `maximumBytes`: refused before it is decoded or unpacked.
        case tooLarge
    }

    /// The most a songs file may be, as the local-network drop already allows (`LANDrop.songsFileLimit`):
    /// a list of at most `MusicPlaylistReader.songLimit` songs is far under it, and a wrong or endless
    /// file is refused instead of being read and decoded whole.
    public static let maximumBytes = LANDrop.songsFileLimit

    /// The file as songs. `ext` is its extension; rows past `limit` are dropped, as with a pasted list.
    public static func songs(from data: Data, kind ext: String, limit: Int = MusicPlaylistReader.songLimit) throws -> [MusicImportSong] {
        guard data.count <= maximumBytes else { throw Failure.tooLarge }
        if ext.lowercased() == "txt" {
            guard let text = decodeText(data) else { throw Failure.unreadable }
            let songs = MusicPlaylistText.songs(from: text, limit: limit)
            guard !songs.isEmpty else { throw Failure.noSongs }
            return songs
        }
        let rows: [[String]]
        switch ext.lowercased() {
        case "xlsx":
            guard let found = XLSX.rows(in: data) else { throw Failure.unreadable }
            rows = found
        case "csv":
            guard let text = decodeText(data) else { throw Failure.unreadable }
            rows = CSV.rows(in: text)
        default:
            guard let text = decodeText(data) else { throw Failure.unreadable }
            rows = text.components(separatedBy: .newlines).map { $0.components(separatedBy: "\t") }
        }
        var songs: [MusicImportSong] = []
        for cells in rows {
            guard songs.count < limit else { break }
            // A cell holding a tab or a line break would shift the columns; it becomes a space. An empty cell is
            // read as no column at all, exactly as when the same row is pasted (the list reading drops empty columns).
            let line = cells.map { $0.replacingOccurrences(of: "\\s", with: " ", options: .regularExpression) }.joined(separator: "\t")
            guard var song = MusicPlaylistText.parse(line) else { continue }
            song.id = songs.count
            songs.append(song)
        }
        guard !songs.isEmpty else { throw Failure.noSongs }
        return songs
    }

    /// Text in UTF-8 or UTF-16 (with its mark), else GB 18030, as Chinese Excel CSV exports often are.
    static func decodeText(_ data: Data) -> String? {
        // Excel's "CSV UTF-8" starts with a mark, which would hide the header row's first word.
        if let text = String(data: data, encoding: .utf8) {
            return text.unicodeScalars.first == "\u{FEFF}" ? String(text.unicodeScalars.dropFirst()) : text
        }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let text = String(data: data, encoding: .utf16) { return text }
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        return String(data: data, encoding: gb)
    }
}

/// Comma-separated rows: quoted fields (`"` doubled inside), line breaks inside quotes, CRLF.
enum CSV {
    static func rows(in text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var index = text.startIndex
        func endField() {
            row.append(field)
            field = ""
        }
        func endRow() {
            endField()
            rows.append(row)
            row = []
        }
        while index < text.endIndex {
            let character = text[index]
            var next = text.index(after: index)
            if inQuotes {
                if character == "\"" {
                    if next < text.endIndex, text[next] == "\"" {
                        field.append("\"")
                        next = text.index(after: next)
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(character)
                }
            } else {
                switch character {
                case "\"" where field.isEmpty:
                    inQuotes = true
                case ",":
                    endField()
                case "\r\n", "\n", "\r":
                    // CRLF is a single Character (one grapheme cluster), so it must be matched as one.
                    endRow()
                default:
                    field.append(character)
                }
            }
            index = next
        }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }
}

/// The first sheet of an Excel workbook, as rows of text cells. Workbooks are ZIP archives; the shared strings,
/// the workbook's own sheet order and the sheet are XML. Only the texts are read — number formats, dates and styles
/// don't matter for a list of songs.
enum XLSX {
    static func rows(in data: Data) -> [[String]]? {
        // The sheets' names first: each may unpack to 64 MB, and only the first is read.
        var sheets: [String] = []
        let entries = ZipArchive.namedEntries(in: data) { name in
            if name.hasPrefix("xl/worksheets/"), name.hasSuffix(".xml") { sheets.append(name) }
            return name == "xl/workbook.xml" || name == "xl/_rels/workbook.xml.rels"
        }
        guard let path = sheetPath(in: entries).flatMap({ sheets.contains($0) ? $0 : nil }) ?? sheets.min(),
              let sheet = ZipArchive.entries(in: data, where: { $0 == path }).first else { return nil }
        let shared = ZipArchive.entries(in: data) { $0 == "xl/sharedStrings.xml" }.first.map(SharedStringsXML.read) ?? []
        return SheetXML.read(sheet, shared: shared)
    }

    /// The workbook's first sheet, through its relationship: workbook.xml names it by id, the relationships file
    /// gives the id's target ("worksheets/sheet1.xml", or "/xl/worksheets/sheet1.xml" when absolute).
    private static func sheetPath(in entries: [(name: String, data: Data)]) -> String? {
        guard let workbook = entries.first(where: { $0.name == "xl/workbook.xml" })?.data,
              let first = WorkbookXML.read(workbook),
              let rels = entries.first(where: { $0.name == "xl/_rels/workbook.xml.rels" })?.data,
              let target = RelsXML.read(rels)[first] else { return nil }
        return target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
    }

    /// The most columns a sheet has; a reference past it is a broken file's, and its row would be filled up to there.
    private static let columnLimit = 16_384

    /// "BC" of "BC12" as a zero-based column: A is 0, Z is 25, AA is 26.
    static func column(_ reference: String) -> Int? {
        var value = 0
        for scalar in reference.unicodeScalars {
            guard scalar.value >= 65, scalar.value <= 90 else { return value > 0 ? value - 1 : nil }
            value = value * 26 + Int(scalar.value) - 64
            guard value <= columnLimit else { return nil }
        }
        return value > 0 ? value - 1 : nil
    }

    private static func parse(_ data: Data, delegate: XMLParserDelegate) {
        let parser = XMLParser(data: data)
        // Attributes keep their prefixes ("r:id"): the relationship id is read by that name.
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        parser.parse()
    }

    /// xl/sharedStrings.xml: one string per `<si>`, the texts of its `<t>` elements joined (rich runs included,
    /// phonetic `<rPh>` text left out).
    final class SharedStringsXML: NSObject, XMLParserDelegate {
        var strings: [String] = []
        private var stack: [String] = []
        private var current: String?

        static func read(_ data: Data) -> [String] {
            let delegate = SharedStringsXML()
            XLSX.parse(data, delegate: delegate)
            return delegate.strings
        }

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            stack.append(element)
            if element == "si" { current = "" }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if stack.last == "t", !stack.contains("rPh") { current? += string }
        }
        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            if element == "si", let text = current { strings.append(text); current = nil }
            if !stack.isEmpty { stack.removeLast() }
        }
    }

    /// xl/workbook.xml: the first `<sheet>`'s relationship id.
    final class WorkbookXML: NSObject, XMLParserDelegate {
        var first: String?

        static func read(_ data: Data) -> String? {
            let delegate = WorkbookXML()
            XLSX.parse(data, delegate: delegate)
            return delegate.first
        }

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            if element == "sheet", first == nil { first = attributes["r:id"] }
        }
    }

    /// xl/_rels/workbook.xml.rels: each relationship's id to its target.
    final class RelsXML: NSObject, XMLParserDelegate {
        var targets: [String: String] = [:]

        static func read(_ data: Data) -> [String: String] {
            let delegate = RelsXML()
            XLSX.parse(data, delegate: delegate)
            return delegate.targets
        }

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            if element == "Relationship", let id = attributes["Id"], let target = attributes["Target"] { targets[id] = target }
        }
    }

    /// xl/worksheets/sheetN.xml: rows of cells. Shared-string cells (`t="s"`) index the shared strings, inline
    /// strings (`t="inlineStr"`) carry their own `<t>`, anything else is read as the `<v>` text. A cell's place comes
    /// from its reference ("B12"), or follows the cell before it when the writer leaves references out.
    final class SheetXML: NSObject, XMLParserDelegate {
        let shared: [String]
        var rows: [[String]] = []
        private var cells: [Int: String] = [:]
        private var cellType: String?
        private var column = 0
        private var nextColumn = 0
        private var text = ""
        private var inCell = false
        private var collecting = false

        init(shared: [String]) { self.shared = shared }

        static func read(_ data: Data, shared: [String]) -> [[String]] {
            let delegate = SheetXML(shared: shared)
            XLSX.parse(data, delegate: delegate)
            return delegate.rows
        }

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            switch element {
            case "row":
                cells = [:]; nextColumn = 0
            case "c":
                inCell = true; text = ""
                cellType = attributes["t"]
                column = attributes["r"].flatMap { XLSX.column($0) } ?? nextColumn
            case "v", "t":
                if inCell { collecting = true }
            default:
                break
            }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if collecting { text += string }
        }
        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            switch element {
            case "v", "t":
                collecting = false
            case "c":
                var value = text
                if cellType == "s", let index = Int(value.trimmingCharacters(in: .whitespaces)), shared.indices.contains(index) { value = shared[index] }
                cells[column] = value
                nextColumn = column + 1
                inCell = false; collecting = false
            case "row":
                let width = (cells.keys.max() ?? -1) + 1
                var dense = (0..<width).map { cells[$0] ?? "" }
                while dense.last == "" { dense.removeLast() }
                if !dense.isEmpty { rows.append(dense) }
            default:
                break
            }
        }
    }
}
