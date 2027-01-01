import Foundation
import CoreFoundation
// The tvOS SDK has a PDFKit stub, so canImport is true there, but Apple TVs don't have the framework: linking it
// made 1.8.52 (91) quit at launch on every Apple TV (dyld "Library not loaded: PDFKit").
#if canImport(PDFKit) && !os(tvOS)
import PDFKit
#endif

/// Importing a book the viewer already owns, from a local TXT, EPUB or PDF file. Parsing lives here so the rules
/// (encoding, chapter cuts, metadata, size limits) stay in one place and can be tested without the UI.
///
/// The parsed result is written into `NovelBooks`' local store as ordinary chapters, so an imported book reads
/// through the exact same path as one from a Legado source — no network, no source, no new reader code.
public enum NovelLocalBook {
    /// A format we can turn into chapters.
    public enum Format: String, Sendable, Codable, CaseIterable {
        case txt, epub, pdf

        /// The file name's extension, without the dot.
        public static func from(name: String) -> Format? {
            let ext = (name as NSString).pathExtension.lowercased()
            return Format(rawValue: ext)
        }
    }

    /// One chapter ready to be written to the books' store.
    public struct Chapter: Sendable {
        public var title: String
        public var paragraphs: [String]
        /// Illustrations in the same order as the markers in `paragraphs`.
        public var images: [ImageResource]
        public init(title: String, paragraphs: [String], images: [ImageResource] = []) {
            self.title = title; self.paragraphs = paragraphs; self.images = images
        }
    }

    /// An image found in an EPUB chapter. Only where it is: its bytes are read from the archive at import, one
    /// picture at a time, and written straight to the book's folder (`ParsedBook.imageData`).
    public struct ImageResource: Sendable {
        /// Safe file name inside the book's `Images` folder.
        public var file: String
        /// The archive path the chapter referred to, after normalisation.
        public var source: String
        public var alt: String
        public init(file: String, source: String, alt: String) {
            self.file = file; self.source = source; self.alt = alt
        }
    }

    /// Reads one picture out of the EPUB when asked, so a book's pictures never sit in memory together.
    final class ArchivePictures: @unchecked Sendable {
        private let data: Data
        private let entries: [SubtitleArchive.Entry]
        private let limits: SubtitleArchive.Limits
        init(data: Data, entries: [SubtitleArchive.Entry], limits: SubtitleArchive.Limits) {
            self.data = data; self.entries = entries; self.limits = limits
        }
        func read(_ path: String) -> Data? {
            guard let entry = entries.first(where: { $0.path == path }), entry.size <= Limits.epubImage else { return nil }
            return try? SubtitleArchive.extract(entry, from: data, limits: limits)
        }
    }

    /// What a file yielded: the metadata for the shelf and the chapters for the reader.
    public struct ParsedBook: Sendable {
        public var format: Format
        /// Display title, from metadata or the file name.
        public var title: String
        public var author: String
        public var chapters: [Chapter]
        /// Illustrations collected across all chapters, written to the book's folder at import.
        public var images: [ImageResource]
        /// Where their bytes are read from, one picture at a time; nil for formats without pictures.
        var pictures: ArchivePictures?
        /// One picture's bytes, read from the book file now. Call it per picture and let each go before the next.
        public func imageData(_ image: ImageResource) -> Data? { pictures?.read(image.source) }
        /// OPF metadata: language and identifier, kept as the book's variables `epub.language` and `epub.identifier`.
        public var language: String
        public var identifier: String
        public init(format: Format, title: String, author: String, chapters: [Chapter],
                    images: [ImageResource] = [], language: String = "", identifier: String = "") {
            self.format = format; self.title = title; self.author = author; self.chapters = chapters
            self.images = images; self.language = language; self.identifier = identifier
        }
    }

    /// Why an import failed, each with a message that says what to do rather than a generic error.
    public enum Failure: Error, Equatable, LocalizedError {
        case unsupportedFormat(String)
        case emptyFile
        case tooLarge
        case damaged
        case encrypted
        case unreadableEncoding
        case noText
        case pdfUnavailable

