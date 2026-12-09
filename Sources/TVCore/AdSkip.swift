import Foundation

/// Ad segments that a source splices into a video's HLS playlist (#567). They come as their own run of segments between
/// `#EXT-X-DISCONTINUITY` tags, from another host, folder or file-name pattern than the film. Some sources show the same
/// ad at every break, and some mark it `#EXT-X-KEY:METHOD=NONE` between encrypted parts of the film. Only the playlist
/// text is changed; segments still load from the CDN. A wrong cut would remove real video, so the rule is narrow and
/// anything it doesn't clearly recognize is left exactly as it was.
///
/// A second signal is a list of known ad markers (`keywordHex32` and friends, from a community M3U8 cleaning
/// plugin): a run whose every segment matches one is an ad even when it sits in the film's own folder, where the
/// family rule cannot tell it apart. The list is enumerative, so a new ad that rotates its hash is missed here and
/// left to the family rule; the usual guards still apply either way.
public enum AdSkip {
    public static let key = "player.skipAds"
    public static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// A run is an ad only when it is this short ...
    static let longestRun = 60.0
    /// ... all the runs removed are this share of the video at most ...
    static let largestShare = 0.15
    /// ... they are no more than this many different ads (one shown at every break counts once) ...
    static let mostAds = 4
    /// ... and the video is at least this long (a short clip's intro is part of it).
    static let shortestVideo = 180.0

    public struct Result: Equatable {
        public let text: String
        public let runs: Int
        public let seconds: Double
        /// The host the removed segments came from.
        public let host: String
    }

    private struct Segment {
        var tags: [String]
        var address: String
        var url: URL
        var duration: Double
        var discontinuity: Bool
    }

    /// The playlist without its ad runs, or nil when it has none (or isn't a finished media playlist the rule applies to).
    public static func clean(_ text: String, origin: URL) -> Result? {
        guard text.contains("#EXT-X-ENDLIST"), !text.contains("#EXT-X-STREAM-INF") else { return nil }
        var header: [String] = [], tail: [String] = [], segments: [Segment] = []
        var pending: [String] = [], duration = 0.0, discontinuity = false, started = false
        for line in text.components(separatedBy: .newlines) {
            let value = line.trimmingCharacters(in: .whitespaces)
            if value.isEmpty { continue }
            if value == "#EXT-X-DISCONTINUITY" { discontinuity = true; continue }
            if value.hasPrefix("#") {
                if value.hasPrefix("#EXTINF:") {
                    started = true
                    duration = Double(value.dropFirst(8).prefix { $0 != "," }.trimmingCharacters(in: .whitespaces)) ?? 0
                }
                if started { pending.append(line) } else { header.append(line) }
                continue
            }
            guard started, let url = URL(string: value, relativeTo: origin)?.absoluteURL else { return nil }
            segments.append(Segment(tags: pending, address: line, url: url, duration: duration, discontinuity: discontinuity))
            pending = []; discontinuity = false; duration = 0
        }
        tail = pending
        let total = segments.reduce(0) { $0 + $1.duration }
        guard segments.count > 1, total >= shortestVideo else { return nil }

        // Which family of segments is the film: the one holding most of the time.
        var time: [String: Double] = [:]
        for segment in segments { time[family(segment.url), default: 0] += segment.duration }
        guard let film = time.max(by: { $0.value < $1.value })?.key else { return nil }

        // Runs are split by discontinuity; a playlist with none (fingerprint ads, iQIYI-style) is split where the
        // family changes instead, and the same guards below decide what goes.
        var runs: [Range<Int>] = []
        var start = 0
        let hasDiscontinuity = segments.contains(where: { $0.discontinuity })
        for index in 1..<segments.count {
            let boundary = hasDiscontinuity
                ? segments[index].discontinuity
                : family(segments[index].url) != family(segments[index - 1].url)
            if boundary { runs.append(start..<index); start = index }
        }
        runs.append(start..<segments.count)
        guard runs.count > 1 else { return nil }

        var removed: [Range<Int>] = []
        var ads: Set<String> = []
        for run in runs {
            let length = segments[run].reduce(0) { $0 + $1.duration }
            guard length <= longestRun else { continue }
            var share: [String: Double] = [:]
            for segment in segments[run] { share[family(segment.url), default: 0] += segment.duration }
            guard let own = share.max(by: { $0.value < $1.value })?.key else { continue }
            // A run is an ad when its dominant family is not the film's, or when every segment in it matches a
            // known ad marker. The second arm is what catches an ad that sits in the film's own folder: family()
            // only sees host and folder, so it cannot tell those apart, while the marker list can. One matching
            // segment inside a film run is not enough — the whole run has to match.
            let keywordRun = segments[run].allSatisfy { matchesKeyword($0.address) }
            guard own != film || keywordRun else { continue }
            removed.append(run)
            // A keyword run in the film's own folder counts under the film's family: one ad shown at every break
            // counts once, and the share guard below still caps how much goes in total.
            ads.insert(own)
        }
        let seconds = removed.reduce(0.0) { $0 + segments[$1].reduce(0) { $0 + $1.duration } }
        guard !removed.isEmpty, ads.count <= mostAds, removed.count < runs.count, seconds <= total * largestShare else { return nil }
        let dropped = Set(removed.flatMap { Array($0) })
        // Init sections, byte ranges and the like inside a removed run could be what the rest relies on. A key is only
        // left behind when the segment that plays next sets its own, so the film is decrypted exactly as before.
        for run in removed {
            let tags = segments[run].flatMap { $0.tags }.filter { !$0.hasPrefix("#EXTINF:") }
            guard !tags.isEmpty else { continue }
            guard tags.allSatisfy({ $0.hasPrefix("#EXT-X-KEY:") }) else { return nil }
            if let next = segments.indices[run.upperBound...].first(where: { !dropped.contains($0) }),
               !segments[next].tags.contains(where: { $0.hasPrefix("#EXT-X-KEY:") }) { return nil }
        }

        var lines = header
        var first = true
        for (index, segment) in segments.enumerated() where !dropped.contains(index) {
            // A discontinuity before the very first segment says nothing.
            if segment.discontinuity, !first { lines.append("#EXT-X-DISCONTINUITY") }
            lines += segment.tags
            lines.append(segment.address)
            first = false
        }
        lines += tail
        let host = removed.first.flatMap { segments[$0.lowerBound].url.host() } ?? "-"
        return Result(text: lines.joined(separator: "\n") + "\n", runs: removed.count, seconds: seconds, host: host)
    }

