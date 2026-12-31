import Foundation

public struct MusicLyricLine: Hashable, Codable, Sendable {
    /// Seconds from the start; 0 for every line of unsynced lyrics.
    public var time: Double
    /// Empty for an instrumental gap.
    public var text: String
    public var translation: String?
    /// Explicit end of a TTML/YRC/QRC line; absent in legacy LRC downloads.
    public var endTime: Double?
    /// Sung syllables/words, including their original spacing. Nil for line-only lyrics.
    public var words: [MusicLyricWord]?
    /// Pronunciation alongside the original text (AMLL's x-roman track).
    public var romanization: String?
    /// Background vocals have their own timing, translation and pronunciation.
    public var isBackground: Bool?
    /// The TTML performer identifier; nil in saved lyrics from older versions.
    public var agent: String?
}

public struct MusicLyricWord: Hashable, Codable, Sendable {
    public var time: Double
    public var endTime: Double
    public var text: String

    /// Calculated from the media clock, so pausing, seeking and lyric offsets need no animation reset.
    public func progress(at position: Double) -> Double {
        guard position.isFinite, time.isFinite, endTime.isFinite, endTime > time else { return 0 }
        return max(0, min(1, (position - time) / (endTime - time)))
    }
}

/// A song's lyrics, with line or word timing and an optional translation per line.
public struct MusicLyrics: Hashable, Codable, Sendable {
    public var lines: [MusicLyricLine]
    public var synced: Bool
    /// Where they came from; timing fits that catalog's recording.
    public var platform: MusicPlatform
    /// A file or community lyric source's name, instead of attributing it to a music catalog.
    public var sourceName: String?

