import Foundation
import Testing
@testable import TVCore

/// Live TV guides kept across launches (`GuideStore`, in a file of their own).
private final class GuideFolder {
    let url = FileManager.default.temporaryDirectory.appending(path: "guidestore-\(UUID().uuidString)", directoryHint: .isDirectory)
    init() { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }
    var database: URL { url.appending(path: "Guides.sqlite") }
    func open() -> Database? { GuideStore.open(url: database) }
}

/// Serves the XMLTV guide or DIYP day registered for a host, and counts requests by host.
private final class StoreGuideProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var counts: [String: Int] = [:]
    nonisolated(unsafe) private static var bodies: [String: Data] = [:]
    static func count(_ host: String) -> Int { lock.withLock { counts[host, default: 0] } }
    static func serve(_ body: Data, on host: String) { lock.withLock { bodies[host] = body } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!, host = url.host ?? ""
        let body = Self.lock.withLock { () -> Data? in
            Self.counts[host, default: 0] += 1
            return Self.bodies[host]
        }
        let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private let mockHTTP: HTTPClient = {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StoreGuideProtocol.self]
    return HTTPClient(session: URLSession(configuration: config))
}()

private func uniqueHost() -> String { "g\(UUID().uuidString.prefix(8).lowercased()).guide.test" }

private let stampFormat: DateFormatter = {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX"); format.timeZone = TimeZone(identifier: "UTC"); format.dateFormat = "yyyyMMddHHmmss"
    return format
}()

/// An XMLTV guide of `channels` channels (`ch0`…), a programme every half hour from `from` hours to `to` hours
/// around now.
private func xmltv(channels: Int, from: Int = -2, to: Int = 30, description: Bool = false) -> Data {
    let base = (Date().timeIntervalSince1970 / 1800).rounded(.down) * 1800
    let stamps = (from * 2...to * 2).map { stampFormat.string(from: Date(timeIntervalSince1970: base + Double($0) * 1800)) + " +0000" }
    var text = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<tv>\n"
    text.reserveCapacity(channels * stamps.count * (description ? 220 : 130))
    for channel in 0..<channels { text += "<channel id=\"ch\(channel)\"><display-name>频道 \(channel)</display-name></channel>\n" }
    for channel in 0..<channels {
        for index in 0..<stamps.count - 1 {
            text += "<programme start=\"\(stamps[index])\" stop=\"\(stamps[index + 1])\" channel=\"ch\(channel)\"><title lang=\"zh\">节目 \(channel)-\(index) News at Noon</title>"
            if description { text += "<desc lang=\"zh\">A description of programme \(index) on channel \(channel), as guides give them.</desc>" }
            text += "</programme>\n"
        }
    }
    text += "</tv>\n"
    return Data(text.utf8)
}

private func channels(_ numbers: some Sequence<Int>) -> [Channel] {
    numbers.map { number in
        var channel = Channel(name: "频道 \(number)", url: URL(string: "https://live.example/\(number)")!)
        channel.guideID = "ch\(number)"
        return channel
    }
}

/// Waits for the writes queued so far.
private func flush(_ database: Database) { _ = try? database.read { _ in } }

@Test func guideIsReadFromDiskByAFreshActor() async throws {
    let folder = GuideFolder(), host = uniqueHost()
    let database = try #require(folder.open())
    StoreGuideProtocol.serve(xmltv(channels: 20), on: host)
    let url = try #require(URL(string: "https://\(host)/e.xml"))
    let wanted = channels(0..<10)
    let first = try await ProgramGuides(http: mockHTTP, store: GuideStore(database: database)).guide(url, for: wanted)
    #expect(StoreGuideProtocol.count(host) == 1)
    flush(database)
    // A relaunch: a new actor and store on the same file.
    let fresh = ProgramGuides(http: mockHTTP, store: GuideStore(database: database))
    let second = try await fresh.guide(url, for: channels(0..<5))
    #expect(StoreGuideProtocol.count(host) == 1)
    for channel in channels(0..<5) {
        let kept = try #require(second.schedule(for: channel))
        #expect(!kept.isEmpty)
        #expect(kept == first.schedule(for: channel))
    }
    // Only the channels asked for were read.
    #expect(second.schedule(for: channels([7])[0]) == nil)
    // The next ask is answered from memory, then a wider one from disk again.
    _ = try await fresh.guide(url, for: channels(0..<5))
    #expect(try await fresh.guide(url, for: wanted).schedule(for: wanted[9]) == first.schedule(for: wanted[9]))
    #expect(StoreGuideProtocol.count(host) == 1)
    // Channels the guide was never asked for: downloaded again.
    _ = try await fresh.guide(url, for: channels(0..<15))
    #expect(StoreGuideProtocol.count(host) == 2)
}

