import Foundation

/// A comic archive's table of contents: its files in the archive's order, and what reading them takes.
public struct ComicArchiveIndex: Codable, Hashable, Sendable {
    public enum Format: String, Codable, Sendable { case zip, rar4, rar5, sevenZip }
    public var format: Format
    /// Whether entries must be unpacked in order from the first (a solid RAR, a 7-Zip archive): a page further on
    /// waits until those before it are unpacked.
    public var solid: Bool
    /// Files only; folders are the paths' own.
    public var entries: [ComicArchiveEntry]
    /// RAR: the bytes before the first file's block (its signature and main header), put before one entry's block
    /// so libarchive unpacks that entry alone.
    public var head: Int64 = 0
}

/// A file inside a comic archive.
public struct ComicArchiveEntry: Codable, Hashable, Sendable {
    /// Its path, with `/` between folders.
    public var path: String
    /// Its size unpacked.
    public var size: Int64
    /// Its size as stored.
    var packed: Int64
    /// ZIP: where its local header is. RAR: where its block (header and data) starts.
    var offset: Int64
    /// RAR: where its data starts. ZIP: unknown until the local header is read.
    var dataOffset: Int64?
    /// ZIP: the method number (0 stored, 8 deflated). RAR: 0 stored, 1 compressed. 7-Zip: 1.
    var method: Int
    var encrypted: Bool
    /// Its place among the entries libarchive walks (RAR folders count too).
    var ordinal: Int
    /// ZIP: the name's length in the directory, the same in its local header almost always.
    var nameLength: Int = 0

    public var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    /// Read as the archive stores it, by range, without unpacking.
    var isStored: Bool { method == 0 && !encrypted && packed == size }
}

public enum ComicArchiveError: LocalizedError, Equatable, Sendable {
    case damaged, encrypted, unsupported, notArchive, multiVolume, noImages, noRanges, unreachable, tooLarge, pageTooLarge, solidRar4

    public var errorDescription: String? {
        switch self {
        case .damaged: L10n.text("The archive is damaged.")
        case .encrypted: L10n.text("The archive is protected by a password.")
        case .unsupported: L10n.text("This page is compressed in a way that isn't supported.")
        case .notArchive: L10n.text("This file isn't a ZIP, RAR or 7z archive.")
        case .multiVolume: L10n.text("This archive is split into parts. Join the parts into one file to read it.")
        case .noImages: L10n.text("There are no pictures here to read.")
        case .noRanges: L10n.text("The server can't send part of a file, so this archive can't be read from it.")
        case .unreachable: L10n.text("The file couldn't be reached. Check the connection and try again.")
        case .tooLarge: L10n.text("The archive's table of contents is too large.")
        case .pageTooLarge: L10n.text("The file is larger than %lld MB.", 32)
        case .solidRar4: L10n.text("This is a solid RAR 4 archive, whose compressed pages can't be read here. Repack it as RAR 5, ZIP or CBZ.")
        }
    }
}

/// Names and order of what comic archives and folders hold.
public enum ComicNames {
    public static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "avif", "jxl", "tif", "tiff"]
    public static let archiveExtensions: Set<String> = ["zip", "cbz", "rar", "cbr", "7z", "cb7"]

    public static func isImage(_ name: String) -> Bool { imageExtensions.contains(ext(name)) && !hidden(name) }
    /// A comic added by itself: an archive, or an EPUB, which in a folder of Cloud Files is as likely a novel.
    public static func isComicFile(_ name: String) -> Bool { isArchive(name) || (ext(name) == "epub" && !hidden(name)) }
    public static func isArchive(_ name: String) -> Bool { archiveExtensions.contains(ext(name)) && !hidden(name) }
    static func ext(_ name: String) -> String { (name as NSString).pathExtension.lowercased() }

    /// What a Mac or Windows leaves in archives: resource forks, `__MACOSX`, thumbnails databases, dot files.
    static func hidden(_ path: String) -> Bool {
        path.split(separator: "/").contains { part in
            part.hasPrefix(".") || part == "__MACOSX" || part.lowercased() == "thumbs.db"
        }
    }

    /// Whether `a` comes before `b` in reading order: as Finder sorts, numbers by value, so "第2话" comes before "第10话" and
    /// "page2" before "page10", a folder's files before the next folder's, and full-width digits like the others.
    public static func precedes(_ a: String, _ b: String) -> Bool {
        let left = a.split(separator: "/", omittingEmptySubsequences: true), right = b.split(separator: "/", omittingEmptySubsequences: true)
        for (x, y) in zip(left, right) where x != y {
            let order = String(x).compare(String(y), options: [.numeric, .caseInsensitive, .widthInsensitive], range: nil, locale: Locale(identifier: "en"))
            if order != .orderedSame { return order == .orderedAscending }
            return x < y
        }
        return left.count < right.count
    }

    public static func sorted(_ paths: [String]) -> [String] { paths.sorted(by: precedes) }

    /// A name without its extension, for a volume's title.
    static func title(_ name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        return base.isEmpty ? name : base
    }
}