    /// The line being sung at `time`: the last line starting at or before it.
    public func index(at time: Double) -> Int? {
        guard time.isFinite, synced, let first = lines.first, time >= first.time else { return nil }
        var low = 0, high = lines.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lines[mid].time <= time { low = mid } else { high = mid - 1 }
        }
        // A background entrance must not pull the scroll anchor away from a singing lead voice.
        if lines[low].isBackground == true,
           let lead = lines.indices.prefix(low + 1).reversed().first(where: {
               lines[$0].isBackground != true && lines[$0].endTime.map { time < $0 } == true
           }) { return lead }
        if let end = lines[low].endTime, time >= end {
            // A duet/background phrase may finish before the preceding voice does.
            if let singing = lines.indices.prefix(low).reversed().first(where: { lines[$0].endTime.map { time < $0 } ?? false }) {
                return singing
            }
            // In a gap the line sung last stays current until the next one starts, as an LRC line does,
            // so the lyrics don't all fade and the player's lyric line doesn't disappear between lines.
            return lines.indices.prefix(low + 1).max { (lines[$0].endTime ?? 0) < (lines[$1].endTime ?? 0) } ?? low
        }
        return low
    }

    /// All voices currently singing. Explicit ends stop highlighting through gaps; legacy LRC
    /// keeps every line at the current timestamp active until the next timestamp.
    public func activeIndices(at time: Double) -> Set<Int> {
        guard time.isFinite, synced else { return [] }
        var active = Set<Int>(), latestStart: Double?
        for index in lines.indices {
            let line = lines[index]
            guard line.time.isFinite, line.time <= time else { continue }
            latestStart = max(latestStart ?? line.time, line.time)
            if let end = line.endTime, end.isFinite, end > line.time, time < end { active.insert(index) }
        }
        if let latestStart {
            for index in lines.indices where lines[index].endTime == nil && lines[index].time == latestStart { active.insert(index) }
        }
        return active
    }

    /// The lyric text without LRC timestamps or per-line translations.
    public var plainText: String {
        lines.map(\.text).joined(separator: "\n")
    }

    private static let stamp = try! NSRegularExpression(pattern: "\\[(\\d{1,3}):(\\d{1,2})(?:[.:](\\d{1,3}))?\\]")
    private static let tag = try! NSRegularExpression(pattern: "^\\[([a-zA-Z#]+):([^\\]]*)\\]\\s*$")

    /// Detects TTML, YRC and QRC before LRC. LRC accepts multiple `[mm:ss.xx]` stamps, an
    /// `[offset:ms]` tag and metadata. Text without stamps becomes unsynced lyrics; empty text is nil.
    public static func parse(_ lrc: String, translation: String? = nil, platform: MusicPlatform) -> MusicLyrics? {
        let trimmed = lrc.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        if trimmed.hasPrefix("<") {
            return (parseTTML(trimmed, platform: platform) ?? parseQRC(trimmed, platform: platform))?.addingTranslation(translation)
        }
        if trimmed.range(of: #"(?m)^[\t ]*\[[+-]?\d+,[+-]?\d+\]"#, options: .regularExpression) != nil {
            // A malformed word timeline must not surface as plain text full of timing tokens.
            return (parseYRC(trimmed, platform: platform) ?? parseQRC(trimmed, platform: platform))?.addingTranslation(translation)
        }
        let (timed, plain, offset) = lines(of: lrc)
        if timed.isEmpty {
            let text = plain.filter { !$0.isEmpty }
            // A catalog that answers with JSON credit records instead of a lyric sheet has no words to show;
            // the raw JSON must never surface as unsynced lyrics (#8804).
            guard !Self.isJSONPayload(text) else { return nil }
            return text.isEmpty || isPlaceholderOnly(text) ? nil
                : MusicLyrics(lines: text.map { MusicLyricLine(time: 0, text: $0) }, synced: false, platform: platform)
        }
        return timedLyrics(timed, offset: offset, translation: translation, platform: platform)
    }

    /// A picked LRC file must have timed lines. Plain text must never replace a song's saved lyrics (#7157).
    public static func parseImportedLRC(_ data: Data) -> MusicLyrics? {
        guard data.count <= 1_048_576, let text = MusicPlaylistFile.decodeText(data) else { return nil }
        let (timed, _, offset) = lines(of: text, importing: true)
        guard !timed.isEmpty else { return nil }
        return timedLyrics(timed, offset: offset, translation: nil, platform: .ext, importing: true)
    }

    private static func timedLyrics(_ timed: [(time: Double, text: String)], offset: Double, translation: String?,
                                    platform: MusicPlatform, importing: Bool = false) -> MusicLyrics? {
        // The raw stamps ride along: translation matching compares them as written, and a line stamped before
        // the offset clamps to 0, so its raw stamp can't be recovered from the result time afterwards.
        typealias Entry = (raw: Double, order: Int, line: MusicLyricLine)
        let entries: [Entry] = timed.enumerated()
            .map { item -> Entry in
                (raw: item.element.time, order: item.offset, line: MusicLyricLine(time: max(0, item.element.time - offset), text: item.element.text))
            }
            .sorted { a, b in a.line.time == b.line.time ? a.order < b.order : a.line.time < b.line.time }
        var result: [MusicLyricLine] = entries.map { $0.line }
        guard result.contains(where: { !$0.text.isEmpty }), !isPlaceholderOnly(result.map(\.text)) else { return nil }
        if let translation {
            let (translated, _, _) = lines(of: translation)
            // Translations are stamped like the original file, before its offset, so their stamps compare
            // against the original stamps as written. Applying the translation's own [offset:] here as well
            // shifted every stamp a second time: with the same offset on both files, nothing within the
            // 0.35 s window matched once the offset passed it, and the translation silently vanished.
            let usable = translated.filter { !$0.text.isEmpty && $0.text != "//" }
            for index in result.indices where !result[index].text.isEmpty {
                let time = entries[index].raw
                if let match = usable.min(by: { abs($0.time - time) < abs($1.time - time) }), abs(match.time - time) < 0.35,
                   match.text != result[index].text {
                    result[index].translation = match.text
                }
            }
        }
        // Catalogs open with the title and credits as timed lines ("晴天 - 周杰伦", "词：周杰伦",
        // "编曲 : …"); they are not sung, so they go. Only the opening run: a sung line ends it.
        // A picked file can open with a singer's part ("男：你好") that looks like a credit.
        if !importing, let firstSung = result.firstIndex(where: { !isCredit($0.text) }), firstSung > 0 {
            result.removeFirst(firstSung)
        }
        // Repeated empty stamps add nothing.
        result = result.enumerated().filter { $0.offset == 0 || !($0.element.text.isEmpty && result[$0.offset - 1].text.isEmpty) }.map(\.element)
        return MusicLyrics(lines: result, synced: true, platform: platform)
    }

    private static let creditLine = try! NSRegularExpression(pattern: "^[^：:]{1,16}\\s*[：:]")

    /// A title line ("Song - Artist"), a credit ("Role: Name"), or an empty stamp.
    static func isCredit(_ text: String) -> Bool {
        let line = text.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.contains(" - ") { return true }
        return creditLine.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }

    /// Catalogs mark an instrumental with a placeholder line instead of no lyrics ("纯音乐，请欣赏", QQ's
    /// "此歌曲为没有填词的纯音乐，请您欣赏"); shown as the current lyric it reads as a sung line (#5785).
    /// Lyrics that are only that line, credits aside, are no lyrics: the player says so, and the loader
    /// can ask another source instead of settling for the placeholder.
    static func isPlaceholderOnly(_ texts: [String]) -> Bool {
        let sung = texts.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !isCredit($0) }
        return !sung.isEmpty && sung.allSatisfy { placeholders.contains(normalized($0)) }
    }

    /// Whether a catalog's lyric sheet is only the instrumental placeholder (#7417): the song has no words, which the
    /// player says rather than "No Lyrics". Timed or not; credits and title lines aside.
    public static func isInstrumentalPlaceholder(_ lrc: String) -> Bool {
        let (timed, plain, _) = lines(of: lrc)
        return isPlaceholderOnly(timed.isEmpty ? plain : timed.map(\.text))
    }

    /// The known placeholder lines, Simplified and Traditional, without their punctuation.
    private static let placeholders: Set<String> = [
        "纯音乐", "纯音乐请欣赏", "此歌曲为没有填词的纯音乐请欣赏", "此歌曲为没有填词的纯音乐请您欣赏",
        "純音樂", "純音樂請欣賞", "此歌曲為沒有填詞的純音樂請欣賞", "此歌曲為沒有填詞的純音樂請您欣賞",
    ]

    private static func normalized(_ text: String) -> String {
        String(text.unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).contains($0)
        })
    }

    /// A JSON document or a run of JSON credit records, as some catalogs send for songs with no lyrics.
    private static func isJSONPayload(_ lines: [String]) -> Bool {
        guard let first = lines.first?.trimmingCharacters(in: .whitespaces),
              first.hasPrefix("{") || first.hasPrefix("[") else { return false }
        let joined = lines.joined(separator: "\n")
        if (try? JSONSerialization.jsonObject(with: Data(joined.utf8))) != nil { return true }
        return lines.allSatisfy { row in
            let trimmed = row.trimmingCharacters(in: .whitespaces)
            return (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")) &&
                (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) != nil
        }
    }

    private static func lines(of lrc: String, importing: Bool = false) -> (timed: [(time: Double, text: String)], plain: [String], offset: Double) {
        var timed: [(time: Double, text: String)] = [], plain: [String] = [], offset = 0.0
        var remaining = MusicImportedLyricsStore.fileLimit
        rows: for raw in lrc.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let range = NSRange(line.startIndex..., in: line)
            if let match = tag.firstMatch(in: line, range: range), let name = Range(match.range(at: 1), in: line), let value = Range(match.range(at: 2), in: line) {
                // An offset no lyric sheet means (`inf`, `nan`, hours) would move every line off the song.
                if line[name].lowercased() == "offset", let milliseconds = Double(line[value].trimmingCharacters(in: .whitespaces)),
                   milliseconds.isFinite { offset = min(max(milliseconds / 1000, -120), 120) }
                continue
            }
            var times: [Double] = [], end = line.startIndex
            for match in stamp.matches(in: line, range: range) {
                guard let whole = Range(match.range, in: line), whole.lowerBound == end,
                      let minutes = Range(match.range(at: 1), in: line).flatMap({ Double(line[$0]) }),
                      let seconds = Range(match.range(at: 2), in: line).flatMap({ Double(line[$0]) }) else { break }
                if importing, seconds >= 60 { continue rows }
                var fraction = 0.0
                if let digits = Range(match.range(at: 3), in: line).map({ String(line[$0]) }), let value = Double(digits) {
                    fraction = value / pow(10, Double(digits.count))
                }
                times.append(minutes * 60 + seconds + fraction)
                end = whole.upperBound
            }
            let text = String(line[end...]).trimmingCharacters(in: .whitespaces)
            // NetEase's credits come as JSON lines in the sheet; a song with nothing else showed them as its lyrics (#8804).
            if text.hasPrefix(#"{"t":"#), text.contains(#""c":["#) { continue }
            // Each stamp repeats the line in the saved file. A short LRC can expand far past the file limit.
            if importing {
                remaining -= times.count * text.utf8.count
                if remaining < 0 { return ([], [], 0) }
            }
            if times.isEmpty { plain.append(text) } else { timed += times.map { (time: $0, text: text) } }
        }
        return (timed, plain, offset)
    }
}

