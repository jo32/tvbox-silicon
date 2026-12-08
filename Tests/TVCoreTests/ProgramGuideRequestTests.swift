import Foundation
import Testing
@testable import TVCore

/// Answers guide requests with the Authorization each carried ("-" for none), and counts them by host.
private final class GuideProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var counts: [String: Int] = [:]
    static func count(_ host: String) -> Int { lock.withLock { counts[host, default: 0] } }
    /// Requests answered, by host: one given up before its (slow) answer isn't among them.
    nonisolated(unsafe) private static var answers: [String: Int] = [:]
    static func answered(_ host: String) -> Int { lock.withLock { answers[host, default: 0] } }
    private let stopped = NSLock()
    nonisolated(unsafe) private var isStopped = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        Self.lock.withLock { Self.counts[url.host ?? "", default: 0] += 1 }
        if url.path.contains("concurrent") { Thread.sleep(forTimeInterval: 0.1) }
        let auth = request.value(forHTTPHeaderField: "Authorization") ?? "-"
        let body: String
        if url.path.hasSuffix(".xml") {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX"); format.timeZone = TimeZone(identifier: "UTC"); format.dateFormat = "yyyyMMddHHmmss"
            let start = format.string(from: Date().addingTimeInterval(-600)), stop = format.string(from: Date().addingTimeInterval(1800))
            let ids = url.path.contains("concurrent") ? ["news", "music", "sport"] : ["news"]
            body = "<tv>" + ids.map { #"<channel id="\#($0)"><display-name>\#($0)</display-name></channel>"# }.joined()
                + ids.map { #"<programme channel="\#($0)" start="\#(start) +0000" stop="\#(stop) +0000"><title>\#(auth)</title></programme>"# }.joined()
                + "</tv>"
        } else {
            body = #"{"epg_data":[{"start":"08:00","end":"09:00","title":"\#(auth)"}]}"#
        }
        let response = HTTPURLResponse(url: url, statusCode: url.path.contains("fail") ? 503 : 200, httpVersion: nil, headerFields: nil)!
        let answer = { [self] in
            guard !stopped.withLock({ isStopped }) else { return }
            Self.lock.withLock { Self.answers[url.host ?? "", default: 0] += 1 }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        // A slow server: the answer comes after a while, unless the request was given up.
        if url.path.contains("slow") { DispatchQueue.global().asyncAfter(deadline: .now() + 0.4, execute: answer) } else { answer() }
    }
    override func stopLoading() { stopped.withLock { isStopped = true } }
}

@Test func concurrentPerChannelGuideRequestsShareOneDownload() async throws {
    let guides = guides(), day = Date()
    let address = try #require(GuideAddress("https://concurrent-diyp.guide.test/concurrent?ch={name}&date={date}"))
    async let live = guides.schedule(address, name: "News", on: day)
    async let replay = guides.schedule(address, name: "News", on: day)
    let (liveSchedule, replaySchedule) = await (live, replay)
    #expect(liveSchedule?.first?.title == "-")
    #expect(replaySchedule == liveSchedule)
    #expect(GuideProtocol.count("concurrent-diyp.guide.test") == 1)
}

/// A row that scrolls away gives up its request, as before requests were shared; one that another asker still waits
/// for goes on, for that asker.
@Test func aPerChannelRequestEndsWhenItsLastAskerLeaves() async throws {
    let guides = guides(), day = Date()
    let address = try #require(GuideAddress("https://slow-diyp.guide.test/slow?ch={name}&date={date}"))
    let alone = Task { await guides.schedule(address, name: "News", on: day) }
    try await Task.sleep(for: .milliseconds(100))
    alone.cancel()
    #expect(await alone.value == nil)
    try await Task.sleep(for: .milliseconds(500))
    #expect(GuideProtocol.count("slow-diyp.guide.test") == 1)
    #expect(GuideProtocol.answered("slow-diyp.guide.test") == 0)

    let leaving = Task { await guides.schedule(address, name: "Music", on: day) }
    let staying = Task { await guides.schedule(address, name: "Music", on: day) }
    try await Task.sleep(for: .milliseconds(100))
    leaving.cancel()
    #expect(await staying.value?.first?.title == "-")
    #expect(await leaving.value == nil)
    #expect(GuideProtocol.count("slow-diyp.guide.test") == 2)
    #expect(GuideProtocol.answered("slow-diyp.guide.test") == 1)
    // The answer was kept: asking again sends nothing.
    #expect(await guides.schedule(address, name: "Music", on: day)?.first?.title == "-")
    #expect(GuideProtocol.count("slow-diyp.guide.test") == 2)
}

@Test func concurrentXMLTVLookupsKeepAllRequestedChannels() async throws {
    let guides = guides()
    let url = try #require(URL(string: "https://concurrent-xml.guide.test/concurrent.xml"))
    let channels = ["News", "Music", "Sport"].map { Channel(name: $0, url: url) }
    async let news = guides.guide(url, for: [channels[0]])
    async let music = guides.guide(url, for: [channels[1]])
    async let sport = guides.guide(url, for: [channels[2]])
    let (newsGuide, musicGuide, sportGuide) = try await (news, music, sport)
    #expect(newsGuide.schedule(for: channels[0])?.count == 1)
    #expect(musicGuide.schedule(for: channels[1])?.count == 1)
    #expect(sportGuide.schedule(for: channels[2])?.count == 1)
    let count = GuideProtocol.count("concurrent-xml.guide.test")
    let combined = try await guides.guide(url, for: channels)
    #expect(channels.allSatisfy { combined.schedule(for: $0)?.count == 1 })
    #expect(GuideProtocol.count("concurrent-xml.guide.test") == count)
}

private func guides() -> ProgramGuides {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [GuideProtocol.self]
    return ProgramGuides(http: HTTPClient(session: URLSession(configuration: config)))
}

@Test func guideHeadersStayOnTheSourceOrigin() {
    let headers = ["Authorization": "token", "Cookie": "a=1", "User-Agent": "Player"]
    let context = GuideRequestContext(origin: URL(string: "https://live.example/list.m3u"), headers: headers)
    #expect(context.headers(for: URL(string: "https://live.example/epg?ch=1")!) == ["authorization": "token", "cookie": "a=1", "user-agent": "Player"])
    for other in ["https://epg.example/e.xml", "http://live.example/e.xml", "https://live.example:8443/e.xml"] {
        #expect(context.headers(for: URL(string: other)!) == ["user-agent": "Player"], "\(other)")
    }
    #expect(GuideRequestContext(headers: headers).headers(for: URL(string: "https://live.example/e.xml")!) == ["user-agent": "Player"])
}

/// A per-channel guide on the source's own server is asked, and kept, per account.
@Test func perChannelGuidesAreKeptPerAccount() async throws {
    let guides = guides(), day = Date()
    let address = try #require(GuideAddress("https://diyp.guide.test/epg?ch={name}&date={date}"))
    let origin = URL(string: "https://diyp.guide.test/list.m3u")
    let a = GuideRequestContext(sourceID: "a", origin: origin, headers: ["Authorization": "account-a"])
    let b = GuideRequestContext(sourceID: "b", origin: origin, headers: ["Authorization": "account-b"])
    #expect(await guides.schedule(address, name: "News", context: a, on: day)?.first?.title == "account-a")
    #expect(await guides.schedule(address, name: "News", context: b, on: day)?.first?.title == "account-b")
    #expect(await guides.schedule(address, name: "News", context: a, on: day)?.first?.title == "account-a")
    #expect(GuideProtocol.count("diyp.guide.test") == 2)
}

/// Playlists that ask a guide elsewhere the same way share one download; on the guide's own origin each account's
/// credentials ask for, and keep, its own.
@Test func xmltvGuidesAreSharedUnlessCredentialsDiffer() async throws {
    let guides = guides()
    let url = try #require(URL(string: "https://xml.guide.test/guide.xml"))
    var channel = Channel(name: "News", url: URL(string: "https://live.example/1")!); channel.guideID = "news"
    let one = GuideRequestContext(sourceID: "one", origin: URL(string: "https://one.example/list.m3u"), headers: ["Authorization": "one"])
    let two = GuideRequestContext(sourceID: "two", origin: URL(string: "https://two.example/list.m3u"), headers: ["Authorization": "two"])
    #expect(try await guides.guide(url, for: [channel], context: one).schedule(for: channel)?.first?.title == "-")
    #expect(try await guides.guide(url, for: [channel], context: two).schedule(for: channel)?.first?.title == "-")
    #expect(GuideProtocol.count("xml.guide.test") == 1)
    let origin = URL(string: "https://xml.guide.test/list.m3u")
    let a = GuideRequestContext(sourceID: "a", origin: origin, headers: ["Authorization": "account-a"])
    let b = GuideRequestContext(sourceID: "b", origin: origin, headers: ["Authorization": "account-b"])
    #expect(try await guides.guide(url, for: [channel], context: a).schedule(for: channel)?.first?.title == "account-a")
    #expect(try await guides.guide(url, for: [channel], context: b).schedule(for: channel)?.first?.title == "account-b")
    #expect(try await guides.guide(url, for: [channel], context: a).schedule(for: channel)?.first?.title == "account-a")
    #expect(GuideProtocol.count("xml.guide.test") == 3)
}

@Test func aFailedPerChannelGuideIsNotAskedAgainAtOnce() async throws {
    let guides = guides()
    let address = try #require(GuideAddress("https://fail.guide.test/fail?ch={name}"))
    #expect(await guides.schedule(address, name: "News") == [])
    #expect(await guides.schedule(address, name: "News") == [])
    #expect(GuideProtocol.count("fail.guide.test") == 1)
}

@Test func guideRequestsRespectSourceCalendarAndDST() throws {
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    let date = Date(timeIntervalSince1970: 1772974800) // 2026-03-08, spring forward
    let address = GuideAddress.perChannel("https://example.com/{name}/{date}")
    #expect(address.address(for: "News", on: date, timeZone: zone)?.path == "/News/2026-03-08")
    let data = Data(#"{"epg_data":[{"start":"08:00","end":"09:00","title":"Morning"}]}"#.utf8)
    let schedule = ProgramGuide.diyp(data, on: date, timeZone: zone)
    #expect(schedule.first?.start == Date(timeIntervalSince1970: 1772971200)) // 12:00 UTC
}

/// A guide address typed in for a playlist stands on its own, and a bare host gets http:// (#3810).
@Test func typedGuideAddressesStandOnTheirOwn() {
    #expect(GuideAddress(typed: " epg.example.com/e.xml.gz ") == .xmltv(URL(string: "http://epg.example.com/e.xml.gz")!))
    #expect(GuideAddress(typed: "https://epg.example.com/e.xml") == .xmltv(URL(string: "https://epg.example.com/e.xml")!))
    #expect(GuideAddress(typed: "192.168.6.66:1905/epg.xml") == .xmltv(URL(string: "http://192.168.6.66:1905/epg.xml")!))
    #expect(GuideAddress(typed: "epg.example.com/?ch={name}&date={date}") == .perChannel("http://epg.example.com/?ch={name}&date={date}"))
    // Not a path on the playlist's server, as the playlist's own relative `x-tvg-url` is.
    #expect(GuideAddress(typed: "guides/e.xml") == nil)
    #expect(GuideAddress(typed: "") == nil)
    #expect(GuideAddress(typed: "ftp://epg.example.com/e.xml") == nil)
}