    /// Where a segment comes from: its host and its folder. The file name is left out on purpose: sources that
    /// name every segment at random (a fresh hash per segment) would otherwise shatter the film into one family
    /// per segment, and a repeated ad would then hold more time than any single film family and be taken for the
    /// film itself (#5513 follow-up, 8K playlist). Same-folder ads are still told apart by the runs they sit in.
    static func family(_ url: URL) -> String {
        return "\(url.host() ?? "")|\(url.deletingLastPathComponent().path)"
    }

    // MARK: - Known ad markers

    /// Ad markers from the 蝴蝶影视 M3U8 cleaning plugin's keyword list (2026-11-25), a community list that
    /// covers 24 sources. Measured against five real videos (弟大勿勃 MILK264, SOAV116, PPPE336, MIKR130 and
    /// 1211633): it hits 72 of their 72 ad segments and none of their 14,190 film segments. The list is
    /// enumerative — a new ad that rotates its hash is missed here and left to the family rule above — so a run
    /// is only cut on these when every segment in it matches, and the usual guards (run length, share, count,
    /// keys) still apply. The categories follow the plugin's own count: 54 thirty-two-digit hashes, 33
    /// sixteen-digit hashes, 23 eight-character tokens, 8 size folders, 8 others and 6 structural literals,
    /// plus one structural pattern below.
    static let keywordHex32 = [
        "166593c3606102a401019474fce039d9",
        "17d215de63c9b4359ed0a708efc5d884",
        "1a761b417fd6c6aa3f446bc1829d0394",
        "1d719833da91dd2394e07b107c2571ed",
        "1e9a8df0cd354c6e3561005b760b968d",
        "1f3dd82b245fe769e01ea816289a36e3",
        "20c692463e73a649ab78ffc5c542905a",
        "3321429ca1e11c655bfcbab7cb8f0308",
        "36b1ff4e13c9cdfdedede79d14efb479",
        "38f96abdc88197de1f5ab881188d950a",
        "39e8dc8cd5c8fb5e68f49998e724259e",
        "3ab4450de204673e0e11192c96e11320",
        "3db83e0d0d1527fc160682ac90ec4059",
        "4082412a445c8621202a93d1abf99b01",
        "41445af00cd823b10d4fcdcb0c800ae3",
        "43019a357ca46f99dae3a02bc543692e",
        "4af5dcd5c9509d868be51b8e83646f2c",
        "54426637dfa41b3edb43c13e36bf97a7",
        "562c943117f10003b1e453293cdfa6c1",
        "5d965933361f9a6a387b47d185ec19d1",
        "60ffd2f4c2e0fbf96171176292ba2152",
        "63805c19a0781ab931707cc66106a0da",
        "6756d685ca4ee76fd26db898bdd598d9",
        "69308648a4705fb418f797096ba98748",
        "75315dddea36232acb50dc0e54ad371c",
        "7a52b3e0d5a61234f6f716867ec59b65",
        "7daf01a4bb3779f876adaa440746eb45",
        "80376b1876e9e59ab4e7fbf957801e11",
        "86e274c34cb03dec26ac1ab83c3441b9",
        "86fc81a0a9e6f0208f111ac7c63f65b3",
        "8ca305388c7d33d288f66f4580867e85",
        "97d341feb549d359140393e11dc0cbb4",
        "9c999db913882bf6a57d705aa74ce174",
        "9f6fc65134f1715660a417d60371cf83",
        "a50d5ec9c3327f405f65cbf25a260f25",
        "a678b55a5ec1960f64b1a7cfaa91f53d",
        "a857e6d222d2cd7c42dd3ae6bc9fc419",
        "a96778aae7a971d10927d10846bef9ca",
        "aaab4b0ade040aac116177afc8cea7bd",
        "b324328a439f7e056262a54805420910",
        "b6ddef913c69c36961acfe8d9182ffcc",
        "b979a2e62235b8f8264da66d6cb61e7c",
        "bc3cec3f3663ef3df502132bc49b8000",
        "c41e19f3051fc03b559186c8c59275e7",
        "c5f90eb6a9f33da0157a995332ace2f8",
        "c691c2a58dc874d4aa147c258cde37d4",
        "cebf27a04c9f1d66356b96ac181cd72e",
        "deb4334407d17d1347cf7ed3f09f4149",
        "e18997a1d8ff1037997c53b8693cd4fb",
        "e21886bb8d8de2034d608e1508500a7b",
        "e96a8ca90f4e458c0cea7ba9320062f4",
        "ed4d44ff768aa508a7f60af6c698cca7",
        "f129eaf09d0d93316a2f6f38d7214029",
        "f4a3fae304e61995864bb36a678c02d7",
    ]

