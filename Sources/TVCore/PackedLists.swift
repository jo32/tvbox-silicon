import Foundation

/// Long lists of keys in the settings, saved compressed on Apple TV. tvOS ends an app that saves anything once its
/// settings come to about 1 MB, and stays that way at every launch: with some ten thousand sources hidden, that list
/// alone took over 600 KB (reports c3a1b788eeb5, af4926507de4 and others). Its keys are subscription
/// addresses over and over, and compress to about a tenth. Every platform reads both forms.
enum PackedLists {
    /// The lists that grow with the viewer's sources.
    static let keys = ["hiddenSources.v1", "sourceOrder.v1", "tabOrder.v1", "hiddenTabs.v1"]
    /// Shorter lists stay as they are.
    static let limit = 16 * 1024
    private static let mark = Data("YXL1".utf8)
    #if os(tvOS)
    static let packs = true
    #else
    static let packs = false
    #endif

    static func value(_ list: [String], packs: Bool = packs) -> Any {
        guard packs, list.reduce(0, { $0 + $1.utf8.count }) > limit, let json = try? JSONEncoder().encode(list),
              let small = try? (json as NSData).compressed(using: .zlib) else { return list }
        return mark + (small as Data)
    }

    static func list(_ value: Any?) -> [String]? {
        if let list = value as? [String] { return list }
        guard let data = value as? Data, data.starts(with: mark),
              let json = try? (Data(data.dropFirst(mark.count)) as NSData).decompressed(using: .zlib) else { return nil }
        return try? JSONDecoder().decode([String].self, from: json as Data)
    }

    /// At launch, before anything else is saved: the lists an earlier version saved in full. Where the settings are
    /// already too big, tvOS keeps the smaller list but still ends the app this once; the next launch goes on.
    static func pack(in defaults: UserDefaults, packs: Bool = packs) {
        guard packs else { return }
        let long = keys.compactMap { key in (defaults.object(forKey: key) as? [String]).map { (key, $0, $0.reduce(0) { $0 + $1.utf8.count }) } }
            .filter { $0.2 > limit }.sorted { $0.2 > $1.2 }
        for (key, list, _) in long { defaults.set(value(list, packs: packs), forKey: key) }
    }
}

public extension UserDefaults {
    /// Compresses the long lists of keys an Apple TV saved in full (`PackedLists`).
    static func packLongListsAtLaunch() { PackedLists.pack(in: .standard) }

    /// Saves `value` as JSON under `key`; false, and nothing written, when it can't be encoded.
    /// `set(try? JSONEncoder().encode(value), forKey:)` writes nil on a failure, which removes the
    /// key: one bad encode (a NaN, a value that grew a throwing `encode`) silently lost the saved
    /// subscriptions, favorites or attempts instead of keeping the last good copy.
    @discardableResult
    func setEncoded<Value: Encodable>(_ value: Value, forKey key: String, encoder: JSONEncoder = JSONEncoder()) -> Bool {
        guard let data = try? encoder.encode(value) else { return false }
        set(data, forKey: key)
        return true
    }
}

extension UserDefaults {
    func packedList(forKey key: String) -> [String]? { PackedLists.list(object(forKey: key)) }
    func set(packedList list: [String], forKey key: String) { set(PackedLists.value(list), forKey: key) }
}