/// Lyrics in the Chinese script the app is read in (#3838): QQ and NetEase list most Chinese lyrics in Simplified
/// characters and some (Cantonese and Taiwanese releases) in Traditional, whatever the listener reads.
extension MusicLyrics {
    /// The viewer's choice of script for Chinese lyrics (#3987), a `NovelScript` raw value. `.original` (Automatic)
    /// follows the app's language (`script(forAppLanguage:)`).
    public static let scriptPreferenceKey = "musicLyricsScript"

    /// The script lyrics show in: the viewer's choice, or the app language's while they leave it on Automatic.
    public static func script(preference: NovelScript, appLanguage: String) -> NovelScript {
        preference == .original ? script(forAppLanguage: appLanguage) : preference
    }

    /// Whether the words or their translation are Chinese, so a choice of script changes anything.
    public var hasChinese: Bool {
        Self.isChinese(lines.map(\.text)) || Self.isChinese(lines.compactMap(\.translation))
    }

    /// The script Chinese lyrics show in for an app language: Traditional for zh-Hant, Simplified for zh-Hans, and
    /// as the catalog lists them for any other language.
    public static func script(forAppLanguage language: String) -> NovelScript {
        switch language {
        case "zh-Hant": .traditional
        case "zh-Hans": .simplified
        default: .original
        }
    }

