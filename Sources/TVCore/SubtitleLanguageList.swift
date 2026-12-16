import Foundation

/// Settings › Subtitle Languages (#6262): the languages online subtitle search shows, in the viewer's order. Results
/// come back in a mix of languages; they are listed by this order, and those in a language that isn't ticked wait
/// behind a "Show All Languages" row at the end, never dropped. Results whose language no one knows always show.
public struct SubtitleLanguageList: Codable, Equatable, Sendable {
    public struct Language: Codable, Equatable, Hashable, Sendable, Identifiable {
        /// BCP-47, as `SubtitleLanguage.normalized` gives it: `zh-Hant`, `en`, `pt-BR`.
        public var code: String
        /// Ticked: its results show.
        public var shown: Bool
        public var id: String { code }
        public init(code: String, shown: Bool) { self.code = code; self.shown = shown }
    }

    /// Ticked ones first, in the viewer's order, then the rest.
    public var languages: [Language]
    public init(languages: [Language]) { self.languages = languages }

    public static let key = "subtitleSearchLanguages"
    /// Posted on the main thread when the list is saved.
    public static let changed = Notification.Name("SubtitleLanguageListChanged")

    /// The languages the list offers: the app's own five, then those subtitle sites carry most.
    public static let offered = ["zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "de", "es", "pt", "pt-BR", "it", "ru", "ar",
                                 "th", "vi", "id", "ms", "tr", "pl", "nl", "sv", "hi"]

    /// The list before the viewer changes it: the app's language first (for Chinese, its script and then the other),
    /// then the device's other languages, then English, all ticked; the other languages unticked.
    public static func standard(appLanguage: String = L10n.resolvedLanguage(), preferred: [String] = Locale.preferredLanguages) -> SubtitleLanguageList {
        var wanted: [String] = []
        func add(_ code: String) { if !code.isEmpty, !wanted.contains(code) { wanted.append(code) } }
        let app = SubtitleLanguage.normalized(appLanguage)
        add(app)
        if app == "zh-Hans" { add("zh-Hant") } else if app == "zh-Hant" { add("zh-Hans") }
        for identifier in preferred { add(SubtitleLanguage.normalized(identifier)) }
        add("en")
        let rest = offered.filter { !wanted.contains($0) }
        return SubtitleLanguageList(languages: wanted.map { Language(code: $0, shown: true) } + rest.map { Language(code: $0, shown: false) })
    }

    /// The viewer's list, else the standard one. Languages added to `offered` since it was saved join it unticked.
    public static func load(_ defaults: UserDefaults = .standard) -> SubtitleLanguageList {
        guard let data = defaults.data(forKey: key), var list = try? JSONDecoder().decode(SubtitleLanguageList.self, from: data),
              !list.languages.isEmpty else { return standard() }
        var seen = Set<String>()
        list.languages = list.languages.filter { !$0.code.isEmpty && seen.insert($0.code).inserted }
        for code in offered where !seen.contains(code) { list.languages.append(Language(code: code, shown: false)) }
        return list
    }

    /// Whether the viewer has changed the list.
    public static func isSaved(_ defaults: UserDefaults = .standard) -> Bool { defaults.data(forKey: key) != nil }