        public var errorDescription: String? {
            switch self {
            case .unsupportedFormat(let ext):
                let name = ext.isEmpty ? L10n.text("unknown format") : ext.uppercased()
                return L10n.text("Unsupported format %@. Choose a TXT, EPUB or PDF file.", name)
            case .emptyFile:
                return L10n.text("This file is empty.")
            case .tooLarge:
                return L10n.text("This file is too large to import.")
            case .damaged:
                return L10n.text("This file is damaged and couldn't be read.")
            case .encrypted:
                return L10n.text("This file is password-protected and can't be read.")
            case .unreadableEncoding:
                return L10n.text("The text in this file couldn't be read.")
            case .noText:
                return L10n.text("No readable text was found in this file.")
            case .pdfUnavailable:
                return L10n.text("PDF import isn't available on this device.")
            }
        }
    }

    /// Guardrails: a single imported text stays modest, and an EPUB's inflated members are bounded.
    public enum Limits {
        public static let file = 200 * 1024 * 1024
        public static let txtCharacters = 40_000_000
        public static let epubEntries = 2_000
        public static let epubMember = 32 * 1024 * 1024
        public static let epubTotal = 128 * 1024 * 1024
        /// A single illustration and the total bytes extracted for pictures. Books ship huge scanned covers;
        /// these bounds keep an imported book from filling the device while still allowing normal illustrations.
        public static let epubImage = 16 * 1024 * 1024
        public static let epubImageTotal = 96 * 1024 * 1024
        /// Below this a chapter cut isn't worth making; the whole book becomes one chapter.
        public static let minimumChapterLength = 200
    }

    // MARK: Format