    /// These lyrics with their Chinese written in `script`. The words and the translations are judged apart: a
    /// Japanese song keeps its kanji (the transform would swap them for Chinese forms) while its Chinese translation
    /// is converted. Each goes through the transform in one pass.
    public func written(in script: NovelScript) -> MusicLyrics {
        guard script != .original else { return self }
        var result = self
        let texts = lines.map(\.text)
        if Self.isChinese(texts) {
            for (index, text) in script.convert(texts).enumerated() {
                result.lines[index].text = text
                guard var words = lines[index].words else { continue }
                // Convert the whole phrase first (头发 → 頭髮), then retain its syllable boundaries.
                // A transform that changes the character count falls back to the readable whole line, and so do
                // words that merge where they join ("\r" + "\n", a word starting with a combining mark): their
                // counts add up to more than the line's, and cutting by them would run past its end.
                guard words.map(\.text).joined() == lines[index].text, text.count == lines[index].text.count,
                      words.reduce(0, { $0 + $1.text.count }) == text.count else {
                    result.lines[index].words = nil
                    continue
                }
                var start = text.startIndex
                for word in words.indices {
                    let end = text.index(start, offsetBy: words[word].text.count)
                    words[word].text = String(text[start..<end])
                    start = end
                }
                result.lines[index].words = words
            }
        }
        let translated = lines.indices.filter { lines[$0].translation != nil }
        let translations = translated.map { lines[$0].translation ?? "" }
        if Self.isChinese(translations) {
            for (index, text) in zip(translated, script.convert(translations)) { result.lines[index].translation = text }
        }
        return result
    }

    /// Whether text is Chinese: Han characters, with kana and Hangul under a tenth of their number. Japanese and Korean
    /// lyrics carry kana or Hangul on nearly every line; a Chinese song may quote a line of either.
    static func isChinese(_ texts: [String]) -> Bool {
        var han = 0, other = 0
        for text in texts {
            for scalar in text.unicodeScalars {
                switch scalar.value {
                case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF, 0x20000...0x2A6DF: han += 1
                case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D, 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF: other += 1
                default: break
                }
            }
        }
        return han > 0 && other * 10 < han
    }
}

public protocol MusicLyricsSource: Sendable {
    var platform: MusicPlatform { get }
    /// Nil when the catalog has none for the song.
    func lyrics(songID: String) async throws -> MusicLyrics?
    /// The lyrics, or that the catalog marks the song instrumental (#7417), or nothing.
    func lyricsAnswer(songID: String) async throws -> MusicLyricsAnswer
}

extension MusicLyricsSource {
    public func lyricsAnswer(songID: String) async throws -> MusicLyricsAnswer {
        try await lyrics(songID: songID).map(MusicLyricsAnswer.lyrics) ?? .none
    }
}