    public func save(_ defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key)
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    /// Back to the standard list.
    public static func reset(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// The ticked languages, most wanted first: what the search asks the sources for.
    public var wanted: [String] { languages.filter(\.shown).map(\.code) }

    /// Where a result in `language` stands among the ticked languages; nil when it isn't one. Chinese without a
    /// script stands with the first Chinese ticked.
    public func rank(of language: String) -> Int? {
        let wanted = wanted
        if let index = wanted.firstIndex(of: language) { return index }
        if language == "zh" { return wanted.firstIndex { $0 == "zh-Hans" || $0 == "zh-Hant" } }
        // A region the list doesn't name (`en-GB`) stands with its language.
        let base = language.split(separator: "-").first.map(String.init) ?? language
        if base != language, base != "zh", let index = wanted.firstIndex(of: base) { return index }
        return nil
    }

    /// Results in the ticked languages, in the list's order (the search's order within each language), and those
    /// in other languages, which wait behind "Show All Languages". A result whose language isn't known shows, after
    /// the ticked languages.
    public func arrange(_ candidates: [SubtitleCandidate]) -> (shown: [SubtitleCandidate], hidden: [SubtitleCandidate]) {
        var shown: [(rank: Int, index: Int, candidate: SubtitleCandidate)] = []
        var hidden: [SubtitleCandidate] = []
        let unknown = wanted.count
        for (index, candidate) in candidates.enumerated() {
            if candidate.language.isEmpty { shown.append((unknown, index, candidate)) }
            else if let rank = rank(of: candidate.language) { shown.append((rank, index, candidate)) }
            else { hidden.append(candidate) }
        }
        shown.sort { $0.rank != $1.rank ? $0.rank < $1.rank : $0.index < $1.index }
        return (shown.map(\.candidate), hidden)
    }
}

/// What language a subtitle is in, where the source doesn't say or says only "Chinese" (#6262).
public enum SubtitleLanguageGuess {
    /// `language` as the source gave it, set right by the file's name where that names a Chinese script the source
    /// didn't (or got wrong): "繁體", "CHT", "Big5" are Traditional; "简体", "CHS" Simplified ("TC", "SC" and "GB" are left alone: in
    /// release names they are a telecine copy or a size). A name naming
    /// both ("简繁") leaves it as it was. Another language the source named stays.
    public static func refined(_ language: String, name: String) -> String {
        guard language.isEmpty || language.hasPrefix("zh") else { return language }
        return script(inName: name) ?? language
    }

    /// The Chinese script a file name names, or nil when it names none or both.
    public static func script(inName name: String) -> String? {
        let lower = name.lowercased()
        if ["简繁", "繁简", "簡繁", "繁簡"].contains(where: lower.contains) { return nil }
        let words = Set(lower.split { !($0.isLetter || $0.isNumber) || $0.isIdeographic }.map(String.init))
        let simplified = ["简体", "簡體", "简中", "簡中", "zh-hans", "zh-cn", "zh_cn"].contains(where: lower.contains)
            || !words.isDisjoint(with: ["chs", "hans"])
        let traditional = ["繁体", "繁體", "繁中", "zh-hant", "zh-tw", "zh_tw", "zh-hk"].contains(where: lower.contains)
            || !words.isDisjoint(with: ["cht", "big5", "hant"])
        if simplified == traditional { return nil }
        return simplified ? "zh-Hans" : "zh-Hant"
    }

    /// The Chinese script a subtitle's text is in, by the characters only one of the two scripts writes, or nil when
    /// there are too few to tell or both are there (a bilingual file). Reads at most the first 40 000 characters.
    public static func script(inText text: String) -> String? {
        var simplified = 0, traditional = 0
        for character in text.prefix(40_000) {
            if simplifiedOnly.contains(character) { simplified += 1 } else if traditionalOnly.contains(character) { traditional += 1 }
        }
        guard simplified + traditional >= 8 else { return nil }
        if simplified >= traditional * 4 { return "zh-Hans" }
        if traditional >= simplified * 4 { return "zh-Hant" }
        return nil
    }

    /// Common characters written differently in the two scripts, pair by pair.
    private static let pairs = "这這个個们們来來时時说說会會对對发發从從实實现現开開关關点點还還进進过過种種机機长長间間见見员員学學样樣当當东東车車书書门門问問题題话話语語视視剧劇电電么麼为為没沒吗嗎让讓给給谁誰认認识識爱愛头頭动動边邊应應该該处處号號听聽买買卖賣钱錢声聲将將经經无無与與业業气氣亲親线線结結级級红紅绝絕总總难難欢歡观觀记記设設请請谢謝妈媽吗嗎还還轻輕岁歲老老"
    private static let simplifiedOnly: Set<Character> = {
        let all = Array(pairs)
        let left = Set(stride(from: 0, to: all.count - 1, by: 2).map { all[$0] })
        let right = Set(stride(from: 1, to: all.count, by: 2).map { all[$0] })
        return left.subtracting(right)
    }()
    private static let traditionalOnly: Set<Character> = {
        let all = Array(pairs)
        let left = Set(stride(from: 0, to: all.count - 1, by: 2).map { all[$0] })
        let right = Set(stride(from: 1, to: all.count, by: 2).map { all[$0] })
        return right.subtracting(left)
    }()
}

private extension Character {
    /// A CJK ideograph: Chinese names have no spaces to split words on.
    var isIdeographic: Bool { unicodeScalars.first?.properties.isIdeographic == true }
}
