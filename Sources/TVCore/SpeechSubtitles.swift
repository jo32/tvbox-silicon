import CryptoKit
import Foundation

// Generate Subtitles (#6337, #6380): subtitles made on the device from what is said in a video. A small speech model
// (SenseVoice through sherpa-onnx, `SpeechListener`) listens to the sound ahead of the playhead (`SpeechAudio`), and
// `SpeechSubtitleGenerator` turns what it hears into a subtitle track the player shows like a subtitle file. The
// design, the engines compared and the numbers are in Docs/speech-subtitles.md. This file is the part with no model
// in it: languages, cues, what was listened to, the track and its cache.

/// The language the viewer says the video speaks, or Automatic: the model tells by itself then.
public enum SpokenLanguage: String, CaseIterable, Sendable, Codable, Identifiable {
    case automatic = "auto", chinese = "zh", english = "en", japanese = "ja", korean = "ko", cantonese = "yue"
    public var id: String { rawValue }
    /// Its language code for the track; nil for Automatic.
    public var code: String? { self == .automatic ? nil : rawValue }
}

/// One subtitle line made from speech, in seconds of the player's clock.
public struct SpeechCue: Codable, Equatable, Sendable {
    public var start: Double, end: Double
    public var text: String
    public init(start: Double, end: Double, text: String) { self.start = start; self.end = end; self.text = text }
}

/// What the model heard in one stretch of speech (a VAD segment), in seconds of the player's clock.
public struct SpeechUtterance: Equatable, Sendable {
    public var start: Double, end: Double
    public var text: String
    /// The language the model heard ("zh", "en", "ja", "ko", "yue"), when it says.
    public var language: String?
    public init(start: Double, end: Double, text: String, language: String? = nil) {
        self.start = start; self.end = end; self.text = text; self.language = language
    }
}

/// Utterances as subtitle lines: short enough to read at a glance, each shown while it is said.
public enum SpeechLines {
    /// The most characters on a line: about what fits across a phone in landscape at the default size.
    static let wideLimit = 18, narrowLimit = 42
    /// A line stays up at least this long, and a little past its last word when nothing follows at once.
    static let shortest = 0.9, linger = 0.6

    /// The text without the tags SenseVoice can leave in it (`<|zh|><|NEUTRAL|><|Speech|><|withitn|>`), its event
    /// marks (🎼, 😊, …) and runs of spaces.
    public static func clean(_ text: String) -> String {
        var text = text.replacing(/<\|[^|>]*\|>/, with: "")
        text = String(text.unicodeScalars.filter { !($0.properties.isEmojiPresentation || (0x1F300...0x1FAFF).contains($0.value)) }.map(Character.init))
        text = text.replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        // The model spaces Japanese word by word; Japanese and Chinese are written without spaces.
        let characters = Array(text)
        var joined = ""
        for (index, character) in characters.enumerated() {
            if character == " ", index > 0, index + 1 < characters.count, isHanOrKana(characters[index - 1]), isHanOrKana(characters[index + 1]) { continue }
            joined.append(character)
        }
        return joined
    }

