import Foundation

public enum Playlist {
    /// `origin`: where relative addresses resolve; nil for a list with no address of its own (`LoopbackPlaylist`), whose
    /// relative addresses are dropped.
    public static func parse(_ text: String, origin: URL?, headers: [String: String] = [:]) throws -> [Channel] {
        var radio = Set<String>()
        return try parse(text, origin: origin, headers: headers, radio: &radio)
    }

    /// The same, and in `radio` the IDs of the channels the list marks as stations (`radio="true"`, as Kodi's lists do).
    static func parse(_ text: String, origin: URL?, headers: [String: String] = [:], radio: inout Set<String>) throws -> [Channel] {
        // TVBox's JSON live format reads as the TXT lines it stands for.
        if let lines = jsonLines(text) { return try parse(lines, origin: origin, headers: headers, radio: &radio) }
        var result: [Channel] = [], seen = Set<String>()
        // Channel addresses this app can't play (rtmp://, rtsp://, P2P), to say so when nothing else is left.
        var otherSchemes = Set<String>()
        // Relative channel addresses in a list without an address of its own: nothing to resolve them against.
        var unresolved = 0
        // Where each named channel is in `result`, by group and name: the same channel again is another line of it.
        var named: [String: Int] = [:]
        var name: String?, logo: URL?, guideID: String?, group = "", entryHeaders = headers, marked = false
        var defaults: [String: String] = [:], catchup: ChannelCatchup?
        // The open `#EXTINF` already had an address.
        var addressed = false
        // The header's own agent and referrer, for every entry that names none (#6614).
        var headerHeaders: [String: String] = [:]
        let lines = text.replacingOccurrences(of: "\u{FEFF}", with: "").components(separatedBy: .newlines)
        let m3u = lines.contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("#EXTINF:") }
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("#EXTM3U") {
                let attributes = M3UAttributes.parse(line[...])
                defaults = attributes.catchup
                if let agent = attributes.httpUserAgent, !agent.isEmpty { headerHeaders["User-Agent"] = agent }
                if let referrer = attributes.referrer, !referrer.isEmpty { headerHeaders["Referer"] = referrer }
            } else if line.hasPrefix("#EXTINF:") {
                let parsed = M3UAttributes.parse(extinf: line)
                name = parsed.title ?? L10n.text("Unnamed channel")
                addressed = false
                group = parsed.attributes.groupTitle ?? ""
                logo = parsed.attributes.tvgLogo.flatMap { try? WebAddress.resolve($0, relativeTo: origin) }
                guideID = parsed.attributes.guideID
                marked = parsed.attributes.radio?.lowercased() == "true"
                entryHeaders = headers.merging(headerHeaders) { _, header in header }
                let attributes = defaults.merging(parsed.attributes.catchup) { _, entry in entry }
                catchup = catchupDeclaration(attributes)
                // APTV-style playlists put the headers on the entry itself; some servers answer only that user agent (#995).
                if let agent = parsed.attributes.httpUserAgent, !agent.isEmpty { entryHeaders["User-Agent"] = agent }
                if let referrer = parsed.attributes.referrer, !referrer.isEmpty { entryHeaders["Referer"] = referrer }
            } else if line.hasPrefix("#EXTGRP:") {
                group = String(line.dropFirst(8))
                // Between an `#EXTINF` and its address it names that channel's group; after the address, a new group starts.
                if addressed { name = nil; logo = nil; guideID = nil; catchup = nil; marked = false }
            } else if line.hasPrefix("#EXTVLCOPT:") {
                let option = line.dropFirst(11).split(separator: "=", maxSplits: 1).map(String.init)
                if option.count == 2 {
                    if option[0] == "http-user-agent" { entryHeaders["User-Agent"] = option[1] }
                    if option[0] == "http-referrer" { entryHeaders["Referer"] = option[1] }
                }
            } else if !line.hasPrefix("#") {
                // One `#EXTINF` with several address lines under it (#11630): the entry stays open until the
                // next `#EXTINF`, so each further address is another line of the same channel, not a channel
                // named after its file.
                let fromEntry = m3u && name != nil
                addressed = true
                var address = line
                if !m3u {
                    let parts = line.split(separator: ",", maxSplits: 1).map(String.init)
                    guard parts.count == 2 else { continue }
                    // Some lists annotate the group line (`抖音K歌,#genre#,DE=3`, #10750); what
                    // follows `#genre#,` is not part of the group name.
                    let marker = parts[1].trimmingCharacters(in: .whitespaces)
                    if marker == "#genre#" || marker.hasPrefix("#genre#,") { group = parts[0]; continue }
                    name = parts[0]; address = parts[1]; entryHeaders = headers
                }
                let lines = addresses(address).compactMap { Self.channelLine($0, headers: entryHeaders, origin: origin, catchup: catchup) }
                guard let first = lines.first else {
                    if let scheme = address.firstMatch(of: /^\s*([A-Za-z][A-Za-z0-9+.-]*):\/\//)?.1.lowercased(), !["http", "https"].contains(scheme) {
                        otherSchemes.insert(scheme)
                    } else if origin == nil, !address.contains("://") { unresolved += 1 }
                    if !fromEntry { name = nil; catchup = nil; marked = false }
                    continue
                }
                if let name, let at = named[group + "|" + name] {
                    // The same channel again in its group: another line of it, as TVBox players treat it (#679).
                    for line in lines where line.url != result[at].url && !result[at].alternates.contains(where: { $0.url == line.url }) {
                        result[at].alternates.append(line)
                    }
                    if marked { radio.insert(result[at].id) }
                } else {
                    var channel = Channel(name: name ?? first.url.lastPathComponent, group: group, url: first.url, logo: logo, headers: first.headers)
                    channel.guideID = guideID
                    channel.catchup = first.catchup
                    for line in lines.dropFirst() where line.url != channel.url && !channel.alternates.contains(where: { $0.url == line.url }) {
                        channel.alternates.append(line)
                    }
                    if marked { radio.insert(channel.id) }
                    if seen.insert(channel.id).inserted {
                        if let name { named[group + "|" + name] = result.count }
                        result.append(channel)
                    }
                }
                if !fromEntry {
                    name = nil; logo = nil; guideID = nil; catchup = nil; marked = false
                    entryHeaders = headers.merging(headerHeaders) { _, header in header }
                }
            }
        }
        guard result.isEmpty else { return result }
        if !otherSchemes.isEmpty {
            let schemes = otherSchemes.sorted().prefix(4).map { $0 + "://" }.joined(separator: ", ")
            throw TVError.unsupported(L10n.text("This playlist only has %@ channels, which Apple's player can't play.", schemes))
        }
        if unresolved > 0 { throw TVError.unsupported(L10n.text("This playlist's channel addresses are relative to the Android player that served it, so they can't be opened here.")) }
        let start = text.prefix(512).lowercased()
        if start.contains("<!doctype") || start.contains("<html") {
            throw TVError.unsupported(L10n.text("The playlist address returned a web page instead of a playlist. Its host may be offline."))
        }
        throw TVError.emptyPlaylist
    }

    /// A playlist's text: UTF-8, as most are. A few bad bytes stay as replacement characters, as on Android
    /// players (OkHttp decodes that way), so the channels still load; a list in GBK/GB18030 decodes as that.
    public static func text(_ data: Data) -> String {
        if let text = String(data: data, encoding: .utf8) { return text }
        let lossy = String(decoding: data, as: UTF8.self)
        if lossy.unicodeScalars.lazy.filter({ $0 == "\u{FFFD}" }).count > 8 {
            let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
            if let text = String(data: data, encoding: gb18030) { return text }
        }
        return lossy
    }

    /// TVBox's JSON live list, `[{"group":…,"channels":[{"name":…,"urls":[…]}]}]` (FongMi also writes
    /// `name`/`channel`), as `group,#genre#` and `name,url#url` lines; nil for anything else.
    static func jsonLines(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        guard trimmed.hasPrefix("[") || trimmed.hasPrefix("{"), let value = try? JSONDecoder().decode(JSONValue.self, from: Data(trimmed.utf8)) else { return nil }
        let groups = value.array ?? value.object?["lives"]?.array ?? []
        var lines: [String] = []
        for group in groups {
            guard let fields = group.object, let channels = (fields["channels"] ?? fields["channel"])?.array else { continue }
            lines.append(((fields["group"] ?? fields["name"])?.string ?? "").replacingOccurrences(of: ",", with: " ") + ",#genre#")
            for channel in channels {
                guard let item = channel.object, let name = item["name"]?.string else { continue }
                let urls = (item["urls"]?.array ?? []).compactMap(\.string).filter { $0.contains("://") }
                if !urls.isEmpty { lines.append(name.replacingOccurrences(of: ",", with: " ") + "," + urls.joined(separator: "#")) }
            }
        }
        return lines.contains { !$0.hasSuffix(",#genre#") } ? lines.joined(separator: "\n") : nil
    }
    /// The XMLTV guides an M3U's header names, `#EXTM3U x-tvg-url="…"` (or `url-tvg`) (#802): all of them, as written
    /// (`a.xml,b.xml`), for `GuideAddress.list` to try in turn (#3810).
    public static func guideAddress(in text: String) -> String? {
        let header = text.prefix(4096).replacingOccurrences(of: "\u{FEFF}", with: "").components(separatedBy: .newlines)
            .first { $0.trimmingCharacters(in: .whitespaces).hasPrefix("#EXTM3U") }
        guard let header, let value = M3UAttributes.parse(header[...]).guideAddress else { return nil }
        let trimmed = value.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",")))
        return trimmed.isEmpty ? nil : trimmed
    }

    /// TVBox lists a channel's lines in one entry, `url1#url2`. A `#` that doesn't start another address is the
    /// address's own (a fragment).
    static func addresses(_ text: String) -> [String] {
        let pieces = text.components(separatedBy: "#").map { $0.trimmingCharacters(in: .whitespaces) }
        return pieces.count > 1 && pieces.allSatisfy({ $0.contains("://") }) ? pieces : [text]
    }

    /// An address with the entry's headers, and its own after a `|` (`url|User-Agent=…&Referer=…`). A line's name
    /// after a `$` (`url$高清`) is dropped.
    private static func channelLine(_ address: String, headers: [String: String], origin: URL?, catchup: ChannelCatchup?) -> ChannelLine? {
        let parts = address.split(separator: "|", maxSplits: 1).map(String.init)
        guard var first = parts.first else { return nil }
        if let dollar = first.lastIndex(of: "$"), !first[first.index(after: dollar)...].contains(where: { "/=&?".contains($0) }) {
            first = String(first[..<dollar])
        }
        guard let url = try? WebAddress.resolve(first, relativeTo: origin) else { return nil }
        var headers = headers
        if parts.count == 2 {
            for pair in parts[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2 { headers[kv[0]] = kv[1].removingPercentEncoding ?? kv[1] }
            }
        }
        return ChannelLine(url: url, headers: headers, catchup: catchup)
    }

    private static func catchupDeclaration(_ attributes: [String: String]) -> ChannelCatchup? {
        guard let source = attributes["catchup-source"], !source.isEmpty else { return nil }
        // An explicitly malformed/zero retention disables replay instead of silently becoming unlimited.
        let days = attributes["catchup-days"].map { Int($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
        return ChannelCatchup(mode: attributes["catchup"] ?? "default", source: source, days: days,
                              replace: attributes["catchup-replace"], timeZone: attributes["catchup-timezone"])
    }
}

/// Parses `#EXTM3U` and `#EXTINF` attribute declarations in a single pass without compiling per-key regular expressions.
private struct M3UAttributes {
    var groupTitle: String?
    var tvgLogo: String?
    var tvgID: String?
    var tvgName: String?
    var httpUserAgent: String?
    var httpReferrer: String?
    var httpReferer: String?
    var xTvgURL: String?
    var urlTvg: String?
    var catchup: [String: String] = [:]
    var radio: String?

    var guideID: String? {
        [tvgID, tvgName].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
    }
    var referrer: String? { httpReferrer ?? httpReferer }
    var guideAddress: String? { xTvgURL ?? urlTvg }

    static func parse(extinf line: String) -> (attributes: M3UAttributes, title: String?) {
        // Commas inside quoted attributes are not the title separator.
        let utf8 = line.utf8
        var quoted = false
        var separator: String.Index?
        var i = utf8.startIndex
        while i < utf8.endIndex {
            let byte = utf8[i]
            if byte == UInt8(ascii: "\"") {
                quoted.toggle()
            } else if byte == UInt8(ascii: ","), !quoted {
                separator = i
                break
            }
            i = utf8.index(after: i)
        }
        guard let separator else { return (parse(line[...]), nil) }
        return (parse(line[..<separator]), String(line[utf8.index(after: separator)...]))
    }

    static func parse(_ text: Substring) -> M3UAttributes {
        var result = M3UAttributes()
        let utf8 = text.utf8
        var index = utf8.startIndex
        let end = utf8.endIndex

        while index < end {
            guard let eq = utf8[index...].firstIndex(of: UInt8(ascii: "=")) else { break }
            let afterEq = utf8.index(after: eq)
            guard afterEq < end, utf8[afterEq] == UInt8(ascii: "\"") else {
                index = afterEq
                continue
            }
            let valueStart = utf8.index(after: afterEq)
            guard let valueEnd = utf8[valueStart...].firstIndex(of: UInt8(ascii: "\"")) else { break }

            var keyStart = eq
            while keyStart > index {
                let prev = text.index(before: keyStart)
                let ch = text[prev]
                if ch.isWhitespace || ch == "," || ch == "\"" { break }
                keyStart = prev
            }

            let key = text[keyStart..<eq]
            let value = String(text[valueStart..<valueEnd])
            switch key {
            case "group-title":
                if result.groupTitle == nil { result.groupTitle = value }
            case "tvg-logo":
                if result.tvgLogo == nil { result.tvgLogo = value }
            case "tvg-id":
                if result.tvgID == nil { result.tvgID = value }
            case "tvg-name":
                if result.tvgName == nil { result.tvgName = value }
            case "http-user-agent":
                if result.httpUserAgent == nil { result.httpUserAgent = value }
            case "http-referrer":
                if result.httpReferrer == nil { result.httpReferrer = value }
            case "http-referer":
                if result.httpReferer == nil { result.httpReferer = value }
            case "x-tvg-url":
                if result.xTvgURL == nil { result.xTvgURL = value }
            case "url-tvg":
                if result.urlTvg == nil { result.urlTvg = value }
            case "radio":
                if result.radio == nil { result.radio = value }
            case "catchup", "catchup-source", "catchup-days", "catchup-replace", "catchup-timezone":
                if keyStart == text.startIndex || text[text.index(before: keyStart)].isWhitespace {
                    let name = String(key)
                    if result.catchup[name] == nil { result.catchup[name] = value }
                }
            default:
                break
            }
            index = utf8.index(after: valueEnd)
        }
        return result
    }
}
