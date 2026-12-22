import SwiftUI
import CoreText
import os
import TVCore
#if os(macOS)
import AppKit
typealias NovelPlatformFont = NSFont
typealias NovelPlatformColor = NSColor
#else
import UIKit
typealias NovelPlatformFont = UIFont
typealias NovelPlatformColor = UIColor
#endif

/// How a chapter is set: the type, its colour and the space around lines and paragraphs.
struct NovelTypeStyle: Hashable {
    var fontSize: Double
    var lineHeight: Double
    var font: NovelFontChoice
    var text: Color
    /// Bumped when a downloaded font arrives, so pages set in the fallback are set again.
    var fontsReady: Int
    /// Space after each paragraph, as a multiple of the font size (#1430).
    var paragraphSpacing: Double = Self.standardParagraphSpacing
    /// The script the chapters were converted to (#1007): not used in setting the text, but a change sets the pages again.
    var script: NovelScript = .original
    /// Quoted dialogue highlighting: carried in the style so a change rebuilds every chapter's pages.
    var dialogue: NovelDialogueHighlight.Style = .current

    static let standardParagraphSpacing = 0.4

    func bodyFont() -> NovelPlatformFont { font.platformFont(size: fontSize, bold: false) }
    func headingFont() -> NovelPlatformFont { font.platformFont(size: fontSize * 1.45, bold: true) }

    /// A chapter as attributed text: a chapter opening set as books print it ("第一章" small and spaced above the
    /// title, centred, a short rule under it, with air above), then the paragraphs, justified, each first line
    /// indented two characters, on a fixed line pitch so every page has the same rhythm.
    /// `decoded` gives an imported illustration, already decoded, by its file name, and `fit` the room one picture may
    /// take: a page's column, so a tall picture is scaled down to fit one page (#6931). Source books have no
    /// pictures, so the defaults keep every other caller unchanged.
    func text(_ content: NovelContent, decoded: ((String) -> CGImage?)? = nil, size: ((String) -> CGSize?)? = nil, fit: CGSize? = nil) -> NSAttributedString {
        let body = bodyFont()
        let color = NovelPlatformColor(text)
        let result = NSMutableAttributedString()
        let opening = Self.opening(content.title)
        let air = fontSize * 4.2

        func centred(_ size: CGFloat, before: CGFloat, after: CGFloat, pitch: CGFloat) -> NSMutableParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.lineBreakMode = .byWordWrapping
            style.minimumLineHeight = pitch
            style.maximumLineHeight = pitch
            style.paragraphSpacingBefore = before
            style.paragraphSpacing = after
            return style
        }
        // TextKit drops the space before a text's first paragraph, so the air above the opening is an empty line.
        result.append(NSAttributedString(string: "\n", attributes: [
            .font: body, .paragraphStyle: centred(body.pointSize, before: 0, after: 0, pitch: air),
        ]))
        if let kicker = opening.kicker {
            let small = font.platformFont(size: fontSize * 0.92, bold: false)
            result.append(NSAttributedString(string: kicker + "\n", attributes: [
                .font: small, .foregroundColor: color.withAlphaComponent(0.6), .kern: fontSize * 0.3,
                .paragraphStyle: centred(small.pointSize, before: 0, after: fontSize * 0.5, pitch: small.pointSize * 1.5),
            ]))
        }
        let heading = headingFont()
        let pitch = heading.pointSize * 1.35
        result.append(NSAttributedString(string: opening.title + "\n", attributes: [
            .font: heading, .foregroundColor: color, .kern: fontSize * 0.08,
            .paragraphStyle: centred(heading.pointSize, before: 0, after: fontSize * 0.7, pitch: pitch),
            .baselineOffset: (pitch - heading.lineHeightValue) / 2,
        ]))
        let rule = font.platformFont(size: fontSize * 0.7, bold: false)
        result.append(NSAttributedString(string: Self.rule + "\n", attributes: [
            .font: rule, .foregroundColor: color.withAlphaComponent(0.3),
            .paragraphStyle: centred(rule.pointSize, before: 0, after: fontSize * 2.4, pitch: rule.pointSize * 1.4),
        ]))