/// File names stored without saying their encoding: ZIP archives made on Chinese or Japanese Windows (no UTF-8 flag)
/// and RAR 4 archives without Unicode names. The archive's names are read in one encoding, the one they make most
/// sense in: UTF-8 if they all are, else GB 18030 or Shift-JIS by which reads as real Chinese or Japanese text.
enum ComicText {
    enum Encoding: Equatable { case utf8, gb18030, shiftJIS, latin1 }

    static func encoding(_ names: [Data]) -> Encoding {
        let foreign = names.filter { $0.contains { $0 >= 0x80 } }
        if foreign.isEmpty || foreign.allSatisfy({ String(data: $0, encoding: .utf8) != nil }) { return .utf8 }
        let chinese = score(foreign, .gb18030), japanese = score(foreign, .shiftJIS)
        if chinese == nil, japanese == nil { return .latin1 }
        return (japanese ?? .min) > (chinese ?? .min) ? .shiftJIS : .gb18030
    }

    static func decode(_ data: Data, _ encoding: Encoding) -> String {
        let text: String?
        switch encoding {
        case .utf8: text = String(data: data, encoding: .utf8)
        case .gb18030: text = foundation(.GB_18030_2000).flatMap { String(data: data, encoding: $0) }
        case .shiftJIS: text = String(data: data, encoding: .shiftJIS)
        case .latin1: text = nil
        }
        return (text ?? String(data: data, encoding: .isoLatin1) ?? "").replacingOccurrences(of: "\\", with: "/")
    }

    /// How much the names read as text in `encoding`: kana and common Chinese characters count for it, half-width
    /// katakana, private-use and rare characters (what bytes of the other encoding turn into) against. Nil when a name
    /// doesn't decode at all.
    private static func score(_ names: [Data], _ encoding: Encoding) -> Int? {
        var total = 0
        for name in names {
            let text: String?
            switch encoding {
            case .gb18030: text = foundation(.GB_18030_2000).flatMap { String(data: name, encoding: $0) }
            default: text = String(data: name, encoding: .shiftJIS)
            }
            guard let text else { return nil }
            for scalar in text.unicodeScalars {
                switch scalar.value {
                case 0x3040...0x30FF: total += 3
                case 0x4E00...0x9FA5: total += commonHan(scalar.value) ? 2 : 1
                case 0x3000...0x303F, 0xFF01...0xFF5E: total += 1
                case 0xFF61...0xFF9F: total -= 3
                case 0xE000...0xF8FF, 0x3400...0x4DBF, 0x20000...: total -= 3
                case 0x80...0x2FFF: total -= 1
                default: break
                }
            }
        }
        return total
    }

    /// The characters comic names use all the time: chapter and volume words and numerals.
    private static func commonHan(_ value: UInt32) -> Bool {
        "第话話卷巻集章回部上中下一二三四五六七八九十百番外篇完结結漫画彩色版".unicodeScalars.contains { $0.value == value }
    }

    private static func foundation(_ encoding: CFStringEncodings) -> String.Encoding? {
        let value = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue))
        return value == UInt(kCFStringEncodingInvalidId) ? nil : String.Encoding(rawValue: value)
    }
}

/// Little-endian numbers in archive headers.
extension Data {
    func le16(_ at: Int) -> UInt16 {
        guard at >= 0, at + 2 <= count else { return 0 }
        let base = startIndex + at
        return UInt16(self[base]) | UInt16(self[base + 1]) << 8
    }
    func le32(_ at: Int) -> UInt32 {
        guard at >= 0, at + 4 <= count else { return 0 }
        let base = startIndex + at
        return UInt32(self[base]) | UInt32(self[base + 1]) << 8 | UInt32(self[base + 2]) << 16 | UInt32(self[base + 3]) << 24
    }
    func le64(_ at: Int) -> UInt64 { UInt64(le32(at)) | UInt64(le32(at + 4)) << 32 }
    func byte(_ at: Int) -> UInt8 { at >= 0 && at < count ? self[startIndex + at] : 0 }
    func bytes(_ at: Int, _ length: Int) -> Data {
        guard at >= 0, length >= 0, at + length <= count else { return Data() }
        return subdata(in: startIndex + at..<startIndex + at + length)
    }
}
