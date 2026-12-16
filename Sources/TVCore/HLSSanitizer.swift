import Foundation

/// HLS playlists that players built on FFmpeg or ExoPlayer open and AVPlayer refuses, made acceptable. Each case was
/// tried against AVPlayer: text before `#EXTM3U` (a PHP notice) or no `#EXTM3U` at all fails with -1002 "unsupported
/// URL"; a missing or too small `#EXT-X-TARGETDURATION`, or a variant without `BANDWIDTH`, with -12642; a malformed
/// `CODECS` list with -15517; a space or Chinese character in a segment's address goes out unencoded, and the server
/// answers 400; two renditions of one group with the same name are a parse error. `#EXT-X-DEFINE` variables are
/// expanded here too, not because AVPlayer can't, but because `HLSProxy` must see the real addresses to register
/// them: left as `{$host}/seg.ts`, an address resolves against the proxy's own loopback name and is refused, and a
/// `QUERYPARAM` definition left in a playlist served from that name has no query parameter left to read. Only what
/// is wrong changes: a well-formed playlist comes back as it was (`HLSProxy` serves the result).
public enum HLSSanitizer {
    public struct Result: Equatable {
        public let text: String
        /// What was repaired, for the log: `header`, `define`, `target-duration`, `bandwidth`, `codecs`,
        /// `media-names`, `uri-encoding`.
        public let fixes: [String]
        /// The variables this playlist defines and that could be resolved, by name: what a playlist it lists may
        /// `IMPORT`. Empty for a playlist that defines none.
        public let variables: [String: String]
    }