/// What a lyrics lookup found (#7417): lyrics, a song the catalog marks as having no words (its lyric sheet only the
/// "纯音乐，请欣赏" placeholder, or NetEase's `pureMusic`), or nothing.
public enum MusicLyricsAnswer: Equatable, Sendable {
    case lyrics(MusicLyrics)
    case instrumental
    case none

    public var lyrics: MusicLyrics? { if case .lyrics(let found) = self { found } else { nil } }
    public var isInstrumental: Bool { self == .instrumental }
}

extension QQMusicCatalog: MusicLyricsSource {
    public func lyrics(songID: String) async throws -> MusicLyrics? { try await lyricsAnswer(songID: songID).lyrics }

    public func lyricsAnswer(songID: String) async throws -> MusicLyricsAnswer {
        do {
            // The MID lookup and native download share a budget, leaving time for the LRC fallback.
            if let native = try await MusicHTTP.withTimeout(3, { try await self.qrcLyrics(songID: songID) }) { return .lyrics(native) }
        } catch {
            if Task.isCancelled || MusicProviderError(error) == .cancelled { throw MusicProviderError.cancelled }
        }
        try Task.checkCancellation()
        let url = MusicHTTP.url("https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg", [("songmid", songID), ("format", "json"), ("nobase64", "1")])
        return Self.lyricsAnswer(try await MusicHTTP.json(transport, MusicHTTP.request(url, timeout: Self.timeout, headers: ["Referer": "https://y.qq.com/"]), timeout: Self.timeout))
    }

    static func parseLyrics(_ json: JSONValue) -> MusicLyrics? { lyricsAnswer(json).lyrics }

    static func lyricsAnswer(_ json: JSONValue) -> MusicLyricsAnswer {
        guard (json["retcode"]?.int ?? json["code"]?.int ?? 0) == 0, let lyric = json["lyric"]?.string else { return .none }
        let translation = json["trans"]?.string.flatMap { $0.isEmpty ? nil : MusicText.entities($0) }
        let romanization = json["roma"]?.string.flatMap { $0.isEmpty ? nil : MusicText.entities($0) }
        let text = MusicText.entities(lyric)
        if let found = MusicLyrics.parse(text, translation: translation, platform: .qq)?.addingRomanization(romanization) { return .lyrics(found) }
        return MusicLyrics.isInstrumentalPlaceholder(text) ? .instrumental : .none
    }
}

extension NeteaseMusicCatalog: MusicLyricsSource {
    public func lyrics(songID: String) async throws -> MusicLyrics? { try await lyricsAnswer(songID: songID).lyrics }

    public func lyricsAnswer(songID: String) async throws -> MusicLyricsAnswer {
        var native = MusicLyricsAnswer.none
        do {
            // YRC is served by v1; keep time for legacy LRC within the loader's six-second deadline.
            native = try await MusicHTTP.withTimeout(3) {
                let json = try await self.neteaseJSON(MusicHTTP.url("https://music.163.com/api/song/lyric/v1", [
                    ("id", songID), ("cp", "false"), ("lv", "0"), ("tv", "0"), ("rv", "0"), ("kv", "0"),
                    ("yv", "0"), ("ytv", "0"), ("yrv", "0"),
                ]))
                return Self.lyricsAnswer(json)
            }
            if native.lyrics != nil { return native }
        } catch {
            if Task.isCancelled || MusicProviderError(error) == .cancelled { throw MusicProviderError.cancelled }
        }
        try Task.checkCancellation()
        let legacy = Self.lyricsAnswer(try await neteaseJSON(MusicHTTP.url("https://music.163.com/api/song/lyric", [
            ("id", songID), ("lv", "1"), ("tv", "1"), ("rv", "1"),
        ])))
        return legacy == .none ? native : legacy
    }

    /// NetEase marks a song with no words `pureMusic` and sends the placeholder as its lyric sheet (#7417).
    static func lyricsAnswer(_ json: JSONValue) -> MusicLyricsAnswer {
        if let found = parseLyrics(json) { return .lyrics(found) }
        if json["pureMusic"]?.string == "true" { return .instrumental }
        let sheets = [json[path: "lrc", "lyric"]?.string, json[path: "yrc", "lyric"]?.string].compactMap { $0 }
        return sheets.contains(where: MusicLyrics.isInstrumentalPlaceholder) ? .instrumental : .none
    }

