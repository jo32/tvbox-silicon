import Foundation

/// The kinds of subtitle the viewer can rank (#8289): the bilingual English–Chinese tracks, Chinese translated from
/// English, plain Simplified or Traditional Chinese, English alone, and anything else. Each is classified from what a
/// track says about itself — its language tag, its title or file name, and for a file its own lines.
public enum SubtitlePriorityKind: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    /// 英简中: English and Simplified Chinese together, a line of each.
    case bilingualSimplified = "bilingual-simplified"
    /// 英繁中: English and Traditional Chinese together.
    case bilingualTraditional = "bilingual-traditional"
    /// 英翻中: Chinese translated from English.
    case englishTranslatedChinese = "english-translated-chinese"
    /// 简中: Simplified Chinese alone.
    case simplifiedChinese = "simplified-chinese"
    /// 繁中: Traditional Chinese alone.
    case traditionalChinese = "traditional-chinese"
    /// 英文: English alone.
    case english
    /// Anything else, or a subtitle with too little known to classify.
    case other

    public var id: String { rawValue }

    /// The name the settings page shows, in the app's language ("英简中", "English + Simplified Chinese").
    public var title: String {
        switch self {
        case .bilingualSimplified: L10n.text("English + Simplified Chinese")
        case .bilingualTraditional: L10n.text("English + Traditional Chinese")
        case .englishTranslatedChinese: L10n.text("Chinese translated from English")
        case .simplifiedChinese: L10n.text("Chinese (Simplified)")
        case .traditionalChinese: L10n.text("Chinese (Traditional)")
        case .english: L10n.text("English")
        case .other: L10n.text("Other Subtitles")
        }
    }
}

/// Parsing a subtitle track or file into a `SubtitlePriorityKind` and picking the best of several, for the viewer's
/// saved order (`SubtitlePriorityList`).
public enum SubtitlePriority {
    /// What is known of one subtitle track or file for classifying it: its language tag, its title or file name, its
    /// lines when it is a file (the first part is enough), and its forced/SDH/commentary kind.
    public struct Descriptor: Equatable, Sendable {
        public var language: String?
        public var title: String?
        public var text: String?
        public var kind: TrackKind

        public init(language: String? = nil, title: String? = nil, text: String? = nil, kind: TrackKind = []) {
            self.language = language; self.title = title; self.text = text; self.kind = kind
        }

        /// An embedded track the player's menus list (`TrackLabel`): a repackaged track's title or rendition names
        /// its language and script.
        public init(_ option: TrackLabel.Option) {
            self.init(language: option.language, title: option.title ?? option.rendition, kind: option.kind)
        }

        /// An mpv or AetherEngine track, named as the app's menus name it.
        public init(_ track: MPVTrack) {
            self.init(track.label)
        }
    }

    /// Which kind a track is (#8289). A title or file name that says it is bilingual wins; then one that says it is
    /// translated from English; then plain Chinese, English or anything else. A Chinese script is read from the title
    /// (`简体`, `繁体`, `CHS`, `CHT`), else from the text, else from the language tag (`zh-Hans`, `zh-Hant`).
    public static func classify(_ descriptor: Descriptor) -> SubtitlePriorityKind {
        let language = SubtitleLanguage.normalized(descriptor.language ?? "")
        if !language.isEmpty, !language.hasPrefix("zh"), language != "en" { return .other }
        let title = (descriptor.title ?? "").lowercased()
        let text = descriptor.text.map { String($0.prefix(40_000)) }
        let script = script(language: language, title: title, text: text)
        let chinese = language.hasPrefix("zh")
            || (language.isEmpty && (script != nil || containsChinese(title) || text.map(isChineseText) == true))
        if bilingualPhrases.contains(where: title.contains) {
            return script == "zh-Hant" ? .bilingualTraditional : .bilingualSimplified
        }
        if language == "en" { return .english }
        if isTranslated(title: title) { return .englishTranslatedChinese }
        if text.map(isBilingual) == true {
            return script == "zh-Hant" ? .bilingualTraditional : .bilingualSimplified
        }
        if chinese { return script == "zh-Hant" ? .traditionalChinese : .simplifiedChinese }
        if let text { return isEnglishText(text) ? .english : .other }
        return isEnglishTitle(title) ? .english : .other
    }

