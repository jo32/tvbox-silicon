import Foundation

/// What automatic danmaku matching asks the services for (#3022, #3379, #6876): the work, its season and the episode,
/// read from the names a source gives instead of sent as they are. A drive's episode is a whole file name
/// ("[6.5GB]The.Vendetta.of.An.2025.S01E17.2160p….mp4【…】"), a season can sit in the episode's name ("第2季-01-4K") or
/// the title's ("庆余年第二季"), and the video page's TMDB match (`Hint`) knows the work's own title, season and kind.
/// The services are then asked for "庆余年 第二季" and "第1集", as their catalogs list them. A name read no surer than
/// before stays as it was, so nothing is guessed: no match is better than the wrong episode's comments.
public struct DanmakuQuery: Sendable, Equatable {
    /// The work's title, without edition notes or a season.
    public var title: String
    public var season: Int?
    public var episode: Int?
    /// The part of a split episode as `CatalogDanmakuMatcher.episodeQualifier` names it ("1" 上, "2" 中, "3" 下), or "".
    public var part: String
    /// Another cut of the episode as `CatalogDanmakuMatcher.episodeCut` names it ("纯享", "加更"), or "".
    public var cut: String
    /// A film: its one episode is the catalog's only one.
    public var isMovie: Bool
    public var year: String?
    /// The episode's file name without the drive's size and note, when the episode is a file: for a server's
    /// file-name match (`CatalogDanmakuClient.match`).
    public var fileName: String?

    /// What the video page's TMDB match says: the title in the catalogs' language (empty: the source's own), whether it
    /// is a film, the season, and the year of that season or film.
    public struct Hint: Sendable, Equatable {
        public var title: String
        public var isMovie: Bool
        public var season: Int?
        public var year: String?
        public init(title: String, isMovie: Bool, season: Int?, year: String?) {
            self.title = title; self.isMovie = isMovie; self.season = season; self.year = year
        }
    }

    public init(_ context: PlaybackHistoryContext, hint: Hint? = nil) {
        let named = DanmakuNames.title(context.videoName)
        let hinted = hint.map { DanmakuNames.title($0.title) }
        let parsed = DanmakuNames.episode(context.episodeName, isMovie: hint?.isMovie == true)
        let isFile = DanmakuNames.isFileName(context.episodeName)
        // TMDB's title only where the source's names no work, or adds a sequel's number to it ("喜人奇妙夜2" for
        // 喜人奇妙夜, season 2): the sources' titles come from the same platforms as the catalogs', TMDB's don't.
        let useHint = hinted.map { hinted in
            let key = CatalogDanmakuMatcher.normalized(hinted.title)
            return !key.isEmpty && (DanmakuNames.isGeneric(named.title) || CatalogDanmakuMatcher.normalized(named.title).hasPrefix(key))
        } ?? false
        title = useHint ? hinted!.title : named.title
        // The title's own season first: a release numbers a later season's files S01E… as often as not.
        season = named.season ?? (useHint ? hinted?.season : nil) ?? parsed.season ?? hint?.season
        episode = parsed.episode
        part = parsed.episode == nil ? "" : parsed.part
        cut = parsed.episode == nil ? "" : DanmakuNames.cut(context.episodeName)
        // A file without an episode number is a film unless TMDB knows it is a series; a named main feature (正片) is
        // read as before.
        isMovie = parsed.episode == nil && parsed.season == nil
            && (parsed.movieName || (isFile && named.season == nil && hint?.isMovie != false) || hint?.isMovie == true)
        // A year narrows a film down among remakes; a series' seasons are listed under their own years, which TMDB's
        // first one isn't, so only the source's own goes for those.
        year = context.year ?? CatalogDanmakuMatcher.postTitle(context.videoName).year ?? (isMovie ? hint?.year ?? parsed.year : nil)
        fileName = isFile ? DanmakuNames.fileName(context.episodeName) : nil
    }

    /// The video's name as the services are asked for it: the title, and its season from the second on.
    public var videoName: String {
        guard let season, season > 1 else { return title }
        return title + " 第" + DanmakuNames.chinese(season) + "季"
    }

