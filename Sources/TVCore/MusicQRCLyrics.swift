import Foundation
import zlib

extension QQMusicCatalog {
    /// The native lyric method uses the numeric song ID; the public catalog stores a MID.
    func qrcLyrics(songID: String) async throws -> MusicLyrics? {
        let numericID: Int
        if let value = Int(songID), value > 0 {
            numericID = value
        } else {
            let details = try await lyricJSON([
                "songinfo": ["module": "music.pf_song_detail_svr", "method": "get_song_detail_yqq",
                             "param": ["song_mid": songID]],
            ])
            guard details["code"]?.int == 0, details[path: "songinfo", "code"]?.int == 0,
                  let song = details[path: "songinfo", "data", "track_info"], song["mid"]?.string == songID,
                  let value = song["id"]?.int, value > 0 else { return nil }
            numericID = value
        }
        try Task.checkCancellation()
        // qrc=1 requests the original word timeline, not the web player's line-only LRC.
        let json = try await lyricJSON([
            "comm": ["ct": 11, "cv": "1003006", "uin": "0"],
            "lyric": ["module": "music.musichallSong.PlayLyricInfo", "method": "GetPlayLyricInfo",
                      "param": ["songID": numericID, "songName": "", "singerName": "", "albumName": "",
                                "interval": 0, "crypt": 1, "qrc": 1, "trans": 1, "roma": 1, "type": 0,
                                "lrc_t": 0, "qrc_t": 0, "trans_t": 0, "roma_t": 0]],
        ])
        try Task.checkCancellation()
        guard json["code"]?.int == 0, json[path: "lyric", "code"]?.int == 0,
              let data = json[path: "lyric", "data"], data["songID"]?.int == numericID else { return nil }
        return Self.parseNativeLyrics(data)
    }

    private func lyricJSON(_ body: [String: Any]) async throws -> JSONValue {
        let data = try JSONSerialization.data(withJSONObject: body)
        let url = MusicHTTP.url("https://u.y.qq.com/cgi-bin/musicu.fcg", [("data", String(decoding: data, as: UTF8.self))])
        return try await MusicHTTP.json(transport, MusicHTTP.request(url, timeout: Self.timeout,
            headers: ["Referer": "https://y.qq.com/"]), timeout: Self.timeout)
    }

    static func parseNativeLyrics(_ data: JSONValue) -> MusicLyrics? {
        guard let crypt = data["crypt"]?.int, crypt == 0 || crypt == 1 else { return nil }
        func decoded(_ field: String) -> String? {
            guard let text = data[field]?.string, !text.isEmpty else { return nil }
            return crypt == 1 ? MusicQRCDecoder.decode(text) : (text.utf8.count <= MusicQRCDecoder.textLimit ? text : nil)
        }
        guard let original = decoded("lyric") else { return nil }
        return (MusicLyrics.parseQRC(original, platform: .qq) ?? MusicLyrics.parse(original, platform: .qq))?
            .addingTranslation(decoded("trans")).addingRomanization(decoded("roma"))
    }
}

