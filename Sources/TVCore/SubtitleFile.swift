import Foundation

/// A subtitle file a source offers beside its video: a CatVod play result's `subs`, which cloud-drive
/// plugins fill with the .srt and .ass files in the film's folder.
public struct ExternalSubtitle: Hashable, Sendable {
    public let name: String
    public let url: URL
    /// The source's language code; often empty.
    public let language: String
    /// The source's MIME type (`application/x-subrip`, `text/x-ssa`, `text/vtt`); often empty.
    public let format: String
    public init(name: String, url: URL, language: String = "", format: String = "") {
        self.name = name; self.url = url; self.language = language; self.format = format
    }

    /// `[{"name", "url", "lang", "format"}]`; entries without an HTTP address are left out.
    static func parse(_ value: JSONValue?) -> [ExternalSubtitle] {
        (value?.array ?? []).compactMap { item in
            guard let fields = item.object, let address = fields["url"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            let name = fields["name"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return ExternalSubtitle(name: name.isEmpty ? url.lastPathComponent : name, url: url,
                                    language: fields["lang"]?.string ?? "", format: fields["format"]?.string ?? "")
        }
    }
}

/// SubRip, WebVTT and ASS/SSA files read into cues, for the subtitles of a repackaged stream (`Remux`).
enum SubtitleFile {
    struct Track: Sendable, Equatable {
        var name: String
        var language: String
        /// Microseconds from the start of the video.
        var cues: [RemuxPlan.Cue]
        /// The address it came from.
        var source: URL? = nil
    }

    /// Larger files are not subtitles.
    static let largest = 8 << 20

    /// At most this many tracks are loaded for one video.
    static let mostTracks = 8

    /// The files' cues, fetched together, in the order given. One that fails, holds no cues or isn't
    /// there within `timeout` is left out — and the next file in line takes its place, so dead links
    /// or archives among the first files don't keep later, working subtitles from ever loading.
    /// At most `mostTracks` tracks come back; no file past the ones needed to fill those places
    /// (counting the ones still in flight) is fetched.
    static func load(_ subtitles: [ExternalSubtitle], headers: [String: String], session: URLSession = .shared,
                     timeout: Duration = .seconds(8)) async -> [Track] {
        guard !subtitles.isEmpty else { return [] }
        return await withTaskGroup(of: (Int, Track?)?.self) { group in
            group.addTask { try? await Task.sleep(for: timeout); return nil }
            var loaded: [Int: Track] = [:], nextIndex = 0, inFlight = 0
            while true {
                while inFlight < mostTracks, loaded.count + inFlight < mostTracks, nextIndex < subtitles.count {
                    let index = nextIndex, subtitle = subtitles[index]
                    nextIndex += 1
                    inFlight += 1
                    group.addTask { (index, await fetch(subtitle, headers: headers, session: session)) }
                }
                guard inFlight > 0, let next = await group.next() else { break }
                guard let (index, track) = next else {
                    Diagnostics.shared.record(.warning, "subtitles", "\(inFlight) files not loaded in time")
                    break
                }
                inFlight -= 1
                loaded[index] = track
            }
            group.cancelAll()
            return loaded.keys.sorted().compactMap { loaded[$0] }
        }
    }

    private static func fetch(_ subtitle: ExternalSubtitle, headers: [String: String], session: URLSession) async -> Track? {
        do {
            let data = try await download(subtitle.url, headers: headers, session: session)
            // An archive's files are the player's to list and choose from (`ExternalSubtitles`), not one track here.
            if SubtitleArchive.isArchive(data) { return nil }
            let cues = Self.cues(data, format: subtitle.format)
            Diagnostics.shared.record(.info, "subtitles", "file format=\(subtitle.format.isEmpty ? "-" : subtitle.format) bytes=\(data.count) cues=\(cues.count)")
            return cues.isEmpty ? nil : Track(name: subtitle.name, language: subtitle.language, cues: cues, source: subtitle.url)
        } catch {
            if !(error is CancellationError), (error as? URLError)?.code != .cancelled {
                Diagnostics.shared.record(.warning, "subtitles", "file host=\(subtitle.url.host() ?? "-") \(error.localizedDescription)")
            }
            return nil
        }
    }

    /// A subtitle file's bytes, counted as they arrive: one that grows past `limit` is dropped then, not once it has
    /// all been held in memory. A Content-Length over the limit is refused before the body.
    static func download(_ url: URL, headers: [String: String], session: URLSession = .shared, limit: Int = largest) async throws -> Data {
        // A file beside the video in Cloud Files: fetched from the drive with the drive's own headers.
        if CloudFiles.isFile(url) {
            let source = try await CloudFiles.source(url)
            guard source.length <= limit else { throw SubtitleLoadError.tooLarge }
            // Beside a video in a folder on this device.
            if source.url.isFileURL { return try Data(contentsOf: source.url) }
            return try await download(source.url, headers: source.headers, session: session, limit: limit, loopbackHeaders: true)
        }
        return try await download(url, headers: headers, session: session, limit: limit, loopbackHeaders: false)
    }

    private static func download(_ url: URL, headers: [String: String], session: URLSession, limit: Int, loopbackHeaders: Bool) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 8)
        // A plugin's loopback proxy wants none; a drive's CDN wants the video's. A drive's own link (a WebDAV share on
        // this machine) wants its own.
        if loopbackHeaders || !["127.0.0.1", "localhost"].contains(url.host() ?? "") { headers.forEach { request.setValue($1, forHTTPHeaderField: $0) } }
        let (bytes, response) = try await session.httpBytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { bytes.task.cancel(); throw SubtitleLoadError.http(status) }
        guard response.expectedContentLength <= Int64(limit) else { bytes.task.cancel(); throw SubtitleLoadError.tooLarge }
        var data = Data()
        if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
        var chunk = [UInt8](); chunk.reserveCapacity(64 << 10)
        for try await byte in bytes {
            chunk.append(byte)
            if chunk.count == 64 << 10 {
                data.append(contentsOf: chunk); chunk.removeAll(keepingCapacity: true)
                if data.count > limit { bytes.task.cancel(); throw SubtitleLoadError.tooLarge }
            }
        }
        data.append(contentsOf: chunk)
        guard data.count <= limit else { throw SubtitleLoadError.tooLarge }
        return data
    }