    /// The Chinese script a track is written in: what its title names, else its lines, else its language tag.
    public static func script(language: String, title: String, text: String?) -> String? {
        if let named = SubtitleLanguageGuess.script(inName: title) { return named }
        // The short forms a bilingual file name uses ("简英双语", "英繁双语"): `SubtitleLanguageGuess` knows the
        // longer names; both scripts named at once leave it unknown.
        let both = ["简繁", "繁简", "簡繁", "繁簡"].contains(where: title.contains)
        let simplified = ["简英", "英简", "簡英", "英簡"].contains(where: title.contains)
        let traditional = ["繁英", "英繁"].contains(where: title.contains)
        if !both, simplified != traditional { return simplified ? "zh-Hans" : "zh-Hant" }
        // A track tagged only as Chinese (`chi`), as in most films and series from streaming services, says which in
        // English or in one character: "Simplified", "Chinese (Traditional)", "简", "繁".
        if !both, language.hasPrefix("zh") {
            let simplified = ["simplified", "简", "簡"].contains(where: title.contains)
            let traditional = ["traditional", "繁"].contains(where: title.contains)
            if simplified != traditional { return simplified ? "zh-Hans" : "zh-Hant" }
        }
        if let text, let written = SubtitleLanguageGuess.script(inText: text) { return written }
        if language == "zh-Hans" || language == "zh-Hant" { return language }
        return nil
    }

    /// The phrases a title or file name uses for a bilingual English–Chinese subtitle.
    private static let bilingualPhrases = [
        "双语", "雙語", "双字", "雙字", "中英", "英中", "简英", "英简", "簡英", "英簡", "繁英", "英繁",
        "英简中", "英繁中", "简英中", "繁英中", "英簡中", "簡英中",
        "eng+chs", "chs+eng", "eng+cht", "cht+eng", "eng&chs", "chs&eng", "eng & chs", "chs & eng",
        "eng-cht", "cht-eng", "eng-chs", "chs-eng", "eng.chs", "chs.eng", "eng_cht", "cht_eng", "eng_chs", "chs_eng",
        "english+chinese", "chinese+english", "english & chinese", "english and chinese", "english-chinese",
        "chinese-english", "english.chinese", "bilingual", "dual language",
    ]

    /// The phrases a title or file name uses for Chinese translated from English.
    private static let translatedPhrases = [
        "英翻", "英譯", "英译", "机翻", "機翻", "机器翻译", "機器翻譯", "machine translation", "machine-translated",
        "machine translated", "auto-translated", "auto translated", "translated from english", "english translation",
    ]

    private static func isTranslated(title: String) -> Bool {
        translatedPhrases.contains(where: title.contains)
    }

    /// Whether a subtitle file pairs Chinese and English lines (the text of one cue of each per breath): at least two
    /// lines of each and neither under a fifth of the lines it counts. Reads the first 40 000 characters.
    public static func isBilingual(_ text: String) -> Bool {
        var chinese = 0, english = 0, counted = 0
        for line in text.prefix(40_000).split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.count >= 2 else { continue }
            if containsChinese(trimmed) {
                chinese += 1; counted += 1
            } else if latinLetters(trimmed) >= 2 {
                english += 1; counted += 1
            }
        }
        guard counted >= 4, chinese >= 2, english >= 2 else { return false }
        return chinese * 5 >= counted && english * 5 >= counted
    }

    private static func containsChinese(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.properties.isIdeographic }
    }

    /// Japanese kana or Korean hangul: not Chinese, and a subtitle written in them isn't English either.
    private static func hasKanaOrHangul(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x3040...0x30FF).contains(scalar.value) || (0xAC00...0xD7AF).contains(scalar.value)
        }
    }

    private static func isChineseText(_ text: String) -> Bool {
        !hasKanaOrHangul(text) && text.unicodeScalars.filter { $0.properties.isIdeographic }.count >= 4
    }

    private static func latinLetters(_ text: String) -> Int {
        text.unicodeScalars.filter { scalar in
            scalar.isASCII && ((scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122))
        }.count
    }

    private static func isEnglishTitle(_ title: String) -> Bool {
        !title.isEmpty && !containsChinese(title) && !hasKanaOrHangul(title) && latinLetters(title) >= 2
    }

    private static func isEnglishText(_ text: String) -> Bool {
        !containsChinese(text) && !hasKanaOrHangul(text) && latinLetters(text) >= 4
    }
}

