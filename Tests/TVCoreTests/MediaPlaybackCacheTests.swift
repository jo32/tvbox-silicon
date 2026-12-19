import Foundation
import Testing
@testable import TVCore

private final class PlaybackCacheFixture: @unchecked Sendable {
    let root: URL
    let suite: String
    let defaults: UserDefaults
    let path: PlaybackCacheTestPath
    let cache: MediaPlaybackCache
    init(free: Int64 = 1 << 40) {
        let root = FileManager.default.temporaryDirectory.appending(path: "playback-cache-" + UUID().uuidString)
        let suite = "playback-cache." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let path = PlaybackCacheTestPath()
        self.root = root; self.suite = suite; self.defaults = defaults; self.path = path
        cache = MediaPlaybackCache(root: root, defaults: defaults, connection: { path.current }, freeSpace: { _ in free })
    }
    deinit { cache.clear(); defaults.removePersistentDomain(forName: suite) }
    func handle(version: String? = "v1", headers: [String: String] = [:], length: Int64 = 4 << 20) throws -> MediaPlaybackCache.Handle {
        try #require(cache.open(url: URL(string: "https://media.example/video.mp4")!, headers: headers, length: length, validator: version))
    }
}
private final class PlaybackCacheTestPath: @unchecked Sendable {
    private let lock = NSLock()
    private var value: MediaPlaybackCache.Connection = .wifi
    var current: MediaPlaybackCache.Connection { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
}

@Suite struct MediaPlaybackCacheTests {
    @Test func defaultsAreDisabledAndInvalidSettingsDoNotEnableCaching() {
        let fixture = PlaybackCacheFixture(), cache = fixture.cache
        #expect(cache.wifiMegabytes == 0); #expect(cache.cellularMegabytes == 0)
        #expect(!cache.enabled)
        #expect(cache.open(url: URL(string: "https://media.example/video.mp4")!, headers: [:], length: 100, validator: "v1") == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.path))
        cache.wifiMegabytes = -1; cache.cellularMegabytes = 12345
        #expect(cache.wifiMegabytes == 0); #expect(cache.cellularMegabytes == 0)
        fixture.defaults.set(-1, forKey: MediaPlaybackCache.wifiKey)
        #expect(!cache.enabled)
    }

    @Test func sparseRangesNeverReturnHolesAndPersistAcrossInstances() throws {
        let fixture = PlaybackCacheFixture(), cache = fixture.cache
        cache.wifiMegabytes = 150
        let handle = try fixture.handle()
        cache.store(Data([8, 9]), for: handle, at: 8)
        cache.store(Data([12]), for: handle, at: 12)
        #expect(cache.data(for: handle, at: 0, count: 100) == nil)
        #expect(cache.data(for: handle, at: 8, count: 100) == Data([8, 9]))
        #expect(cache.data(for: handle, at: 10, count: 100) == nil)
        cache.store(Data([10, 11]), for: handle, at: 10)
        #expect(cache.data(for: handle, at: 8, count: 100) == Data([8, 9, 10, 11, 12]))
        let boundary = Int64(MediaPlaybackCache.chunkSize - 2)
        cache.store(Data([1, 2, 3, 4]), for: handle, at: boundary)
        #expect(cache.data(for: handle, at: boundary, count: 4) == Data([1, 2]))
        #expect(cache.data(for: handle, at: boundary + 2, count: 4) == Data([3, 4]))
        let second = MediaPlaybackCache(root: fixture.root, defaults: fixture.defaults, connection: { .wifi }, freeSpace: { _ in 1 << 40 })
        let reopened = try #require(second.open(url: URL(string: "https://media.example/video.mp4")!, headers: [:], length: 4 << 20, validator: "v1"))
        #expect(second.data(for: reopened, at: 8, count: 100) == Data([8, 9, 10, 11, 12]))
        #expect(second.data(for: reopened, at: 0, count: 8) == nil)
    }

    @Test func clearAndDisableRejectPreviouslyOpenedHandles() throws {
        let fixture = PlaybackCacheFixture(), cache = fixture.cache
        cache.wifiMegabytes = 150
        let handle = try fixture.handle()
        cache.store(Data([1]), for: handle, at: 0)
        cache.clear()
        cache.store(Data([2]), for: handle, at: 0)
        #expect(cache.data(for: handle, at: 0, count: 1) == nil)
        #expect(cache.size == 0)
        let next = try fixture.handle()
        cache.store(Data([3]), for: next, at: 0)
        cache.wifiMegabytes = 0
        cache.store(Data([4]), for: next, at: 0)
        #expect(cache.data(for: next, at: 0, count: 1) == nil)
        #expect(cache.size == 0)
        cache.wifiMegabytes = 150
        cache.store(Data([5]), for: next, at: 0)
        #expect(cache.data(for: try fixture.handle(), at: 0, count: 1) == nil)
    }