    /// The episode's name as the services are asked for it, or nil when nothing surer than the name itself was read.
    public var episodeName: String? {
        if let episode {
            if !cut.isEmpty { return "第\(episode)期" + (["1": "上", "2": "中", "3": "下"][part] ?? "") + cut }
            let suffix = ["1": "(上)", "2": "(中)", "3": "(下)"][part] ?? ""
            return "第\(episode)集" + suffix
        }
        return isMovie ? "正片" : nil
    }

    /// `context` with the names the services are asked for. What reads the same as before keeps its own spelling, so
    /// the cache and a show picked by hand still find it.
    public func context(_ context: PlaybackHistoryContext) -> PlaybackHistoryContext {
        let video = CatalogDanmakuMatcher.sameWork(videoName, context.videoName) || title.isEmpty ? context.videoName : videoName
        let episode = episodeName ?? context.episodeName
        var copy = PlaybackHistoryContext(origin: context.origin, sourceKey: context.sourceKey, sourceName: context.sourceName,
            videoID: context.videoID, videoName: video, poster: context.poster, episodeID: context.episodeID,
            episodeName: episode, episodeFlag: context.episodeFlag)
        copy.year = year; copy.officialPage = context.officialPage; copy.posterHeaders = context.posterHeaders
        return copy
    }

    /// Whether a title search can find the work: a drive folder called "Season 1" or "4K" names none.
    public var hasTitle: Bool { !DanmakuNames.isGeneric(title) }
}

public extension DanmakuQuery.Hint {
    /// What the video page's TMDB match says (the viewer's own pick first, as the skip lookup reads it), or nil when
    /// the title isn't matched. The catalogs list works under Chinese titles: TMDB's first Chinese name, else none
    /// (the source's own then).
    init?(answer: TMDBMatch.Answer?, choice: TMDBMatchStore.Choice?) {
        guard let match = PlaybackSkipLookup.Media.match(answer: answer, choice: choice) else { return nil }
        let details = answer?.details.flatMap { $0.id == match.id && $0.mediaType == match.mediaType ? $0 : nil }
        let names = [details?.name].compactMap { $0 } + (details?.otherNames ?? []) + [details?.originalName].compactMap { $0 }
        let title = names.first(where: Self.isChinese) ?? ""
        let movie = match.mediaType == .movie
        self.init(title: title, isMovie: movie, season: movie || match.numbering != .season ? nil : match.season,
                  year: movie ? details?.year.map(String.init) : nil)
    }

    /// The hint for a video page's match (`TMDBMatchStore.key`), while TMDB matching is on.
    static func lookUp(_ key: String?) async -> Self? {
        guard TMDBMatch.enabled, let key else { return nil }
        let choice = await TMDBMatchStore.shared.choice(for: key)
        let answer = await TMDBMatchStore.shared.kept(for: key)
        return Self(answer: answer, choice: choice)
    }

    /// Han characters and no kana: Chinese rather than Japanese.
    static func isChinese(_ text: String) -> Bool {
        let scalars = text.unicodeScalars
        return scalars.contains { (0x4E00...0x9FFF).contains($0.value) } && !scalars.contains { (0x3040...0x30FF).contains($0.value) }
    }
}

/// Reads titles, seasons and episodes out of the names sources give (`DanmakuQuery`).
enum DanmakuNames {
    private static let extensions = #"(?i)\.(?:mkv|mp4|m4v|avi|ts|m2ts|mts|mov|wmv|flv|rmvb|rm|webm|mpe?g|iso|strm|vob)(?![a-z0-9])"#
    private static let size = #"(?i)[\[【(（]\s*\d+(?:\.\d+)?\s*(?:gb|mb|tb|kb|g|m|t)\s*[\]】)）]|(?<![a-z0-9.])\d+(?:\.\d+)?\s*(?:gb|mb|tb)(?![a-z])"#
    private static let numerals = "零〇一二两三四五六七八九十百"