    /// Chinese characters, kana and their punctuation.
    static func isHanOrKana(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x3000...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF01...0xFF0F, 0xFF1A...0xFF1F: return true
        default: return false
        }
    }

    /// Chinese, Japanese and Korean read as wide characters: fewer of them fit on a line.
    static func isWide(_ text: String) -> Bool {
        var wide = 0, other = 0
        for scalar in text.unicodeScalars where !scalar.properties.isWhitespace {
            switch scalar.value {
            case 0x1100...0x11FF, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0xFF00...0xFFEF: wide += 1
            default: if scalar.properties.isAlphabetic { other += 1 }
            }
        }
        return wide > 0 && wide * 2 >= other
    }

    static let sentenceEnds: Set<Character> = ["。", "！", "？", "!", "?", "…", ".", "；", ";"]
    static let pauses: Set<Character> = ["，", ",", "、", "：", ":"]

    /// One utterance as lines, its time shared out by their length (Korean and Latin text by letters, Chinese and
    /// Japanese by characters).
    public static func cues(_ utterance: SpeechUtterance) -> [SpeechCue] {
        let text = clean(utterance.text)
        guard !text.isEmpty, utterance.end > utterance.start else { return [] }
        let pieces = split(text)
        let weights = pieces.map { Double(max(1, $0.filter { !$0.isWhitespace && !$0.isPunctuation }.count)) }
        let total = weights.reduce(0, +)
        var cues: [SpeechCue] = [], at = utterance.start
        let span = utterance.end - utterance.start
        for (piece, weight) in zip(pieces, weights) {
            let end = at + span * weight / total
            cues.append(SpeechCue(start: (at * 1000).rounded() / 1000, end: (end * 1000).rounded() / 1000, text: piece))
            at = end
        }
        return cues
    }

    /// The text in lines of at most the limit: at the ends of sentences first, then at pauses, then between words (or
    /// anywhere, in Chinese and Japanese). Short neighbours join again while they fit.
    static func split(_ text: String) -> [String] {
        let wide = isWide(text)
        let limit = wide ? wideLimit : narrowLimit
        guard text.count > limit else { return [text] }
        var pieces: [String] = []
        for sentence in cut(text, after: sentenceEnds, wide: wide) {
            guard sentence.count > limit else { pieces.append(sentence); continue }
            for clause in cut(sentence, after: pauses, wide: wide) {
                guard clause.count > limit else { pieces.append(clause); continue }
                pieces += hardCut(clause, limit: limit, wide: wide)
            }
        }
        // Joined back while two neighbours fit on one line.
        var joined: [String] = []
        for piece in pieces {
            if let last = joined.last, last.count + piece.count + (wide ? 0 : 1) <= limit {
                joined[joined.count - 1] = wide ? last + piece : last + " " + piece
            } else {
                joined.append(piece)
            }
        }
        return joined
    }

    /// Pieces of `text`, each ending with one of `marks`. A Latin full stop counts only before a space (not "3.5").
    private static func cut(_ text: String, after marks: Set<Character>, wide: Bool) -> [String] {
        var pieces: [String] = [], current = ""
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            current.append(character)
            guard marks.contains(character) else { continue }
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            if character == "." || character == ":" || character == ",", let next, !next.isWhitespace, !wide { continue }
            if let next, marks.contains(next) { continue }
            let piece = current.trimmingCharacters(in: .whitespaces)
            if !piece.isEmpty { pieces.append(piece) }
            current = ""
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { pieces.append(rest) }
        return pieces
    }

    /// Even pieces of at most `limit`: between words where there are spaces, else by characters.
    private static func hardCut(_ text: String, limit: Int, wide: Bool) -> [String] {
        let parts = Int((Double(text.count) / Double(limit)).rounded(.up))
        let size = Int((Double(text.count) / Double(parts)).rounded(.up))
        if !wide {
            var lines: [String] = [], current = ""
            for word in text.split(separator: " ") {
                if !current.isEmpty, current.count + 1 + word.count > max(size, 1) {
                    lines.append(current); current = ""
                }
                current += current.isEmpty ? String(word) : " " + word
            }
            if !current.isEmpty { lines.append(current) }
            return lines
        }
        var lines: [String] = [], rest = Substring(text)
        while !rest.isEmpty {
            lines.append(String(rest.prefix(size)))
            rest = rest.dropFirst(size)
        }
        return lines
    }
}

/// The stretches of a video already listened to, in seconds: sorted, apart from each other.
public struct SpeechCoverage: Codable, Equatable, Sendable {
    public private(set) var ranges: [ClosedRange<Double>] = []
    public init(_ ranges: [ClosedRange<Double>] = []) { ranges.forEach { insert($0) } }

    /// Stretches closer than this count as one: a chunk's rounding shouldn't leave a sliver to listen to again.
    static let join = 0.05

    public mutating func insert(_ range: ClosedRange<Double>) {
        guard range.upperBound > range.lowerBound else { return }
        var merged = range, kept: [ClosedRange<Double>] = []
        for existing in ranges {
            if existing.upperBound + Self.join < merged.lowerBound || merged.upperBound + Self.join < existing.lowerBound {
                kept.append(existing)
            } else {
                merged = min(existing.lowerBound, merged.lowerBound)...max(existing.upperBound, merged.upperBound)
            }
        }
        kept.append(merged)
        ranges = kept.sorted { $0.lowerBound < $1.lowerBound }
    }

    public func contains(_ time: Double) -> Bool { ranges.contains { $0.contains(time) } }

    /// How far from `time` on is listened to without a break: `time` itself when it isn't.
    public func reach(from time: Double) -> Double {
        ranges.first { $0.lowerBound <= time + Self.join && time <= $0.upperBound }?.upperBound ?? time
    }

    /// The first stretch not listened to yet between `start` and `start + within` (and the end of the video, when known);
    /// nil when all of it was.
    public func gap(from start: Double, within: Double, duration: Double? = nil) -> Range<Double>? {
        var limit = start + within
        if let duration, duration > 0 { limit = min(limit, duration) }
        // A newly known duration may end before the playhead, including when cached coverage extends
        // farther. There is nothing to listen to in an empty/reversed window.
        guard start.isFinite, limit.isFinite, start < limit else { return nil }
        var at = start
        for range in ranges where range.upperBound > at {
            if range.lowerBound > at + Self.join { return at..<min(range.lowerBound, limit) }
            at = max(at, range.upperBound)
            if at >= limit { return nil }
        }
        return at + Self.join < limit ? at..<limit : nil
    }
}