    /// Recognises a file by its first bytes when they say, else by name: a misleading extension
    /// (an EPUB renamed .txt, a PDF renamed .epub) must not send the file to the wrong parser.
    /// TXT has no magic, so a name is all a text file has.
    public static func detect(name: String, data: Data) -> Format? {
        if data.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return .epub } // ZIP, an EPUB's container
        if data.starts(with: [0x25, 0x50, 0x44, 0x46]) { return .pdf }   // %PDF
        return Format.from(name: name)
    }

    /// Parses one file into chapters. The caller supplies the display name so metadata can fall back to it.
    public static func parse(name: String, data: Data) throws -> ParsedBook {
        guard !data.isEmpty else { throw Failure.emptyFile }
        guard data.count <= Limits.file else { throw Failure.tooLarge }
        let displayName = (name as NSString).deletingPathExtension
        switch detect(name: name, data: data) {
        case .txt: return try parseTxt(name: displayName, data: data)
        case .epub: return try parseEpub(name: displayName, data: data)
        case .pdf: return try parsePdf(name: displayName, data: data)
        case nil:  throw Failure.unsupportedFormat((name as NSString).pathExtension)
        }
    }

    // MARK: TXT

    /// Decodes TXT in the encodings Chinese web novels actually ship in: UTF-8 (with or without BOM), UTF-16,
    /// GB18030 and Big5. A BOM wins; otherwise UTF-8 first, then whichever of GB18030 and Big5 reads as
    /// Chinese — the subtitle reader's reading (`SubtitleFile.text`), since Big5 bytes are valid GB18030
    /// too and trying GB first mojibaked every Big5 book.
    static func decodeTxt(_ data: Data) throws -> String {
        if data.starts(with: [0xFF, 0xFE]), String(data: data.dropFirst(2), encoding: .utf16LittleEndian) == nil {
            throw Failure.unreadableEncoding
        }
        if data.starts(with: [0xFE, 0xFF]), String(data: data.dropFirst(2), encoding: .utf16BigEndian) == nil {
            throw Failure.unreadableEncoding
        }
        guard let text = SubtitleFile.text(data, encoding: .automatic) else { throw Failure.unreadableEncoding }
        return text
    }

    /// An EPUB member's text. The XML declaration or a meta charset names the encoding when a Chinese
    /// tool wrote GBK or Big5 instead of the UTF-8 the format asks for; undeclared bytes go through the
    /// same reading as a TXT book. Reading everything as UTF-8 turned those chapters into replacement
    /// characters.
    static func decodeEpubText(_ bytes: Data) -> String {
        // Bytes that read as UTF-8 are UTF-8, whatever a careless tool declared.
        if let utf8 = String(data: bytes, encoding: .utf8) { return utf8 }
        if let declared = declaredEncoding(bytes), let text = String(data: bytes, encoding: declared) {
            return text
        }
        return SubtitleFile.text(bytes)
    }

    /// The encoding an XHTML head declares (`<?xml … encoding="GBK"?>`, `<meta charset="big5">`), read
    /// from the ASCII head alone: the declaration itself is ASCII in every encoding at issue.
    static func declaredEncoding(_ bytes: Data) -> String.Encoding? {
        let head = String(decoding: bytes.prefix(1024), as: UTF8.self).lowercased()
        for marker in ["encoding=", "charset="] {
            guard let range = head.range(of: marker) else { continue }
            let label = String(head[range.upperBound...].drop { $0 == "\"" || $0 == "'" || $0 == " " }
                .prefix { $0.isLetter || $0.isNumber || "-_".contains($0) })
            guard !label.isEmpty else { continue }
            switch label {
            case "utf-8", "utf8": return .utf8
            case "gbk", "gb2312", "gb18030", "x-gbk", "gb_2312-80": return SubtitleEncoding.gb18030.foundation
            case "big5", "big5-hkscs", "cn-big5", "x-x-big5": return SubtitleEncoding.big5.foundation
            case "shift_jis", "shift-jis", "sjis": return .shiftJIS
            default:
                let cf = CFStringConvertIANACharSetNameToEncoding(label as CFString)
                if cf != kCFStringEncodingInvalidId {
                    return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
                }
            }
        }
        return nil
    }

    /// A line that opens a chapter: 第一章 / 第 1 章 / 卷一 / Chapter 3 and similar. Kept deliberately broad;
    /// a source-specific rule would need a plugin, which a plain text file doesn't have.
    static let chapterPattern: String = #"^\s*(?:第\s*[0-9零一二三四五六七八九十百千万两]+\s*[章节回卷部篇集]|卷\s*[0-9零一二三四五六七八九十百千万两]+|Chapter\s+[0-9]+|CHAPTER\s+[0-9]+)[^\n]{0,80}$"#

    static func parseTxt(name: String, data: Data) throws -> ParsedBook {
        // No encoding takes more than 4 bytes a character: refuse before decoding a file that can't fit the limit.
        guard data.count <= Limits.txtCharacters * 4 else { throw Failure.tooLarge }
        let text = try decodeTxt(data)
        guard text.utf16.count <= Limits.txtCharacters else { throw Failure.tooLarge }
        let lines = text.components(separatedBy: .newlines)
        var chapters: [Chapter] = []
        var currentTitle: String?
        var current: [String] = []
        let regex = try? NSRegularExpression(pattern: chapterPattern, options: [])
        func flush() {
            let paragraphs = current.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if let title = currentTitle {
                if !paragraphs.isEmpty { chapters.append(Chapter(title: title, paragraphs: paragraphs)) }
            } else if !paragraphs.isEmpty {
                chapters.append(Chapter(title: L10n.text("Beginning"), paragraphs: paragraphs))
            }
            current = []
        }
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let isHeading = !trimmed.isEmpty && (trimmed.count <= 80) && regex.map {
                $0.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
            } ?? false
            if isHeading {
                flush()
                currentTitle = trimmed
            } else if currentTitle == nil, chapters.isEmpty, metadataPrefixes.contains(where: trimmed.hasPrefix) {
                // The 书名/作者 header is the book's metadata (read below), not a chapter of its own.
                continue
            } else {
                current.append(line)
            }
        }
        flush()
        guard !chapters.isEmpty else { throw Failure.noText }
        chapters = chapters.flatMap(split)
        let meta = metadata(from: text, fallbackTitle: name)
        // Titles from the book's own heading beat the file name; the author line is kept as metadata only.
        return ParsedBook(format: .txt, title: meta.title, author: meta.author, chapters: chapters)
    }

    /// The most text one TXT chapter keeps, in UTF-16 units; a long web novel chapter has about 10,000.
    static let chapterLength = 40_000

    /// A chapter of a book without chapter lines is the whole file: laying it out froze the reader (#8735). Such a
    /// chapter is cut between paragraphs, its parts numbered. The same goes for an EPUB whose one XHTML file is
    /// the whole book, and for a single paragraph longer than a chapter on its own — no newlines, or one huge
    /// `<p>` — which is cut inside itself, at a sentence end where one is near.
    static func split(_ chapter: Chapter) -> [Chapter] {
        let paragraphs = chapter.paragraphs.flatMap { paragraph in
            paragraph.utf16.count > chapterLength && !NovelContent.isImageMarker(paragraph)
                ? cut(paragraph) : [paragraph]
        }
        var parts: [[String]] = [[]], length = 0
        for paragraph in paragraphs {
            let count = paragraph.utf16.count
            if length > 0, length + count > chapterLength { parts.append([]); length = 0 }
            parts[parts.count - 1].append(paragraph); length += count
        }
        guard parts.count > 1 else { return [chapter] }
        // Illustrations follow their marker paragraphs into whichever part they landed in.
        var images = chapter.images[...]
        return parts.enumerated().map { index, paragraphs in
            let markers = paragraphs.count(where: NovelContent.isImageMarker)
            let partImages = Array(images.prefix(markers))
            images = images.dropFirst(partImages.count)
            return Chapter(title: index == 0 ? chapter.title : "\(chapter.title) (\(index + 1))",
                           paragraphs: paragraphs, images: partImages)
        }
    }

    /// One paragraph longer than a chapter, cut into chapter-sized pieces: at the last sentence end
    /// in the second half of a piece where there is one, else at the limit itself. No piece is over
    /// `chapterLength` UTF-16 units, and no character is split.
    static func cut(_ paragraph: String) -> [String] {
        let enders: Set<Character> = ["。", "！", "？", ".", "!", "?", "…"]
        var pieces: [String] = []
        var rest = paragraph[...]
        while rest.utf16.count > chapterLength {
            var length = 0
            var limit = rest.startIndex
            var sentence: String.Index?
            var index = rest.startIndex
            while index < rest.endIndex {
                let next = rest.index(after: index)
                let count = String(rest[index]).utf16.count
                if length + count > chapterLength { break }
                length += count
                limit = next
                if length >= chapterLength / 2, enders.contains(rest[index]) { sentence = next }
                index = next
            }
            let at = sentence ?? limit
            pieces.append(String(rest[..<at]).trimmingCharacters(in: .whitespaces))
            rest = rest[at...].drop(while: { $0 == " " || $0 == "\t" })
        }
        if !rest.isEmpty { pieces.append(String(rest)) }
        return pieces
    }

    static let metadataPrefixes = ["书名：", "书名:", "作者：", "作者:"]

    /// Picks up a leading "书名：…" / "作者：…" pair when the file starts with one.
    static func metadata(from text: String, fallbackTitle: String) -> (title: String, author: String) {
        let head = text.prefix(4_000)
        var title = fallbackTitle, author = ""
        for line in head.components(separatedBy: .newlines).prefix(12) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("书名：") || trimmed.hasPrefix("书名:") {
                let candidate = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if !candidate.isEmpty { title = candidate }
            }
            if trimmed.hasPrefix("作者：") || trimmed.hasPrefix("作者:") {
                let candidate = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if !candidate.isEmpty { author = candidate }
            }
        }
        return (title, author)
    }

    // MARK: EPUB

    /// EPUB is a ZIP of XHTML plus an OPF manifest. `SubtitleArchive` already does safe, bounded ZIP reading,
    /// so it is reused with limits widened for a book rather than a subtitle file.
    static func parseEpub(name: String, data: Data) throws -> ParsedBook {
        guard SubtitleArchive.isArchive(data) else { throw Failure.damaged }
        var limits = SubtitleArchive.Limits()
        limits.anyFile = true
        limits.entries = Limits.epubEntries
        limits.entry = Limits.epubMember
        // Pictures and fonts are listed but never read, so the archive-wide total isn't the guard here; the text
        // actually inflated is counted against `Limits.epubTotal` below.
        limits.total = Int.max
        limits.archive = Limits.file
        limits.ratio = 200
        let entries: [SubtitleArchive.Entry]
        do { entries = try SubtitleArchive.entries(data, limits: limits) }
        catch let failure as SubtitleArchive.Failure {
            switch failure {
            case .encrypted: throw Failure.encrypted
            case .tooLarge, .tooManyEntries: throw Failure.tooLarge
            default: throw Failure.damaged
            }
        }

        var inflated = 0
        func read(_ path: String) -> Data? {
            guard let entry = entries.first(where: { $0.path == path }), inflated + entry.size <= Limits.epubTotal else { return nil }
            inflated += entry.size
            return try? SubtitleArchive.extract(entry, from: data, limits: limits)
        }
        func text(_ path: String) -> String? {
            guard let bytes = read(path) else { return nil }
            return decodeEpubText(bytes)
        }

        // The container file points at the OPF; some books put it at a fixed path instead.
        // XMLDocument exists only on macOS, so the container and the OPF are read with XMLParser (EpubXML).
        var opfPath: String?
        if let container = text("META-INF/container.xml"), let parsed = EpubXML.elements(container) {
            opfPath = parsed.first { $0.name == "rootfile" && $0.attributes["full-path"] != nil }?.attributes["full-path"]
        }
        opfPath = opfPath ?? entries.first(where: { $0.path.hasSuffix(".opf") })?.path
        guard let opfPath, let opf = text(opfPath), let document = EpubXML.elements(opf) else { throw Failure.damaged }
        func firstText(_ name: String) -> String? {
            document.first { $0.name == name && $0.ancestors.contains("metadata") }?.text
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var title = firstText("title") ?? name
        let author = firstText("creator") ?? ""
        let language = firstText("language") ?? ""
        let identifier = firstText("identifier") ?? ""

        // Manifest id → href, then spine order. Books with no spine fall back to manifest HTML order.
        var hrefById: [String: String] = [:]
        for element in document where element.name == "item" && element.ancestors.contains("manifest") {
            guard let id = element.attributes["id"], let href = element.attributes["href"] else { continue }
            hrefById[id] = href
        }
        let base = (opfPath as NSString).deletingLastPathComponent
        func resolve(_ href: String) -> String {
            let cleaned = (href.removingPercentEncoding ?? href).components(separatedBy: "#")[0]
            if cleaned.contains("://") { return cleaned }
            // Folders as the archive names them: "OEBPS/Text/../Images" is "OEBPS/Images".
            var parts: [Substring] = []
            for part in ((base.isEmpty ? "" : base + "/") + cleaned).split(separator: "/") {
                if part == ".." { _ = parts.popLast() } else if part != "." { parts.append(part) }
            }
            return parts.joined(separator: "/")
        }
        var ordered: [String] = []
        for element in document where element.name == "itemref" && element.ancestors.contains("spine") {
            guard let idref = element.attributes["idref"], let href = hrefById[idref],
                  element.attributes["linear"] != "no" else { continue }
            ordered.append(resolve(href))
        }
        if ordered.isEmpty {
            ordered = entries.filter { ["xhtml", "html", "htm"].contains(($0.path as NSString).pathExtension.lowercased()) }
                .map(\.path)
        }
        guard !ordered.isEmpty else { throw Failure.damaged }

        // The book's own table of contents, by chapter file: EPUB 3's nav page, else EPUB 2's NCX. Read only when a
        // chapter's text doesn't open with a heading.
        lazy var contents: [String: String] = {
            let items = document.filter { $0.name == "item" && $0.ancestors.contains("manifest") }
            let nav = items.first { $0.attributes["properties"]?.split(separator: " ").contains("nav") == true }
            let ncx = items.first { $0.attributes["media-type"] == "application/x-dtbncx+xml" }
            for href in [nav, ncx].compactMap({ $0?.attributes["href"] }) {
                let path = resolve(href)
                guard let page = text(path), let elements = EpubXML.elements(page) else { continue }
                let titles = Self.contents(elements, folder: (path as NSString).deletingLastPathComponent)
                if !titles.isEmpty { return titles }
            }
            return [:]
        }()

        var chapters: [Chapter] = []
        var images: [ImageResource] = []
        var imageBytes = 0
        var counted = Set<String>()
        func safeFileName(for path: String) -> String {
            let ext = (path as NSString).pathExtension.lowercased()
            let allowed = ["jpg", "jpeg", "png", "gif", "webp", "svg", "bmp", "avif"]
            let suffix = allowed.contains(ext) ? ext : "png"
            let digest = PluginChecksum.sha256(Data(path.utf8)).prefix(12)
            return "\(digest).\(suffix)"
        }

        for path in ordered {
            // Each chapter's markup and the strings stripped from it are let go before the next one is read.
            let result = autoreleasepool { () -> (chapter: Chapter?, images: [ImageResource])? in
                guard let html = text(path) else { return nil }
                let chapterBase = (path as NSString).deletingLastPathComponent
                let found = imageReferences(in: html)
                var chapterImages: [ImageResource] = []
                var keep: [Bool] = []
                // Resolve against the XHTML's own folder: "Images/a.jpg" in Text/ch1.xhtml is Text/Images/a.jpg,
                // not OEBPS/Images/a.jpg. Fall back to the OPF base for loose books. Only tags whose bytes were
                // actually extracted get a marker, so marker order always matches the `images` array.
                for reference in found {
                    // Sized from the archive's directory: nothing is inflated here, the pictures are read at import.
                    let candidates = [Self.resolve(reference.src, relativeTo: chapterBase), resolve(reference.src)]
                    guard let resolved = candidates.first(where: { path in entries.contains { $0.path == path } }),
                          let entry = entries.first(where: { $0.path == resolved }), entry.size > 0,
                          entry.size <= Limits.epubImage,
                          counted.contains(resolved) || imageBytes + entry.size <= Limits.epubImageTotal
                    else { keep.append(false); continue }
                    if counted.insert(resolved).inserted { imageBytes += entry.size }
                    chapterImages.append(ImageResource(file: safeFileName(for: resolved), source: resolved, alt: reference.alt))
                    keep.append(true)
                }
                // Put one marker paragraph where each extracted image was, then strip tags as before.
                let marked = replacingImages(in: html, keep: keep)
                var paragraphs = plainText(fromHTML: marked)
                guard !paragraphs.isEmpty else { return nil }
                let chapterTitle: String
                // An image marker is one character and must never be taken for the chapter's title.
                if let first = paragraphs.first, !NovelContent.isImageMarker(first),
                   let heading = firstParagraphTitle(in: paragraphs) {
                    chapterTitle = heading
                    paragraphs.removeFirst()
                } else {
                    // Not the file's name: some books scramble those (#10889).
                    chapterTitle = contents[path] ?? L10n.text("Chapter %lld", chapters.count + 1)
                }
                guard !paragraphs.isEmpty else { return nil }
                return (Chapter(title: chapterTitle, paragraphs: paragraphs, images: chapterImages), chapterImages)
            }
            guard let result else { continue }
            if let chapter = result.chapter { chapters.append(chapter) }
            images.append(contentsOf: result.images)
        }
        guard !chapters.isEmpty else { throw Failure.noText }
        // One XHTML file can be the whole book: cut an over-long chapter as a TXT one is (#8735).
        chapters = chapters.flatMap(split)
        if title.isEmpty { title = name }
        var parsed = ParsedBook(format: .epub, title: title, author: author, chapters: chapters,
                                images: images, language: language, identifier: identifier)
        if !images.isEmpty { parsed.pictures = ArchivePictures(data: data, entries: entries, limits: limits) }
        return parsed
    }

    /// The first title a table of contents gives each file: `navPoint`s of an NCX, or the links of a nav page.
    private static func contents(_ elements: [EpubXML.Element], folder: String) -> [String: String] {
        var titles: [String: String] = [:], label = ""
        func take(_ title: String, _ href: String?) {
            let title = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard let href, !title.isEmpty else { return }
            let path = resolve(href, relativeTo: folder)
            if titles[path] == nil { titles[path] = title }
        }
        for element in elements {
            if element.name == "text", element.ancestors.last == "navLabel" { label = element.text }
            else if element.name == "content", element.ancestors.last == "navPoint" { take(label, element.attributes["src"]); label = "" }
            else if element.name == "a", element.ancestors.contains("nav") { take(element.text, element.attributes["href"]) }
        }
        return titles
    }

    /// An `<img>` / `<image>` reference, with the raw `src` and its `alt` text.
    struct ImageReference {
        var src: String
        var alt: String
    }

    /// Finds image tags in XHTML text. EPUBs use `src` on `<img>` and `xlink:href` on SVG `<image>`; both are
    /// accepted, with either quote style and either attribute order. Simple markup never needs a full HTML parser.
    static func imageReferences(in html: String) -> [ImageReference] {
        guard let tag = try? NSRegularExpression(pattern: #"<(?:img|image)\b[^>]*>"#, options: .caseInsensitive),
              let source = try? NSRegularExpression(pattern: #"(?:src|xlink:href|href)\s*=\s*"([^"]*)""#, options: .caseInsensitive),
              let single = try? NSRegularExpression(pattern: #"(?:src|xlink:href|href)\s*=\s*'([^']*)'"#, options: .caseInsensitive),
              let alt = try? NSRegularExpression(pattern: #"alt\s*=\s*"([^"]*)""#, options: .caseInsensitive) else { return [] }
        var result: [ImageReference] = []
        let whole = NSRange(html.startIndex..., in: html)
        for match in tag.matches(in: html, options: [], range: whole) {
            guard let tagRange = Range(match.range, in: html) else { continue }
            let text = String(html[tagRange])
            let tagNS = NSRange(text.startIndex..., in: text)
            let src = source.firstMatch(in: text, options: [], range: tagNS).flatMap { Range($0.range(at: 1), in: text) }
                ?? single.firstMatch(in: text, options: [], range: tagNS).flatMap { Range($0.range(at: 1), in: text) }
            guard let src, !src.isEmpty else { continue }
            let description = alt.firstMatch(in: text, options: [], range: tagNS).flatMap { Range($0.range(at: 1), in: text) }
            result.append(ImageReference(src: String(text[src]), alt: description.map { String(text[$0]) } ?? ""))
        }
        return result
    }

    /// Resolves an image href against the chapter's folder. Kept separate from the OPF `resolve` because an
    /// XHTML page's relative URLs are relative to that page, not to the package document.
    static func resolve(_ href: String, relativeTo base: String) -> String {
        let cleaned = (href.removingPercentEncoding ?? href).components(separatedBy: "#")[0]
        if cleaned.contains("://") { return cleaned }
        var parts: [Substring] = []
        for part in ((base.isEmpty ? "" : base + "/") + cleaned).split(separator: "/") {
            if part == ".." { _ = parts.popLast() } else if part != "." && !part.isEmpty { parts.append(part) }
        }
        return parts.joined(separator: "/")
    }

    /// Replaces each image tag with a marker paragraph when its bytes were extracted, and drops the tag otherwise.
    static func replacingImages(in html: String, keep: [Bool]) -> String {
        var result = html
        let pattern = #"<(?:img|image)\b[^>]*>"#
        var index = 0
        while let range = result.range(of: pattern, options: .regularExpression) {
            let replacement = index < keep.count && keep[index] ? "\n\(NovelContent.imageMarker)\n" : ""
            result.replaceSubrange(range, with: replacement)
            index += 1
        }
        return result
    }

    /// Strips tags, scripts and entities from one XHTML document into readable paragraphs. A small, dependency-free
    /// scanner is enough here: EPUB text is simple markup, and never let a malformed tag abort the whole import.
    static func plainText(fromHTML html: String) -> [String] {
        var source = html
        // Drop head/script/style content, including their bodies.
        for tag in ["script", "style", "head"] {
            source = source.replacingOccurrences(of: #"<\#(tag)\b[^>]*>[\s\S]*?</\#(tag)\s*>"#, with: "", options: .regularExpression)
        }
        // Block tags become line breaks so paragraphs survive.
        source = source.replacingOccurrences(of: #"</?(?:p|div|h[1-6]|li|br|tr|section|article)\b[^>]*>"#, with: "\n", options: .regularExpression)
        source = source.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        var text = source
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
        text = text.replacingOccurrences(of: "&#[0-9]+;", with: "", options: .regularExpression)
        return text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Uses a chapter's first short line as its title when it looks like one, then drops it from the body.
    static func firstParagraphTitle(in paragraphs: [String]) -> String? {
        guard let first = paragraphs.first, first.count <= 60 else { return nil }
        return first
    }

    // MARK: PDF

    /// PDFKit is available on iOS and macOS but not tvOS, so the format is only imported where it exists.
    static func parsePdf(name: String, data: Data) throws -> ParsedBook {
        #if canImport(PDFKit) && !os(tvOS)
        guard let document = PDFDocument(data: data) else { throw Failure.damaged }
        if document.isEncrypted { throw Failure.encrypted }
        let count = document.pageCount
        guard count > 0 else { throw Failure.noText }
        var chapters: [Chapter] = []
        for index in 0..<count {
            // Each page's text and glyph caches are autoreleased: drain them per page, not after the whole book.
            let raw: String = autoreleasepool { document.page(at: index)?.string ?? "" }
            let paragraphs = raw.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !paragraphs.isEmpty else { continue }
            chapters.append(Chapter(title: L10n.text("Page %lld", index + 1), paragraphs: paragraphs))
        }
        guard !chapters.isEmpty else { throw Failure.noText }
        let title = document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String
        let author = document.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String
        return ParsedBook(format: .pdf,
                          title: title?.trimmingCharacters(in: .whitespaces).isEmpty == true ? name : (title ?? name),
                          author: author ?? "", chapters: chapters)
        #else
        throw Failure.pdfUnavailable
        #endif
    }
}

/// The few things an EPUB's container.xml and OPF are read for: every element's local name (prefix dropped),
/// its attributes, its own text and the local names of the elements around it. `XMLDocument` isn't on iOS/tvOS.
private final class EpubXML: NSObject, XMLParserDelegate {
    struct Element {
        var name: String
        var attributes: [String: String]
        var text = ""
        var ancestors: [String]
    }
    private var found: [Element] = []
    private var open: [Int] = []

    /// The elements in document order; nil when nothing could be read. A parse error after some elements keeps
    /// what was read, the way a lenient reader would.
    static func elements(_ text: String) -> [Element]? {
        let reader = EpubXML()
        let parser = XMLParser(data: Data(text.utf8))
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        _ = parser.parse()
        return reader.found.isEmpty ? nil : reader.found
    }

    private static func local(_ name: String) -> String {
        name.split(separator: ":").last.map(String.init) ?? name
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        var attributes: [String: String] = [:]
        for (key, value) in attributeDict { attributes[Self.local(key)] = attributes[Self.local(key)] ?? value }
        found.append(Element(name: Self.local(elementName), attributes: attributes,
                             ancestors: open.map { found[$0].name }))
        open.append(found.count - 1)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        _ = open.popLast()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if let last = open.last { found[last].text += string }
        // A link's text in reading order, whatever it is wrapped in.
        for link in open.dropLast() where found[link].name == "a" { found[link].text += string }
    }
}
