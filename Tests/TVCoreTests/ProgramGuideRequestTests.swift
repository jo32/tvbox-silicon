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
