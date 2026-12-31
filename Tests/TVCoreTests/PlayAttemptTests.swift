import Foundation
import Testing
@testable import TVCore

private func makeReports(_ name: String) -> (ErrorReports, UserDefaults, URL, () -> Void) {
    let suite = "play-attempt-\(name)-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    let reports = ErrorReports(defaults: defaults, directory: directory, interval: 0)
    return (reports, defaults, directory, {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    })
}

private func counters(_ reports: ErrorReports, _ directory: URL) throws -> [String: Int] {
    reports.save()
    let file = directory.appendingPathComponent("error-reports.json")
    guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
    let saved = try JSONDecoder().decode([String: ErrorReports.Group].self, from: Data(contentsOf: directory.appendingPathComponent("error-reports.json")))
    return Dictionary(uniqueKeysWithValues: saved.values.filter { $0.category == "player.stats" }.map { ($0.message, $0.count) })
}

@Test func playAttemptsCountOneOutcomeEachWithTheRungThatSavedThem() async throws {
    let (reports, _, directory, clean) = makeReports("outcomes")
    defer { clean() }
    await reports.start()

    var rescued = PlayAttempt(live: true, address: URL(string: "https://cdn.example.com/ch/1.m3u8?token=abc")!, reports: reports)
    rescued.retrying("repackage")
    rescued.retrying("line")
    rescued.resolve(.started, playing: URL(string: "http://127.0.0.1:52114/remux/1.m3u8")!)
    rescued.resolve(.failed, playing: nil)       // A later failure doesn't change a play already counted.
    rescued.retrying("drop")
    #expect(rescued.outcome == .started && rescued.rung == "line")

    var plain = PlayAttempt(live: false, address: URL(string: "https://cdn.example.com/Some%20Title.MP4")!, reports: reports)
    plain.resolve(.started, playing: URL(string: "https://cdn.example.com/Some%20Title.MP4")!)
    var again = PlayAttempt(live: false, address: URL(string: "https://other.example.org/x.mp4")!, reports: reports)
    again.resolve(.started, playing: URL(string: "https://other.example.org/x.mp4")!)
    var failed = PlayAttempt(live: false, address: URL(string: "https://cdn.example.com/watch.php?id=9")!, reports: reports)
    failed.resolve(.failed, playing: nil)
    var left = PlayAttempt(live: false, address: URL(string: "drive-stream://file/abc")!, reports: reports)
    left.resolve(.abandoned, playing: URL(string: "drive-stream://file/abc")!)

    #expect(try counters(reports, directory) == [
        "attempt live=1 via=local-proxy format=m3u8": 1,
        "started live=1 via=local-proxy format=m3u8": 1,
        "recovered rung=line live=1 via=local-proxy format=m3u8": 1,
        "attempt live=0 via=direct format=mp4": 2,
        "started live=0 via=direct format=mp4": 2,
        "attempt live=0 via=none format=other": 1,
        "failed live=0 via=none format=other": 1,
        "attempt live=0 via=drive-stream format=none": 1,
        "abandoned live=0 via=drive-stream format=none": 1,
    ])
}

@Test func playCountersCarryNoAddressTitleOrSource() {
    var attempt = PlayAttempt(live: false, address: URL(string: "https://secret-host.example/My%20Show/E01.mkv?token=hunter2")!)
    attempt.retrying("Line 2! 线路")
    let text = attempt.messages(.started, via: PlayAttempt.via(URL(string: "https://secret-host.example/My%20Show/E01.mkv?token=hunter2")))
        .joined(separator: "\n")
    #expect(text == "attempt live=0 via=direct format=mkv\nstarted live=0 via=direct format=mkv\nrecovered rung=line2 live=0 via=direct format=mkv")
    #expect(PlayAttempt.via(URL(string: "weird+scheme.with.a.very.long.name://x")) == "other")
    #expect(PlayAttempt.format(URL(string: "https://a.example/v.4k")!) == "other")
}

private final class ReportsMock: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var bodies: [Data] = []
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "reports.play-attempt.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 65536)
            while case let read = stream.read(&buffer, maxLength: buffer.count), read > 0 { body.append(buffer, count: read) }
        }
        Self.bodies.append(body)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Sends what is due to the mock and returns the body. Each new count or error also starts a send of its own when one
/// is due: let those find no address first, so exactly one upload carries everything.
private func upload(_ reports: ErrorReports, _ defaults: UserDefaults) async -> Data? {
    try? await Task.sleep(for: .milliseconds(300))
    ReportsMock.bodies = []
    defaults.set("https://reports.play-attempt.test/v1/reports", forKey: "qaErrorReports")
    await reports.sendIfDue()
    for _ in 0..<20 where ReportsMock.bodies.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
    return ReportsMock.bodies.last
}
