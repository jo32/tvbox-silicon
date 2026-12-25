import Foundation

/// Finds sources by name the way people type them (#4801, #6265): the name itself, its pinyin, its initials, or a mix of
/// the two, so `wo`, `wanou`, `wano` and `wanO` all find 玩偶. Every source search shares it: the Sources page, Find a
/// source on the Sources tab, Sources to Search, a group's Add Sources and the assistant's source list.
///
/// Rules, after both sides are folded (case, width and accents ignored; traditional characters read as simplified;
/// emoji, punctuation and decorations such as `|`, `·` and `┃` dropped, so 🥬百度资源 and 玩偶|4K are 百度资源 and 玩偶4k):
/// - the name contains the query;
/// - or a query of Latin letters and digits spells a run of the name's characters, each by a prefix of its pinyin,
///   starting at any character: initials (`bdzy`), whole syllables (`baidu`) or both mixed (`baiduzy`, `bdziyuan`).
///   A run of Latin letters or digits in the name counts as one syllable (`wo4k` finds 玩偶|4K).
/// A character read more than one way (重 zhong/chong, 长 chang/zhang, 行 xing/hang) matches by any of its readings.
///
/// Each name is worked out once and kept, so filtering thousands of sources on every keystroke stays well under a
/// frame; `warm(_:)` reads a whole list's new characters in one transliteration.
public enum SourceNameMatch {
    /// What was typed, folded once per keystroke.
    public struct Query: Sendable, Equatable {
        /// The folded text: letters and digits only.
        public let text: String
        /// The text as bytes when it is all ASCII letters and digits, which can spell pinyin; nil otherwise.
        let latin: [UInt8]?

