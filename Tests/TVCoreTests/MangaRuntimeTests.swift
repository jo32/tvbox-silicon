import CoreGraphics
import Foundation
import Testing
@testable import TVCore

/// 禁漫天堂 sends its pages cut into bands in reverse order, and its `modifyImage` script puts them back. The
/// reader loads several pages at once; each one must come out whole, not as stacked bands (#836).
@Test func mangaPagesUnscrambleWhileSeveralLoadAtOnce() async throws {
    let key = "unscrambletest"
    // The 禁漫天堂 script's unscrambling, with a fixed number of bands.
    let code = """
    class UnscrambleTest extends ComicSource {
        name = "Unscramble Test"
        key = "\(key)"
        version = "1.0.0"
        minAppVersion = "1.0.0"
        url = ""
        comic = {
            onImageLoad: (url, comicId, epId) => ({
                modifyImage: `
                    let modifyImage = (image) => {
                        const num = 4
                        let blockSize = Math.floor(image.height / num)
                        let remainder = image.height % num
                        let res = Image.empty(image.width, image.height)
                        let y = 0
                        for (let i = num - 1; i >= 0; i--) {
                            let height = blockSize + (i !== num - 1 ? 0 : remainder)
                            res.fillImageRangeAt(0, y, image, 0, i * blockSize, image.width, height)
                            y += height
                        }
                        return res
                    }
                `
            })
        }
    }
    """
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("manga-test-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let session = try await MangaRuntime.start(key: key, code: code, revision: "", profile: folder)
    defer { session.script.close() }
    let answer = await session.script.evaluate("__venera.imageConfig('image', 'https://example.com/1.jpg', '1', '300000').then(JSON.stringify)", within: 10)
    let config = try #require(answer["value"]?.string.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] })
    let value = try #require(config["value"] as? [String: Any], "\(config)")
    #expect(value["modifyImage"] as? Bool == true)
    let id = try #require((value["id"] as? NSNumber)?.intValue)

    let pages = 8
    let runtime = MangaRuntime()
    let results = try await withThrowingTaskGroup(of: (Int, [[UInt8]]).self) { group in
        for number in 0..<pages {
            let scrambled = UnscramblePage.make(number, scrambled: true)
            group.addTask { (number, UnscramblePage.rows(try await runtime.modify(in: session, config: id, image: scrambled))) }
        }
        return try await group.reduce(into: [Int: [[UInt8]]]()) { $0[$1.0] = $1.1 }
    }
    for number in 0..<pages {
        #expect(results[number] == UnscramblePage.rows(UnscramblePage.make(number, scrambled: false)), "page \(number) is not put back together")
    }
}

/// One Global Search over ~150 comic sources kept ~150 script runtimes open for the life of the app, each a QuickJS heap
/// on a thread with a 16 MB stack, and an iPad ran out of address space (#8116). Idle runtimes past the limit close,
/// least recently used first; one a call is using never does.
@Suite struct MangaRuntimeShelfTests {
    @Test func idleRuntimesPastTheLimitCloseLeastRecentFirst() {
        var shelf = MangaRuntimeShelf(limit: 3)
        for key in ["a", "b", "c", "d", "e"] { shelf.touch(key) }
        shelf.hold("b")
        #expect(shelf.overflow() == ["a", "c"])
        #expect(shelf.recent == ["b", "d", "e"])
        #expect(shelf.overflow().isEmpty)
    }

    @Test func aRuntimeInUseStaysOpenAndClosesOnceItsLastCallEnds() {
        var shelf = MangaRuntimeShelf(limit: 2)
        for key in ["a", "b", "c"] { shelf.hold(key); shelf.touch(key) }
        shelf.hold("a")
        #expect(shelf.overflow().isEmpty, "a wide search holds more than the limit for a while")
        shelf.letGo("a")
        #expect(shelf.inUse("a"))
        #expect(shelf.overflow().isEmpty)
        shelf.letGo("a")
        #expect(!shelf.inUse("a"))
        #expect(shelf.overflow() == ["a"])
        shelf.letGo("b"); shelf.letGo("c")
        #expect(shelf.overflow().isEmpty)
        #expect(shelf.recent == ["b", "c"])
    }

    @Test func usingARuntimeAgainKeepsItLongest() {
        var shelf = MangaRuntimeShelf(limit: 2)
        for key in ["a", "b", "c"] { shelf.touch(key) }
        shelf.touch("a")
        #expect(shelf.overflow() == ["b"])
        #expect(shelf.recent == ["c", "a"])
    }

    @Test func goingToTheBackgroundClosesEveryIdleRuntime() {
        var shelf = MangaRuntimeShelf(limit: 8)
        for key in ["a", "b", "c"] { shelf.touch(key) }
        shelf.hold("b")
        #expect(shelf.idle() == ["a", "c"])
        #expect(shelf.recent == ["b"])
        // A source closed by reset is no longer counted.
        shelf.remove("b")
        #expect(shelf.recent.isEmpty)
        // Letting go more often than held never counts a source as in use.
        shelf.letGo("b"); shelf.letGo("b")
        #expect(!shelf.inUse("b"))
    }

    @Test func theLimitFollowsTheDevicesMemory() {
        #expect(MangaRuntime.maximumSessions(physicalMemory: 2 << 30) == 4)
        #expect(MangaRuntime.maximumSessions(physicalMemory: 6 << 30) == 6)
        #expect(MangaRuntime.maximumSessions(physicalMemory: 8 << 30) == 8)
        #expect(MangaRuntime.maximumSessions(physicalMemory: 16 << 30) == 12)
    }
}

/// Test pages: 4 bands of 10 rows, every row a different shade of red, and the page's number in green.
private enum UnscramblePage {
    static let width = 6, height = 40

    static func make(_ number: Int, scrambled: Bool) -> CGImage {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for row in 0..<height {
            let source = scrambled ? (3 - row / 10) * 10 + row % 10 : row
            for column in 0..<width {
                let at = (row * width + column) * 4
                pixels[at] = UInt8(source * 6); pixels[at + 1] = UInt8(number * 20); pixels[at + 2] = 0
            }
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    /// Each row's red and green.
    static func rows(_ image: CGImage) -> [[UInt8]] {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<height).map { row in [pixels[row * width * 4], pixels[row * width * 4 + 1]] }
    }
}

/// A fetch still suspended when the viewer signs out (or the source is reset — both bump the
/// kept-answer generation in `forgetKept`) must not be joined by the next caller, and its
/// answer must not be published: it was fetched as whoever was signed in before (#8481).
@Test func mangaFlightFromBeforeSignOutOrResetIsNotJoinedOrPublished() async {
    var flights = MangaFlights<String>()
    let before = MangaFlightKey(request: "src|comic", revision: "r1", generation: 0)
    let id = UUID()
    let task = Task { try await Task.sleep(for: .seconds(60)); return "signed-in answer" }
    flights.register(id, task, for: before)
    #expect(flights.task(for: before) != nil)
    // Sign-out / reset: the generation moves while the fetch is suspended.
    let after = MangaFlightKey(request: "src|comic", revision: "r1", generation: 1)
    #expect(flights.task(for: after) == nil, "a caller after sign-out joined the signed-in fetch")
    #expect(!before.matches(revision: "r1", generation: 1), "the suspended fetch may still publish")
    #expect(after.matches(revision: "r1", generation: 1))
    task.cancel()
    _ = try? await task.value
}

/// The same for a revision that moves while a fetch is suspended (an update landing without
/// a reset): the next caller asks the new script, and the old script's answer is not kept.
@Test func mangaFlightFromBeforeRevisionChangeIsNotJoinedOrPublished() async {
    var flights = MangaFlights<String>()
    let before = MangaFlightKey(request: "src|explore|0", revision: "r1", generation: 0)
    let id = UUID()
    let task = Task { try await Task.sleep(for: .seconds(60)); return "old script answer" }
    flights.register(id, task, for: before)
    let after = MangaFlightKey(request: "src|explore|0", revision: "r2", generation: 0)
    #expect(flights.task(for: after) == nil, "a caller after the update joined the old script's fetch")
    #expect(!before.matches(revision: "r2", generation: 0), "the suspended fetch may still publish")
    task.cancel()
    _ = try? await task.value
}

/// A details Try Again supersedes the fetch already asking, `forgetPages` invalidates a page
/// fetch already asking, and a superseded fetch finishing removes only itself — never the
/// fetch that replaced it (#8481).
@Test func mangaFreshRetrySupersedesAndForgetPagesInvalidatesFlights() async {
    var flights = MangaFlights<String>()
    let key = MangaFlightKey(request: "src|comic|chapter", revision: "r1", generation: 0)
    let olderID = UUID()
    let older = Task { try await Task.sleep(for: .seconds(60)); return "older" }
    flights.register(olderID, older, for: key)
    let retryID = UUID()
    let retry = Task { try await Task.sleep(for: .seconds(60)); return "retry" }
    flights.register(retryID, retry, for: key)
    #expect(!flights.isCurrent(key, olderID), "the superseded fetch may still publish")
    #expect(flights.isCurrent(key, retryID))
    flights.remove(key, if: olderID)
    #expect(flights.isCurrent(key, retryID), "the superseded fetch removed its replacement")
    flights.invalidate(request: "src|comic|chapter")
    #expect(!flights.isCurrent(key, retryID), "forgetPages left the page fetch publishable")
    #expect(flights.task(for: key) == nil, "forgetPages left the page fetch joinable")
    older.cancel()
    retry.cancel()
    _ = try? await older.value
    _ = try? await retry.value
}