/// A generated subtitle track: its lines in order, what was listened to, and the language spoken.
public struct SpeechTrack: Codable, Equatable, Sendable {
    /// Bumped when the model or the line making changes: older caches are made again.
    public static let version = 1
    public var version = SpeechTrack.version
    /// What the viewer chose.
    public var language: SpokenLanguage
    /// Seconds of speech heard per language the model reported, for naming the track under Automatic.
    public var heard: [String: Double] = [:]
    public private(set) var cues: [SpeechCue] = []
    public var coverage = SpeechCoverage()
    /// The video's length, once known: listened to up to it, the track is whole.
    public var duration: Double?

    public init(language: SpokenLanguage) { self.language = language }

    /// The language the track is in: the one chosen, or the one heard most under Automatic.
    public var spoken: String? { language.code ?? heard.max { $0.value < $1.value }?.key }

    /// Whether the whole video was listened to.
    public var isComplete: Bool {
        guard let duration, duration > 0 else { return false }
        return coverage.gap(from: 0, within: duration, duration: duration) == nil
    }

    /// Adds what was heard: its lines in order, and its language. A line that mostly overlaps one already there was
    /// heard twice (listening began again a little before a seek's place) and is left out.
    public mutating func add(_ utterance: SpeechUtterance) {
        let lines = SpeechLines.cues(utterance)
        guard !lines.isEmpty else { return }
        if let language = utterance.language, !language.isEmpty { heard[language, default: 0] += utterance.end - utterance.start }
        for line in lines {
            let overlaps = cues.contains { cue in
                let shared = min(cue.end, line.end) - max(cue.start, line.start)
                return shared > 0.5 * min(cue.end - cue.start, line.end - line.start)
            }
            if overlaps { continue }
            let index = cues.firstIndex { $0.start > line.start } ?? cues.endIndex
            cues.insert(line, at: index)
        }
    }

    /// The lines as shown: each up for at least `SpeechLines.shortest` and a little past its end, never into the next.
    public var shown: [SpeechCue] {
        cues.enumerated().map { index, cue in
            let next = index + 1 < cues.count ? cues[index + 1].start : .infinity
            let end = min(max(cue.end + SpeechLines.linger, cue.start + SpeechLines.shortest), next)
            return SpeechCue(start: cue.start, end: max(cue.end, min(end, next)), text: cue.text)
        }
    }

    /// The track as SubRip, what the player reads it as.
    public func srt() -> String {
        shown.enumerated().map { index, cue in
            "\(index + 1)\n\(Self.stamp(cue.start)) --> \(Self.stamp(cue.end))\n\(cue.text)\n"
        }.joined(separator: "\n")
    }

    static func stamp(_ seconds: Double) -> String {
        let total = Int((max(0, seconds) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", total / 3_600_000, total / 60_000 % 60, total / 1000 % 60, total % 1000)
    }

    /// The track as a document the player shows; nil while it has no lines yet.
    public func document(id: String, name: String) -> SubtitleDocument? {
        guard !cues.isEmpty else { return nil }
        // No language of its own: the name says it ("Generated (Japanese)"), and a heard language isn't a pick to remember.
        return try? SubtitleDocument(id: id, name: name, language: "", data: Data(srt().utf8), format: "srt", encoding: .utf8)
    }
}

/// Generated tracks kept on the device, one per video and language, so playing it again shows them at once and goes on
/// where listening stopped. In Caches: the system may clear it, and it is made again then.
public enum SpeechSubtitleCache {
    public static var folder: URL { URL.cachesDirectory.appending(path: "GeneratedSubtitles", directoryHint: .isDirectory) }
    /// The most tracks kept; the least recently used go first.
    static let kept = 300

    /// The file of a video's track in a language: a digest, as video keys hold addresses.
    static func file(video: String, language: SpokenLanguage, in folder: URL) -> URL {
        let digest = SHA256.hash(data: Data((video + "|" + language.rawValue).utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: digest + ".json")
    }

    public static func load(video: String, language: SpokenLanguage, folder: URL = folder) -> SpeechTrack? {
        let url = file(video: video, language: language, in: folder)
        guard let data = try? Data(contentsOf: url), let track = try? JSONDecoder().decode(SpeechTrack.self, from: data),
              track.version == SpeechTrack.version, track.language == language else { return nil }
        // Used now: it is kept longer than ones not played for a while.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return track
    }

    public static func save(_ track: SpeechTrack, video: String, folder: URL = folder) {
        let manager = FileManager.default
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(track) else { return }
        try? data.write(to: file(video: video, language: track.language, in: folder), options: .atomic)
        prune(folder)
    }

    static func prune(_ folder: URL, keeping limit: Int = kept) {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys), files.count > limit else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast) }
        for (file, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(limit) { try? FileManager.default.removeItem(at: file) }
    }

    public static func removeAll() { try? FileManager.default.removeItem(at: folder) }
}
