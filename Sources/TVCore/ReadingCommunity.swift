import CryptoKit
import Foundation

// MARK: What people read
// The novels and comics a signed-in reader opens, for their profile (yingxia-accounts src/reading.ts), as songs are
// (MusicCommunity.swift). A book goes out as its title, author, cover and the chapter reached: never its source. Imported
// files and books on the reader's own servers and drives are never sent, nor anything in Incognito, while signed out, or
// once sharing is off.

public enum ReadingCommunity {
    public struct Book: Hashable, Sendable {
        public let isNovel: Bool
        public let title: String
        public let author: String?
        /// https, without a query (a source's signed address could carry the reader's sign-in); nil otherwise.
        public let cover: URL?
        /// From a public source: false for imported files and the reader's own servers and drives.
        public let isPublic: Bool

        public init(_ book: NovelBook) {
            isNovel = true; title = book.name
            let writer = book.author.trimmingCharacters(in: .whitespacesAndNewlines)
            author = writer.isEmpty ? nil : writer
            cover = ReadingCommunity.shareable(book.coverRequest?.url)
            // A book source's key is its site's address.
            isPublic = !NovelLibrary.isLocal(book) && ReadingCommunity.isPublic(host: URL(string: book.sourceKey)?.host ?? "source")
        }

        public init(_ comic: MangaComic) {
            isNovel = false; title = comic.title; author = nil
            let address = URL(string: comic.cover)
            cover = ReadingCommunity.shareable(address)
            isPublic = !ComicFiles.handles(comic.sourceKey) && !comic.sourceKey.hasPrefix("komga-") && !comic.carriesPythonProxy
                && address?.isFileURL != true && ReadingCommunity.isPublic(host: address?.host ?? "source")
        }

        /// A public book by name alone.
        public init(title: String, author: String?, isNovel: Bool) {
            self.isNovel = isNovel; self.title = title; self.author = author; cover = nil; isPublic = true
        }

        /// One book from two sources has one key: a hash of its normalized title, and a novel's author.
        public var key: String {
            let text = isNovel ? "novel|" + NovelBook.normalized(title) + "|" + NovelBook.normalizedAuthor(author ?? "") : "comic|" + TitleMatch.normalize(title)
            return (isNovel ? "n:" : "c:") + SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        }
    }

    /// An address that may leave the device one day: https, and no query that could carry a sign-in.
    static func shareable(_ url: URL?) -> URL? {
        guard let url, url.scheme == "https", url.query == nil, url.user == nil, isPublic(host: url.host) else { return nil }
        return url
    }

    /// Whether a host is on the internet, not in the reader's home: an address on the local network, or a name only it knows.
    static func isPublic(host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        if host == "source" { return true }
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".lan") || host.hasSuffix(".home.arpa") || host.hasSuffix(".ts.net")
            || host.contains(":") || !host.contains(".") { return false }
        let parts = host.split(separator: ".").map { Int($0) }
        guard parts.count == 4, let a = parts[0], let b = parts[1], parts[2] != nil, parts[3] != nil else { return true }
        return !(a == 10 || a == 127 || a == 0 || (a == 192 && b == 168) || (a == 172 && (16...31).contains(b)) || (a == 169 && b == 254) || (a == 100 && (64...127).contains(b)))
    }

    /// One book read, as sent in a batch.
    public struct Read: Codable, Hashable, Sendable {
        public struct Info: Codable, Hashable, Sendable {
            public var title: String
            public var author: String?
            public var cover: URL?
        }
        public var book: String
        /// Unix seconds.
        public var at: Int
        /// The chapter reached, from 1, and how many there are.
        public var chapter: Int?
        public var chapters: Int?
        public var info: Info

        public init(_ book: Book, chapter: Int? = nil, chapters: Int? = nil, at date: Date = Date()) {
            self.book = book.key; at = Int(date.timeIntervalSince1970); self.chapter = chapter; self.chapters = chapters
            info = Info(title: book.title, author: book.author, cover: book.cover)
        }
    }

    /// The most a batch carries (the server's limit).
    public static let readsPerRequest = 50
    private struct Body: Encodable { let items: [Read] }
    private struct OK: Decodable { let ok: Bool }

    /// Sends a batch; false when the server keeps nothing because sharing is off.
    public static func report(_ reads: [Read], token: String, session: URLSession = .shared) async throws -> Bool {
        var request = URLRequest(url: AccountService.base.appending(path: "v1/me/read"), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Body(items: Array(reads.prefix(readsPerRequest))))
        let (data, response) = try await BoundedHTTPData.load(ServerPass.signed(request), session: session, maximumBytes: 8_000_000)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return (try? JSONDecoder().decode(OK.self, from: data))?.ok ?? true
        case 401: throw AccountService.Failure.signedOut
        default: throw AccountService.Failure.failed
        }
    }
}