        let line = fontSize * lineHeight
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .justified
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.firstLineHeadIndent = fontSize * 2
        paragraph.minimumLineHeight = line
        paragraph.maximumLineHeight = line
        paragraph.paragraphSpacing = fontSize * paragraphSpacing
        paragraph.hyphenationFactor = 0.8
        let bodyStart = result.length
        let bodyAttributes: [NSAttributedString.Key: Any] = [
            .font: body, .foregroundColor: color, .paragraphStyle: paragraph,
            .baselineOffset: (line - body.lineHeightValue) / 2,
        ]
        // Build the body paragraph by paragraph. An illustration marker becomes an attachment with the same
        // single-character length, so every offset used for bookmarks and read-aloud stays aligned with the
        // scroll layout. Images are drawn centred, capped at the column width and capped in height to a screen.
        var imageIndex = 0
        let paragraphs = Self.paragraphs(content)
        for (offset, item) in paragraphs.enumerated() {
            if offset > 0 { result.append(NSAttributedString(string: "\n", attributes: bodyAttributes)) }
            if NovelContent.isImageMarker(item), let images = content.images, imageIndex < images.count {
                let image = images[imageIndex]
                imageIndex += 1
                // Inside the column with a line's room to spare, so the picture always fits one page.
                let room = fit.map { CGSize(width: max(1, $0.width - 2), height: max(fontSize * 2, $0.height * 0.92 - fontSize * 2)) }
                    ?? CGSize(width: fontSize * 24, height: fontSize * 24 * 1.6)
                let picture = decoded?(image.file)
                if let attachment = Self.imageAttachment(picture, size: size?(image.file), fit: room) {
                    let centred = NSMutableParagraphStyle()
                    centred.alignment = .center
                    centred.lineBreakMode = .byWordWrapping
                    let drawn = NSMutableAttributedString(attachment: attachment)
                    drawn.addAttributes([.paragraphStyle: centred, .font: body], range: NSRange(location: 0, length: 1))
                    result.append(drawn)
                    continue
                }
                // No bytes to draw: keep the single marker character so offsets still match the scroll layout.
                let centred = NSMutableParagraphStyle()
                centred.alignment = .center
                result.append(NSAttributedString(string: item, attributes: [
                    .font: body, .foregroundColor: color.withAlphaComponent(0.4), .paragraphStyle: centred,
                ]))
                continue
            }
            result.append(NSAttributedString(string: item, attributes: bodyAttributes))
        }
        if dialogue.enabled {
            Self.highlightDialogue(in: result, from: bodyStart, style: dialogue)
        }
        return result
    }

    /// One imported illustration as a TextKit attachment scaled down to fit `fit`. A picture that isn't decoded now
    /// but whose `size` is known leaves its room empty, so nothing moves when it is back.
    static func imageAttachment(_ picture: CGImage?, size known: CGSize? = nil, fit: CGSize) -> NSTextAttachment? {
        guard let size = picture.map({ CGSize(width: $0.width, height: $0.height) }) ?? known,
              size.width > 0, size.height > 0 else { return nil }
        #if os(macOS)
        let image = picture.map { NSImage(cgImage: $0, size: size) } ?? NSImage(size: size)
        #else
        let image = picture.map { UIImage(cgImage: $0) } ?? UIImage()
        #endif
        let scale = min(1, fit.width / size.width, fit.height / size.height)
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
        return attachment
    }

    /// Colours quoted dialogue without touching the text or its paragraph layout: only `.foregroundColor` is set,
    /// over the exact character ranges the detector returns. Both paged and scroll readers share the rule and palette.
    static func highlightDialogue(in text: NSMutableAttributedString, from start: Int,
                                  style: NovelDialogueHighlight.Style) {
        // Ranges are found in the text after `start` (the body, not the heading before it) and shifted back by it.
        let whole = text.string as NSString
        guard start >= 0, start < whole.length else { return }
        let body = whole.substring(from: start) as NSString
        for range in NovelDialogueHighlight.ranges(in: body) {
            let local = NSRange(location: start + range.location, length: range.length)
            switch style.mode {
            case .single:
                if let c = NovelDialogueHighlight.color(at: 0, palette: style.colors) {
                    text.addAttribute(.foregroundColor, value: NovelPlatformColor(red: c.r, green: c.g, blue: c.b, alpha: 1), range: local)
                }
            case .gradient:
                // One colour per character keeps the gradient tight to the dialogue without touching its glyphs.
                let count = max(1, range.length)
                for k in 0..<count {
                    let fraction = count == 1 ? 0 : Double(k) / Double(count - 1)
                    if let c = NovelDialogueHighlight.color(at: fraction, palette: style.colors) {
                        text.addAttribute(.foregroundColor,
                                          value: NovelPlatformColor(red: c.r, green: c.g, blue: c.b, alpha: 1),
                                          range: NSRange(location: local.location + k, length: 1))
                    }
                }
            }
        }
    }

    private static let rule = "\u{2014}\u{2014}"

    nonisolated(unsafe) private static let openingPattern = try! NSRegularExpression(
        pattern: #"^(第[0-9０-９〇零一二三四五六七八九十百千万两壹贰叁肆伍陆柒捌玖拾佰仟]+[章节回卷集部篇话])[\s:：、.．·\-—_]*(.+)$"#)

    /// "第一章：海洋时代" as ("第一章", "海洋时代"); a title without a chapter number stays whole.
    static func opening(_ title: String) -> (kicker: String?, title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = openingPattern.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
              let kicker = Range(match.range(at: 1), in: title), let rest = Range(match.range(at: 2), in: title) else {
            return (nil, title)
        }
        return (String(title[kicker]), String(title[rest]))
    }

    /// The chapter's paragraphs without the indents and blank lines sites put in, and without a first line that only
    /// repeats the title.
    static func paragraphs(_ content: NovelContent) -> [String] {
        var paragraphs = content.paragraphs
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{3000}\u{00A0}"))) }
            .filter { !$0.isEmpty }
        if let first = paragraphs.first, NovelChapterTitle.key(first) == NovelChapterTitle.key(content.title) { paragraphs.removeFirst() }
        return paragraphs
    }

    /// The length of `text(content)`, which does not depend on the style: positions are kept as a share of it.
    static func length(_ content: NovelContent) -> Int {
        let opening = opening(content.title)
        var length = 1 + (opening.title as NSString).length + 1 + (rule as NSString).length + 1
        if let kicker = opening.kicker { length += (kicker as NSString).length + 1 }
        return length + (paragraphs(content).joined(separator: "\n") as NSString).length
    }
}

