import Foundation
import Testing
@testable import TVCore

// The text front end needs only these three synthetic text files. There are no rule FSTs, model weights,
// voices, downloads or platform-specific GPU calls involved in these fixtures.
private func withKokoroTokenizer(tokens: String, english: String, chinese: String,
                                 _ check: (KokoroTokenizer) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "kokoro-tokenizer-\(UUID().uuidString)",
                                                                   directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    for (file, contents) in [("tokens.txt", tokens), ("lexicon-us-en.txt", english), ("lexicon-zh.txt", chinese)] {
        try contents.write(to: folder.appending(path: file), atomically: true, encoding: .utf8)
    }
    try check(KokoroTokenizer(folder: folder))
}

@Test func kokoroTokenizerReadsTokenAndLexiconFormats() throws {
    try withKokoroTokenizer(tokens: """
        p1 11
        p2\t12
        p3 13
        ni3 14
        ʃ 15
        ɑ 16
        ㄋ 17
        ㄧ 18
        ˇ 19
        7
        bad nope
        extra 20 trailing
        huge 2147483648
        """, english: """
        # comment
        alpha p1
        beta\tp2
        ipa || ʃɑ
        pinyin ni3
        incomplete || p1 bad extra huge
        no-phones
        empty ||
        """, chinese: """
        alpha || p3
        甲 || ㄋㄧˇ
        """) { tokenizer in
        // The later Chinese lexicon wins on a duplicate key.
        #expect(tokenizer.tokens("alpha") == [0, 13, 0])
        #expect(tokenizer.tokens("beta") == [0, 12, 0])
        // IPA ending in a non-Latin scalar is split; a pinyin-like token ending in a digit stays whole.
        #expect(tokenizer.tokens("ipa") == [0, 15, 16, 0])
        #expect(tokenizer.tokens("pinyin") == [0, 14, 0])
        #expect(tokenizer.tokens("甲") == [0, 17, 18, 19, 0])
        #expect(tokenizer.tokens(" ") == [0, 7, 0])
        // Bad token table rows are ignored; the valid listed phoneme still survives.
        #expect(tokenizer.tokens("incomplete") == [0, 11, 0])
        #expect(tokenizer.tokens("comment").isEmpty)
        #expect(tokenizer.tokens("no-phones").isEmpty)
        #expect(tokenizer.tokens("empty").isEmpty)
    }
}

@Test func kokoroTokenizerNormalizesLexiconKeysAndInput() throws {
    try withKokoroTokenizer(tokens: """
        p1 21
        p2 22
        p3 23
        """, english: """
        CAFÉ || p1
        A\u{0301}BC p3
        """, chinese: """
        CAFE\u{0301} || p2
        """) { tokenizer in
        // The normalized duplicate key overrides the earlier spelling, independent of input composition/case.
        for input in ["CAFÉ", "café", "Cafe\u{0301}"] {
            #expect(tokenizer.tokens(input) == [0, 22, 0], Comment(rawValue: input))
        }
        #expect(tokenizer.tokens("ábc") == [0, 23, 0])
        #expect(tokenizer.tokens("A\u{0301}BC") == [0, 23, 0])
    }
}

@Test func kokoroTokenizerUsesLongestPhraseAndFallsBack() throws {
    try withKokoroTokenizer(tokens: """
        p1 31
        p2 32
        p3 33
        p4 34
        p5 35
        p6 36
        """, english: """
        alpha p5
        beta p6
        """, chinese: """
        甲 p1
        乙 p4
        丁 p4
        甲乙 || p2
        甲乙丙 || p3
        """) { tokenizer in
        #expect(tokenizer.tokens("甲乙丙") == [0, 33, 0])
        // No three-character entry for this phrase: try the longest remaining prefix, then the single character.
        #expect(tokenizer.tokens("甲乙丁") == [0, 32, 34, 0])
        #expect(tokenizer.tokens("乙甲") == [0, 34, 31, 0])
        // An unknown CJK character is skipped, without eating the recognized neighbors.
        #expect(tokenizer.tokens("甲未知丁") == [0, 31, 34, 0])
        // There is no compound lexicon entry; the hyphenated word falls back to its individual parts.
        #expect(tokenizer.tokens("ALPHA-BETA") == [0, 35, 36, 0])
        #expect(tokenizer.tokens("unknown").isEmpty)
    }
}

@Test func kokoroTokenizerPadsAndPreservesClosingPunctuation() throws {
    try withKokoroTokenizer(tokens: """
        p1 41
        p2 42
        . 43
        ! 44
        ? 45
        , 46
        ; 47
        48
        """, english: """
        alpha p1
        """, chinese: """
        甲 p1
        乙 p2
        """) { tokenizer in
        #expect(tokenizer.tokens("").isEmpty)
        #expect(tokenizer.tokens("unlisted").isEmpty)
        #expect(tokenizer.tokens("alpha") == [0, 41, 0])
        // Chinese punctuation folds to the token table's ASCII marks; the final mark is not appended twice.
        #expect(tokenizer.tokens("alpha。") == [0, 41, 43, 0])
        #expect(tokenizer.tokens("alpha！") == [0, 41, 44, 0])
        #expect(tokenizer.tokens("甲、乙？") == [0, 41, 46, 42, 45, 0])
        #expect(tokenizer.tokens("甲；乙。") == [0, 41, 47, 42, 43, 0])
        // The final punctuation is still present immediately before PAD when the source ends in whitespace.
        #expect(Array(tokenizer.tokens("alpha。 ").suffix(2)) == [43, 0])
    }
}