/// A guide kept longer ago than its lifetime is downloaded again by a fresh actor, and replaces the old one.
@Test func staleGuideIsDownloadedAgain() async throws {
    let folder = GuideFolder(), host = uniqueHost()
    let database = try #require(folder.open())
    StoreGuideProtocol.serve(xmltv(channels: 4), on: host)
    let url = try #require(URL(string: "https://\(host)/e.xml"))
    let wanted = channels(0..<4), keys = ProgramGuide.wanted(wanted)
    let old = try ProgramGuide.xmltv(xmltv(channels: 4), wanted: keys, from: Date().addingTimeInterval(-3600), to: Date().addingTimeInterval(30 * 3600))
    let store = GuideStore(database: database)
    store.keep(old, url: url, headers: [:], wanted: keys, at: Date().addingTimeInterval(-4 * 3600), lookback: 3600)
    flush(database)
    _ = try await ProgramGuides(http: mockHTTP, store: store).guide(url, for: wanted)
    #expect(StoreGuideProtocol.count(host) == 1)
    flush(database)
    #expect(try database.read { try $0.scalar("SELECT count(*) FROM guides") } == 1)
    _ = try await ProgramGuides(http: mockHTTP, store: GuideStore(database: database)).guide(url, for: wanted)
    #expect(StoreGuideProtocol.count(host) == 1)
}

/// Headers carry accounts' tokens and cookies, addresses their queries: neither is ever written.
@Test func headersAndAddressesNeverReachTheFile() async throws {
    let folder = GuideFolder(), host = uniqueHost()
    let database = try #require(folder.open())
    let token = "tok-\(UUID().uuidString)", cookie = "sid-\(UUID().uuidString)", query = "q-\(UUID().uuidString)"
    StoreGuideProtocol.serve(xmltv(channels: 3), on: host)
    let context = GuideRequestContext(origin: URL(string: "https://\(host)/list.m3u"), headers: ["Authorization": token, "Cookie": cookie])
    let url = try #require(URL(string: "https://\(host)/e.xml?key=\(query)"))
    let guides = ProgramGuides(http: mockHTTP, store: GuideStore(database: database))
    _ = try await guides.guide(url, for: channels(0..<3), context: context)
    let diypHost = uniqueHost()
    StoreGuideProtocol.serve(Data(#"{"epg_data":[{"start":"08:00","end":"09:00","title":"Morning"}]}"#.utf8), on: diypHost)
    let address = try #require(GuideAddress("https://\(diypHost)/epg?ch={name}&date={date}&key=\(query)"))
    let diypContext = GuideRequestContext(origin: URL(string: "https://\(diypHost)/list.m3u"), headers: ["Authorization": token, "Cookie": cookie])
    #expect(await guides.schedule(address, name: "News", context: diypContext)?.first?.title == "Morning")
    flush(database)
    #expect(try database.read { try $0.scalar("SELECT count(*) FROM guide_days") } == 1)
    #expect(try database.read { try $0.scalar("SELECT count(*) FROM guides") } == 1)
    var bytes = Data()
    for suffix in ["", "-wal", "-shm"] { bytes.append((try? Data(contentsOf: URL(fileURLWithPath: database.url.path + suffix))) ?? Data()) }
    #expect(bytes.count > 0)
    for secret in [token, cookie, query, host, diypHost] { #expect(bytes.range(of: Data(secret.utf8)) == nil, "\(secret)") }
    // The rows are there, under their hashes.
    #expect(bytes.range(of: Data("Morning".utf8)) != nil)
}

/// Without the database, or with one whose reads fail, guides are asked of the network as before.
@Test func unusableDatabaseFallsBackToTheNetwork() async throws {
    let host = uniqueHost(), diypHost = uniqueHost()
    StoreGuideProtocol.serve(xmltv(channels: 2), on: host)
    StoreGuideProtocol.serve(Data(#"{"epg_data":[{"start":"08:00","end":"09:00","title":"Morning"}]}"#.utf8), on: diypHost)
    let url = try #require(URL(string: "https://\(host)/e.xml"))
    let address = try #require(GuideAddress("https://\(diypHost)/epg?ch={name}&date={date}"))
    let folder = GuideFolder()
    // A file that can't be opened (its folder is a file), and one without the guide tables.
    try Data().write(to: folder.url.appending(path: "blocked"))
    let unopenable = GuideStore.open(url: folder.url.appending(path: "blocked/Guides.sqlite"))
    #expect(unopenable == nil)
    let empty = try Database(url: folder.url.appending(path: "empty.sqlite"), disposable: true, migrations: [])
    for (index, store) in [GuideStore(database: unopenable), GuideStore(database: empty)].enumerated() {
        for round in 1...2 {
            let guides = ProgramGuides(http: mockHTTP, store: store)
            #expect(try await guides.guide(url, for: channels(0..<2)).schedule(for: channels([1])[0])?.isEmpty == false)
            #expect(await guides.schedule(address, name: "News")?.first?.title == "Morning")
            #expect(StoreGuideProtocol.count(host) == index * 2 + round)
            #expect(StoreGuideProtocol.count(diypHost) == index * 2 + round)
        }
    }
}

// MARK: Measurements