    static let keywordHex16 = [
        "05bb649091fc096a",
        "0916de7dab851cd8",
        "0a2acd07d03288af",
        "1f1d60431202f328",
        "2db1cf28fb771e0d",
        "2f1563ca37e75212",
        "32ecc33b8d1e7c15",
        "39803bb0fa0ec24b",
        "39f3e5a2f5727612",
        "4191e7c27087c514",
        "4690328c6509c259",
        "5568049a638c79f9",
        "5e832462b16dcf7f",
        "6444e8ffb5a21d69",
        "65e7a9371db1b651",
        "6c2930392cd9ebf8",
        "787de3b9178c4058",
        "7e14ee319bf8017d",
        "7ec9ed3208d14032",
        "899e4c25adb4829c",
        "a2e91550e9009288",
        "a3a6eda11cbfa352",
        "a6b9d4136946ad41",
        "ac080df0b161b6fb",
        "c503e768f43dd945",
        "d2eddf9bedda997d",
        "de1a12ef56b06437",
        "de820e92881bd4d1",
        "e6ee01f98adfd08f",
        "ea6bb8a311db9dd0",
        "ec5db3bbf268dd34",
        "f92bb5f778e1a655",
        "fc76bef3267bdf23",
    ]

    static let keywordTokens = [
        "0qgR2U2V",
        "30EjJFTT",
        "5jnnmlLG",
        "7Lzh4PuW",
        "9gWW64MM",
        "Bjf6z0RU",
        "C7bAbClC",
        "CEBB1nJe",
        "DoMaUgPr",
        "GB1mnQDZ",
        "JKyp1S2D",
        "OaTAobvH",
        "RCP0FQBQ",
        "TUlzEsb7",
        "UoK3btd2",
        "V2C7MJhC",
        "W7fqTmbJ",
        "Zse0Tpg8",
        "eklZ2YH9",
        "jHKrrx6s",
        "nlfRR6gH",
        "nwFFGF8u",
        "ymO7zGr9",
    ]

    static let keywordSizes = [
        "10105kb",
        "10115kb",
        "10141kb",
        "10152kb",
        "2075kb",
        "2078kb",
        "9622kb",
        "9641kb",
    ]

    static let keywordOther = [
        "1787319",
        "178732000",
        "6aa3d5aa8e8c1ac11479d82a",
        "751808405d7",
        "84_9109598f",
        "8jlf67z19",
        "9c08cdc",
        "a0fd38",
    ]

    static let keywordStructural = [
        "/mov/AD/",
        "/stream/",
        "/video/adjump",
        "adjump",
        "erlgnf.com",
        "seg_iif",
    ]

    /// The literal markers, lowercased once, matched as substrings of a segment's address line.
    static let keywordLiterals: Set<String> = Set(
        (keywordHex32 + keywordHex16 + keywordTokens + keywordSizes + keywordOther + keywordStructural)
            .map { $0.lowercased() })

    /// A relative address of the form /20261209/dec4c55fc9f499ae/seg_... — a dated folder of ad segments. This
    /// one is a pattern, not a literal: it only matches the address as written in the playlist, so the check
    /// below runs on the raw line, never on the resolved URL (resolving drops the leading slash and the anchor
    /// stops matching, which is how 1211633's eight segments were missed once).
    static let structuralAdPattern = try? NSRegularExpression(pattern: #"^/\d{8}/[a-f0-9]{16}/seg_"#)

    /// Whether the segment's address line, as written in the playlist, matches a known ad marker.
    static func matchesKeyword(_ address: String) -> Bool {
        let line = address.trimmingCharacters(in: .whitespaces).lowercased()
        if keywordLiterals.contains(where: { line.contains($0) }) { return true }
        guard let pattern = structuralAdPattern else { return false }
        return pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }
}