private extension NovelPlatformFont {
    var lineHeightValue: CGFloat {
        #if os(macOS)
        ascender - descender + leading
        #else
        lineHeight
        #endif
    }
}

/// The reader's typefaces. Songti and Kaiti come with macOS; iPhone, iPad and Apple TV download them from Apple the
/// first time they are picked, setting the text in the system font until they arrive.
/// Custom is a font file the reader added (`NovelFonts.importFont`); with none on this device it sets the text in the
/// system font.
enum NovelFontChoice: String, CaseIterable, Identifiable {
    case system, songti, kaiti, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: L10n.text("System")
        case .songti: L10n.text("Songti")
        case .kaiti: L10n.text("Kaiti")
        case .custom: L10n.text("Custom")
        }
    }
    fileprivate func postScriptName(bold: Bool) -> String? {
        switch self {
        case .system: nil
        case .songti: bold ? "STSongti-SC-Bold" : "STSongti-SC-Regular"
        case .kaiti: bold ? "STKaitiSC-Bold" : "STKaitiSC-Regular"
        case .custom: NovelFonts.registeredName
        }
    }

    func platformFont(size: Double, bold: Bool) -> NovelPlatformFont {
        if let name = postScriptName(bold: bold), let font = NovelPlatformFont(name: name, size: size) { return font }
        if bold, let name = postScriptName(bold: false), let font = NovelPlatformFont(name: name, size: size) { return font }
        return NovelPlatformFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
    }

    /// The face for SwiftUI text, such as the scroll layout and the font buttons.
    func font(size: Double, bold: Bool = false) -> Font { Font(platformFont(size: size, bold: bold) as CTFont) }

    var isInstalled: Bool {
        guard let name = postScriptName(bold: false) else { return true }
        return NovelPlatformFont(name: name, size: 12) != nil
    }
}