    static func parseLyrics(_ json: JSONValue) -> MusicLyrics? {
        guard json["nolyric"]?.string != "true" else { return nil }
        let translation = json[path: "tlyric", "lyric"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let romanization = json[path: "romalrc", "lyric"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        // A word sheet with a malformed row gives way to the plain one, which has every line; without that, its good rows show.
        let plain = json[path: "lrc", "lyric"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        if let yrc = json[path: "yrc", "lyric"]?.string,
           let timed = MusicLyrics.parseYRC(yrc, platform: .netease, whole: plain != nil) {
            return timed.addingTranslation(json[path: "ytlrc", "lyric"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? translation)
                .addingRomanization(json[path: "yromalrc", "lyric"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? romanization)
        }
        guard let lyric = json[path: "lrc", "lyric"]?.string else { return nil }
        return MusicLyrics.parse(lyric, translation: translation, platform: .netease)?.addingRomanization(romanization)
    }
}

extension MusicTrack {
    /// Whether the track itself says it has no singing (#7417): its title marks an instrumental or backing-track version
    /// (`MusicVersionTag.instrumental`), or QQ Music lists its language as instrumental. When no lyrics are found the
    /// player says Instrumental rather than No Lyrics. Words in a title outside its version brackets prove nothing.
    public var isInstrumental: Bool { tags.contains(.instrumental) || language == .instrumental }

    /// A song only a spider source or a music extension lists: no catalog has it, so its lyrics and cover
    /// are found by matching it against the catalogs by title and artist (#8358, #8048).
    public var needsCatalogMatch: Bool { ids[.spider] != nil || ids[.ext] != nil }

    /// Such a song with neither length nor album: nothing tells its recording from another of the same name (#9543).
    public var matchesOnlyByName: Bool {
        needsCatalogMatch && duration == nil && MusicMatching.normalize(album ?? "").isEmpty
    }

    /// A spider or a music extension may list only the title and artist. Use the stream length to identify
    /// the recording (#6744).
    public func forCatalogMatch(playbackDuration: Double?) -> MusicTrack {
        guard needsCatalogMatch, duration == nil, let playbackDuration,
              playbackDuration.isFinite, playbackDuration > 0 else { return self }
        var copy = self
        copy.duration = playbackDuration
        return copy
    }

    /// This song with what a catalog match adds, for the queue and Liked Songs. An extension song keeps
    /// only its own ID and takes just the cover, length and album: catalog IDs written back would put the
    /// catalogs' channels ahead of the extension's own (`MusicResolver.candidates`), so the song the
    /// listener opened from the extension would stop playing from it. Other songs take the fuller copy
    /// as before, catalogs and all (#3865).
    public func widenedByCatalogMatch(_ wider: MusicTrack) -> MusicTrack {
        guard ids[.ext] != nil else { return wider }
        var copy = self
        copy.artwork = artwork ?? wider.artwork
        copy.duration = duration ?? wider.duration
        copy.album = album ?? wider.album
        return copy
    }
}

/// Finds a track's lyrics: optional community TTML first, then the catalog whose recording is playing,
/// and finally the other catalog that lists the same recording.
public struct MusicLyricsLoader: Sendable {
    let sources: [any MusicLyricsSource]
    /// Looks up a track no lyrics catalog lists, such as a music extension's own song, by title and artist (#1058).
    let companions: MusicCompanionFinder?
    let online: MusicOnlineTTMLSource?
    /// The listener's own lyrics server (#2026), when one is set and switched on.
    let api: MusicLyricsAPISource?
    public init(sources: [any MusicLyricsSource], companions: MusicCompanionFinder? = nil, api: MusicLyricsAPISource? = nil) {
        self.sources = sources; self.companions = companions; self.online = nil; self.api = api
    }
    public init(transport: MusicTransport = URLSessionMusicTransport(),
                onlineSettings: MusicOnlineTTMLSettings = .load(), onlineCache: MusicOnlineTTMLCache = .shared,
                apiSettings: MusicLyricsAPISettings = .load()) {
        let sources: [any MusicLyricsSource] = [QQMusicCatalog(transport: transport), NeteaseMusicCatalog(transport: transport)]
        let catalogs = MusicSearchModel.defaultCatalogs(transport: transport).filter { catalog in sources.contains { $0.platform == catalog.platform } }
        self.sources = sources
        self.companions = MusicCompanionFinder(catalogs: catalogs)
        self.online = MusicOnlineTTMLSource(settings: onlineSettings, transport: transport, cache: onlineCache)
        self.api = apiSettings.isActive ? MusicLyricsAPISource(settings: apiSettings, transport: transport) : nil
    }

    /// With a callback, catalog lyrics are reported while online TTML loads. The callback runs at most once,
    /// before the final online result, and is not called if timed online lyrics finish first. Untimed lyrics
    /// from the listener's own server are only a fallback: they neither cancel the catalog load nor replace
    /// what it finds, and are returned only when the catalogs have nothing.
    public func lyrics(for track: MusicTrack, playing platform: MusicPlatform?,
                       onCatalogLyrics: (@Sendable (MusicLyrics) async -> Void)? = nil) async -> MusicLyrics? {
        if let onCatalogLyrics {
            return await withTaskGroup(of: LoadResult.self, returning: MusicLyrics?.self) { group in
                group.addTask { .online(await self.onlineLyrics(for: track, playing: platform)) }
                group.addTask { .catalog(await self.catalogLyrics(for: track, playing: platform)) }
                var baseline: MusicLyrics?, untimed: MusicLyrics?
                for await result in group {
                    guard !Task.isCancelled else { group.cancelAll(); return nil }
                    switch result {
                    case .online(let found):
                        if let found, found.synced { group.cancelAll(); return found }
                        untimed = untimed ?? found
                    case .catalog(let found):
                        baseline = found
                        if let found { await onCatalogLyrics(found) }
                    }
                }
                return Task.isCancelled ? nil : baseline ?? untimed
            }
        }
        let online = await onlineLyrics(for: track, playing: platform)
        if let online, online.synced { return online }
        guard !Task.isCancelled else { return nil }
        return await catalogLyrics(for: track, playing: platform) ?? online
    }

    private enum LoadResult: Sendable { case online(MusicLyrics?), catalog(MusicLyrics?) }

    /// Separate from the catalog load so the player can show catalog lyrics while the optional TTML is fetched.
    /// Word-timed TTML wins; the listener's own lyrics server (#2026) is asked at the same time and comes next,
    /// ahead of the catalogs' lyrics, which its timed lyrics replace once it answers. Its untimed text is
    /// returned as well, but only as a fallback: callers must not let it replace or cancel timed lyrics.
    public func onlineLyrics(for track: MusicTrack, playing platform: MusicPlatform?) async -> MusicLyrics? {
        guard let api else { return await online?.lyrics(for: track, playing: platform) }
        async let own = api.lyrics(for: track, playing: platform)
        if let ttml = await online?.lyrics(for: track, playing: platform) { return ttml }
        return await own
    }

    public func catalogLyrics(for track: MusicTrack, playing platform: MusicPlatform?) async -> MusicLyrics? {
        await catalogAnswer(for: track, playing: platform).lyrics
    }

    /// The catalogs' lyrics as `catalogLyrics` finds them, or, when none has any, whether one marks the song instrumental
    /// (#7417). Another catalog's real lyrics still win over one catalog's placeholder.
    public func catalogAnswer(for track: MusicTrack, playing platform: MusicPlatform?) async -> MusicLyricsAnswer {
        guard !Task.isCancelled else { return .none }
        var track = track
        if !sources.contains(where: { track.ids[$0.platform] != nil }), let companions, let wider = await companions.find(track) { track = wider }
        let ordered = sources.sorted { a, _ in a.platform == platform }
        var unsynced: MusicLyrics?, instrumental = false
        for source in ordered {
            guard !Task.isCancelled else { return .none }
            guard let songID = track.ids[source.platform] else { continue }
            guard let answer = try? await MusicHTTP.withTimeout(6, { try await source.lyricsAnswer(songID: songID) }) else { continue }
            guard !Task.isCancelled else { return .none }
            guard let found = answer.lyrics else { instrumental = instrumental || answer.isInstrumental; continue }
            if found.synced { return .lyrics(found) }
            unsynced = unsynced ?? found
        }
        if Task.isCancelled { return .none }
        return unsynced.map(MusicLyricsAnswer.lyrics) ?? (instrumental ? .instrumental : .none)
    }
}