    /// Whether a name is a file's: it ends in a video extension (perhaps before a drive's note) or starts with a size.
    static func isFileName(_ name: String) -> Bool {
        name.range(of: extensions, options: .regularExpression) != nil
            || name.range(of: #"(?i)^\s*[\[【]\s*\d+(?:\.\d+)?\s*(?:gb|mb|tb|g|m)\s*[\]】]"#, options: .regularExpression) != nil
    }

    /// A file name without its size, its extension and the drive's note after it: what a server's match reads.
    static func fileName(_ name: String) -> String {
        var text = name
        if let range = text.range(of: extensions, options: .regularExpression) { text = String(text[..<range.upperBound]) }
        text = text.replacingOccurrences(of: size, with: "", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The words of a name with what only describes the file taken out: its size, extension, the drive's note,
    /// resolution, source, codecs, sound, dates. Dots and underscores between words become spaces.
    static func core(_ name: String) -> String {
        var text = name
        if let range = text.range(of: extensions, options: .regularExpression) { text = String(text[..<range.lowerBound]) }
        let noise = [
            size,
            #"(?i)(?<![a-z0-9])(?:19|20)\d{2}[-./]\d{1,2}[-./]\d{1,2}(?!\d)"#, // dates
            #"(?<!\d)(?:19|20)\d{6}(?!\d)"#,
            #"(?i)(?<![a-z0-9])\d{3,4}[pi](?![a-z0-9])"#, #"(?i)(?<![a-z0-9])[248]k(?![a-z0-9])"#,
            #"(?i)(?<![a-z0-9])[hx]\.?26[45](?![0-9])"#,
            #"(?i)(?<![a-z0-9])(?:aac|ac3|eac3|e-ac-3|ddp|dd\+?|flac|dts|truehd|atmos|opus|lpcm|mp3)(?:[-.]?(?:hd|ma|x))?(?:\s*\d\.\d)?(?![a-z0-9])"#,
            #"(?i)(?<![a-z0-9])\d+\s*audios?(?![a-z0-9])"#,
            #"(?<![0-9.])\d\.\d(?![0-9])"#, // 5.1, 2.0 channels
            #"(?i)(?<![a-z0-9])\d{2,3}\s*fps(?![a-z0-9])"#, #"(?i)(?<![a-z0-9])\d{1,2}\s*bits?(?![a-z0-9])"#,
            #"(?i)(?<![a-z0-9])(?:web-?dl|web-?rip|bluray|blu-ray|bdrip|brrip|hdtv|hdrip|dvdrip|remux|uhd|hq|hevc|avc|av1|hdr10\+?|hdr|dv|dovi|sdr|hlg|nf|amzn|dsnp|hmax|atvp|itunes|hifi|repack|proper)(?![a-z0-9])"#,
            "(?:60|120)帧|高码率?|杜比视界|杜比|臻彩|国语|國語|粤语|粵語|中字|双语|雙語|简繁|內嵌|内嵌|特效字幕",
        ]
        for pattern in noise { text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression) }
        text = text.replacingOccurrences(of: #"(?<=[\p{L}\p{N}])[._](?=[\p{L}\p{N}])"#, with: " ", options: .regularExpression)
        return text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    struct Episode: Equatable {
        var season: Int?, episode: Int?, part = "", movieName = false, year: String?
    }

    /// Another cut of the episode, read from the episode's own name: a drive folder's note after
    /// the file name ("04.mkv【01 第一季 纯享合集】") describes the folder, not this episode, and
    /// reading 纯享 out of it asked for the pure cut of a main episode (#8726, as #8637 has it for
    /// the number). `episode` reads "extra" the same way, so a note's 花絮 doesn't silence a main
    /// episode either.
    static func cut(_ name: String) -> String {
        CatalogDanmakuMatcher.episodeCut(core(name))
    }

    static func episode(_ name: String, isMovie: Bool) -> Episode {
        var text = core(name)
        guard !CatalogDanmakuMatcher.isExtra(text) else { return Episode() }
        var found = Episode(year: year(in: name))
        found.part = CatalogDanmakuMatcher.episodeQualifier(text)
        // A note the drive put after the file name ("…mkv【谷YU2026】") is gone with the extension; one around a whole
        // episode name ("【6】五月的证人") is its number.
        if CatalogDanmakuMatcher.movieTitles.contains(CatalogDanmakuMatcher.normalized(text)) { found.movieName = true; return found }
        if let match = first(#"(?i)(?<![a-z0-9])s(\d{1,2})\s*[._-]?\s*e(\d{1,4})(?![0-9])"#, in: text, groups: 2) {
            found.season = Int(match[0]); found.episode = positive(Int(match[1])); return found
        }
        if let match = first("第\\s*([0-9]{1,2}|[\(numerals)]+)\\s*季", in: text, groups: 1) {
            found.season = number(match[0])
            text = text.replacingOccurrences(of: "第\\s*([0-9]{1,2}|[\(numerals)]+)\\s*季", with: " ", options: .regularExpression)
        } else if let match = first(#"(?i)(?<![a-z0-9])season\s*0*(\d{1,2})(?![0-9])"#, in: text, groups: 1) {
            found.season = Int(match[0])
            text = text.replacingOccurrences(of: #"(?i)(?<![a-z0-9])season\s*0*\d{1,2}(?![0-9])"#, with: " ", options: .regularExpression)
        }
        let explicit = matches("第\\s*([0-9]{1,4}|[\(numerals)]+)\\s*[集话話回期]", in: text).compactMap(number)
        if !explicit.isEmpty {
            found.episode = Set(explicit).count == 1 ? explicit.first : nil
            return found
        }
        if let match = first(#"(?i)(?<![a-z0-9])(?:ep(?:isode)?[. ]?|e)(\d{1,4})(?![0-9])"#, in: text, groups: 1) {
            found.episode = positive(Int(match[0])); return found
        }
        let rest = text.replacingOccurrences(of: #"(?<!\d)(?:19|20)\d{2}(?!\d)"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-_.·")))
        // A long series can reach four digits ("1121_4K [2.00GB]", #11599). Take them only on their own.
        if !isMovie, rest.count == 4, let number = Int(rest), number >= 1000, !isYearOrResolution(number) {
            found.episode = number; return found
        }
        if found.season == nil, let match = first(#"^(\d{1,2})\s*-\s*(\d{1,3})$"#, in: rest, groups: 2) {
            found.season = Int(match[0]); found.episode = positive(Int(match[1])); return found
        }
        if let match = first(#"^[【\[(（]\s*(\d{1,3})\s*[】\])）]"#, in: rest, groups: 1)
            ?? first(#"^(\d{1,3})(?:\s*[.、．:：_-]|\s|$)"#, in: rest, groups: 1) {
            found.episode = positive(Int(match[0])); return found
        }
        if let number = releaseNumber(in: rest) {
            found.episode = number
            // "Name S2" beside the number: without it a later season's file would ask for the first one's comments.
            found.season = found.season ?? first(#"(?i)(?<![a-z0-9])s0*([1-9]\d?)(?![a-z0-9])"#, in: rest, groups: 1).flatMap { Int($0[0]) }
                ?? first(#"(?i)(?<![a-z0-9])([1-9]\d?)(?:st|nd|rd|th)\s+season(?![a-z])"#, in: rest, groups: 1).flatMap { Int($0[0]) }
            return found
        }
        // With the season taken out, a lone number left is the episode: "第2季-01-4K".
        if found.season != nil, let match = first(#"^[-_\s]*(\d{1,3})[-_\s]*$"#, in: rest, groups: 1) {
            found.episode = positive(Int(match[0]))
        }
        return found
    }

    /// A bare 1080 or 1920 needs an episode marker to tell it apart from a picture size or a year.
    static func isYearOrResolution(_ number: Int) -> Bool {
        (1900...2099).contains(number) || [1080, 1280, 1440, 2160, 2560, 3840, 4096, 4320, 7680].contains(number)
    }

    /// The episode in a release group's file name, which starts with the group in brackets: a number alone in brackets
    /// ("[Group][Name][17][1080P]") or after a dash ("[Group] Name - 17 [1080P]"), "v2" after it for a corrected file. Such
    /// a file gave no number, so its comments were never found and a show picked by hand wasn't followed to the next
    /// file (#9654). More than one such number says nothing, nor does the number of an opening, a trailer or a special.
    private static func releaseNumber(in text: String) -> Int? {
        guard text.range(of: #"^[【\[][^】\]]+[】\]]"#, options: .regularExpression) != nil,
              text.range(of: #"(?i)(?<![a-z])(?:NCOP|NCED|SP|PV|CM|Menu)\d*(?![a-z])|[【\[](?:OP|ED)\d*[】\]]"#, options: .regularExpression) == nil else { return nil }
        let numbers = Set(matches(#"(?i)[【\[]\s*(\d{1,3})(?:v\d)?\s*[】\]]"#, in: text) + matches(#"(?i)\s-\s*(\d{1,3})(?:v\d)?(?=\s*(?:[【\[(（]|$))"#, in: text))
        return numbers.count == 1 ? positive(numbers.first.flatMap { Int($0) }) : nil
    }

    /// A title without edition notes, with its season apart: "庆余年第二季" is 庆余年, 2.
    static func title(_ name: String) -> (title: String, season: Int?) {
        var text = CatalogDanmakuMatcher.withoutReleaseNotes(CatalogDanmakuMatcher.postTitle(name).title)
        // A leading quality tag ("[4K]庆余年").
        while let range = text.range(of: #"^\s*[【\[][^】\]]+[】\]]\s*"#, options: .regularExpression), range.upperBound < text.endIndex {
            var note = CatalogDanmakuMatcher.normalized(String(text[range]))
            for word in CatalogDanmakuMatcher.releaseWords { note = note.replacingOccurrences(of: word, with: "") }
            guard note.isEmpty else { break }
            text = String(text[range.upperBound...])
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for pattern in ["\\s*第\\s*([0-9]{1,2}|[\(numerals)]+)\\s*季\\s*$", #"(?i)\s+(?:season\s*|s)0*([0-9]{1,2})\s*$"#, #"(?i)^(?:season\s*|s)0*([0-9]{1,2})\s*$"#] {
            guard let match = first(pattern, in: text, groups: 1), let season = number(match[0]), let range = text.range(of: pattern, options: .regularExpression) else { continue }
            return (String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines), season)
        }
        return (text, nil)
    }

    /// A drive folder's name that names no work: a season, a disc, a quality, a kind of video.
    static func isGeneric(_ title: String) -> Bool {
        let key = CatalogDanmakuMatcher.normalized(title)
        if key.isEmpty || key.allSatisfy(\.isNumber) { return true }
        let words: Set<String> = ["电影", "电视剧", "剧集", "动漫", "动画", "综艺", "纪录片", "movie", "movies", "tv", "tvshows", "shows", "series",
            "video", "videos", "视频", "download", "downloads", "下载", "我的下载", "来自分享", "我的资源", "资源", "合集", "全集", "specials", "extras",
            "4k", "1080p", "2160p", "蓝光", "原盘", "高清"]
        if words.contains(key) { return true }
        return key.range(of: "^(?:season|s|disc|disk|cd|part|vol|第[0-9\(numerals)]+[季部张碟])[0-9\(numerals)]*$", options: .regularExpression) != nil
    }

    static func year(in name: String) -> String? {
        let text = name.replacingOccurrences(of: size, with: " ", options: .regularExpression)
        guard let match = first(#"(?<![0-9])((?:19[2-9]|20[0-4])\d)(?![0-9])"#, in: text, groups: 1) else { return nil }
        return match[0]
    }

    /// 2 → 二, 12 → 十二, 21 → 二十一: how the catalogs write a season.
    static func chinese(_ value: Int) -> String {
        let digits = Array("零一二三四五六七八九")
        guard value > 0, value < 100 else { return String(value) }
        if value < 10 { return String(digits[value]) }
        let tens = value / 10, ones = value % 10
        return (tens == 1 ? "" : String(digits[tens])) + "十" + (ones == 0 ? "" : String(digits[ones]))
    }

    /// A number in digits or Chinese numerals.
    static func number(_ text: String) -> Int? {
        if let value = Int(text) { return value > 0 ? value : nil }
        return CatalogDanmakuMatcher.episodeNumber("第" + text + "集")
    }

    private static func positive(_ value: Int?) -> Int? { value.flatMap { $0 > 0 ? $0 : nil } }

    private static func first(_ pattern: String, in text: String, groups: Int) -> [String]? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        let values = (1...groups).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
        return values.count == groups ? values : nil
    }

    private static func matches(_ pattern: String, in text: String) -> [String] {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } }
    }
}
