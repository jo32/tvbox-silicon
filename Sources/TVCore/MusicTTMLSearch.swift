import Foundation

/// A community lyric chosen explicitly by the listener, independent of automatic online lyrics.
public struct MusicTTMLSearchResult: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let artists: [String]
    public let album: String?
    public let sourceName: String
    fileprivate let filename: String?

    public init(id: String, title: String, artists: [String], album: String? = nil,
                sourceName: String = "AMLL TTML DB") {
        self.id = id; self.title = title; self.artists = artists; self.album = album
        self.sourceName = sourceName; self.filename = nil
    }

    fileprivate init(id: String, title: String, artists: [String], album: String?, filename: String?) {
        self.id = id; self.title = title; self.artists = artists; self.album = album
        self.sourceName = "AMLL TTML DB"; self.filename = filename
    }
}

/// Searches the real AMLL API by song title. Merely creating this service makes no requests.
public struct MusicTTMLSearchService: Sendable {
    private static let api = "https://api.amll.dev/v1/lyrics"
    private static let repository = "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/refs/heads/main/raw-lyrics/"
    private static let jsonLimit = 2 * 1_024 * 1_024
    private static let ttmlLimit = 1_024 * 1_024
    private let transport: any MusicTransport

    public init(transport: any MusicTransport = URLSessionMusicTransport()) { self.transport = transport }

    /// The API's musicName filter accepts a title, rather than a combined title-and-artist query.
    public func search(query: String) async throws -> [MusicTTMLSearchResult] {
        try Task.checkCancellation()
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        guard query.utf8.count <= 512 else { throw MusicProviderError.invalidResponse("TTML search query is too long") }
        let url = MusicHTTP.url(Self.api + "/search", [("musicName", query), ("page", "1"), ("pageSize", "50")])
        let answer: MusicHTTPResponse
        do { answer = try await response(for: url, limit: Self.jsonLimit, timeout: 8) }
        catch MusicProviderError.noMatch { return [] }
        guard let envelope = try? JSONDecoder().decode(SearchEnvelope.self, from: answer.body) else {
            throw MusicProviderError.invalidResponse("Invalid TTML search response")
        }
        if envelope.status == 404 { return [] }
        guard envelope.status == nil || envelope.status == 200, let items = envelope.data?.items else {
            throw MusicProviderError.invalidResponse("Invalid TTML search status")
        }
        var seen = Set<String>()
        let results = items.prefix(50).compactMap { record -> MusicTTMLSearchResult? in
            guard !record.id.value.isEmpty, record.id.value.utf8.count <= 512,
                  let title = record.musicNames.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                  seen.insert(record.id.value).inserted else { return nil }
            return MusicTTMLSearchResult(id: record.id.value, title: title,
                                         artists: record.artistNames.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
                                         album: record.albumNames.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
                                         filename: record.filename)
        }
        try Task.checkCancellation()
        return results
    }

    /// Returns the original validated TTML for the existing imported-lyrics persistence path.
    public func download(_ result: MusicTTMLSearchResult) async throws -> String {
        try Task.checkCancellation()
        guard !result.id.isEmpty, result.id.utf8.count <= 512 else {
            throw MusicProviderError.invalidResponse("Invalid TTML record ID")
        }
        return try await MusicHTTP.withTimeout(8) { try await self.downloadDocument(result) }
    }

    private func downloadDocument(_ result: MusicTTMLSearchResult) async throws -> String {
        let repositoryURL = result.filename.flatMap(Self.repositoryURL)
        do {
            // A filename from the search record identifies the exact same document in the repository.
            let answer = try await response(for: MusicHTTP.url(Self.api + "/get", [("id", result.id)]),
                                            limit: Self.jsonLimit, timeout: repositoryURL == nil ? 8 : 2)
            guard let envelope = try? JSONDecoder().decode(LyricsEnvelope.self, from: answer.body) else {
                throw MusicProviderError.invalidResponse("Invalid TTML download response")
            }
            if envelope.status == 404 { throw MusicProviderError.noMatch }
            guard envelope.status == nil || envelope.status == 200, let text = envelope.data?.lyrics else {
                throw MusicProviderError.invalidResponse("Invalid TTML download status")
            }
            return try Self.validate(text)
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            guard let repositoryURL else { throw error }
            let answer = try await response(for: repositoryURL, limit: Self.ttmlLimit, timeout: 4)
            guard let text = String(data: answer.body, encoding: .utf8) else {
                throw MusicProviderError.invalidResponse("TTML document is not UTF-8")
            }
            return try Self.validate(text)
        }
    }

    private func response(for url: URL, limit: Int, timeout: TimeInterval) async throws -> MusicHTTPResponse {
        try Task.checkCancellation()
        let answer: MusicHTTPResponse
        do {
            answer = try await MusicHTTP.withTimeout(timeout) {
                try await transport.send(MusicHTTP.request(url, timeout: timeout), limit: limit + 1)
            }
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            throw MusicProviderError(error)
        }
        try Task.checkCancellation()
        switch answer.status {
        case 200..<300: break
        case 404: throw MusicProviderError.noMatch
        case 429: throw MusicProviderError.rateLimited(until: answer.retryAfter())
        case 401, 403: throw MusicProviderError.authRequired
        default: throw MusicProviderError.invalidResponse("TTML HTTP \(answer.status)")
        }
        guard !answer.truncated, answer.body.count <= limit else {
            throw MusicProviderError.invalidResponse("TTML response exceeds byte limit")
        }
        return answer
    }

    private static func validate(_ text: String) throws -> String {
        guard text.utf8.count <= ttmlLimit, let lyrics = MusicLyrics.parseTTML(text, platform: .ext),
              lyrics.synced, lyrics.lines.contains(where: { !($0.words?.isEmpty ?? true) }) else {
            throw MusicProviderError.invalidResponse("TTML document has no usable word timeline")
        }
        try Task.checkCancellation()
        return text
    }

    private static func repositoryURL(_ filename: String) -> URL? {
        // The server supplies a filename, never an arbitrary download URL or path.
        guard filename.utf8.count <= 256, filename.hasSuffix(".ttml"), filename.count > 5,
              !filename.contains(".."), filename.utf8.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                      || $0 == 45 || $0 == 95 || $0 == 46
              }) else { return nil }
        return URL(string: repository + filename)
    }

    private struct SearchEnvelope: Decodable {
        var status: Int?
        var data: SearchData?
    }
    private struct SearchData: Decodable { var items: [SearchRecord] }
    private struct SearchRecord: Decodable {
        var id: Identifier
        var filename: String?
        var musicNames: [String]
        var artistNames: [String]
        var albumNames: [String]
        private enum CodingKeys: String, CodingKey { case id, filename, musicNames, artistNames, albumNames }
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(Identifier.self, forKey: .id)
            filename = try container.decodeIfPresent(String.self, forKey: .filename)
            musicNames = try container.decodeIfPresent([String].self, forKey: .musicNames) ?? []
            artistNames = try container.decodeIfPresent([String].self, forKey: .artistNames) ?? []
            albumNames = try container.decodeIfPresent([String].self, forKey: .albumNames) ?? []
        }
    }
    private struct LyricsEnvelope: Decodable {
        var status: Int?
        var data: LyricsData?
    }
    private struct LyricsData: Decodable { var lyrics: String? }
    private struct Identifier: Decodable {
        var value: String
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let string = try? container.decode(String.self) { value = string }
            else { value = String(try container.decode(Int64.self)) }
        }
    }
}
