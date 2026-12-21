import Foundation

/// A live quality whose address is one variant of another quality's master playlist, with the master's sound. Some
/// live plugins list a demuxed HLS stream's master as "auto" and each of its variants as a quality of its own; such a
/// variant names the master's audio rendition (`AUDIO="234"`) but has no sound in its own segments, so picking it played
/// the picture alone. It plays instead as the master trimmed to that one variant and the renditions it names, which
/// the `LiveRepair` loader hands AVPlayer from memory. The variant and its renditions load from the server as before.
public enum LiveVariantSound {
    /// The query item marking a trimmed master's address, which `LiveRepair.upstream` leaves out.
    static let marker = "yx-variant"
    /// Trimmed masters by `LiveRepair.identity` of their address, the newest last.
    nonisolated(unsafe) private static var made: [(key: String, text: String)] = []
    nonisolated(unsafe) private static var count = 0
    private static let lock = NSLock()

    /// The address to play `variant` at with its sound, when one of `masters` (another quality's address and headers)
    /// is a master playlist listing it with an audio group; nil otherwise, also when a master can't be read. The
    /// masters are read together, each for at most a few seconds.
    public static func address(for variant: URL, headers: [String: String], masters: [(url: URL, headers: [String: String])]) async -> URL? {
        guard looksLikeHLS(variant) else { return nil }
        let candidates = masters.filter { $0.url != variant && looksLikeHLS($0.url) }.prefix(6)
        guard !candidates.isEmpty else { return nil }
        // A variant that is itself a master needs nothing.
        if let own = await read(variant, headers: headers), own.contains("#EXT-X-STREAM-INF") { return nil }
        return await withTaskGroup(of: (Int, URL?).self) { group in
            for (index, master) in candidates.enumerated() {
                group.addTask {
                    guard let text = await read(master.url, headers: master.headers) else { return (index, nil) }
                    return (index, serve(variant, of: master.url, text: text, headers: master.headers))
                }
            }
            // The first master in the plugin's order that lists it.
            var found: [Int: URL] = [:]
            for await (index, url) in group { if let url { found[index] = url } }
            return found.min { $0.key < $1.key }?.value
        }
    }

    /// `master` trimmed to `variant`, kept for the loader; its address.
    static func serve(_ variant: URL, of master: URL, text: String, headers: [String: String]) -> URL? {
        guard let trimmed = trimmed(text, origin: master, to: variant) else { return nil }
        let number = lock.withLock { count += 1; return count }
        let spelled = master.absoluteString
        guard let marked = URL(string: spelled + (master.query == nil ? "?" : "&") + "\(marker)=\(number)") else { return nil }
        let address = LiveRepair.address(marked, headers: headers)
        lock.withLock {
            made.append((LiveRepair.identity(address), trimmed))
            if made.count > 16 { made.removeFirst(made.count - 16) }
        }
        return address
    }

    /// The trimmed master at `url`, an address from `serve`.
    static func text(for url: URL) -> String? {
        let key = LiveRepair.identity(url)
        return lock.withLock { made.last { $0.key == key }?.text }
    }

    /// The server's address behind a marked one: the master itself.
    static func unmarked(_ url: URL) -> URL {
        let spelled = url.absoluteString
        guard let range = spelled.range(of: "[?&]\(marker)=\\d+$", options: .regularExpression) else { return url }
        return URL(string: String(spelled[..<range.lowerBound])) ?? url
    }

    /// A master playlist with only the variant at `variant`, the renditions of the groups it names, and the master's
    /// own tags, every address absolute. Nil when the master doesn't list the variant, or the variant names no audio
    /// group: its sound is then in its own segments.
    static func trimmed(_ text: String, origin: URL, to variant: URL) -> String? {
        guard text.contains("#EXT-X-STREAM-INF") else { return nil }
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        func absolute(_ value: String) -> URL? { URL(string: value, relativeTo: origin)?.absoluteURL }
        // Each variant: its tag and its address.
        var variants: [(info: String, url: URL)] = []
        for (index, line) in lines.enumerated() where line.hasPrefix("#EXT-X-STREAM-INF:") {
            guard let uri = lines[(index + 1)...].first(where: { !$0.isEmpty && !$0.hasPrefix("#") }), let url = absolute(uri) else { continue }
            variants.append((line, url))
        }
        // The same address; else the one variant on the same path, as an address can be spelled with its query
        // escaped differently.
        let samePath = variants.filter { $0.url.host() == variant.host() && $0.url.path() == variant.path() }
        guard let picked = variants.first(where: { $0.url.absoluteString == variant.absoluteString }) ?? (samePath.count == 1 ? samePath.first : nil),
              let audio = attribute("AUDIO", of: picked.info) else { return nil }
        var groups: [String: String] = ["AUDIO": audio]
        for type in ["SUBTITLES", "CLOSED-CAPTIONS", "VIDEO"] { groups[type] = attribute(type, of: picked.info) }
        var out: [String] = []
        for line in lines where line.hasPrefix("#") {
            if line.hasPrefix("#EXT-X-STREAM-INF:") || line.hasPrefix("#EXT-X-I-FRAME-STREAM-INF:") { continue }
            if line.hasPrefix("#EXT-X-MEDIA:") {
                guard let type = attribute("TYPE", of: line, quoted: false), let group = groups[type], attribute("GROUP-ID", of: line) == group else { continue }
                if let match = line.firstMatch(of: /URI="([^"]+)"/), let url = absolute(String(match.1)) {
                    out.append(line.replacingCharacters(in: match.1.startIndex..<match.1.endIndex, with: url.absoluteString))
                } else {
                    out.append(line)
                }
                continue
            }
            out.append(line)
        }
        guard out.contains(where: { $0.hasPrefix("#EXT-X-MEDIA:") && $0.contains("TYPE=AUDIO") }) else { return nil }
        out.append(picked.info)
        out.append(picked.url.absoluteString)
        return out.joined(separator: "\n") + "\n"
    }

    /// An attribute's value in a tag's attribute list.
    static func attribute(_ name: String, of line: String, quoted: Bool = true) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        let pattern = quoted ? "(?:[:,])\(escaped)=\"([^\"]*)\"" : "(?:[:,])\(escaped)=([^,]*)"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let range = Range(match.range(at: 1), in: line) else { return nil }
        return String(line[range])
    }

    private static func looksLikeHLS(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.absoluteString.lowercased().contains("m3u8")
    }

    private static func read(_ url: URL, headers: [String: String]) async -> String? {
        var request = URLRequest(url: url, timeoutInterval: 4)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              ((response as? HTTPURLResponse)?.statusCode).map({ (200..<300).contains($0) }) ?? false,
              data.count < 2_000_000 else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        return text.hasPrefix("#EXTM3U") || text.hasPrefix("\u{FEFF}#EXTM3U") ? text : nil
    }
}
