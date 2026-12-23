#if os(iOS)
import XCTest

/// The player's UIKit controls (`PlayerControlsController`): each one takes its touch, and the picture under them still
/// takes the rest. `-qaPlayURL` is a silent ten-minute video on a local server (Scripts/test-player-ui.sh).
final class PlayerControlsUITests: XCTestCase {
    @MainActor private func launch(_ more: [String] = [], playing: Bool = true) -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        // The app itself, built before (Scripts/test-player-ui.sh), not a copy made for the tests.
        let app = ProcessInfo.processInfo.environment["PLAYER_APP"].map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        app.launchArguments = ["-qaSection", "downloads", "-qaIsolatedData", "1", "-qaVersion", "999.0", "-updates.announcedVersion", "999.0",
                               "-qaPlayURL", "http://127.0.0.1:\(ProcessInfo.processInfo.environment["PLAYER_PORT"] ?? "8791")/clip.mp4", "-qaPlaybackProbe", "1", "-danmakuEnabled", "0", "-player.newControls", "1",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + more
        if !playing, let link = app.launchArguments.firstIndex(of: "-qaPlayURL") { app.launchArguments.removeSubrange(link...link + 1) }
        app.launch()
        guard playing else { return app }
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
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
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
        let picture = app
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

    /// A multi-line series full screen on an upright phone: the bottom row's buttons (next, episodes, danmaku,
    /// subtitles, speed, rotate, full screen) must not overlap each other or run off the screen, however many of
    /// them the video offers. The lists are pinned to the row's start and the choices to its end, so a full row
    /// used to cover the episodes button.
    @MainActor func testPortraitBottomRowDoesNotOverlap() {
        let server = "http://127.0.0.1:" + (ProcessInfo.processInfo.environment["PLAYER_PORT"] ?? "8791")
        let app = launch(["-qaPlayerControls", "1", "-qaSubscription", server + "/config.json", "-qaPage", "detail:qa-standard:1"], playing: false)
        XCTAssertTrue(app.staticTexts["Episodes"].firstMatch.waitForExistence(timeout: 30))
        if app.alerts.firstMatch.waitForExistence(timeout: 4) { app.alerts.firstMatch.buttons["OK"].tap() }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        let play = app.buttons["player.playPause"], full = app.buttons["player.fullScreen"]
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        full.tap()
        wait("full screen") { app.buttons["player.lock"].exists && app.buttons["player.lock"].isHittable }
        XCTAssertLessThan(app.windows.firstMatch.frame.width, app.windows.firstMatch.frame.height, "still upright")

        let ids = ["player.next", "player.episodes", "player.channels", "player.guide", "player.backToLive",
                   "player.danmaku", "player.subtitlesMenu", "player.speed", "player.rotate", "player.fullScreen"]
        let row = ids.map { app.buttons[$0] }.filter(\.exists).sorted { $0.frame.minX < $1.frame.minX }
        XCTAssertTrue(row.contains { $0.identifier == "player.episodes" }, "a multi-line series offers its episodes")
        for button in row {
            XCTAssertGreaterThanOrEqual(button.frame.minX, app.windows.firstMatch.frame.minX - 0.5, button.identifier)
            XCTAssertLessThanOrEqual(button.frame.maxX, app.windows.firstMatch.frame.maxX + 0.5, button.identifier)
        }
        for (left, right) in zip(row, row.dropFirst()) {
            XCTAssertLessThanOrEqual(left.frame.maxX, right.frame.minX + 0.5,
                                     "\(left.identifier) overlaps \(right.identifier)")
        }
        XCTAssertTrue(app.buttons["player.episodes"].isHittable, "the episodes button isn't covered")
    }

    /// The small player at the top of a watch page, full screen and back (the project's local server's own source).
    @MainActor func testWatchPage() {
        let server = "http://127.0.0.1:" + (ProcessInfo.processInfo.environment["PLAYER_PORT"] ?? "8791")
        let app = launch(["-qaPlayerControls", "1", "-qaSubscription", server + "/config.json", "-qaPage", "detail:qa-standard:1"], playing: false)
        XCTAssertTrue(app.staticTexts["Episodes"].firstMatch.waitForExistence(timeout: 30))
        // A new install's notice comes over the page.
        if app.alerts.firstMatch.waitForExistence(timeout: 4) { app.alerts.firstMatch.buttons["OK"].tap() }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        let play = app.buttons["player.playPause"], full = app.buttons["player.fullScreen"]
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        XCTAssertTrue(play.isHittable && full.isHittable)
        XCTAssertLessThan(full.frame.maxY, app.frame.height / 2)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "watch"; shot.lifetime = .keepAlways; add(shot)
        play.tap()
        wait("pauses") { play.label == "Play" }
        play.tap()
        wait("plays on") { play.label == "Pause" }
        full.tap()
        wait("full screen") { app.buttons["player.lock"].exists && app.buttons["player.lock"].isHittable }
        XCTAssertTrue(play.isHittable)
        app.buttons["player.close"].tap()
        wait("back on the page") { full.exists && full.isHittable && full.frame.maxY < app.frame.height / 2 }
        play.tap()
        wait("its buttons still work") { play.label == "Play" }
    }

    /// With Switch Episodes chosen, a slide up plays the next episode and one down the episode before; a short one
    /// goes nowhere. The new controls, then the standard ones.
    @MainActor func testSlideSwitchesEpisodes() {
        let server = "http://127.0.0.1:" + (ProcessInfo.processInfo.environment["PLAYER_PORT"] ?? "8791")
        for controls in ["1", "0"] {
            let app = launch(["-qaPlayerControls", "1", "-player.newControls", controls, "-player.slidesEpisodes", "1",
                              "-qaSubscription", server + "/config.json", "-qaPage", "detail:qa-standard:1"], playing: false)
            XCTAssertTrue(app.staticTexts["Episodes"].firstMatch.waitForExistence(timeout: 30))
            if app.alerts.firstMatch.waitForExistence(timeout: 4) { app.alerts.firstMatch.buttons["OK"].tap() }
            // The page may still be loading at the first tap.
            let full = app.buttons["player.fullScreen"]
            for _ in 0..<5 where !full.exists {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
                _ = full.waitForExistence(timeout: 4)
            }
            XCTAssertTrue(full.exists)
            full.tap()
            wait("full screen") { app.buttons["player.lock"].exists && app.buttons["player.lock"].isHittable }
            func plays(_ number: Int) -> Bool {
                app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "\u{7B2C} \(number) \u{96C6}")).allElementsBoundByIndex.contains { $0.isHittable }
            }
            func slide(from start: Double, to end: Double) {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: start))
                    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: end)), withVelocity: .slow, thenHoldForDuration: 0.3)
            }
            func showControls() {
                if !app.buttons["player.lock"].isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap() }
            }
            // A later launch goes on at the episode watched last.
            var first = 1
            wait("an episode plays, controls \(controls)") { showControls(); first = (1...9).first(where: plays) ?? 0; return first > 0 }
            slide(from: 0.4, to: 0.36)
            Thread.sleep(forTimeInterval: 1)
            wait("a short slide stays, controls \(controls)") { showControls(); return plays(first) }
            slide(from: 0.42, to: 0.18)
            wait("up plays the next episode, controls \(controls)", 20) { showControls(); return plays(first + 1) }
            slide(from: 0.18, to: 0.42)
            wait("down plays the one before, controls \(controls)", 20) { showControls(); return plays(first) }
            app.terminate()
        }
    }
}
#endif
