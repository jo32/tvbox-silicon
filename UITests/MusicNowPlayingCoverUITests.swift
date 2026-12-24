#if os(iOS)
import XCTest

/// #9267: use the production artwork button in both directions, not a QA flag to change panels.
@MainActor final class MusicNowPlayingCoverUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testSmallArtworkReturnsFromLyricsAndQueue() {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "music", "-qaMusicDemo", "2", "-qaMusicPresent", "1",
                               "-qaNowPlaying", "artwork", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/empty-config.json",
                               "-qaVersion", "999.0", "-updates.announcedVersion", "999.0",
                               "-music.playerSkin", "standard", "-musicLyricsAutoHide", "0",
                               "-musicOnlineTTMLEnabled", "0", "-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }
        let large = app.buttons["music.cover"]
        let small = app.buttons["music.cover.compact"]
        XCTAssertTrue(large.waitForExistence(timeout: 30))
        for entry in [large, app.buttons["Up Next"].firstMatch] {
            XCTAssertTrue(entry.waitForExistence(timeout: 10))
            entry.tap()
            XCTAssertTrue(small.waitForExistence(timeout: 10), "The panel did not bring in the small artwork")
            XCTAssertEqual(small.label, "Artwork")
            small.tap()
            XCTAssertTrue(large.waitForExistence(timeout: 10), "Tapping the small artwork did not restore the cover")
            let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: small)
            XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 10), .completed)
        }
        XCTAssertEqual(app.state, .runningForeground)
    }
}
#endif
