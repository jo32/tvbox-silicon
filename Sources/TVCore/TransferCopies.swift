import Foundation

/// The sending device's own copies of what the receiving one would otherwise download again: its subscriptions and book
/// source lists. Copy from iPhone or iPad waited minutes on slow addresses for what the phone beside it already had
/// (owner 12-23). A copy may hold headers or tokens its provider put in, so copies never go into a backup file: only
/// sealed, beside the sign-ins (`SignInTransfer`).
public struct TransferCopies: Codable, Sendable, Equatable {
    /// By address, compressed.
    var subscriptions: [String: Data] = [:]
    var bookLists: [String: Data] = [:]
    /// The most the copies take together, compressed. What doesn't fit is downloaded as before.
    static let budget = 12 << 20

    public init() {}
    public var isEmpty: Bool { subscriptions.isEmpty && bookLists.isEmpty }
    public var count: Int { subscriptions.count + bookLists.count }

    /// Copies of what `document` lists and this device has, the smallest first so a huge one doesn't crowd out the rest.
    /// Imported files travel in the backup itself. Slow (it reads and compresses files): call it off the main thread.
    public static func collect(for document: BackupDocument, subscriptions: [String: Subscription]) -> TransferCopies {
        collect(for: document, subscriptions: subscriptions, books: .shared, budget: budget)
    }

    static func collect(for document: BackupDocument, subscriptions: [String: Subscription], books: NovelSources, budget: Int) -> TransferCopies {
        var found: [(book: Bool, address: String, data: Data)] = []
        var seen = Set<String>()
        for entry in document.profiles.flatMap(\.subscriptions) where entry.enabled && !ImportedFiles.isImported(entry.address) {
            guard seen.insert(entry.address).inserted, let value = subscriptions[entry.address],
                  let data = (try? JSONEncoder().encode(value)).flatMap(packed) else { continue }
            found.append((false, entry.address, data))
        }
        for list in document.bookLists where list.text == nil {
            guard let data = (try? Data(contentsOf: books.file(list.address))).flatMap(packed) else { continue }
            found.append((true, list.address.absoluteString, data))
        }
        var copies = TransferCopies(), used = 0
        for item in found.sorted(by: { $0.data.count < $1.data.count }) {
            guard used + item.data.count <= budget else { break }
            used += item.data.count
            if item.book { copies.bookLists[item.address] = item.data } else { copies.subscriptions[item.address] = item.data }
        }
        return copies
    }

    public func subscription(_ address: String) -> Subscription? {
        subscriptions[address].flatMap(Self.unpacked).flatMap { try? JSONDecoder().decode(Subscription.self, from: $0) }
    }

    func bookList(_ address: URL) -> Data? { bookLists[address.absoluteString].flatMap(Self.unpacked) }

    private static func packed(_ data: Data) -> Data? { try? (data as NSData).compressed(using: .lzfse) as Data }
    private static func unpacked(_ data: Data) -> Data? { try? (data as NSData).decompressed(using: .lzfse) as Data }
}
