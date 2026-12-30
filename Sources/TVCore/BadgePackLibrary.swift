import Foundation

/// The badge packs the viewer keeps (#6240), each with a name of their choosing. The one in use is still
/// `BadgePack.addressKey`, so the player and import links work as before.
public struct BadgePackLibrary: Equatable, Sendable {
    public static let key = "player.tags.badgePackLibrary"

    public struct Pack: Codable, Hashable, Sendable, Identifiable {
        public var address: String
        /// Empty shows a name taken from the address.
        public var name: String
        public var id: String { address }

        public var title: String {
            let given = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return given.isEmpty ? Self.fallback(address) : given
        }

        public static func fallback(_ address: String) -> String {
            if address == BadgePack.defaultAddress { return L10n.text("Default") }
            guard let url = URL(string: address) else { return address }
            let file = url.deletingPathExtension().lastPathComponent
            let host = url.host() ?? address
            return file.isEmpty || file == "/" ? host : "\(file) · \(host)"
        }
    }

    public private(set) var packs: [Pack]

    public init(_ text: String) {
        var seen = Set<String>()
        packs = ((try? JSONDecoder().decode([Pack].self, from: Data(text.utf8))) ?? []).filter { seen.insert($0.address).inserted }
    }

    public var text: String {
        guard !packs.isEmpty, let data = try? JSONEncoder().encode(packs) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    public static func url(_ address: String) -> URL? {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: address), url.scheme?.hasPrefix("http") == true, url.host() != nil else { return nil }
        return url
    }

    public func pack(_ address: String) -> Pack? {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        return packs.first { $0.address == address }
    }

    public mutating func add(_ address: String) {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.url(address) != nil, pack(address) == nil else { return }
        packs.append(Pack(address: address, name: ""))
    }

    public mutating func rename(_ address: String, to name: String) {
        guard let index = packs.firstIndex(where: { $0.address == pack(address)?.address }) else { return }
        packs[index].name = name
    }

    /// Removes a pack and returns the address to use after it: the next in the list, else the default pack.
    @discardableResult public mutating func remove(_ address: String) -> String {
        packs.removeAll { $0.address == address }
        return packs.first?.address ?? BadgePack.defaultAddress
    }
}
