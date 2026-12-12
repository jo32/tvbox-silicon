import Foundation
#if canImport(SherpaOnnxC) && arch(arm64)
import SherpaOnnxC
#endif

/// Kokoro v1.1-zh's text front end, as sherpa-onnx v2.0.4 runs it (`OfflineTtsKokoroImpl::TokenizeFromLexiconStr`,
/// `ParseLexiconFile` and `ReadTokens`): the rule FSTs read numbers, dates and phone numbers out in Chinese, then
/// the longest phrase in `lexicon-zh.txt` / `lexicon-us-en.txt` gives each stretch of text its phonemes (bopomofo with
/// tones for Chinese), which `tokens.txt` turns into the model's token IDs. The GPU voice (`KokoroGPUVoice`) uses
/// it so it reads exactly as the CPU one; `TVBoxProbe --tts-tokens` checks the two give the same IDs.
public final class KokoroTokenizer: @unchecked Sendable {
    private let tokenIDs: [String: Int32]
    private let lexicon: [String: [String]]
    private let maxPhraseWords: Int
    private let normalizers: [KokoroTextNormalizer]

    public init(folder: URL) throws {
        func text(_ name: String) throws -> String {
            guard let data = FileManager.default.contents(atPath: folder.appending(path: name).path),
                  let text = String(data: data, encoding: .utf8) else { throw KokoroError.missingModel }
            return text
        }
        var ids: [String: Int32] = [:]
        for line in try text("tokens.txt").split(separator: "\n", omittingEmptySubsequences: false) {
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" })
            // A line with only an ID is the space.
            if fields.count == 1, let id = Int32(fields[0]) { ids[" "] = id }
            else if fields.count == 2, let id = Int32(fields[1]) { ids[String(fields[0])] = id }
        }
        tokenIDs = ids
        var lexicon: [String: [String]] = [:]
        var longest = 1
        // The order sherpa-onnx loads them in (`KokoroVoice`): later files win.
        for name in ["lexicon-us-en.txt", "lexicon-zh.txt"] {
            for line in try text(name).split(separator: "\n") {
                guard let entry = Self.entry(line) else { continue }
                lexicon[entry.key] = entry.phonemes
                longest = max(longest, Self.lookupWords(entry.key))
            }
        }
        self.lexicon = lexicon
        maxPhraseWords = longest
        normalizers = ["date-zh.fst", "phone-zh.fst", "number-zh.fst"].compactMap { KokoroTextNormalizer(path: folder.appending(path: $0).path) }
    }

    /// The token IDs for one stretch of text, with the PAD (0) at both ends as the model wants them, and the text's
    /// closing punctuation mark spoken (sherpa-onnx adds it when the tokens don't end with it). Empty when nothing in
    /// it can be said.
    public func tokens(_ text: String) -> [Int32] {
        let normalized = Self.replacingPunctuation(self.normalized(text))
        let words = Self.words(normalized)
        var ids: [Int32] = []
        var i = 0
        while i < words.count {
            let word = words[i]
            if word == " " {
                if let id = tokenIDs[" "] { ids.append(id) }
                i += 1
                continue
            }
            if Self.isPunctuation(word) {
                if let id = tokenIDs[word] { ids.append(id) }
                i += 1
                continue
            }
            var found = false
            for length in stride(from: min(maxPhraseWords, words.count - i), through: 1, by: -1) {
                var phrase = ""
                for j in i..<(i + length) {
                    let previousCJK = phrase.unicodeScalars.last.map(Self.isCJK) ?? false
                    let currentCJK = words[j].unicodeScalars.first.map(Self.isCJK) ?? false
                    if j > i && !(previousCJK && currentCJK) { phrase.append(" ") }
                    phrase += Self.lexiconKey(words[j])
                }
                if let phonemes = lexicon[phrase] {
                    ids += phonemes.compactMap { tokenIDs[$0] }
                    i += length
                    found = true
                    break
                }
            }
            if found { continue }
            if word.unicodeScalars.contains(where: Self.isCJK) {
                for scalar in word.unicodeScalars {
                    if let phonemes = lexicon[Self.lexiconKey(String(scalar))] { ids += phonemes.compactMap { tokenIDs[$0] } }
                }
            } else if word.contains("-") {
                // "two-thirds": each part on its own.
                for part in word.split(separator: "-") {
                    let key = Self.lexiconKey(part.trimmingCharacters(in: .whitespaces))
                    if let phonemes = lexicon[key] { ids += phonemes.compactMap { tokenIDs[$0] } }
                }
            }
            i += 1
        }
        guard !ids.isEmpty else { return [] }
        // The closing mark, as sherpa-onnx's Generate adds it.
        let trimmed = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        if let last = trimmed.last.map(String.init), Self.isPunctuation(last), let id = tokenIDs[last], ids.last != id {
            ids.append(id)
        }
        return [0] + ids + [0]
    }

    /// The text after the rule FSTs, in sherpa-onnx's order.
    public func normalized(_ text: String) -> String { normalizers.reduce(text) { $1.normalize($0) } }

