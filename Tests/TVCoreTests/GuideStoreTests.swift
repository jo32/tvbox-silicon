import Foundation
import Testing
@testable import TVCore

/// Live TV guides kept across launches (`GuideStore`, rows of `LookupDatabase`).
private final class GuideFolder {
    let url = FileManager.default.temporaryDirectory.appending(path: "guidestore-\(UUID().uuidString)", directoryHint: .isDirectory)
    init() { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }
    var database: URL { url.appending(path: "Lookups.sqlite") }
    func open() -> Database? { LookupDatabase.open(url: database) }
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

@Test func keptGuideMissesWhenStaleWiderOrLonger() throws {
    let folder = GuideFolder()
    let database = try #require(folder.open())
    let store = GuideStore(database: database)
    let url = try #require(URL(string: "https://epg.example/e.xml?token=abc"))
    let now = Date()
    let wanted = ProgramGuide.wanted(channels(0..<4))
    let guide = try ProgramGuide.xmltv(xmltv(channels: 8), wanted: wanted, from: now.addingTimeInterval(-3600), to: now.addingTimeInterval(30 * 3600))
    store.keep(guide, url: url, headers: ["user-agent": "Player"], wanted: wanted, at: now, lookback: 3600)
    flush(database)
    let kept = try #require(store.guide(url, headers: ["user-agent": "Player"], wanted: ProgramGuide.wanted(channels([1, 2])), lookback: 3600, now: now))
    #expect(abs(kept.at.timeIntervalSince(now)) < 0.001 && kept.lookback == 3600)
    #expect(kept.guide.schedule(for: channels([2])[0]) == guide.schedule(for: channels([2])[0]))
    #expect(kept.bytes > 0)
    #expect(store.guide(url, headers: ["user-agent": "Player"], wanted: wanted, lookback: 3600, now: now.addingTimeInterval(2 * 3600)) != nil)
    // Stale, wider, longer, asked another way, another address, from a clock set back.
    #expect(store.guide(url, headers: ["user-agent": "Player"], wanted: wanted, lookback: 3600, now: now.addingTimeInterval(3 * 3600 + 1)) == nil)
    #expect(store.guide(url, headers: ["user-agent": "Player"], wanted: ProgramGuide.wanted(channels(0..<5)), lookback: 3600, now: now) == nil)
    #expect(store.guide(url, headers: ["user-agent": "Player"], wanted: wanted, lookback: 7 * 86400, now: now) == nil)
    #expect(store.guide(url, headers: ["user-agent": "Other"], wanted: wanted, lookback: 3600, now: now) == nil)
    #expect(store.guide(url, headers: [:], wanted: wanted, lookback: 3600, now: now) == nil)
    #expect(store.guide(URL(string: "https://epg.example/e.xml?token=abd")!, headers: ["user-agent": "Player"], wanted: wanted, lookback: 3600, now: now) == nil)
    #expect(store.guide(url, headers: ["user-agent": "Player"], wanted: wanted, lookback: 3600, now: now.addingTimeInterval(-60)) == nil)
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
    let unopenable = LookupDatabase.open(url: folder.url.appending(path: "blocked/Lookups.sqlite"))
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

@Test func diypPastDaysOutliveToday() async throws {
    let folder = GuideFolder()
    let database = try #require(folder.open())
    let store = GuideStore(database: database)
    let utc = TimeZone(identifier: "UTC")!, now = Date()
    let url = try #require(URL(string: "https://diyp.example/epg?ch=News"))
    let programmes = [Programme(title: "新闻", start: now.addingTimeInterval(-3 * 86400), end: now.addingTimeInterval(-3 * 86400 + 1800))]
    let past = now.addingTimeInterval(-3 * 86400)
    store.keep(day: programmes, url: url, headers: [:], day: "past|UTC", date: past, zone: utc, at: now)
    store.keep(day: programmes, url: url, headers: [:], day: "today|UTC", date: now, zone: utc, at: now)
    flush(database)
    #expect(store.day(url, headers: [:], day: "past|UTC", now: now.addingTimeInterval(6 * 86400)) == programmes)
    #expect(store.day(url, headers: [:], day: "past|UTC", now: now.addingTimeInterval(7 * 86400 + 1)) == nil)
    #expect(store.day(url, headers: [:], day: "today|UTC", now: now.addingTimeInterval(2 * 3600)) == programmes)
    #expect(store.day(url, headers: [:], day: "today|UTC", now: now.addingTimeInterval(3 * 3600 + 1)) == nil)
    #expect(store.day(url, headers: ["cookie": "x"], day: "today|UTC", now: now) == nil)
    // A day fetched while it was still on is not kept past three hours once it has ended.
    store.keep(day: programmes, url: url, headers: [:], day: "yesterday|UTC", date: now.addingTimeInterval(-86400), zone: utc, at: now.addingTimeInterval(-86400))
    flush(database)
    #expect(store.day(url, headers: [:], day: "yesterday|UTC", now: now) == nil)

    // Through the actor: a relaunch asks no server for a day already answered.
    let host = uniqueHost()
    StoreGuideProtocol.serve(Data(#"{"epg_data":[{"start":"08:00","end":"09:00","title":"Morning"}]}"#.utf8), on: host)
    let address = try #require(GuideAddress("https://\(host)/epg?ch={name}&date={date}"))
    let yesterday = now.addingTimeInterval(-86400)
    for _ in 1...2 {
        let guides = ProgramGuides(http: mockHTTP, store: GuideStore(database: database))
        #expect(await guides.schedule(address, name: "News")?.first?.title == "Morning")
        #expect(await guides.schedule(address, name: "News", on: yesterday)?.first?.title == "Morning")
        flush(database)
    }
    #expect(StoreGuideProtocol.count(host) == 2)
}

@Test func guideTablesStayBounded() throws {
    let folder = GuideFolder()
    let database = try #require(folder.open())
    let store = GuideStore(database: database)
    let now = Date()
    let wanted = ProgramGuide.wanted(channels(0..<2))
    let guide = try ProgramGuide.xmltv(xmltv(channels: 2), wanted: wanted, from: now.addingTimeInterval(-3600), to: now.addingTimeInterval(30 * 3600))
    for number in 0..<(GuideStore.guideLimit + 3) {
        store.keep(guide, url: URL(string: "https://epg.example/\(number).xml")!, headers: [:], wanted: wanted, at: now.addingTimeInterval(Double(number)), lookback: 3600)
    }
    flush(database)
    func count(_ table: String) throws -> Int { try database.read { try $0.scalar("SELECT count(*) FROM \(table)") ?? 0 } }
    #expect(try count("guides") == GuideStore.guideLimit)
    // Their channels and lists went with them.
    #expect(try count("guide_channels") == GuideStore.guideLimit * (guide.schedules.count + guide.exact.count))
    #expect(try count("guide_lists") == GuideStore.guideLimit * 2)
    #expect(store.guide(URL(string: "https://epg.example/0.xml")!, headers: [:], wanted: wanted, lookback: 3600, now: now.addingTimeInterval(20)) == nil)
    #expect(store.guide(URL(string: "https://epg.example/10.xml")!, headers: [:], wanted: wanted, lookback: 3600, now: now.addingTimeInterval(20)) != nil)

    // Days: past ones a week, others three hours, the newest `dayLimit` at most.
    let blob = GuideStore.encode([Programme(title: "x", start: now, end: now.addingTimeInterval(60))])
    let time = now.timeIntervalSince1970
    try database.write { db in
        try db.execute("INSERT INTO guide_days(key, saved, ended, programmes) VALUES ('today-stale', ?, ?, ?)", [.real(time - 4 * 3600), .real(time + 3600), .blob(blob)])
        try db.execute("INSERT INTO guide_days(key, saved, ended, programmes) VALUES ('past-kept', ?, ?, ?)", [.real(time - 2 * 86400), .real(time - 3 * 86400), .blob(blob)])
        try db.execute("INSERT INTO guide_days(key, saved, ended, programmes) VALUES ('past-gone', ?, ?, ?)", [.real(time - 8 * 86400), .real(time - 9 * 86400), .blob(blob)])
    }
    // No sweep noted yet: one runs at once.
    store.sweepIfDue(now: now)
    #expect(Set(try database.read { try $0.query("SELECT key FROM guide_days") { $0.string(0) ?? "" } }) == ["past-kept"])
    // Within the noted interval a sweep still runs when a table is over its limit: the oldest saved go.
    try database.write { db in
        for number in 0..<(GuideStore.dayLimit + 100) {
            try db.execute("INSERT INTO guide_days(key, saved, ended, programmes) VALUES (?, ?, ?, ?)", [.text("d\(number)"), .real(time - 60 + Double(number) / 1000), .real(time + 86400), .blob(blob)])
        }
    }
    store.sweepIfDue(now: now.addingTimeInterval(30))
    #expect(try count("guide_days") == GuideStore.dayLimit)
    let keys = Set(try database.read { try $0.query("SELECT key FROM guide_days") { $0.string(0) ?? "" } })
    #expect(keys.contains("d\(GuideStore.dayLimit + 99)") && !keys.contains("d0") && !keys.contains("past-kept"))
    // Under the limits, only once the interval has passed.
    try database.write { try $0.execute("DELETE FROM guide_days WHERE key IN ('d100', 'd101')") }
    try database.write { try $0.execute("INSERT INTO guide_days(key, saved, ended, programmes) VALUES ('later-stale', ?, ?, ?)", [.real(time - 4 * 3600), .real(time + 3600), .blob(blob)]) }
    store.sweepIfDue(now: now.addingTimeInterval(60))
    #expect(try count("guide_days") == GuideStore.dayLimit - 1)
    store.sweepIfDue(now: now.addingTimeInterval(GuideStore.sweepInterval + 60))
    #expect(try count("guides") == 0)
    #expect(try count("guide_channels") == 0 && count("guide_lists") == 0)
    #expect(!Set(try database.read { try $0.query("SELECT key FROM guide_days") { $0.string(0) ?? "" } }).contains("later-stale"))
}

@Test func programmesRoundTripTheirEncoding() {
    let start = Date(timeIntervalSince1970: 1_794_654_000.5)
    let list = [Programme(title: "CCTV-1 新闻联播 😀", start: start, end: start.addingTimeInterval(1800)), Programme(title: "", start: start, end: start.addingTimeInterval(1))]
    let data = GuideStore.encode(list)
    #expect(GuideStore.decode(data) == list)
    #expect(GuideStore.decode(Data()) == [])
    #expect(GuideStore.decode(data.dropLast()) == nil)
    #expect(GuideStore.decode(data.prefix(10)) == nil)
}

// MARK: Measurements

private func cpuSeconds() -> Double {
    var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
}
private func footprint() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
}

/// The highest footprint while it runs, sampled every 2 ms on another thread.
private final class PeakSampler: @unchecked Sendable {
    private let lock = NSLock()
    private var peak = 0, running = true
    init() {
        Thread.detachNewThread { [self] in
            while lock.withLock({ running }) {
                let now = footprint()
                lock.withLock { peak = max(peak, now) }
                usleep(2000)
            }
        }
    }
    func stop() -> Int { lock.withLock { running = false; return max(peak, footprint()) } }
}

/// What a relaunch costs with a big XMLTV guide: download and parse (the mock serves it from memory, so no network
/// time is in it) against reading the kept guide from disk. Off unless `USERDATA_BENCH` is set
/// (`TEST_RUNNER_USERDATA_BENCH=1` for a simulator run); prints its numbers.
@Test(.enabled(if: ProcessInfo.processInfo.environment["USERDATA_BENCH"] != nil))
func guideRelaunchCost() async throws {
    let cases: [(String, Data, [Channel])] = [
        ("2000 ch x 32 h, all wanted", xmltv(channels: 2000), channels(0..<2000)),
        ("2000 ch x 32 h, 300 wanted", xmltv(channels: 2000), channels(0..<300)),
        ("2000 ch x 94 h (near 60 MB), all wanted", xmltv(channels: 2000, from: -60, to: 34), channels(0..<2000)),
    ]
    for (name, body, wanted) in cases {
        let folder = GuideFolder(), host = uniqueHost()
        let database = try #require(folder.open())
        StoreGuideProtocol.serve(body, on: host)
        let url = try #require(URL(string: "https://\(host)/e.xml"))
        flush(database)
        let fileBefore = database.fileBytes, usedBefore = database.usedBytes

        var base = footprint(), sampler = PeakSampler()
        var clock = Date(), cpu = cpuSeconds()
        let downloaded = try await ProgramGuides(http: mockHTTP, store: GuideStore(database: database)).guide(url, for: wanted)
        let downloadWall = Date().timeIntervalSince(clock), downloadCPU = cpuSeconds() - cpu
        var peak = sampler.stop(), resident = footprint()
        clock = Date()
        flush(database)
        let storeWall = Date().timeIntervalSince(clock)
        let written = database.fileBytes - fileBefore, used = database.usedBytes - usedBefore
        print("USERDATA_BENCH guide \(name): download+parse \(body.count / 1024) KB read, \(String(format: "%.0f", downloadWall * 1000)) ms wall, \(String(format: "%.0f", downloadCPU * 1000)) ms CPU, footprint +\((peak - base) / 1024) KB peak, +\((resident - base) / 1024) KB after; store \(written / 1024) KB written (db+wal), \(used / 1024) KB used, \(String(format: "%.0f", storeWall * 1000)) ms on the queue after")
        let channelCount = downloaded.exact.count

        // A relaunch: a fresh actor and store on the same file, its WAL checkpointed as a later launch finds it.
        database.reclaim()
        let kept = GuideStore(database: database)
        base = footprint(); sampler = PeakSampler()
        clock = Date(); cpu = cpuSeconds()
        let loaded = try await ProgramGuides(http: mockHTTP, store: kept).guide(url, for: wanted)
        let diskWall = Date().timeIntervalSince(clock), diskCPU = cpuSeconds() - cpu
        peak = sampler.stop(); resident = footprint()
        #expect(StoreGuideProtocol.count(host) == 1)
        #expect(loaded.exact.count == channelCount)
        #expect(loaded.schedule(for: wanted[wanted.count - 1]) == downloaded.schedule(for: wanted[wanted.count - 1]))
        let bytes = kept.guide(url, headers: [:], wanted: ProgramGuide.wanted(wanted), lookback: 3600)?.bytes ?? 0
        print("USERDATA_BENCH guide \(name): disk load \(bytes / 1024) KB read, \(String(format: "%.0f", diskWall * 1000)) ms wall, \(String(format: "%.0f", diskCPU * 1000)) ms CPU, footprint +\((peak - base) / 1024) KB peak, +\((resident - base) / 1024) KB after; \(channelCount) channels")
    }
}