        public init(_ typed: String) {
            text = SourceNameMatch.fold(typed)
            latin = !text.isEmpty && text.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) } ? Array(text.utf8) : nil
        }

        public var isEmpty: Bool { text.isEmpty }
    }

    /// Whether `name` is one the query finds. An empty query finds every name.
    public static func matches(_ query: Query, _ name: String) -> Bool {
        guard !query.isEmpty else { return true }
        let entry = entry(for: name)
        if entry.folded.contains(query.text) { return true }
        guard let latin = query.latin else { return false }
        return spells(latin, entry.units)
    }

    /// Whether `query` names a source by its key: a word of the key after its kind (`csp_`, `py_`…) starts with the
    /// query, at least two letters long. A key carries the name sources are known by among their users (`wogg`).
    public static func matches(_ query: Query, key: String) -> Bool {
        guard let latin = query.latin, latin.count >= 2 else { return false }
        let words = key.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        return words.dropFirst(words.count > 1 ? 1 : 0).contains { $0.hasPrefix(query.text) }
    }

    /// Works out every name not seen yet, transliterating their new characters in one pass.
    public static func warm<Names: Sequence>(_ names: Names) where Names.Element == String {
        var missing: [String] = []
        lock.lock()
        for name in names where entries[name] == nil { missing.append(name) }
        lock.unlock()
        guard !missing.isEmpty else { return }
        let folded = missing.map(fold)
        Pinyin.learn(folded.joined())
        var built: [String: Entry] = [:]
        for (name, text) in zip(missing, folded) { built[name] = Entry(folded: text) }
        lock.lock()
        if entries.count + built.count > limit { entries.removeAll(keepingCapacity: true) }
        entries.merge(built) { _, new in new }
        lock.unlock()
    }

    // MARK: Names

    struct Entry {
        /// The name folded like a query.
        let folded: String
        /// The name as syllables, each with every way to read it: a Han character's pinyin readings, a run of Latin
        /// letters and digits as itself, any other letter as itself.
        let units: [[[UInt8]]]

        init(folded: String) {
            self.folded = folded
            var units: [[[UInt8]]] = []
            var run: [UInt8] = []
            func endRun() { if !run.isEmpty { units.append([run]); run = [] } }
            for character in folded {
                if character.isASCII, let byte = character.asciiValue {
                    run.append(byte)
                    continue
                }
                endRun()
                if let readings = Pinyin.readings(character) {
                    units.append(readings.map { Array($0.utf8) })
                } else {
                    units.append([Array(String(character).utf8)])
                }
            }
            endRun()
            self.units = units
        }
    }

    nonisolated(unsafe) private static var entries: [String: Entry] = [:]
    private static let lock = NSLock()
    /// Names kept before the cache starts over: far more than the largest library's sources.
    private static let limit = 50_000

    static func entry(for name: String) -> Entry {
        lock.lock()
        if let entry = entries[name] { lock.unlock(); return entry }
        lock.unlock()
        warm(CollectionOfOne(name))
        lock.lock()
        defer { lock.unlock() }
        return entries[name] ?? Entry(folded: fold(name))
    }

    /// Letters and digits only, lowercased, without accents, half width, with traditional characters as simplified.
    static func fold(_ text: String) -> String {
        let plain = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var kept = String.UnicodeScalarView()
        var han = false
        for scalar in plain.unicodeScalars where scalar.properties.isAlphabetic || scalar.properties.generalCategory == .decimalNumber {
            // Letters that are only marks or modifiers (a variation selector, a skin tone) went with their emoji.
            if scalar.properties.generalCategory == .modifierLetter { continue }
            if Pinyin.isHan(scalar) { han = true }
            kept.append(scalar)
        }
        let folded = String(kept).lowercased()
        guard han else { return folded }
        return folded.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? folded
    }

    /// Whether `query` is spelled by consecutive units from any one of them, each by a prefix of one of its readings.
    static func spells(_ query: [UInt8], _ units: [[[UInt8]]]) -> Bool {
        guard !query.isEmpty, !units.isEmpty else { return false }
        let first = query[0]
        let width = query.count + 1
        // Places already known to fail (unit, position in the query), so a long name of many readings stays linear.
        var failed = [Bool](repeating: false, count: (units.count + 1) * width)
        func from(_ unit: Int, _ at: Int) -> Bool {
            if at == query.count { return true }
            if unit == units.count || failed[unit * width + at] { return false }
            for reading in units[unit] {
                var length = 0
                let most = min(reading.count, query.count - at)
                while length < most, reading[length] == query[at + length] { length += 1 }
                // The longest prefix first: a whole syllable before its initial.
                var take = length
                while take > 0 {
                    if from(unit + 1, at + take) { return true }
                    take -= 1
                }
            }
            failed[unit * width + at] = true
            return false
        }
        for start in units.indices where units[start].contains(where: { $0.first == first }) {
            if from(start, 0) { return true }
        }
        return false
    }

    // MARK: Pinyin

    /// Each Han character's pinyin, toneless: the system's reading first (`mandarinToLatin`), then the other common
    /// readings of characters read more than one way, so either finds the name.
    enum Pinyin {
        nonisolated(unsafe) private static var known: [Character: [String]] = [:]
        private static let lock = NSLock()

        static func isHan(_ scalar: Unicode.Scalar) -> Bool {
            switch scalar.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F: true
            default: false
            }
        }

        static func readings(_ character: Character) -> [String]? {
            guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first, isHan(scalar) else { return nil }
            lock.lock()
            if let readings = known[character] { lock.unlock(); return readings }
            lock.unlock()
            learn(String(character))
            lock.lock()
            defer { lock.unlock() }
            return known[character]
        }

        /// Reads every Han character of `text` not known yet, in one transliteration.
        static func learn(_ text: String) {
            lock.lock()
            var seen = Set<Character>()
            let missing = text.filter { character in
                guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1, isHan(scalar) else { return false }
                return known[character] == nil && seen.insert(character).inserted
            }
            lock.unlock()
            guard !missing.isEmpty else { return }
            let characters = Array(missing)
            let latin = characters.map(String.init).joined(separator: "\n")
                .applyingTransform(.mandarinToLatin, reverse: false)?.lowercased() ?? ""
            func spell(_ text: String) -> [Substring] {
                (text.applyingTransform(.stripDiacritics, reverse: false) ?? text).split(separator: "\n", omittingEmptySubsequences: false)
            }
            let spelled = spell(latin)
            // ü is typed v on a keyboard (绿 lv, 女 nv): the reading with v as well as the one with u.
            let typed = spell(String(latin.map { "üǖǘǚǜ".contains($0) ? "v" : $0 }))
            var learned: [Character: [String]] = [:]
            for (index, character) in characters.enumerated() {
                var readings: [String] = []
                for list in [spelled, typed] where index < list.count {
                    let reading = String(list[index].filter { $0.isASCII && $0.isLetter })
                    if !reading.isEmpty, !readings.contains(reading) { readings.append(reading) }
                }
                for other in polyphones[character] ?? [] where !readings.contains(other) { readings.append(other) }
                learned[character] = readings.isEmpty ? [String(character)] : readings
            }
            lock.lock()
            known.merge(learned) { old, _ in old }
            lock.unlock()
        }

        /// Characters often read more than one way in names, with the readings the system's single reading misses
        /// (it reads 长 as zhang and 重 as zhong). Either reading finds the name.
        static let polyphones: [Character: [String]] = [
            "长": ["chang", "zhang"], "重": ["zhong", "chong"], "行": ["xing", "hang"], "乐": ["le", "yue"],
            "还": ["hai", "huan"], "藏": ["cang", "zang"], "传": ["chuan", "zhuan"], "调": ["diao", "tiao"],
            "朝": ["chao", "zhao"], "便": ["bian", "pian"], "解": ["jie", "xie"], "单": ["dan", "shan", "chan"],
            "曾": ["ceng", "zeng"], "都": ["dou", "du"], "觉": ["jue", "jiao"], "降": ["jiang", "xiang"],
            "弹": ["dan", "tan"], "了": ["le", "liao"], "着": ["zhe", "zhao", "zhuo"], "和": ["he", "huo", "hu"],
            "地": ["di", "de"], "的": ["de", "di"], "大": ["da", "dai"], "落": ["luo", "la", "lao"],
            "薄": ["bo", "bao"], "盛": ["sheng", "cheng"], "省": ["sheng", "xing"], "校": ["xiao", "jiao"],
            "角": ["jiao", "jue"], "差": ["cha", "chai", "ci"], "系": ["xi", "ji"], "沈": ["shen", "chen"],
            "区": ["qu", "ou"], "尾": ["wei", "yi"], "奇": ["qi", "ji"], "番": ["fan", "pan"], "茄": ["qie", "jia"],
            "率": ["lv", "shuai"], "厦": ["sha", "xia"], "柏": ["bai", "bo"], "会": ["hui", "kuai"],
            "给": ["gei", "ji"], "露": ["lu", "lou"],
            "雀": ["que", "qiao"], "仇": ["chou", "qiu"], "查": ["cha", "zha"],
            "折": ["zhe", "she"], "得": ["de", "dei"], "度": ["du", "duo"],
            "壳": ["ke", "qiao"], "拓": ["tuo", "ta"], "参": ["can", "shen"], "宿": ["su", "xiu"], "属": ["shu", "zhu"],
            "约": ["yue", "yao"],
            "仔": ["zai", "zi"], "秘": ["mi", "bi"], "汤": ["tang", "shang"],
        ]
    }
}