    /// The cues of a subtitle file, in order. The format comes from its contents; `format` (a MIME type) only
    /// breaks a tie.
    static func cues(_ data: Data, format: String = "") -> [RemuxPlan.Cue] {
        let text = Self.text(data)
        return cues(text: text, format: Self.format(text, hint: format))
    }

    static func cues(text: String, format: SubtitleDocument.Format) -> [RemuxPlan.Cue] {
        let cues = bccCues(text) ?? (format.isStyled ? assCues(text) : timedCues(text, webVTT: format == .vtt))
        return cues.sorted { $0.start < $1.start }
    }

    /// The file's format by its contents; a MIME type or file name only breaks a tie.
    static func format(_ text: String, hint: String = "", name: String = "") -> SubtitleDocument.Format {
        let named = (hint + " " + name.lowercased())
        let ass = text.contains("[Events]") || text.range(of: #"(?m)^Dialogue:"#, options: .regularExpression) != nil
            || ((named.contains("ssa") || named.contains("ass")) && !text.contains("-->"))
        if ass { return text.contains("[V4 Styles]") || named.hasSuffix(".ssa") ? .ssa : .ass }
        return text.hasPrefix("WEBVTT") ? .vtt : .srt
    }

    /// The file's text: by its byte order mark, else UTF-8, else Shift-JIS when it reads as Japanese, else GB 18030
    /// or Big5, whichever reads as Chinese (Chinese subtitles often use one of the two).
    static func text(_ data: Data) -> String {
        text(data, encoding: .automatic) ?? String(decoding: data, as: UTF8.self)
    }

    /// The file's text in `encoding`; nil when the bytes aren't text in it.
    static func text(_ data: Data, encoding: SubtitleEncoding) -> String? {
        if let chosen = encoding.foundation {
            var bytes = data
            if chosen == .utf8, data.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = data.dropFirst(3) }
            if chosen == .utf16LittleEndian, data.starts(with: [0xFF, 0xFE]) { bytes = data.dropFirst(2) }
            if chosen == .utf16BigEndian, data.starts(with: [0xFE, 0xFF]) { bytes = data.dropFirst(2) }
            return String(data: bytes, encoding: chosen)
        }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: data.dropFirst(3), as: UTF8.self) }
        if data.starts(with: [0xFF, 0xFE]), let text = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) { return text }
        if data.starts(with: [0xFE, 0xFF]), let text = String(data: data.dropFirst(2), encoding: .utf16BigEndian) { return text }
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: .shiftJIS), japanese(text) { return text }
        // Big5 bytes are nearly always valid GB 18030 too, so trying GB 18030 first read every Big5 file as
        // mojibake and never reached Big5. Read both ways and keep the one that reads as Chinese; a tie keeps
        // GB 18030, as before.
        let gb = SubtitleEncoding.gb18030.foundation.flatMap { String(data: data, encoding: $0) }
        let big5 = SubtitleEncoding.big5.foundation.flatMap { String(data: data, encoding: $0) }
        if let gb, let big5 { return chineseScore(big5) > chineseScore(gb) ? big5 : gb }
        return gb ?? big5
    }

    /// How much a reading looks like Chinese subtitle text: common characters and Chinese punctuation count for
    /// it; private-use, rare and other scripts' characters (what the other encoding's bytes turn into — kana,
    /// Cyrillic and private-use from Big5 read as GB 18030, bopomofo and rare characters from GB read as Big5)
    /// count against. Reads at most the first 40 000 characters.
    static func chineseScore(_ text: String) -> Int {
        var total = 0
        for scalar in text.unicodeScalars.prefix(40_000) {
            switch scalar.value {
            case 0x00...0x7F: break
            case _ where commonChinese.contains(scalar): total += 3
            case 0x4E00...0x9FFF: total += 1
            case 0x3000...0x303F, 0xFF01...0xFF5E: total += 2
            case 0xE000...0xF8FF, 0x3400...0x4DBF, 0x20000..., 0xFFFD: total -= 5
            case 0x3040...0x31FF, 0xFF61...0xFF9F, 0x2460...0x24FF, 0xF900...0xFAFF: total -= 3
            case 0x0370...0x2FFF: total -= 2
            default: total -= 1
            }
        }
        return total
    }

    /// The characters Chinese subtitles use all the time, Simplified and Traditional alike.
    private static let commonChinese: Set<Unicode.Scalar> = Set((
        "的一是了不在有人我他这个們们中來来上大為为和國国地到以說说時时要就出會会可也你對对生能而子那得於于著下自之年過过發发後后作裡里用道行所然家種种事成方多經经麼么去法學学如都同現现當当沒没動动面起看定天分還还進进好小部其些主樣样理心她本前開开但因只從从想實实日者意無无力它與与長长把機机十民第公此已工使情明性知全三又關关點点正業业外將将兩两高間间由問问很最重並并物手應应戰战向頭头文體体政美相見见被利什二等產产或新己身果加西月話话合回特代內内信表化老給给世位次度門门任常先海通教兒儿原東东聲声提立及比員员解水名真論论處处走義义各入幾几口認认條条平系氣气題题活更別别打女變变四總总何電电數数安少報报才結结反受目太量再感建務务做接必場场件計计管期市直德資资命山金指克許许統统區区保至隊队形社便空決决治展馬马科司五基眼書书非則则聽听白卻却界達达光放強强即像難难且權权思王象完設设式色路記记南品住告類类求據据程北邊边死張张該该交規规萬万取拉格望覺觉術术領领共確确傳传師师觀观清今切院讓让識识候帶带導导爭争運运笑飛飞風风步改收根幹干造言聯联持組组每濟济車车親亲極极林服快辦办議议往元英士證证近失轉转夫令準准布始怎呢存未遠远叫臺台單单影具羅罗字愛爱擊击流備备兵連连調调深商算質质團团集百需價价花黨党華华城石級级整府離离況况"
        + "謝谢請请嗎吗吧啊哦嗯哈哎呀喂誰谁什麼么怎麼怎這里裡哪裡知道覺得觉喜歡欢愛爱恨怕殺杀聽听真假對对錯错壞坏醜丑大小多少快慢早晚明天昨現在现在過去过未來来時間间時候候年月日天小時时分鐘钟秒先生小姐太太朋友家人父母親亲爸爸媽媽妈哥哥姐姐弟弟妹妹孩子男人女人老闆板醫医生警察老師师學生学這这個个國国們们來来時时說说會会對对發发從从實实现現開开關关點点還还進进過过種种機机長长間间見见員员學学樣样當当東东車车書书門门問问题題話话語语視视劇剧電电麼么為为沒没嗎吗讓让給给誰谁認认識识愛爱頭头動动邊边應应该該處处號号聽听買买賣卖錢钱聲声將将經经無无與与業业氣气親亲線线結结級级紅红絕绝總总難难歡欢觀观記记設设請请謝谢媽妈輕轻歲岁"
    ).unicodeScalars)

    /// Japanese writes much of every sentence in kana. Chinese bytes read as Shift-JIS come out as half-width katakana
    /// and kanji, almost never as full-width kana, so a fifth of the letters being kana tells the two apart.
    static func japanese(_ text: String) -> Bool {
        var letters = 0, kana = 0
        for scalar in text.unicodeScalars where scalar.value > 0x7F {
            letters += 1
            if (0x3041...0x30FF).contains(scalar.value) { kana += 1 }
        }
        return letters > 0 && kana * 5 >= letters
    }

    /// Bilibili's subtitles (BCC): JSON whose `body` holds `{from, to, content}` in seconds. Nil for any other text.
    static func bccCues(_ text: String) -> [RemuxPlan.Cue]? {
        guard text.first(where: { !$0.isWhitespace }) == "{", text.contains("\"body\""),
              let json = try? JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8)),
              let body = json["body"]?.array else { return nil }
        return body.compactMap { item in
            guard let line = item.object, let from = line["from"]?.double, let to = line["to"]?.double,
                  let content = line["content"]?.string, !content.isEmpty, from.isFinite, to.isFinite else { return nil }
            // Both times must fit the microsecond clock, even if the end would be clamped to the start.
            // The failable conversion also catches overflow during scaling; rounding toward zero keeps the
            // ordinary Int64 conversion's precision without trapping at the floating-point Int64 bounds.
            guard let start = Int64(exactly: (from * 1_000_000).rounded(.towardZero)),
                  let end = Int64(exactly: (to * 1_000_000).rounded(.towardZero)) else { return nil }
            // Cue text is WebVTT's: its markup characters are escaped.
            let escaped = content.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            return RemuxPlan.Cue(start: start, end: max(start, end), text: escaped)
        }
    }

    /// SubRip and WebVTT: a timing line, then the cue's text up to a blank line. Numbers and cue names before
    /// the timing line, and WebVTT's NOTE and STYLE blocks, have no timing line and are passed over.
    private static func timedCues(_ text: String, webVTT: Bool) -> [RemuxPlan.Cue] {
        var cues: [RemuxPlan.Cue] = []
        var current: (start: Int64, end: Int64)?
        var lines: [String] = []
        func flush() {
            if let timing = current, let value = RemuxPlan.cueText(Data(lines.joined(separator: "\n").utf8), codec: webVTT ? "webvtt" : "subrip") {
                cues.append(RemuxPlan.Cue(start: timing.start, end: max(timing.end, timing.start), text: value))
            }
            current = nil; lines = []
        }
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n") {
            if line.contains("-->"), let match = line.firstMatch(of: timing) {
                flush()
                current = (time(match.1), time(match.2))
            } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
                flush()
            } else if current != nil {
                lines.append(line)
            }
        }
        flush()
        return cues
    }

    /// ASS and SSA: each Dialogue line of [Events], its fields named by the Format line before it.
    private static func assCues(_ text: String) -> [RemuxPlan.Cue] {
        var fields = ["layer", "start", "end", "style", "name", "marginl", "marginr", "marginv", "effect", "text"]
        var cues: [RemuxPlan.Cue] = []
        for raw in text.replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Format:") {
                let names = line.dropFirst("Format:".count).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                if names.last == "text" { fields = names }
                continue
            }
            guard line.hasPrefix("Dialogue:"), let start = fields.firstIndex(of: "start"), let end = fields.firstIndex(of: "end") else { continue }
            let values = line.dropFirst("Dialogue:".count).split(separator: ",", maxSplits: fields.count - 1, omittingEmptySubsequences: false)
            guard values.count == fields.count,
                  let from = String(values[start]).firstMatch(of: clock), let to = String(values[end]).firstMatch(of: clock) else { continue }
            // FFmpeg's ASS event, which `cueText` reads: ReadOrder, Layer, Style, Name, margins, Effect, then Text.
            guard let value = RemuxPlan.cueText(Data(("0,0,,,0,0,0,," + values[values.count - 1]).utf8), codec: "ass") else { continue }
            let (first, last) = (time(from.output), time(to.output))
            cues.append(RemuxPlan.Cue(start: first, end: max(last, first), text: value))
        }
        return cues
    }

    /// `01:02:03,456`, `02:03.456` (WebVTT) or `1:02:03.45` (ASS).
    nonisolated(unsafe) private static let clock = /(?:\d+:)?\d{1,2}:\d{1,2}(?:[.,]\d{1,3})?/
    nonisolated(unsafe) private static let timing = /^\s*((?:\d+:)?\d{1,2}:\d{1,2}(?:[.,]\d{1,3})?)\s*-->\s*((?:\d+:)?\d{1,2}:\d{1,2}(?:[.,]\d{1,3})?)/

    /// Microseconds of a clock time.
    static func time(_ value: Substring) -> Int64 {
        let parts = value.split(whereSeparator: { $0 == "." || $0 == "," })
        let clock = parts[0].split(separator: ":").compactMap { Int64($0) }
        let seconds = clock.reduce(0) { $0 * 60 + $1 }
        var fraction: Int64 = 0
        if parts.count > 1 {
            let digits = String(parts[1].prefix(3))
            fraction = (Int64(digits) ?? 0) * [1, 100, 10, 1][digits.count]
        }
        return (seconds * 1000 + fraction) * 1000
    }
}