extension MusicLyrics {
    /// QQ QRC records absolute line and word starts in milliseconds: text(start,duration).
    public static func parseQRC(_ text: String, platform: MusicPlatform) -> MusicLyrics? {
        guard text.utf8.count <= MusicQRCDecoder.textLimit,
              !text.localizedCaseInsensitiveContains("<!DOCTYPE"),
              !text.localizedCaseInsensitiveContains("<!ENTITY") else { return nil }
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        let rows: [String]
        if body.hasPrefix("<") {
            let reader = MusicQRCReader()
            let parser = XMLParser(data: Data(body.utf8))
            parser.shouldResolveExternalEntities = false
            parser.delegate = reader
            guard parser.parse(), !reader.failed, let payload = reader.payload else { return nil }
            body = payload
            // Literal newlines in LyricContent are normalized by XMLParser. Headers retain the boundaries.
            let ns = body as NSString
            let headers = qrcHeader.matches(in: body, range: NSRange(location: 0, length: ns.length))
            rows = headers.enumerated().map { index, match in
                let end = index + 1 < headers.count ? headers[index + 1].range.location : ns.length
                return ns.substring(with: NSRange(location: match.range.location, length: end - match.range.location))
            }
        } else {
            rows = body.components(separatedBy: .newlines)
        }
        var lines: [MusicLyricLine] = []
        // One bad line must not cost the whole song its word timing: a word that merely crosses the
        // line's edge is clamped into it, and a line that cannot be read is skipped on its own.
        // Malformed timing hidden in the text still refuses the document (below), as before.
        lineLoop: for raw in rows {
            let row = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if row.isEmpty { continue }
            let ns = row as NSString
            let range = NSRange(location: 0, length: ns.length)
            if qrcMetadata.firstMatch(in: row, range: range) != nil { continue }
            guard let header = qrcLine.firstMatch(in: row, range: range),
                  let start = Double(ns.substring(with: header.range(at: 1))),
                  let duration = Double(ns.substring(with: header.range(at: 2))),
                  start.isFinite, duration.isFinite, (start + duration).isFinite else { continue }
            if duration == 0 { continue }
            let matches = qrcWord.matches(in: row, range: NSRange(location: header.range.length, length: ns.length - header.range.length))
            if matches.isEmpty {
                // Translation/romanization QRC can have line timing alone. Keep it without inventing words.
                let sung = ns.substring(from: header.range.length).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !sung.isEmpty, !sung.contains(where: { $0 == "(" || $0 == ")" }) else { continue }
                lines.append(MusicLyricLine(time: start / 1000, text: sung, endTime: (start + duration) / 1000))
                continue
            }
            var cursor = header.range.length, pending = ""
            var words: [MusicLyricWord] = []
            var previousStart: Double?
            for match in matches {
                guard let begin = Double(ns.substring(with: match.range(at: 1))),
                      let length = Double(ns.substring(with: match.range(at: 2))),
                      begin.isFinite, length.isFinite, (begin + length).isFinite,
                      previousStart.map({ begin >= $0 }) ?? true else { continue lineLoop }
                let token = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                // Unsigned markers were consumed above; a numeric tuple left in the text is malformed.
                // Check before zero-duration punctuation can hide it in pending text. Ordinary parentheses stay.
                guard qrcTimingPrefix.firstMatch(in: token, range: NSRange(token.startIndex..., in: token)) == nil else { return nil }
                // Clamp into the line: providers round a word's end a millisecond past the line's, or
                // start the first word just before it. A sung word wholly outside the line is not a
                // rounding difference, so that line is skipped instead of inventing a place for it.
                let clampedBegin = max(begin, start)
                let clampedEnd = min(begin + length, start + duration)
                guard length == 0 || clampedEnd > clampedBegin else { continue lineLoop }
                cursor = NSMaxRange(match.range)
                previousStart = begin
                if length == 0 { pending += token; continue }
                guard !token.isEmpty else { continue lineLoop }
                words.append(MusicLyricWord(time: clampedBegin / 1000, endTime: clampedEnd / 1000, text: pending + token))
                pending = ""
            }
            let tail = ns.substring(from: cursor)
            guard tail.unicodeScalars.allSatisfy({ CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).contains($0) }),
                  !words.isEmpty else { continue }
            words[words.count - 1].text += pending + tail
            words[0].text = words[0].text.replacingOccurrences(of: "^\\s+", with: "", options: .regularExpression)
            words[words.count - 1].text = words[words.count - 1].text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            words.removeAll { $0.text.isEmpty }
            let sung = words.map(\.text).joined()
            if sung.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            var line = MusicLyricLine(time: start / 1000, text: sung, endTime: (start + duration) / 1000, words: words)
            if sung.hasPrefix("(") && sung.hasSuffix(")") || sung.hasPrefix("（") && sung.hasSuffix("）") { line.isBackground = true }
            lines.append(line)
        }
        guard !lines.isEmpty, !isPlaceholderOnly(lines.map(\.text)) else { return nil }
        lines = lines.enumerated().sorted {
            $0.element.time == $1.element.time ? $0.offset < $1.offset : $0.element.time < $1.element.time
        }.map(\.element)
        return MusicLyrics(lines: lines, synced: true, platform: platform)
    }

    private static let qrcLine = try! NSRegularExpression(pattern: "^\\[(\\d+),(\\d+)\\]")
    private static let qrcHeader = try! NSRegularExpression(pattern: "\\[(\\d+),(\\d+)\\]")
    private static let qrcWord = try! NSRegularExpression(pattern: "\\((\\d+),(\\d+)\\)")
    private static let qrcTimingPrefix = try! NSRegularExpression(pattern: #"\(\s*[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?\s*,"#)
    private static let qrcMetadata = try! NSRegularExpression(pattern: "^\\[[a-zA-Z][a-zA-Z0-9_-]*:.*\\]$")
}