/// Downloads the system's optional Chinese book faces on demand, and keeps the font the reader added from a file.
@MainActor @Observable final class NovelFonts {
    static let shared = NovelFonts()
    /// Changes as each font arrives.
    private(set) var generation = 0
    private(set) var downloading: Set<NovelFontChoice> = []
    /// The reader's own font (#5081), while it is registered: its PostScript name and its file in `customFolder`.
    private(set) var custom: (name: String, file: URL)?
    /// The name alone, for `NovelFontChoice.postScriptName`, which isn't tied to the main actor.
    nonisolated private static let nameLock = OSAllocatedUnfairLock<String?>(initialState: nil)
    nonisolated static var registeredName: String? { nameLock.withLock { $0 } }
    private var importing = false
    var hasCustomFont: Bool { custom != nil }

    /// One defaults value, [PostScript name, file name], so the two are never saved apart.
    private static let customKey = "novel.customFont"
    /// Beside the shelf, not in Documents: the Files app shows that folder, and on the Mac it is the user's own.
    private static var customFolder: URL { NovelLibrary.root.appending(path: "Fonts", directoryHint: .isDirectory) }

    init() { registerSaved() }

    private func setCustom(_ value: (name: String, file: URL)?) {
        custom = value
        Self.nameLock.withLock { $0 = value?.name }
        generation += 1
    }

    /// The saved font, registered again: a registration lasts as long as the process. A record whose file is gone is
    /// forgotten and the reader sets its text in the system font; so is any file left by an import that was cut short.
    private func registerSaved() {
        let saved = UserDefaults.standard.stringArray(forKey: Self.customKey).flatMap { $0.count == 2 ? $0 : nil }
        let name = saved.map { ($0[1] as NSString).lastPathComponent }
        for file in (try? FileManager.default.contentsOfDirectory(at: Self.customFolder, includingPropertiesForKeys: nil)) ?? []
        where file.lastPathComponent != name {
            try? FileManager.default.removeItem(at: file)
        }
        guard let saved, let name else { return }
        let file = Self.customFolder.appending(path: name)
        guard FileManager.default.fileExists(atPath: file.path) else {
            UserDefaults.standard.removeObject(forKey: Self.customKey)
            return
        }
        guard CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil) else { return }
        setCustom((saved[0], file))
    }

    /// Makes a font file the reader's own (#5081), in place of the one before: a TrueType or OpenType font or a
    /// collection (.ttf, .otf, .ttc) of up to 64 MB, copied into the app's folder. The file is read, checked and
    /// copied off the main actor. False when it isn't a font the system can use; nothing changes then.
    func importFont(_ url: URL) async -> Bool {
        guard !importing else { return false }
        importing = true
        defer { importing = false }
        let folder = Self.customFolder
        let copied = await Task.detached(priority: .userInitiated) { () -> (name: String, file: URL)? in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let limit = 64 << 20
            guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= limit,
                  let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count >= 12, data.count <= limit else { return nil }
            let ext: String
            switch [UInt8](data.prefix(4)) {
            case [0, 1, 0, 0], Array("true".utf8): ext = "ttf"
            case Array("OTTO".utf8): ext = "otf"
            case Array("ttcf".utf8): ext = "ttc"
            default: return nil
            }
            // The file's first face names it; a collection registers all of its faces.
            guard let faces = CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor], let face = faces.first,
                  let name = CTFontDescriptorCopyAttribute(face, kCTFontNameAttribute) as? String, !name.isEmpty else { return nil }
            let file = folder.appending(path: "\(UUID().uuidString).\(ext)")
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
            } catch { return nil }
            return (name, file)
        }.value
        guard let copied else { return false }
        let old = custom
        // The font before goes first: two files can't be registered under one name.
        if let old { CTFontManagerUnregisterFontsForURL(old.file as CFURL, .process, nil) }
        guard CTFontManagerRegisterFontsForURL(copied.file as CFURL, .process, nil) else {
            try? FileManager.default.removeItem(at: copied.file)
            if let old { CTFontManagerRegisterFontsForURL(old.file as CFURL, .process, nil) }
            return false
        }
        UserDefaults.standard.set([copied.name, copied.file.lastPathComponent], forKey: Self.customKey)
        if let old { try? FileManager.default.removeItem(at: old.file) }
        setCustom(copied)
        return true
    }

    func removeCustomFont() {
        guard let old = custom, !importing else { return }
        CTFontManagerUnregisterFontsForURL(old.file as CFURL, .process, nil)
        try? FileManager.default.removeItem(at: old.file)
        UserDefaults.standard.removeObject(forKey: Self.customKey)
        setCustom(nil)
    }

    func prepare(_ choice: NovelFontChoice) {
        guard choice != .custom, !choice.isInstalled, !downloading.contains(choice) else { return }
        let names = [choice.postScriptName(bold: false), choice.postScriptName(bold: true)].compactMap { $0 }
        downloading.insert(choice)
        let descriptors = names.map { CTFontDescriptorCreateWithNameAndSize($0 as CFString, 0) } as CFArray
        CTFontDescriptorMatchFontDescriptorsWithProgressHandler(descriptors, nil) { state, _ in
            switch state {
            case .didFinish:
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        NovelFonts.shared.downloading.remove(choice)
                        NovelFonts.shared.generation += 1
                    }
                }
            default: break
            }
            return true
        }
    }
}