    // MARK: sherpa-onnx's text helpers

    /// `ReplacePunctuations`, then NFC.
    static func replacingPunctuation(_ text: String) -> String {
        var result = text
        for (from, to) in [("，", ","), ("、", ","), ("；", ";"), ("：", ","), (":", ","), ("。", "."), ("？", "?"), ("！", "!"), ("…", "...")] {
            result = result.replacingOccurrences(of: from, with: to)
        }
        return result.precomposedStringWithCanonicalMapping
    }

    /// Spaces, punctuation marks and CJK characters each on their own; other runs of characters as words.
    static func words(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        func flush() { if !current.isEmpty { words.append(current); current = "" } }
        for scalar in text.unicodeScalars {
            switch scalar {
            case " ", "\t", "\n", "\r":
                flush(); words.append(" ")
            case "，", "、", "：": flush(); words.append(",")
            case "。": flush(); words.append(".")
            case "！": flush(); words.append("!")
            case "？": flush(); words.append("?")
            case "；": flush(); words.append(";")
            case "…": flush(); words.append("...")
            case ",", ".", "!", "?", ";", ":":
                flush(); words.append(String(scalar))
            default:
                if isCJK(scalar) { flush(); words.append(String(scalar)) } else { current.unicodeScalars.append(scalar) }
            }
        }
        flush()
        return words
    }

    static func isPunctuation(_ text: String) -> Bool { text.count == 1 && ",.;:!?".contains(text) }

    /// sherpa-onnx's `IsCJK` (CJK, kana, Hangul and full-width ranges).
    static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        let c = scalar.value
        return (0x1100...0x11FF).contains(c) || (0x2E80...0xA4CF).contains(c) || (0xA840...0xD7AF).contains(c)
            || (0xF900...0xFAFF).contains(c) || (0xFE30...0xFE4F).contains(c) || (0xFF65...0xFFDC).contains(c)
            || (0x20000...0x2FFFF).contains(c)
    }

    /// `NormalizeLexiconKey`: NFC, simple lower case, NFC.
    static func lexiconKey(_ text: String) -> String {
        var lowered = String.UnicodeScalarView()
        for scalar in text.precomposedStringWithCanonicalMapping.unicodeScalars {
            let mapping = scalar.properties.lowercaseMapping.unicodeScalars
            if mapping.count == 1, let first = mapping.first { lowered.append(first) } else { lowered.append(scalar) }
        }
        return String(lowered).precomposedStringWithCanonicalMapping
    }

    /// An upper bound on the words a key spans in `tokens`: its character count. sherpa-onnx counts them more
    /// tightly (`CountLexiconPhraseWords`), but a key only matches a phrase of as many words as it has, so trying
    /// longer phrases first finds the same matches.
    static func lookupWords(_ key: String) -> Int { key.unicodeScalars.count }

    /// One line of a lexicon (`ParseLexiconFile`): "word || p1 p2" or "word p1 p2"; phonemes that don't end in a
    /// digit or Latin letter are split into their characters (IPA), ones that do (pinyin-like) stay whole.
    static func entry(_ line: Substring) -> (key: String, phonemes: [String])? {
        guard !line.isEmpty, line.first != "#" else { return nil }
        let key: String
        let phonemeText: Substring
        if let bars = line.range(of: "||") {
            key = lexiconKey(line[..<bars.lowerBound].trimmingCharacters(in: .whitespaces))
            phonemeText = line[bars.upperBound...]
        } else {
            let fields = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard let word = fields.first else { return nil }
            key = lexiconKey(String(word))
            phonemeText = fields.count > 1 ? fields[1] : ""
        }
        var phonemes: [String] = []
        for phone in phonemeText.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" }) {
            let scalars = phone.unicodeScalars
            if scalars.count <= 1 { phonemes.append(String(phone)); continue }
            let last = scalars[scalars.index(before: scalars.endIndex)]
            if ("0"..."9").contains(last) || ("a"..."z").contains(last) || ("A"..."Z").contains(last) {
                phonemes.append(String(phone))
            } else {
                phonemes += scalars.map { String($0) }
            }
        }
        guard !key.isEmpty, !phonemes.isEmpty else { return nil }
        return (key, phonemes)
    }
}

/// One of the model's rule FSTs (`kaldifst::TextNormalizer`, through `Scripts/sherpa-onnx-extras`).
final class KokoroTextNormalizer: @unchecked Sendable {
    #if canImport(SherpaOnnxC) && arch(arm64)
    private let handle: UnsafeMutableRawPointer

    init?(path: String) {
        guard FileManager.default.fileExists(atPath: path), let handle = YingxiaTextNormalizerCreate(path) else { return nil }
        self.handle = handle
    }

    deinit { YingxiaTextNormalizerDestroy(handle) }

    func normalize(_ text: String) -> String {
        guard let result = YingxiaTextNormalizerNormalize(handle, text) else { return text }
        defer { YingxiaTextNormalizerFreeString(result) }
        return String(cString: result)
    }
    #else
    init?(path: String) { return nil }
    func normalize(_ text: String) -> String { text }
    #endif
}
