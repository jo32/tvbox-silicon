#if os(iOS)
import XCTest

/// The player's UIKit controls (`PlayerControlsController`): each one takes its touch, and the picture under them still
/// takes the rest. `-qaPlayURL` is a silent ten-minute video on a local server (Scripts/test-player-ui.sh).
final class PlayerControlsUITests: XCTestCase {
    @MainActor private func launch(_ more: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        // The app itself, built before (Scripts/test-player-ui.sh), not a copy made for the tests.
        let app = ProcessInfo.processInfo.environment["PLAYER_APP"].map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        app.launchArguments = ["-qaSection", "downloads", "-qaIsolatedData", "1", "-qaVersion", "999.0", "-updates.announcedVersion", "999.0",
                               "-qaPlayURL", "http://127.0.0.1:\(ProcessInfo.processInfo.environment["PLAYER_PORT"] ?? "8791")/clip.mp4", "-qaPlaybackProbe", "1", "-danmakuEnabled", "0",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + more
        app.launch()
        XCTAssertTrue(app.buttons["player.playPause"].waitForExistence(timeout: 60))
        return app
    }
    @MainActor private func value(_ app: XCUIApplication, _ probe: String) -> String {
        app.descendants(matching: .any)["player.qa." + probe].firstMatch.value as? String ?? ""
    }
    @MainActor private func position(_ app: XCUIApplication) -> Double { Double(value(app, "position")) ?? -1 }
    @MainActor private func wait(_ what: String, _ timeout: Double = 10, _ met: @escaping () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !met() { if Date() > end { return XCTFail(what) }; Thread.sleep(forTimeInterval: 0.2) }
    }

    @MainActor func testButtonsSeekBarAndLock() {
        let app = launch(["-qaPlayerControls", "1"])
        let play = app.buttons["player.playPause"]
        wait("plays") { self.position(app) > 1 }
        play.tap()
        wait("pauses") { self.value(app, "paused") == "true" }

        // A drag from the middle moves by as much as the finger; a tap jumps.
        let bar = app.descendants(matching: .any)["player.seek"].firstMatch
        XCTAssertTrue(bar.isHittable)
        let y = (bar.frame.height - 16) / bar.frame.height
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)).tap()
        wait("a tap on the bar seeks") { abs(self.position(app) - 300) < 20 }
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y))
            .press(forDuration: 0.1, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: y)))
        wait("a drag on the bar seeks") { abs(self.position(app) - 450) < 30 }
        XCTAssertTrue(play.isHittable, "the middle comes back after a drag")

        app.buttons["player.speed"].tap()
        let fast = app.buttons["1.5×"].firstMatch
        XCTAssertTrue(fast.waitForExistence(timeout: 5))
        fast.tap()
        wait("the speed shows") { app.buttons["player.speed"].value as? String == "1.5×" }

        app.buttons["player.lock"].tap()
        wait("locked, the controls go") { !play.isHittable }
        XCTAssertEqual(app.buttons["player.lock"].label, "Unlock Controls")
        app.buttons["player.lock"].tap()
        wait("unlocked, they are back") { play.isHittable }
        play.tap()
        wait("plays on") { self.value(app, "paused") == "false" }

        app.buttons["player.rotate"].tap()
        wait("turns") { app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height }
        for id in ["player.close", "player.options", "player.playPause", "player.speed", "player.rotate", "player.lock"] {
            XCTAssertTrue(app.buttons[id].isHittable, id)
        }
        XCTAssertGreaterThan(bar.frame.width, app.windows.firstMatch.frame.width * 0.7)
        app.buttons["player.options"].tap()
        wait("the panel hides the controls") { !play.isHittable }
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        wait("the panel closes") { play.isHittable }
        app.buttons["player.close"].tap()
        wait("Back closes the player") { !play.exists }
    }

    /// The controls let through what isn't theirs: a tap hides and shows them, a slide across the picture seeks.
    @MainActor func testPictureTakesTheOtherTouches() {
        let app = launch()
        let play = app.buttons["player.playPause"]
        wait("plays") { self.position(app) > 1 }
        wait("the controls leave by themselves", 15) { !play.isHittable }
        let picture = app.windows.firstMatch
        picture.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
        wait("a tap shows them") { play.isHittable }
        picture.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
        wait("a tap hides them") { !play.isHittable }
        let before = position(app)
        picture.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.35))
            .press(forDuration: 0.05, thenDragTo: picture.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.35)))
        wait("a slide seeks") { self.position(app) > before + 15 }
        picture.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
        wait("the controls show again") { play.isHittable }
    }

    /// What lies under the controls and isn't theirs keeps its buttons, with the controls up.
    @MainActor func testButtonUnderTheControls() {
        let app = launch(["-qaPlayerControls", "1", "-qaSkipTimes", "60,0"])
        let undo = app.buttons["Undo"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 15))
        XCTAssertGreaterThan(position(app), 50)
        undo.tap()
        wait("Undo goes back to the intro") { self.position(app) < 40 }
    }
}
#endif