/// A chapter laid out in columns of one size, for the page layout. Each column is a TextKit text container, so a page
/// shows exactly the lines that fit and the next page starts at the next line.
@MainActor final class NovelPages {
    let chapter: Int
    let length: Int
    let columns: Int
    private let storage: NSTextStorage
    private let manager = NSLayoutManager()
    private var containers: [NSTextContainer] = []
    /// The first character of each column.
    private var starts: [Int] = []

    init(chapter: Int, text: NSAttributedString, column: CGSize, columns: Int) {
        self.chapter = chapter
        self.columns = max(1, columns)
        length = text.length
        storage = NSTextStorage(attributedString: text)
        manager.allowsNonContiguousLayout = false
        manager.usesFontLeading = false
        storage.addLayoutManager(manager)
        let glyphs = manager.numberOfGlyphs
        while containers.count < 4000 {
            let container = NSTextContainer(size: column)
            container.lineFragmentPadding = 0
            manager.addTextContainer(container)
            let range = manager.glyphRange(for: container)
            if range.length == 0, !containers.isEmpty { manager.removeTextContainer(at: containers.count); break }
            containers.append(container)
            starts.append(manager.characterIndexForGlyph(at: range.location))
            if NSMaxRange(range) >= glyphs { break }
        }
    }

    /// Screens (one column, or two side by side on wide screens).
    var spreadCount: Int { max(1, (containers.count + columns - 1) / columns) }
    func spread(containing location: Int) -> Int {
        let column = (starts.lastIndex { $0 <= location }) ?? 0
        return min(spreadCount - 1, column / columns)
    }
    func location(ofSpread spread: Int) -> Int {
        let column = min(max(0, spread * columns), starts.count - 1)
        return starts.isEmpty ? 0 : starts[column]
    }
    func hasColumn(_ index: Int) -> Bool { containers.indices.contains(index) }

    /// Draws one column with its top-left corner at `origin`, in a flipped context, with the sentence being read
    /// aloud (`highlight`, characters of the chapter's set text) marked behind the type.
    func draw(column index: Int, at origin: CGPoint, highlight: NSRange? = nil, color: NovelPlatformColor? = nil) {
        guard containers.indices.contains(index) else { return }
        let range = manager.glyphRange(for: containers[index])
        manager.drawBackground(forGlyphRange: range, at: origin)
        if let highlight, let color { drawHighlight(highlight, column: index, at: origin, color: color) }
        manager.drawGlyphs(forGlyphRange: range, at: origin)
    }