/// Settings › Subtitle Priority (#8289): the viewer's order of subtitle kinds. Once the viewer saves an order
/// (`isSaved`), a video with no subtitle pick remembered for it takes the first of its tracks in that order — the
/// embedded subtitles, the source's own subtitle files, or mpv's tracks. Reset to Standard returns to the app's own
/// choice (no automatic pick from this list).
public struct SubtitlePriorityList: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Hashable, Sendable, Identifiable {
        public var kind: SubtitlePriorityKind
        /// Ticked: the kind takes part in the automatic pick.
        public var enabled: Bool
        public var id: SubtitlePriorityKind { kind }
        public init(kind: SubtitlePriorityKind, enabled: Bool) { self.kind = kind; self.enabled = enabled }
    }

    /// Ticked kinds first, in the viewer's order, then the rest.
    public var items: [Item]
    public init(items: [Item]) { self.items = items }

    public static let key = "subtitlePriority.v1"
    /// Posted on the main thread when the list is saved or reset.
    public static let changed = Notification.Name("SubtitlePriorityListChanged")

    /// The order before the viewer changes it. In Simplified Chinese it is the order the feedback asked for (#8289):
    /// English + Simplified Chinese, Chinese translated from English, Simplified Chinese, Traditional Chinese, then
    /// the rest. Traditional Chinese leads with its bilingual and plain tracks; other apps with English.
    public static func standard(appLanguage: String = L10n.resolvedLanguage()) -> SubtitlePriorityList {
        let order: [SubtitlePriorityKind]
        switch L10n.resolvedLanguage(appLanguage) {
        case "zh-Hans":
            order = [.bilingualSimplified, .englishTranslatedChinese, .simplifiedChinese, .traditionalChinese,
                     .bilingualTraditional, .english, .other]
        case "zh-Hant":
            order = [.bilingualTraditional, .traditionalChinese, .englishTranslatedChinese, .bilingualSimplified,
                     .simplifiedChinese, .english, .other]
        default:
            order = [.english, .bilingualSimplified, .bilingualTraditional, .englishTranslatedChinese,
                     .simplifiedChinese, .traditionalChinese, .other]
        }
        return SubtitlePriorityList(items: order.map { Item(kind: $0, enabled: true) })
    }

    /// The viewer's list, else the standard one. Kinds added since it was saved join it unticked.
    public static func load(_ defaults: UserDefaults = .standard) -> SubtitlePriorityList {
        decode(defaults.data(forKey: key))
    }

    public static func decode(_ data: Data?) -> SubtitlePriorityList {
        guard let data, let saved = try? JSONDecoder().decode(SubtitlePriorityList.self, from: data) else {
            return standard()
        }
        var seen = Set<SubtitlePriorityKind>()
        var items = saved.items.filter { seen.insert($0.kind).inserted }
        for kind in SubtitlePriorityKind.allCases where !seen.contains(kind) { items.append(Item(kind: kind, enabled: false)) }
        return SubtitlePriorityList(items: items)
    }

    /// Whether the viewer has changed the order; until then the app keeps its own choice for subtitles.
    public static func isSaved(_ defaults: UserDefaults = .standard) -> Bool { defaults.data(forKey: key) != nil }

    /// The list the player picks by, or nil until the viewer has saved an order: the app's own choice stays until
    /// then, as the settings page says.
    public static func automatic(_ defaults: UserDefaults = .standard) -> SubtitlePriorityList? {
        isSaved(defaults) ? load(defaults) : nil
    }

    /// The kinds ticked, most wanted first.
    public var wanted: [SubtitlePriorityKind] { items.filter(\.enabled).map(\.kind) }

    /// Where a kind stands among the ticked ones; nil when it isn't ticked.
    public func rank(of kind: SubtitlePriorityKind) -> Int? { wanted.firstIndex(of: kind) }

    public func rank(of descriptor: SubtitlePriority.Descriptor) -> Int? {
        rank(of: SubtitlePriority.classify(descriptor))
    }

    /// Compare both kinds of automatic pick in the same order regardless of which loaded first.
    public func prefersFile(_ file: SubtitlePriority.Descriptor, over embedded: SubtitlePriority.Descriptor?) -> Bool {
        guard let embedded else { return best([file], descriptor: { $0 }) != nil }
        return best([embedded, file], descriptor: { $0 }) == 1
    }

    /// The best of `candidates` by the saved order: the first ticked kind that one of them is, then a plain track
    /// before an SDH one (a forced track or commentary is never picked automatically), then the earliest in the list.
    /// Nil when nothing is ticked or none fits a ticked kind.
    public func best<T>(_ candidates: [T], descriptor: (T) -> SubtitlePriority.Descriptor) -> Int? {
        let wanted = wanted
        guard !wanted.isEmpty, !candidates.isEmpty else { return nil }
        var pick: (index: Int, priority: Int, sdh: Int)?
        for (index, candidate) in candidates.enumerated() {
            let described = descriptor(candidate)
            guard !described.kind.contains(.forced), !described.kind.contains(.commentary),
                  let priority = wanted.firstIndex(of: SubtitlePriority.classify(described)) else { continue }
            let sdh = described.kind.isEmpty ? 0 : 1
            if let current = pick {
                if priority < current.priority || (priority == current.priority && sdh < current.sdh) {
                    pick = (index, priority, sdh)
                }
            } else {
                pick = (index, priority, sdh)
            }
        }
        return pick?.index
    }
}