private final class MusicQRCReader: NSObject, XMLParserDelegate {
    var payload: String?
    var failed = false
    private var stack: [String] = []

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        guard stack.count < 64 else { failed = true; parser.abortParsing(); return }
        if stack.isEmpty, elementName != "QrcInfos" { failed = true; parser.abortParsing(); return }
        if elementName == "Lyric_1", stack == ["QrcInfos", "LyricInfo"] {
            guard payload == nil, let content = attributeDict["LyricContent"] else { failed = true; parser.abortParsing(); return }
            payload = content
        }
        stack.append(elementName)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if !stack.isEmpty { stack.removeLast() }
    }
}

/// QQ's cloud QRC wire format: hex, its DES variant in EDE order, then a zlib stream.
/// Implemented with the DES bit permutations rather than a third-party decoder. QQ changes the
/// byte order of each 32-bit word, two S-box values, and the D-half input to key compression.
/// The platform CommonCrypto 3DES operation therefore cannot decode this format.
enum MusicQRCDecoder {
    static let textLimit = 1_048_576
    static let encryptedLimit = 262_144

    static func decode(_ hex: String) -> String? {
        guard hex.utf8.count <= encryptedLimit * 2 else { return nil }
        let text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let encoded = Array(text.utf8)
        guard !encoded.isEmpty, encoded.count.isMultiple(of: 16) else { return nil }
        func nibble(_ value: UInt8) -> UInt8? {
            switch value {
            case 48...57: return value - 48
            case 65...70: return value - 55
            case 97...102: return value - 87
            default: return nil
            }
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(encoded.count / 2)
        for offset in stride(from: 0, to: encoded.count, by: 2) {
            guard let high = nibble(encoded[offset]), let low = nibble(encoded[offset + 1]) else { return nil }
            bytes.append(high << 4 | low)
        }
        var decrypted: [UInt8] = []
        decrypted.reserveCapacity(bytes.count)
        for offset in stride(from: 0, to: bytes.count, by: 8) {
            if offset.isMultiple(of: 8192), Task.isCancelled { return nil }
            var block: UInt64 = 0
            for index in wordOrder { block = block << 8 | UInt64(bytes[offset + index]) }
            for schedule in schedules { block = transform(block, schedule: schedule) }
            for index in wordOrder { decrypted.append(UInt8(truncatingIfNeeded: block >> ((7 - index) * 8))) }
        }
        guard let data = inflate(Data(decrypted)), let result = String(data: data, encoding: .utf8), !result.isEmpty else { return nil }
        return result
    }

    private static func inflate(_ data: Data) -> Data? {
        var stream = z_stream()
        guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { inflateEnd(&stream) }
        var result = Data()
        let status: Int32 = data.withUnsafeBytes { source in
            stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(source.count)
            var buffer = [UInt8](repeating: 0, count: 16_384)
            var status: Int32 = Z_OK
            repeat {
                let written = buffer.withUnsafeMutableBufferPointer { target -> Int in
                    stream.next_out = target.baseAddress
                    stream.avail_out = uInt(target.count)
                    status = zlib.inflate(&stream, Z_NO_FLUSH)
                    return target.count - Int(stream.avail_out)
                }
                guard result.count + written <= textLimit else { return Z_MEM_ERROR }
                result.append(contentsOf: buffer.prefix(written))
            } while status == Z_OK
            return status
        }
        // QRC pads encrypted blocks with bytes after the zlib stream. Require a complete stream/checksum.
        return status == Z_STREAM_END ? result : nil
    }

    private static func permute(_ value: UInt64, width: Int, table: [Int]) -> UInt64 {
        table.reduce(0) { ($0 << 1) | ((value >> (width - $1)) & 1) }
    }

    private static func transform(_ block: UInt64, schedule: [UInt64]) -> UInt64 {
        let input = permute(block, width: 64, table: initial)
        var left = UInt32(truncatingIfNeeded: input >> 32), right = UInt32(truncatingIfNeeded: input)
        for key in schedule {
            let expanded = permute(UInt64(right), width: 32, table: expansion) ^ key
            var substituted: UInt64 = 0
            for box in 0..<8 {
                let bits = Int((expanded >> ((7 - box) * 6)) & 63)
                let index = (bits & 32) | ((bits & 1) << 4) | ((bits >> 1) & 15)
                substituted = substituted << 4 | UInt64(sboxes[box][index])
            }
            let value = UInt32(truncatingIfNeeded: permute(substituted, width: 32, table: permutation))
            (left, right) = (right, left ^ value)
        }
        return permute(UInt64(right) << 32 | UInt64(left), width: 64, table: final)
    }

    private static func schedule(_ offset: Int, reversed: Bool) -> [UInt64] {
        let key = Array("!@#)(*$%123ZXC!@!@#)(NHL".utf8)
        var block: UInt64 = 0
        for index in wordOrder { block = block << 8 | UInt64(key[offset + index]) }
        let bits = permute(block, width: 64, table: keySelection)
        let mask: UInt32 = 0x0FFF_FFFF
        var c = UInt32(bits >> 28) & mask, d = UInt32(bits & UInt64(mask))
        var result: [UInt64] = []
        for shift in rotations {
            c = ((c << shift) | (c >> (28 - shift))) & mask
            d = ((d << shift) | (d >> (28 - shift))) & mask
            let halves = UInt64(c) << 28 | UInt64((d << 1) & mask)
            result.append(permute(halves, width: 56, table: keyCompression))
        }
        return reversed ? Array(result.reversed()) : result
    }

    private static let wordOrder = [3, 2, 1, 0, 7, 6, 5, 4]
    private static let schedules = [schedule(16, reversed: true), schedule(8, reversed: false), schedule(0, reversed: true)]
    private static let rotations = [1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1]
    private static let initial = [58, 50, 42, 34, 26, 18, 10, 2, 60, 52, 44, 36, 28, 20, 12, 4,
                                  62, 54, 46, 38, 30, 22, 14, 6, 64, 56, 48, 40, 32, 24, 16, 8,
                                  57, 49, 41, 33, 25, 17, 9, 1, 59, 51, 43, 35, 27, 19, 11, 3,
                                  61, 53, 45, 37, 29, 21, 13, 5, 63, 55, 47, 39, 31, 23, 15, 7]
    private static let final = [40, 8, 48, 16, 56, 24, 64, 32, 39, 7, 47, 15, 55, 23, 63, 31,
                                38, 6, 46, 14, 54, 22, 62, 30, 37, 5, 45, 13, 53, 21, 61, 29,
                                36, 4, 44, 12, 52, 20, 60, 28, 35, 3, 43, 11, 51, 19, 59, 27,
                                34, 2, 42, 10, 50, 18, 58, 26, 33, 1, 41, 9, 49, 17, 57, 25]
    private static let expansion = [32, 1, 2, 3, 4, 5, 4, 5, 6, 7, 8, 9, 8, 9, 10, 11, 12, 13,
                                    12, 13, 14, 15, 16, 17, 16, 17, 18, 19, 20, 21, 20, 21, 22, 23, 24, 25,
                                    24, 25, 26, 27, 28, 29, 28, 29, 30, 31, 32, 1]
    private static let permutation = [16, 7, 20, 21, 29, 12, 28, 17, 1, 15, 23, 26, 5, 18, 31, 10,
                                      2, 8, 24, 14, 32, 27, 3, 9, 19, 13, 30, 6, 22, 11, 4, 25]
    private static let keySelection = [57, 49, 41, 33, 25, 17, 9, 1, 58, 50, 42, 34, 26, 18,
                                       10, 2, 59, 51, 43, 35, 27, 19, 11, 3, 60, 52, 44, 36,
                                       63, 55, 47, 39, 31, 23, 15, 7, 62, 54, 46, 38, 30, 22,
                                       14, 6, 61, 53, 45, 37, 29, 21, 13, 5, 28, 20, 12, 4]
    private static let keyCompression = [14, 17, 11, 24, 1, 5, 3, 28, 15, 6, 21, 10, 23, 19, 12, 4, 26, 8, 16, 7, 27, 20, 13, 2,
                                         41, 52, 31, 37, 47, 55, 30, 40, 51, 45, 33, 48, 44, 49, 39, 56, 34, 53, 46, 42, 50, 36, 29, 32]
    private static let sboxes: [[UInt8]] = [
        [14, 4, 13, 1, 2, 15, 11, 8, 3, 10, 6, 12, 5, 9, 0, 7, 0, 15, 7, 4, 14, 2, 13, 1, 10, 6, 12, 11, 9, 5, 3, 8,
         4, 1, 14, 8, 13, 6, 2, 11, 15, 12, 9, 7, 3, 10, 5, 0, 15, 12, 8, 2, 4, 9, 1, 7, 5, 11, 3, 14, 10, 0, 6, 13],
        [15, 1, 8, 14, 6, 11, 3, 4, 9, 7, 2, 13, 12, 0, 5, 10, 3, 13, 4, 7, 15, 2, 8, 15, 12, 0, 1, 10, 6, 9, 11, 5,
         0, 14, 7, 11, 10, 4, 13, 1, 5, 8, 12, 6, 9, 3, 2, 15, 13, 8, 10, 1, 3, 15, 4, 2, 11, 6, 7, 12, 0, 5, 14, 9],
        [10, 0, 9, 14, 6, 3, 15, 5, 1, 13, 12, 7, 11, 4, 2, 8, 13, 7, 0, 9, 3, 4, 6, 10, 2, 8, 5, 14, 12, 11, 15, 1,
         13, 6, 4, 9, 8, 15, 3, 0, 11, 1, 2, 12, 5, 10, 14, 7, 1, 10, 13, 0, 6, 9, 8, 7, 4, 15, 14, 3, 11, 5, 2, 12],
        [7, 13, 14, 3, 0, 6, 9, 10, 1, 2, 8, 5, 11, 12, 4, 15, 13, 8, 11, 5, 6, 15, 0, 3, 4, 7, 2, 12, 1, 10, 14, 9,
         10, 6, 9, 0, 12, 11, 7, 13, 15, 1, 3, 14, 5, 2, 8, 4, 3, 15, 0, 6, 10, 10, 13, 8, 9, 4, 5, 11, 12, 7, 2, 14],
        [2, 12, 4, 1, 7, 10, 11, 6, 8, 5, 3, 15, 13, 0, 14, 9, 14, 11, 2, 12, 4, 7, 13, 1, 5, 0, 15, 10, 3, 9, 8, 6,
         4, 2, 1, 11, 10, 13, 7, 8, 15, 9, 12, 5, 6, 3, 0, 14, 11, 8, 12, 7, 1, 14, 2, 13, 6, 15, 0, 9, 10, 4, 5, 3],
        [12, 1, 10, 15, 9, 2, 6, 8, 0, 13, 3, 4, 14, 7, 5, 11, 10, 15, 4, 2, 7, 12, 9, 5, 6, 1, 13, 14, 0, 11, 3, 8,
         9, 14, 15, 5, 2, 8, 12, 3, 7, 0, 4, 10, 1, 13, 11, 6, 4, 3, 2, 12, 9, 5, 15, 10, 11, 14, 1, 7, 6, 0, 8, 13],
        [4, 11, 2, 14, 15, 0, 8, 13, 3, 12, 9, 7, 5, 10, 6, 1, 13, 0, 11, 7, 4, 9, 1, 10, 14, 3, 5, 12, 2, 15, 8, 6,
         1, 4, 11, 13, 12, 3, 7, 14, 10, 15, 6, 8, 0, 5, 9, 2, 6, 11, 13, 8, 1, 4, 10, 7, 9, 5, 0, 15, 14, 2, 3, 12],
        [13, 2, 8, 4, 6, 15, 11, 1, 10, 9, 3, 14, 5, 0, 12, 7, 1, 15, 13, 8, 10, 3, 7, 4, 12, 5, 6, 11, 0, 14, 9, 2,
         7, 11, 4, 1, 9, 12, 14, 2, 0, 6, 10, 13, 15, 3, 5, 8, 2, 1, 14, 7, 4, 10, 8, 13, 15, 12, 9, 0, 3, 5, 6, 11],
    ]
}