    /// One rounded band per line behind `characters` where they fall in the column, as tall as the type (not the whole
    /// line pitch, which would run the bands of two lines together).
    private func drawHighlight(_ characters: NSRange, column index: Int, at origin: CGPoint, color: NovelPlatformColor) {
        let container = containers[index]
        let glyphs = manager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
        let shown = NSIntersectionRange(glyphs, manager.glyphRange(for: container))
        guard shown.length > 0 else { return }
        color.setFill()
        manager.enumerateLineFragments(forGlyphRange: shown) { rect, _, lineContainer, lineGlyphs, _ in
            guard lineContainer === container else { return }
            let part = NSIntersectionRange(lineGlyphs, shown)
            guard part.length > 0 else { return }
            let box = self.manager.boundingRect(forGlyphRange: part, in: container)
            let character = self.manager.characterIndexForGlyph(at: part.location)
            let size = (self.storage.attribute(.font, at: character, effectiveRange: nil) as? NovelPlatformFont)?.pointSize ?? 17
            let style = self.storage.attribute(.paragraphStyle, at: character, effectiveRange: nil) as? NSParagraphStyle
            // Lines have a fixed pitch with the type centred in it (`NovelTypeStyle.text`); the last line of a
            // paragraph is taller by the paragraph's spacing, below the type.
            let pitch = (style?.maximumLineHeight ?? 0) > 0 ? style!.maximumLineHeight : rect.height
            let band = min(pitch, size * 1.34)
            let pad = size * 0.1
            let frame = CGRect(x: origin.x + box.minX - pad, y: origin.y + rect.minY + (pitch - band) / 2,
                               width: box.width + pad * 2, height: band)
            #if os(macOS)
            NSBezierPath(roundedRect: frame, xRadius: size * 0.16, yRadius: size * 0.16).fill()
            #else
            UIBezierPath(roundedRect: frame, cornerRadius: size * 0.16).fill()
            #endif
        }
    }

    /// The character at `point` (in the column's own coordinates) of column `index`: where a press starts Read Aloud.
    func characterIndex(column index: Int, at point: CGPoint) -> Int? {
        guard containers.indices.contains(index) else { return nil }
        let container = containers[index]
        let range = manager.glyphRange(for: container)
        guard range.length > 0 else { return nil }
        var fraction: CGFloat = 0
        let glyph = manager.glyphIndex(for: point, in: container, fractionOfDistanceThroughGlyph: &fraction)
        return manager.characterIndexForGlyph(at: min(max(glyph, range.location), NSMaxRange(range) - 1))
    }
}

/// One column of a chapter, drawn by TextKit.
struct NovelColumn: View {
    let pages: NovelPages
    let index: Int
    /// The sentence being read aloud, in the chapter's set text, and its colour.
    var highlight: NSRange?
    var highlightColor: Color = .clear
    var body: some View { NovelColumnCanvas(pages: pages, index: index, highlight: highlight, color: NovelPlatformColor(highlightColor)) }
}

#if os(macOS)
private struct NovelColumnCanvas: NSViewRepresentable {
    let pages: NovelPages
    let index: Int
    let highlight: NSRange?
    let color: NSColor
    func makeNSView(context: Context) -> ColumnView { ColumnView() }
    func updateNSView(_ view: ColumnView, context: Context) {
        if view.pages !== pages || view.index != index || view.highlight != highlight || view.color != color {
            view.pages = pages; view.index = index; view.highlight = highlight; view.color = color; view.needsDisplay = true
        }
    }
    final class ColumnView: NSView {
        var pages: NovelPages?
        var index = 0
        var highlight: NSRange?
        var color: NSColor = .clear
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            MainActor.assumeIsolated { pages?.draw(column: index, at: .zero, highlight: highlight, color: color) }
        }
    }
}
#else
private struct NovelColumnCanvas: UIViewRepresentable {
    let pages: NovelPages
    let index: Int
    let highlight: NSRange?
    let color: UIColor
    func makeUIView(context: Context) -> ColumnView {
        let view = ColumnView()
        view.isOpaque = false
        view.backgroundColor = .clear
        view.contentMode = .redraw
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: ColumnView, context: Context) {
        if view.pages !== pages || view.index != index || view.highlight != highlight || view.color != color {
            view.pages = pages; view.index = index; view.highlight = highlight; view.color = color; view.setNeedsDisplay()
        }
    }
    final class ColumnView: UIView {
        var pages: NovelPages?
        var index = 0
        var highlight: NSRange?
        var color: UIColor = .clear
        override func draw(_ rect: CGRect) {
            MainActor.assumeIsolated { pages?.draw(column: index, at: .zero, highlight: highlight, color: color) }
        }
    }
}
#endif


