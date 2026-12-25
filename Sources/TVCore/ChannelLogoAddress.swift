import Foundation

/// Logos for the channels whose playlist gives none (#6846, #4660, #7571), from an address the viewer types in, with
/// `{name}` where the channel's name goes, as a program guide's can have (`GuideAddress`). The app names no logo site of
/// its own, and nothing is asked for while the address is empty.
public enum ChannelLogoAddress {
    public static let key = "live.logoAddress"

    /// The typed text as an address that can be used; nil when it can't.
    public static func template(_ typed: String) -> String? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.contains("{name}"), let url = URL(string: text.replacingOccurrences(of: "{name}", with: "name")),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host()?.isEmpty == false else { return nil }
        return text
    }

    /// Where `name`'s logo may be, to try in order: the name as the playlist writes it, then as merging reads it
    /// (`LiveChannelName`), without notes and picture words, and CCTV channels with and without their dash.
    public static func addresses(for name: String, typed: String) -> [URL] {
        guard let template = template(typed) else { return [] }
        let key = LiveChannelName.key(name)
        var names = [name.trimmingCharacters(in: .whitespacesAndNewlines), key]
        if key.hasPrefix("CCTV"), key.dropFirst(4).first?.isNumber == true { names.append("CCTV-" + key.dropFirst(4)) }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/&+=?#;")
        var seen = Set<String>()
        return names.filter { !$0.isEmpty && seen.insert($0).inserted }.compactMap { name in
            name.addingPercentEncoding(withAllowedCharacters: allowed).flatMap { URL(string: template.replacingOccurrences(of: "{name}", with: $0)) }
        }
    }
}