extension Site {
    /// Whether a typed query finds this source: by its name (or the name the viewer gave it and the subscription's
    /// own), its note, or a word of its key (`SourceNameMatch`).
    public func matches(_ query: SourceNameMatch.Query) -> Bool {
        guard !query.isEmpty else { return true }
        return SourceNameMatch.matches(query, name)
            || ownName.map { SourceNameMatch.matches(query, $0) } == true
            || note.map { SourceNameMatch.matches(query, $0) } == true
            || SourceNameMatch.matches(query, key: sourceKey)
    }
}

extension Array where Element == SourceGroup {
    /// The sources a typed query finds (`Site.matches`), under their groups; groups left empty drop out. An empty query
    /// keeps everything. A query that finds a group's own title, or the text kept for it in `groupText` (a
    /// subscription's note, the tag its viewer gave it, #6468), keeps the whole group when none of its sources
    /// match by themselves: "4K" still finds the 4K sources of a subscription with 4K in its name.
    public func matching(_ typed: String, groupText: [String: String] = [:]) -> [SourceGroup] {
        let query = SourceNameMatch.Query(typed)
        guard !query.isEmpty else { return self }
        SourceNameMatch.warm(lazy.flatMap(\.sites).flatMap { [$0.name, $0.ownName, $0.note].compactMap { $0 } })
        SourceNameMatch.warm(flatMap { [$0.title, groupText[$0.id]].compactMap { $0 } })
        return compactMap { group in
            var kept = group
            kept.sites = group.sites.filter { $0.matches(query) }
            if !kept.sites.isEmpty { return kept }
            // Only names people gave: the built-in groups' titles are the app's own English keys.
            switch group.kind {
            case .subscription, .folder: break
            default: return nil
            }
            let named = SourceNameMatch.matches(query, group.title)
                || groupText[group.id].map({ SourceNameMatch.matches(query, $0) }) == true
            return named ? group : nil
        }
    }
}