    /// The text of a playlist, or nil when the bytes are something else: an HTML or JSON page, a video. A playlist in
    /// GB 18030 (some Chinese servers) is read as such; a UTF-8 byte order mark goes.
    public static func text(_ data: Data) -> String? {
        var bytes = data
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
        let head = bytes.prefix(1024)
        // A playlist is text: a NUL among its first bytes is a video or an image. The `#EXT`
        // search reaches further than that first kilobyte — a script's notice before the playlist
        // can run past it, and `sanitize` can only repair what this lets through — but stays
        // bounded, so a segment's bytes are never scanned whole.
        guard !head.isEmpty, !head.contains(0),
              bytes.prefix(64 * 1024).range(of: Data("#EXT".utf8)) != nil else { return nil }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        guard let text = String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: gb18030) else { return nil }
        return text.contains("#EXTM3U") || text.contains("#EXTINF") || text.contains("#EXT-X-STREAM-INF") ? text : nil
    }

    /// `origin` is the playlist's own address, for `QUERYPARAM` definitions; `imported` is what the multivariant
    /// playlist that listed this one defined, for `IMPORT` definitions (and, as a repair, for a reference to one of
    /// its variables that forgot its `IMPORT`). A variable that can't be resolved from either — an unknown
    /// `IMPORT`, a missing query parameter, a cycle — is left exactly as written, definition and references alike,
    /// for AVPlayer to expand itself.
    public static func sanitize(_ original: String, origin: URL? = nil, imported: [String: String] = [:]) -> Result {
        var fixes: [String] = []
        func fixed(_ name: String) { if !fixes.contains(name) { fixes.append(name) } }
        var lines = original.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        if lines.first?.hasPrefix("\u{FEFF}") == true { lines[0].removeFirst() }
        // Whatever a script printed before the playlist, or a playlist that never says it is one.
        if let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("#EXTM3U") }) {
            if start > 0 || lines[start] != lines[start].trimmingCharacters(in: .whitespaces) {
                if lines[..<start].contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) || lines[start].first?.isWhitespace == true { fixed("header") }
                lines.removeFirst(start)
                lines[0] = lines[0].trimmingCharacters(in: .whitespaces)
            }
        } else {
            lines.insert("#EXTM3U", at: 0)
            fixed("header")
        }

        // Variables first: every repair below (an address to encode, a `BANDWIDTH` to read) must see the expanded
        // text, and an unexpanded `{$name}` must not be percent-encoded into `%7B$name%7D` on the way.
        let expansion = expandDefines(lines, origin: origin, imported: imported)
        lines = expansion.lines
        if expansion.changed { fixed("define") }

        let master = lines.contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("#EXT-X-STREAM-INF") }
        var longest = 0.0, target: (index: Int, value: Int)?, segments = 0
        var renditions: [String: Set<String>] = [:]
        for index in lines.indices {
            let line = lines[index]
            let value = line.trimmingCharacters(in: .whitespaces)
            if value.isEmpty { continue }
            if !value.hasPrefix("#") {
                // An address: a space, a Chinese character or a `|` in it is sent as it is, and the server refuses it.
                let encoded = encodeAddress(value)
                if encoded != line { lines[index] = encoded; if encoded != value { fixed("uri-encoding") } }
                if !master { segments += 1 }
                continue
            }
            var tag = line
            if value.hasPrefix("#EXTINF:") {
                longest = max(longest, duration(value.dropFirst(8).prefix { $0 != "," }))
            } else if value.hasPrefix("#EXT-X-TARGETDURATION:") {
                target = (index, Int(duration(value.dropFirst(22))))
            } else if value.hasPrefix("#EXT-X-STREAM-INF:") {
                if let bandwidth = attribute("BANDWIDTH", in: tag) {
                    // Present but not a positive number is no bandwidth at all; replace it in place, unquoted,
                    // rather than leaving AVPlayer the same -12642 a missing one earns.
                    if (Int(bandwidth) ?? 0) <= 0, let range = attributeRange("BANDWIDTH", in: tag) {
                        tag.replaceSubrange(range, with: String(estimatedBandwidth(tag)))
                        fixed("bandwidth")
                    }
                } else {
                    tag = value.replacingOccurrences(of: "#EXT-X-STREAM-INF:", with: "#EXT-X-STREAM-INF:BANDWIDTH=\(estimatedBandwidth(tag)),")
                    fixed("bandwidth")
                }
                if let codecs = attribute("CODECS", in: tag), !validCodecs(codecs) {
                    tag = removing("CODECS", from: tag)
                    fixed("codecs")
                }
            } else if value.hasPrefix("#EXT-X-MEDIA:"), let name = attribute("NAME", in: tag) {
                let group = "\(attribute("TYPE", in: tag) ?? "")|\(attribute("GROUP-ID", in: tag) ?? "")"
                var unique = name, count = 1
                while renditions[group, default: []].contains(unique) { count += 1; unique = "\(name) \(count)" }
                renditions[group, default: []].insert(unique)
                if unique != name { tag = replacing("NAME", in: tag, with: unique); fixed("media-names") }
            }
            if let address = attribute("URI", in: tag) {
                let encoded = encodeAddress(address)
                if encoded != address { tag = replacing("URI", in: tag, with: encoded); fixed("uri-encoding") }
            }
            if tag != line { lines[index] = tag }
        }
        // Every segment must fit the target duration, rounded (RFC 8216 4.3.3.1); one longer, or none given, fails.
        if !master, segments > 0 {
            let needed = max(1, Int(longest.rounded()))
            if let target, target.value < needed {
                lines[target.index] = "#EXT-X-TARGETDURATION:\(max(1, Int(longest.rounded(.up))))"
                fixed("target-duration")
            } else if target == nil {
                lines.insert("#EXT-X-TARGETDURATION:\(max(1, Int(longest.rounded(.up))))", at: 1)
                fixed("target-duration")
            }
        }
        if fixes.isEmpty { return Result(text: original, fixes: [], variables: expansion.variables) }
        var text = lines.joined(separator: "\n")
        if !text.hasSuffix("\n") { text += "\n" }
        return Result(text: text, fixes: fixes, variables: expansion.variables)
    }

    /// `#EXT-X-DEFINE` variable substitution (HLS 2nd edition, §4.3): `NAME`/`VALUE` from the playlist itself,
    /// `QUERYPARAM` from its own address's query (percent-decoded), `IMPORT` from the multivariant playlist that
    /// listed it. References are expanded where the specification allows them — address lines, quoted-string
    /// attribute values and hexadecimal values — plus an unquoted `URI=` some servers write. A definition whose
    /// value is known is dropped once expanded (a `QUERYPARAM` left behind would be read against the proxy's
    /// loopback address, which has no such parameter, and fail the whole playlist); one that can't be resolved
    /// and is still referenced stays, with its references, for AVPlayer. A name defined twice keeps its first
    /// definition and drops the rest, where a strict parser fails the playlist outright.
    private static func expandDefines(_ lines: [String], origin: URL?, imported: [String: String])
        -> (lines: [String], variables: [String: String], changed: Bool) {
        struct Define { let index: Int; let name: String; let raw: String?; let duplicate: Bool }
        var defines: [Define] = []
        var seen: Set<String> = []
        let query = origin.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        for (index, line) in lines.enumerated() {
            let value = line.trimmingCharacters(in: .whitespaces)
            guard value.hasPrefix("#EXT-X-DEFINE:") else { continue }
            let name = attribute("NAME", in: value), importedName = attribute("IMPORT", in: value)
            let queryName = attribute("QUERYPARAM", in: value)
            // Exactly one of the three, and a name a reference can spell; anything else is left for AVPlayer.
            let names = [name, importedName, queryName].compactMap { $0 }
            guard names.count == 1, let variable = names.first, validVariableName(variable) else { continue }
            let raw: String?
            if name != nil {
                guard let defined = attribute("VALUE", in: value) else { continue }
                raw = defined
            } else if importedName != nil {
                raw = imported[variable]
            } else {
                // No parameter of that name, or one without a value (`?token`), resolves to nothing; `?token=`
                // is an empty value and resolves to it.
                raw = query.first { $0.name == variable }?.value
            }
            defines.append(Define(index: index, name: variable, raw: raw, duplicate: !seen.insert(variable).inserted))
        }
        guard !defines.isEmpty || !imported.isEmpty else { return (lines, [:], false) }

        // The first definition of each name, as written; a value may itself reference another variable.
        var rawByName: [String: String?] = [:]
        for define in defines where !define.duplicate { rawByName[define.name] = define.raw }
        var resolved: [String: String] = [:]
        var failed: Set<String> = []
        func resolve(_ name: String, _ visiting: Set<String>) -> String? {
            if let value = resolved[name] { return value }
            // A cycle, or a chain no playlist should need: unresolvable, left as written.
            guard !failed.contains(name), !visiting.contains(name), visiting.count < 64 else { return nil }
            let raw = rawByName[name] ?? imported[name]
            guard let raw else {
                if rawByName[name] != nil { failed.insert(name) }
                return nil
            }
            var value = ""
            var rest = Substring(raw)
            var visiting = visiting
            visiting.insert(name)
            while let reference = variableReference(in: rest) {
                value += rest[..<reference.range.lowerBound]
                guard let substituted = resolve(reference.name, visiting) else {
                    if rawByName[name] != nil { failed.insert(name) }
                    return nil
                }
                value += substituted
                // A value that doubles at every step (`{$a}{$a}`, then `{$b}{$b}`…) must not grow without bound:
                // a token or an address prefix is nowhere near this long.
                guard value.count <= 16_384 else {
                    if rawByName[name] != nil { failed.insert(name) }
                    return nil
                }
                rest = rest[reference.range.upperBound...]
            }
            value += rest
            // A quote or a line break in the value (a query parameter can decode to either) would break every
            // quoted string it lands in; the specification forbids it, and it stays unexpanded here.
            guard value.count <= 16_384, !value.contains("\""), !value.contains("\n"), !value.contains("\r") else {
                if rawByName[name] != nil { failed.insert(name) }
                return nil
            }
            if rawByName[name] != nil { resolved[name] = value }
            return value
        }
        for define in defines where !define.duplicate { _ = resolve(define.name, []) }

        var changed = false
        var remaining: Set<String> = []
        var expanded = lines
        let defineIndices = Set(defines.map(\.index))
        for index in expanded.indices where !defineIndices.contains(index) {
            let line = expanded[index]
            let value = line.trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { continue }
            let replacement: String
            if !value.hasPrefix("#") {
                replacement = expandReferences(in: line, resolve: { resolve($0, []) }, remaining: &remaining)
            } else if value.hasPrefix("#EXT") {
                replacement = expandTagReferences(in: line, resolve: { resolve($0, []) }, remaining: &remaining)
            } else {
                continue // A comment: no substitution there.
            }
            if replacement != line { expanded[index] = replacement; changed = true }
        }
        // A definition kept for the player keeps the definitions its own value references, and theirs in turn:
        // dropping `b` from `a="{$b}"` would leave the kept definition naming nothing.
        var grew = true
        while grew {
            grew = false
            for define in defines where !define.duplicate && resolved[define.name] == nil && remaining.contains(define.name) {
                var rest = Substring(define.raw ?? "")
                while let reference = variableReference(in: rest) {
                    if remaining.insert(reference.name).inserted { grew = true }
                    rest = rest[reference.range.upperBound...]
                }
            }
        }
        var kept: [String] = []
        for (index, line) in expanded.enumerated() {
            if let define = defines.first(where: { $0.index == index }),
               define.duplicate || resolved[define.name] != nil || !remaining.contains(define.name) {
                changed = true
                continue
            }
            kept.append(line)
        }
        return (kept, resolved, changed)
    }

    /// Every `{$name}` in an address line replaced by its value; one that can't be resolved stays as written and
    /// is noted in `remaining`.
    private static func expandReferences(in text: String, resolve: (String) -> String?, remaining: inout Set<String>) -> String {
        var result = ""
        var rest = Substring(text)
        while let reference = variableReference(in: rest) {
            result += rest[..<reference.range.lowerBound]
            if let value = resolve(reference.name) { result += value }
            else { result += rest[reference.range]; remaining.insert(reference.name) }
            rest = rest[reference.range.upperBound...]
        }
        result += rest
        return result
    }

    /// The same for a tag line, but only where substitution belongs: inside a quoted string, in a hexadecimal
    /// value (`IV=0x{$iv}`), or as an unquoted `URI=` value. A title or a comment that happens to spell
    /// `{$name}` is not a reference and is left alone.
    private static func expandTagReferences(in line: String, resolve: (String) -> String?, remaining: inout Set<String>) -> String {
        var result = ""
        var quoted = false
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if character == "\"" { quoted.toggle(); result.append(character); index = line.index(after: index); continue }
            if character == "{", let reference = variableReference(in: line[index...]), reference.range.lowerBound == index {
                let prefix = line[..<index]
                var hexadecimal = prefix
                while let last = hexadecimal.last, last.isASCII, last.isHexDigit { hexadecimal = hexadecimal.dropLast() }
                let inHexadecimal = (hexadecimal.hasSuffix("0x") || hexadecimal.hasSuffix("0X"))
                    && (hexadecimal.dropLast(2).last.map { "=,:".contains($0) } ?? true)
                if quoted || inHexadecimal || prefix.hasSuffix("URI=") {
                    if let value = resolve(reference.name) { result += value }
                    else { result += line[reference.range]; remaining.insert(reference.name) }
                    index = reference.range.upperBound
                    continue
                }
            }
            result.append(character)
            index = line.index(after: index)
        }
        return result
    }

    /// The first `{$name}` in `text`, with a name of letters, digits, `-` and `_` (case-sensitive).
    private static func variableReference(in text: Substring) -> (name: String, range: Range<Substring.Index>)? {
        var index = text.startIndex
        while index < text.endIndex {
            guard text[index] == "{" else { index = text.index(after: index); continue }
            let dollar = text.index(after: index)
            guard dollar < text.endIndex, text[dollar] == "$" else { index = dollar; continue }
            var end = text.index(after: dollar)
            let nameStart = end
            while end < text.endIndex, variableNameCharacter(text[end]) { end = text.index(after: end) }
            if end > nameStart, end < text.endIndex, text[end] == "}" {
                return (String(text[nameStart..<end]), index..<text.index(after: end))
            }
            index = dollar
        }
        return nil
    }

    private static func validVariableName(_ name: String) -> Bool {
        !name.isEmpty && name.allSatisfy(variableNameCharacter)
    }

    private static func variableNameCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || character == "-" || character == "_")
    }

    /// RFC 3986's characters, except `#`: in a URL a `#` starts the fragment, which is never sent to the
    /// server. A segment address (or a signed URL) containing a literal `#` would be cut short there, so
    /// it is percent-encoded to `%23`. Anything else outside this set is encoded too (#3457).
    private static let addressCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?[]@!$&'()*+,;=%")
    static func encodeAddress(_ address: String) -> String {
        let value = address.trimmingCharacters(in: .whitespaces)
        guard value.unicodeScalars.contains(where: { !addressCharacters.contains($0) || $0 == "%" }) else { return value }
        // A `%` that doesn't start an escape is a character of its own. A `{$name}` that couldn't be expanded
        // stays as it was: encoding it to `%7B$name%7D` would take away AVPlayer's chance to expand it itself.
        var result = ""
        let characters = Array(value)
        var index = 0
        while index < characters.count {
            if characters[index] == "{", index + 2 < characters.count, characters[index + 1] == "$" {
                var end = index + 2
                while end < characters.count, variableNameCharacter(characters[end]) { end += 1 }
                if end > index + 2, end < characters.count, characters[end] == "}" {
                    result += String(characters[index...end])
                    index = end + 1
                    continue
                }
            }
            let character = characters[index]
            if character == "%", index + 2 < characters.count,
               characters[index + 1].isASCII, characters[index + 1].isHexDigit,
               characters[index + 2].isASCII, characters[index + 2].isHexDigit {
                result += "%"
            } else if character != "%", character.unicodeScalars.allSatisfy({ addressCharacters.contains($0) }) {
                result.append(character)
            } else {
                result += String(character).utf8.map { String(format: "%%%02X", $0) }.joined()
            }
            index += 1
        }
        return result
    }

    /// A codec list AVPlayer can read: four-character codes, each with its own parameters after a dot.
    static func validCodecs(_ list: String) -> Bool {
        let codecs = list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        return !codecs.isEmpty && codecs.allSatisfy { $0.range(of: "^[A-Za-z0-9-]{4}(\\.[A-Za-z0-9.]+)?$", options: .regularExpression) != nil }
    }

    /// A duration a playlist claims, in seconds: 0 for a value that isn't a finite number (`inf`, `nan`, text),
    /// and never more than a day. Playlists come from servers nobody vetted; converting `1e30` or `inf` to `Int`
    /// traps, so a malformed tag must not reach the conversions below as it was written.
    private static func duration(_ text: Substring) -> Double {
        guard let value = Double(text.trimmingCharacters(in: .whitespaces)), value.isFinite else { return 0 }
        return min(max(value, 0), 86_400)
    }

    /// A guess at a variant's bandwidth from its resolution: AVPlayer only needs one, to order the variants.
    private static func estimatedBandwidth(_ tag: String) -> Int {
        guard let resolution = attribute("RESOLUTION", in: tag), let height = Int(resolution.split(separator: "x").last ?? ""),
              height > 0 else { return 2_000_000 }
        // A height no picture has would overflow the multiplication; 8K is the tallest worth ordering by.
        return max(500_000, min(height, 4_320) * 4_000)
    }

    /// An attribute's value in a tag's list, without its quotes.
    static func attribute(_ name: String, in tag: String) -> String? {
        guard let range = attributeRange(name, in: tag) else { return nil }
        let value = String(tag[range])
        return value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 ? String(value.dropFirst().dropLast()) : value
    }

    /// Where an attribute's value is, quotes included: `NAME=` only counts after `:` or `,`, so `NAME` is not found in `GROUP-NAME`.
    private static func attributeRange(_ name: String, in tag: String) -> Range<String.Index>? {
        guard let colon = tag.firstIndex(of: ":") else { return nil }
        var index = tag.index(after: colon)
        while index < tag.endIndex {
            var end = index
            var quoted = false
            while end < tag.endIndex, quoted || tag[end] != "," {
                if tag[end] == "\"" { quoted.toggle() }
                end = tag.index(after: end)
            }
            let pair = tag[index..<end]
            if let equals = pair.firstIndex(of: "="), pair[pair.startIndex..<equals].trimmingCharacters(in: .whitespaces) == name {
                return tag.index(after: equals)..<end
            }
            index = end < tag.endIndex ? tag.index(after: end) : end
        }
        return nil
    }

    private static func replacing(_ name: String, in tag: String, with value: String) -> String {
        guard let range = attributeRange(name, in: tag) else { return tag }
        var result = tag
        result.replaceSubrange(range, with: "\"\(value)\"")
        return result
    }

    private static func removing(_ name: String, from tag: String) -> String {
        guard let range = attributeRange(name, in: tag) else { return tag }
        // The whole `NAME=value` pair, with the comma after it (or, for the last one, the comma before it).
        var start = range.lowerBound
        while start > tag.startIndex, ![",", ":"].contains(tag[tag.index(before: start)]) { start = tag.index(before: start) }
        var end = range.upperBound
        if end < tag.endIndex, tag[end] == "," { end = tag.index(after: end) }
        else if start > tag.startIndex, tag[tag.index(before: start)] == "," { start = tag.index(before: start) }
        var result = tag
        result.removeSubrange(start..<end)
        return result
    }
}