/// Chapter pictures, an imported EPUB's (#6931) or a source's illustrations (#3584), decoded off the main thread and
/// kept downsampled in a bounded cache, so the readers only look them up: the paged layout, the iPhone's rows and the scroll view never decode on the main thread.
enum NovelIllustrations {
    private final class Box: @unchecked Sendable {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }
    /// About a screenful of pictures at most; NSCache lets them go under memory pressure.
    nonisolated(unsafe) private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    /// The size each picture was decoded at, kept after the picture itself is let go: the cache is emptied when the
    /// app goes to the background, and a chapter may hold more pictures than it has room for (#7439).
    private static let sizes = OSAllocatedUnfairLock<[String: CGSize]>(initialState: [:])
    /// The longest side a picture is decoded at: sharp on a phone's or a TV's width, small beside a full scan.
    static let maxPixels = 1_400
    /// The longest side for the pictures of a chapter with many of them (`prepare`).
    private static let limits = OSAllocatedUnfairLock<[String: Int]>(initialState: [:])

    private static func key(_ book: NovelBook, _ file: String) -> NSString { (book.url + "|" + file) as NSString }

    static func cached(_ book: NovelBook, file: String) -> CGImage? { cache.object(forKey: key(book, file))?.image }

    static func size(_ book: NovelBook, file: String) -> CGSize? {
        let key = key(book, file) as String
        return sizes.withLock { $0[key] }
    }

    /// Reads and decodes one picture, downsampled, on the calling thread: call it off the main thread.
    static func decode(_ book: NovelBook, file: String) -> CGImage? {
        if let hit = cached(book, file: file) { return hit }
        return autoreleasepool {
            guard let data = NovelLibrary.imageData(book, file: file),
                  let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let name = key(book, file) as String
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: limits.withLock { $0[name] } ?? maxPixels,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            cache.setObject(Box(image), forKey: key(book, file), cost: image.bytesPerRow * image.height)
            let size = CGSize(width: image.width, height: image.height)
            sizes.withLock { $0[name] = size }
            return image
        }
    }

    /// Decodes a chapter's pictures off the main thread before it is laid out. A source's illustrations (#3584) are
    /// downloaded first, but a slow site holds the text back a few seconds at most: the answer is then the rest of
    /// the work, after which the chapter can be laid out again with its pictures. Nil when nothing is left to do.
    static func prepare(_ book: NovelBook, _ content: NovelContent) async -> Task<Void, Never>? {
        guard let images = content.images, !images.isEmpty else { return nil }
        // Pages hold all their chapter's pictures at once, so one with many draws them smaller.
        if images.count > 8 {
            let limit = max(600, Int(Double(maxPixels) * (8 / Double(images.count)).squareRoot()))
            let keys = images.map { key(book, $0.file) as String }
            limits.withLock { limits in for key in keys { limits[key] = limit } }
        }
        func decodeAll() async {
            await Task.detached(priority: .userInitiated) {
                for image in images { _ = decode(book, file: image.file) }
            }.value
        }
        if NovelLibrary.hasImages(book, images) { await decodeAll(); return nil }
        let download = Task { await NovelLibrary.fetchImages(book, images) }
        let (finished, signal) = AsyncStream.makeStream(of: Bool.self)
        Task { await download.value; signal.yield(true); signal.finish() }
        let timer = Task { try? await Task.sleep(for: .seconds(4)); signal.yield(false); signal.finish() }
        let inTime = await finished.first { _ in true } ?? false
        timer.cancel()
        await decodeAll()
        guard !inTime else { return nil }
        return Task { await download.value; await decodeAll() }
    }

    /// One illustration downloaded, unless it is here, and decoded.
    static func fetch(_ book: NovelBook, _ image: NovelContentImage) async -> CGImage? {
        await NovelLibrary.fetchImage(book, image)
        return await Task.detached(priority: .userInitiated) { decode(book, file: image.file) }.value
    }

    /// The pictures named, decoded off the main thread and held by the caller, whatever the cache keeps of them.
    static func pictures(_ book: NovelBook, files: [String]) async -> [String: CGImage] {
        await Task.detached(priority: .userInitiated) {
            var pictures: [String: CGImage] = [:]
            for file in files { pictures[file] = decode(book, file: file) }
            return pictures
        }.value
    }
}