    @Test func resourceVersionsAndCredentialsAreIsolated() throws {
        let fixture = PlaybackCacheFixture(), cache = fixture.cache
        cache.wifiMegabytes = 150
        let first = try fixture.handle(headers: ["Authorization": "Bearer account-a"])
        cache.store(Data([7]), for: first, at: 0)
        #expect(cache.data(for: try fixture.handle(headers: ["authorization": "Bearer account-a"]), at: 0, count: 1) == Data([7]))
        #expect(cache.data(for: try fixture.handle(headers: ["Authorization": "Bearer account-b"]), at: 0, count: 1) == nil)
        #expect(cache.data(for: try fixture.handle(version: "v2", headers: ["Authorization": "Bearer account-a"]), at: 0, count: 1) == nil)
        #expect(cache.open(url: URL(string: "http://127.0.0.1/video.mp4")!, headers: [:], length: 10, validator: "v1") == nil)
        #expect(cache.open(url: URL(string: "http://[::1]/video.mp4")!, headers: [:], length: 10, validator: "v1") == nil)
        #expect(cache.open(url: URL(fileURLWithPath: "/tmp/video.mp4"), headers: [:], length: 10, validator: "v1") == nil)
    }

    @Test func invalidatingAHandleRejectsCopiesWithoutErasingValidBytes() throws {
        let fixture = PlaybackCacheFixture(), cache = fixture.cache
        cache.wifiMegabytes = 150
        let handle = try fixture.handle(), copy = handle
        cache.store(Data([1]), for: handle, at: 0)
        cache.invalidate(handle)
        cache.store(Data([2]), for: copy, at: 1)
        #expect(cache.data(for: copy, at: 0, count: 1) == nil)
        let reopened = try fixture.handle()
        #expect(cache.data(for: reopened, at: 0, count: 1) == Data([1]))
        #expect(cache.data(for: reopened, at: 1, count: 1) == nil)
    }

    @Test func aFailedCacheDirectoryKeepsPlaybackBytesInMemory() throws {
        let fixture = PlaybackCacheFixture(), cache = fixture.cache
        cache.wifiMegabytes = 150
        #expect(FileManager.default.createFile(atPath: fixture.root.path, contents: Data()))
        let handle = try fixture.handle()
        cache.store(Data([6, 7]), for: handle, at: 0)
        #expect(cache.data(for: handle, at: 0, count: 2) == Data([6, 7]))
    }

    @Test func lowDiskAndMissingValidatorsUseBoundedMemoryOnly() throws {
        let fixture = PlaybackCacheFixture(free: 0), cache = fixture.cache
        cache.wifiMegabytes = 150
        let handle = try fixture.handle(length: 20 << 20)
        let chunk = Data(repeating: 4, count: MediaPlaybackCache.chunkSize)
        for index in 0..<20 { cache.store(chunk, for: handle, at: Int64(index * chunk.count)) }
        #expect(cache.data(for: handle, at: 0, count: 1) == nil)
        #expect(cache.data(for: handle, at: 19 << 20, count: 1) == Data([4]))
        #expect(cache.size == 0)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.path))
        let unvalidated = try fixture.handle(version: nil)
        cache.store(Data([5]), for: unvalidated, at: 0)
        #expect(cache.data(for: unvalidated, at: 0, count: 1) == Data([5]))
        #expect(cache.data(for: try fixture.handle(version: nil), at: 0, count: 1) == nil)
        #expect(cache.size == 0)
    }

    @Test func networkChangesNeverBorrowTheWiFiAllowance() throws {
        let fixture = PlaybackCacheFixture(), cache = fixture.cache
        cache.wifiMegabytes = 150
        let handle = try fixture.handle()
        cache.store(Data([1]), for: handle, at: 0)
        fixture.path.current = .cellular
        #expect(!cache.enabled)
        cache.store(Data([2]), for: handle, at: 1)
        #expect(cache.data(for: handle, at: 0, count: 1) == nil)
        fixture.path.current = .wifi
        #expect(cache.data(for: handle, at: 0, count: 1) == Data([1]))
        #expect(cache.data(for: handle, at: 1, count: 1) == nil)
        cache.cellularMegabytes = 500
        fixture.path.current = .cellular
        #expect(cache.enabled)
        let traffic = try fixture.handle()
        fixture.path.current = .unavailable
        #expect(!cache.enabled)
        #expect(cache.data(for: traffic, at: 0, count: 1) == nil)
    }

    @Test func fullCacheEvictsOldChunksWithinTheConfiguredDiskLimit() throws {
        let fixture = PlaybackCacheFixture(), cache = fixture.cache
        cache.wifiMegabytes = 150
        let handle = try fixture.handle(length: 151 << 20)
        let chunk = Data(repeating: 3, count: MediaPlaybackCache.chunkSize)
        for index in 0..<151 { cache.store(chunk, for: handle, at: Int64(index * chunk.count)) }
        #expect(cache.data(for: handle, at: 0, count: 1) == nil)
        #expect(cache.data(for: handle, at: 150 << 20, count: 1) == Data([3]))
        #expect(cache.size <= 150 << 20)
    }

    @Test func httpPoliciesRejectUncacheableResponses() throws {
        let url = URL(string: "https://media.example/video.mp4")!
        func response(_ headers: [String: String]) throws -> HTTPURLResponse { try #require(HTTPURLResponse(url: url, statusCode: 206, httpVersion: nil, headerFields: headers)) }
        #expect(!MediaPlaybackCache.accepts(response: try response(["Cache-Control": "private, no-store"])))
        #expect(!MediaPlaybackCache.accepts(response: try response(["Vary": "Accept, *"])))
        #expect(!MediaPlaybackCache.accepts(response: try response(["Content-Encoding": "gzip"])))
        #expect(MediaPlaybackCache.validator(for: try response(["ETag": "W/\"v1\""])) == nil)
        #expect(MediaPlaybackCache.validator(for: try response(["ETag": "\"v1\""])) == "etag:\"v1\"")
    }
}
