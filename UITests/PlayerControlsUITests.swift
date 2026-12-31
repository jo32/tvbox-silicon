#if os(iOS)
import XCTest

/// The player's UIKit controls (`PlayerControlsController`): each one takes its touch, and the picture under them still
/// takes the rest. `-qaPlayURL` is a silent ten-minute video on a local server (Scripts/test-player-ui.sh).
final class PlayerControlsUITests: XCTestCase {
    @MainActor private func launch(_ more: [String] = [], playing: Bool = true, danmaku: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        // The app itself, built before (Scripts/test-player-ui.sh), not a copy made for the tests.
        let app = ProcessInfo.processInfo.environment["PLAYER_APP"].map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        app.launchArguments = ["-qaSection", "downloads", "-qaIsolatedData", "1", "-qaVersion", "999.0", "-updates.announcedVersion", "999.0",
                               "-qaPlayURL", "http://127.0.0.1:\(ProcessInfo.processInfo.environment["PLAYER_PORT"] ?? "8791")/clip.mp4", "-qaPlaybackProbe", "1", "-danmakuEnabled", "0",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + more
        if !playing, let link = app.launchArguments.firstIndex(of: "-qaPlayURL") { app.launchArguments.removeSubrange(link...link + 1) }
        // Passed as an argument, the switch can't be changed from the player.
        if danmaku, let off = app.launchArguments.firstIndex(of: "-danmakuEnabled") { app.launchArguments.removeSubrange(off...off + 1) }
        // `LAYOUT=template Scripts/test-player-ui.sh`: the same touches on the standard layout run as a script.
        if let layout = ProcessInfo.processInfo.environment["PLAYER_LAYOUT"], !layout.isEmpty, !more.contains("-qaPlayerLayout") { app.launchArguments += ["-qaPlayerLayout", layout] }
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

    /// One tap on the danmaku button opens its menu, whose first row shows or hides the comments, in both sets of controls.
    @MainActor func testDanmakuTapOpensMenu() {
        for controls in ["1", "0"] {
            let app = launch(["-qaPlayerControls", "1", "-player.newControls", controls], danmaku: true)
            wait("plays") { self.position(app) > 1 }
            app.buttons["player.playPause"].tap()
            let button = app.buttons["player.danmaku"]
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            for _ in 0..<2 {
                let before = button.value as? String
                button.tap()
                let show = app.buttons["Show Danmaku"].firstMatch
                XCTAssertTrue(show.waitForExistence(timeout: 5), "controls \(controls)")
                XCTAssertTrue(app.buttons["Danmaku Settings…"].exists)
                XCTAssertEqual(button.value as? String, before, "opening the menu changes nothing")
                let shot = XCTAttachment(screenshot: app.screenshot()); shot.lifetime = .keepAlways; shot.name = "danmaku-menu-" + controls; add(shot)
                show.tap()
                wait("shown or hidden, controls \(controls)") { (button.value as? String) != before }
            }
            app.terminate()
        }
    }

    /// A layout of one's own (Sources › Player Layouts): its button asks the player and changes what shows, its seek bar
    /// moves the video, the player's own parts still work, and a broken one gives way to the standard layout.
    @MainActor func testPlayerLayoutOfOnesOwn() throws {
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("layout.js")
        try """
            export default ({ player, state }) => {
              const more = state(false);
              return VStack(
                HStack(Back(), Title(), Spacer(), Settings().glass()).topBar(),
                Spacer(), PlayPause().size(56), Spacer(),
                more.value && HStack(Speed()).glass(),
                HStack(Text(player.time), Button("ellipsis", () => more.toggle(), { label: "Extras" }).glass(), Button("star", () => player.skip(100), { label: "Far" })),
                ZStack({ align: "leading" }, Capsule().fill("#ffffff40").height(6), Capsule().fill("#ff5a5f").height(6).width(player.progress))
                  .height(44).onDrag(player.scrub),
              ).padding(16);
            };
            """.write(to: file, atomically: true, encoding: .utf8)
        let app = launch(["-qaPlayerControls", "1", "-qaPlayerLayout", file.path])
        wait("plays") { self.position(app) > 1 }
        let more = app.buttons["Extras"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["player.speed"].exists)
        XCTAssertFalse(app.otherElements["player.seek"].isHittable, "the layout has no seek bar of the player's")
        app.buttons["player.playPause"].tap()
        more.tap()
        XCTAssertTrue(app.buttons["player.speed"].waitForExistence(timeout: 3))
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.lifetime = .keepAlways; shot.name = "layout"; add(shot)
        let before = position(app)
        app.buttons["Far"].tap()
        wait("skips") { self.position(app) > before + 90 }
        // A tap in the middle of its bar goes to the middle of the ten minutes.
        let window = app.windows.firstMatch.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.midX, dy: more.frame.maxY + 8 + 22)).tap()
        wait("goes to the middle") { abs(self.position(app) - 300) < 30 }
        app.buttons["player.close"].tap()
        wait("closes") { !app.buttons["player.close"].exists }
        app.terminate()

        try "export default () => { while (true) {} }".write(to: file, atomically: true, encoding: .utf8)
        let broken = launch(["-qaPlayerControls", "1", "-qaPlayerLayout", file.path])
        XCTAssertTrue(broken.buttons["player.rotate"].waitForExistence(timeout: 5), "the standard layout shows")
        broken.buttons["player.playPause"].tap()
    }

    /// Sources › Player Layouts: a layout added by address is the one in use, also after a restart; one that doesn't work
    /// isn't added; Standard brings the usual controls back.
    @MainActor func testAddingAPlayerLayout() {
        let server = "http://127.0.0.1:\(ProcessInfo.processInfo.environment["PLAYER_PORT"] ?? "8791")"
        let page = ["-qaSection", "sites", "-qaSourcesFilter", "layouts"]
        let app = launch(page, playing: false)
        let address = app.textFields["playerLayouts.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 20))
        address.tap(); address.typeText(server + "/layout.js\n")
        let added = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Corner")).firstMatch
        XCTAssertTrue(added.waitForExistence(timeout: 10))
        XCTAssertTrue(added.isSelected)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.lifetime = .keepAlways; shot.name = "layouts"; add(shot)
        address.tap(); address.typeText(server + "/broken-layout.js\n")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "The layout wasn't added.")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(added.isSelected)
        app.terminate()

        let player = launch(["-qaPlayerControls", "1"])
        XCTAssertTrue(player.buttons["Far"].waitForExistence(timeout: 5))
        XCTAssertFalse(player.buttons["player.speed"].exists)
        player.terminate()

        let again = launch(page, playing: false)
        let standard = again.buttons["Standard"].firstMatch
        XCTAssertTrue(standard.waitForExistence(timeout: 20))
        standard.tap()
        wait("standard chosen") { standard.isSelected }
        let row = again.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Corner")).firstMatch
        row.swipeLeft()
        again.buttons["Remove"].firstMatch.tap()
        wait("removed") { !row.exists }
        again.terminate()
        XCTAssertTrue(launch(["-qaPlayerControls", "1"]).buttons["player.speed"].waitForExistence(timeout: 5))
    }

    /// A layout written in the app: typed quotes stay straight, a mistake keeps the page open with what is wrong, and once
    /// mended the layout is in the list, in use and open to change.
    @MainActor func testWritingAPlayerLayout() {
        let app = launch(["-qaSection", "sites", "-qaSourcesFilter", "layouts"], playing: false)
        let write = app.buttons["playerLayouts.write"].firstMatch
        XCTAssertTrue(write.waitForExistence(timeout: 20))
        write.tap()
        let script = app.textViews["playerLayouts.script"], save = app.buttons["playerLayouts.save"]
        XCTAssertTrue(script.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        script.tap()
        script.typeText("export const name = \"Written\"; export default () => HStack(Back(), Text(\"it's\"), Playy")
        save.tap()
        XCTAssertTrue(app.staticTexts["playerLayouts.failure"].waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.lifetime = .keepAlways; shot.name = "editor"; add(shot)
        script.typeText(XCUIKeyboardKey.delete.rawValue + "Pause())")
        save.tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Written")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        wait("in use") { row.isSelected }
        let list = XCTAttachment(screenshot: app.screenshot()); list.lifetime = .keepAlways; list.name = "layouts"; add(list)
        row.swipeLeft()
        app.buttons["Edit"].firstMatch.tap()
        XCTAssertTrue(script.waitForExistence(timeout: 5))
        XCTAssertTrue((script.value as? String)?.contains("PlayPause())") == true)
        app.buttons["Cancel"].firstMatch.tap()
        row.swipeLeft()
        app.buttons["Remove"].firstMatch.tap()
        wait("removed") { !row.exists }
    }

    @MainActor func testButtonsSeekBarAndLock() {
        let app = launch(["-qaPlayerControls", "1"])
        let play = app.buttons["player.playPause"]
        wait("plays") { self.position(app) > 1 }
        XCTAssertFalse(app.buttons["player.audio"].exists, "The single-track test clip must not offer an Audio shortcut")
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
        // The clip is wide, which Automatic turns sideways in Full Screen.
        let app = launch(["-qaPlayerControls", "1", "-qaSubscription", server + "/config.json", "-qaPage", "detail:qa-standard:1",
                          "-player.fullScreenOrientation", "portrait"], playing: false)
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

    /// Holding a tab with a page picked under Long Press Actions offers that page (#9361, #9998).
    @MainActor func testHoldingATabOffersItsPickedPage() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        // Quoted once more: an argument that starts with a brace is read as a property list, and dropped.
        let app = launch(["-tabLongPressActions", #""{\"Discover\":\"Settings\"}""#], playing: false)
        let tab = app.tabBars.buttons["Discover"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 30))
        if app.alerts.firstMatch.waitForExistence(timeout: 3) { app.alerts.firstMatch.buttons["OK"].tap() }
        tab.press(forDuration: 1.2)
        let settings = app.collectionViews.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "the picked page is offered")
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), "the page opens")
    }

    /// Holding the More tab lists its pages (#6509); a tap on one opens it. Another tab's hold does nothing.
    @MainActor func testHoldingMoreListsItsPages() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        let app = launch(playing: false)
        let more = app.tabBars.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 30))
        if app.alerts.firstMatch.waitForExistence(timeout: 3) { app.alerts.firstMatch.buttons["OK"].tap() }
        let items = app.collectionViews.buttons
        app.tabBars.buttons.element(boundBy: 0).press(forDuration: 1.2)
        XCTAssertFalse(items["Settings"].waitForExistence(timeout: 2), "only More has the menu")
        more.press(forDuration: 1.2)
        let settings = items["Settings"].firstMatch
        let shown = settings.waitForExistence(timeout: 5)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "more-menu"; shot.lifetime = .keepAlways; add(shot)
        XCTAssertTrue(shown, "the menu lists More's pages")
        XCTAssertTrue(more.exists, "the tab bar stays visible while More's menu is open")
        XCTAssertTrue(app.tabBars.buttons.element(boundBy: 0).exists, "the other tabs stay visible too")
        // Dismiss without choosing: the bar should already be showing, not blank until the animation ends (#10029).
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        XCTAssertFalse(settings.waitForExistence(timeout: 2), "tapping outside closes the menu")
        XCTAssertTrue(more.exists, "the tab bar is back as soon as the menu closes")
        more.press(forDuration: 1.2)
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "the menu lists More's pages")
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), "the page opens")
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

    /// A stream that never sends a picture: Full Screen and Back both work while it waits (#5015).
    @MainActor func testWatchPageFullScreenWhileWaiting() {
        let server = "http://127.0.0.1:" + (ProcessInfo.processInfo.environment["PLAYER_PORT"] ?? "8791")
        let app = launch(["-qaSubscription", server + "/stall-config.json", "-qaPage", "detail:qa-stream-stall:1",
                          "-watchPage.autoPlay", "0"], playing: false)
        let play = app.buttons["watch.play"], full = app.buttons["watch.fullScreen"]
        XCTAssertTrue(play.waitForExistence(timeout: 30))
        if app.alerts.firstMatch.waitForExistence(timeout: 4) { app.alerts.firstMatch.buttons["OK"].tap() }
        play.tap()
        XCTAssertTrue(full.waitForExistence(timeout: 10))
        let back = app.buttons["player.close"], episodes = app.staticTexts["Episodes"].firstMatch
        // Turning upright isn't a request to stay on the page the next time the phone turns.
        if UIDevice.current.userInterfaceIdiom == .phone {
            for _ in 0..<2 {
                XCUIDevice.shared.orientation = .landscapeLeft
                wait("turning opens full screen") { app.frame.width > app.frame.height && !episodes.exists }
                XCUIDevice.shared.orientation = .portrait
                wait("upright on the page") { app.frame.height > app.frame.width && episodes.exists && full.exists && full.isHittable }
            }
        }
        full.tap()
        wait("full screen before the first picture") { back.exists && back.isHittable && !episodes.exists }
        back.tap()
        wait("back on the page, still waiting") { episodes.exists && full.exists && full.isHittable }
    }

    /// AetherEngine forgot the speed it was given before its load: every next episode played at 1× under a menu that said
    /// 2× (#10147). The speed set in Settings starts the same way.
    @MainActor func testAetherEngineKeepsTheSpeed() {
        let server = "http://127.0.0.1:" + (ProcessInfo.processInfo.environment["PLAYER_PORT"] ?? "8791")
        let app = launch(["-qaPlayerControls", "1", "-qaSubscription", server + "/config.json", "-qaPage", "detail:qa-standard:1",
                          "-qaEngine", "aether", "-player.playbackSpeed", "2"], playing: false)
        XCTAssertTrue(app.staticTexts["Episodes"].firstMatch.waitForExistence(timeout: 30))
        if app.alerts.firstMatch.waitForExistence(timeout: 4) { app.alerts.firstMatch.buttons["OK"].tap() }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        wait("plays", 30) { self.position(app) > 2 }
        let start = Date(), from = position(app)
        Thread.sleep(forTimeInterval: 10)
        let pace = (position(app) - from) / Date().timeIntervalSince(start)
        XCTAssertGreaterThan(pace, 1.6, "plays at \(pace)x")
    }

    /// Video Info opened from the video's tags keeps these controls (#9636): before iOS 26 the previous ones took their
    /// place, which have no `player.next`, and the title's logo and the tags loaded again.
    @MainActor func testVideoInfoKeepsTheControls() {
        let server = "http://127.0.0.1:" + (ProcessInfo.processInfo.environment["PLAYER_PORT"] ?? "8791")
        let app = launch(["-qaPlayerControls", "1", "-qaSubscription", server + "/config.json", "-qaPage", "detail:qa-standard:1",
                          "-player.fullScreenOrientation", "portrait"], playing: false)
        XCTAssertTrue(app.staticTexts["Episodes"].firstMatch.waitForExistence(timeout: 30))
        if app.alerts.firstMatch.waitForExistence(timeout: 4) { app.alerts.firstMatch.buttons["OK"].tap() }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        let full = app.buttons["player.fullScreen"], next = app.buttons["player.next"]
        XCTAssertTrue(full.waitForExistence(timeout: 20))
        full.tap()
        wait("full screen") { app.buttons["player.lock"].exists && app.buttons["player.lock"].isHittable }
        XCTAssertTrue(next.exists)
        let info = app.descendants(matching: .any)["player.info"].firstMatch
        app.descendants(matching: .any)["player.badges"].firstMatch.tap()
        XCTAssertTrue(info.waitForExistence(timeout: 5), "the tags open Video Info")
        XCTAssertTrue(next.exists, "the same controls stay")
        XCTAssertTrue(next.isHittable && app.buttons["player.playPause"].isHittable, "and still take touches")
        app.descendants(matching: .any)["player.badges"].firstMatch.tap()
        wait("the tags close it") { !info.exists }
        XCTAssertTrue(next.exists)
    }

    /// The watch page's All sheet can switch away from preview cards to one row per episode (#2071).
    @MainActor func testAllEpisodesOffersListView() {
        let server = "http://127.0.0.1:" + (ProcessInfo.processInfo.environment["PLAYER_PORT"] ?? "8791")
        let app = launch(["-qaPlayerControls", "1", "-qaSubscription", server + "/config.json",
                          "-qaPage", "detail:qa-standard:1", "-qaAllEpisodes", "large"], playing: false)
        if app.alerts.firstMatch.waitForExistence(timeout: 4) { app.alerts.firstMatch.buttons["OK"].tap() }
        let layout = app.buttons["episodes.sheet.layout"]
        XCTAssertTrue(layout.waitForExistence(timeout: 45))
        // The preference belongs to the current profile and may have been used in an earlier test run.
        if layout.label == "Grid View" {
            layout.tap()
            wait("the original episode layout returns") { layout.label == "List View" }
        }
        XCTAssertEqual(layout.label, "List View")
        layout.tap()
        wait("the compact list is selected") { layout.label == "Grid View" }
        let items = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "episodes.sheet.item."))
        func visibleItems() -> [XCUIElement] {
            items.allElementsBoundByIndex.filter(\.isHittable).sorted { $0.frame.minY < $1.frame.minY }
        }
        wait("at least two episode rows appear") { visibleItems().count >= 2 }
        let rows = visibleItems()
        let first = rows[0].frame, second = rows[1].frame
        XCTAssertEqual(first.minX, second.minX, accuracy: 2)
        XCTAssertEqual(first.width, second.width, accuracy: 2)
        XCTAssertGreaterThanOrEqual(second.minY, first.maxY - 2)
        layout.tap()
        wait("the original episode layout returns") { layout.label == "List View" }
    }

    /// Choose the slide mode from the player's Picture settings (#9101), without leaving playback. Off does not
    /// change episodes; Switch Episodes plays the next or previous one, and a short slide goes nowhere.
    /// The new controls, then the standard ones.
    @MainActor func testSlideSwitchesEpisodes() {
        let server = "http://127.0.0.1:" + (ProcessInfo.processInfo.environment["PLAYER_PORT"] ?? "8791")
        for controls in ["1", "0"] {
            let app = launch(["-qaPlayerControls", "1", "-player.newControls", controls,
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
            func chooseSlideMode(_ title: String) {
                showControls()
                let gear = app.buttons["player.options"]
                wait("settings are reachable") { gear.isHittable }
                gear.tap()
                // Held sideways the panel is short: its lower rows come in as it scrolls, not before.
                XCTAssertTrue(app.buttons["player.panel.close"].waitForExistence(timeout: 5))
                let picture = app.buttons["player.panel.picture"], rows = app.otherElements["player.panel"].collectionViews.firstMatch
                for _ in 0..<4 where !(picture.exists && picture.isHittable) { rows.swipeUp(velocity: .slow) }
                XCTAssertTrue(picture.exists && picture.isHittable, "the panel has a Picture row")
                picture.tap()
                let picker = app.descendants(matching: .any)["player.panel.slide"].firstMatch
                XCTAssertTrue(picker.waitForExistence(timeout: 5))
                picker.tap()
                let option = app.buttons[title].firstMatch
                XCTAssertTrue(option.waitForExistence(timeout: 5))
                // A tap while the menu still opens is lost, and nothing under an open menu can be touched.
                let close = app.buttons["player.panel.close"]
                for _ in 0..<4 {
                    if option.exists && option.isHittable { option.tap() }
                    Thread.sleep(forTimeInterval: 1.5)
                    if close.isHittable { break }
                }
                XCTAssertTrue(close.isHittable, "the menu closes")
                close.tap()
                wait("the panel closes") { !app.buttons["player.panel.close"].exists }
            }
            // A later launch goes on at the episode watched last.
            var first = 1
            wait("an episode plays, controls \(controls)") { showControls(); first = (1...9).first(where: plays) ?? 0; return first > 0 }
            chooseSlideMode("Off")
            slide(from: 0.42, to: 0.18)
            Thread.sleep(forTimeInterval: 1)
            wait("Off does not change episode, controls \(controls)") { showControls(); return plays(first) }
            chooseSlideMode("Switch Episodes")
            slide(from: 0.4, to: 0.36)
            Thread.sleep(forTimeInterval: 1)
            wait("a short slide stays, controls \(controls)") { showControls(); return plays(first) }
            slide(from: 0.42, to: 0.18)
            wait("up plays the next episode, controls \(controls)", 20) { showControls(); return plays(first + 1) }
            slide(from: 0.18, to: 0.42)
            wait("down plays the one before, controls \(controls)", 20) { showControls(); return plays(first) }
            chooseSlideMode("Brightness and Volume")
            app.terminate()
        }
    }

    /// The channel list on a phone (#7302, #8729): held upright it opens under the picture with the groups beside the
    /// channels; held sideways it sits at the picture's side and stays open as channels are picked. With Switch Episodes,
    /// a slide up plays the next channel (#8343).
    @MainActor func testLiveChannelList() {
        let server = "http://127.0.0.1:" + (ProcessInfo.processInfo.environment["PLAYER_PORT"] ?? "8791")
        XCUIDevice.shared.orientation = .portrait
        let app = launch(["-qaSection", "live", "-qaPage", "player-live:" + server, "-player.slidesEpisodes", "1"], playing: false)
        let list = app.buttons["player.channels"].firstMatch
        func openList() {
            for _ in 0..<6 where !(list.exists && list.isHittable) {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.3)).tap()
                Thread.sleep(forTimeInterval: 1)
            }
            XCTAssertTrue(list.exists); list.tap()
        }
        func channel(_ number: Int) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Channel \(number)")).firstMatch
        }
        func plays(_ number: Int) -> Bool { channel(number).exists && channel(number).isSelected }
        let films = app.buttons["player.channels.group.Films"]
        Thread.sleep(forTimeInterval: 6)
        let turned = app.frame.width > app.frame.height
        if turned { XCUIDevice.shared.orientation = .portrait; Thread.sleep(forTimeInterval: 2) }
        openList()
        wait("the list opens on the playing channel") { films.exists && plays(5) }
        if app.frame.height > app.frame.width {
            XCTAssertGreaterThan(app.navigationBars.firstMatch.frame.minY, app.frame.height * 0.55, "The list covers the picture")
        }
        films.tap()
        wait("the group's channels") { channel(12).exists && channel(12).isHittable }
        channel(12).tap()
        wait("a pick closes the sheet") { !films.exists }
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 3)
        openList()
        let close = app.buttons["player.channels.close"]
        wait("docked") { close.exists && close.isHittable && plays(12) }
        XCTAssertGreaterThan(films.frame.minX, app.frame.width * 0.45, "The list covers the picture")
        channel(13).tap()
        wait("it stays open and marks the new channel") { close.exists && plays(13) }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        wait("a tap on the picture closes it") { !close.exists }
        Thread.sleep(forTimeInterval: 5)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.7))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.25)), withVelocity: .slow, thenHoldForDuration: 0.3)
        Thread.sleep(forTimeInterval: 4)
        openList()
        wait("a slide up played the next channel") { plays(14) }
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    /// Changing the live channel without leaving the player (#9916, #9266, #10109, #10028): the arrows beside Play, a slide
    /// sideways, and the favorites and recent channels in the channel list, which leads back to the playlist; the Live page
    /// then plays a recent channel in one tap. `PLAYER_SHOTS=<folder>` keeps pictures of the steps.
    @MainActor func testLiveChannelSwitching() {
        let server = "http://127.0.0.1:" + (ProcessInfo.processInfo.environment["PLAYER_PORT"] ?? "8791")
        func shot(_ name: String) {
            guard let folder = ProcessInfo.processInfo.environment["PLAYER_SHOTS"] else { return }
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder + "/" + name + ".png"))
        }
        let app = launch(["-qaSection", "live", "-qaSubscription", server + "/config.json", "-qaPage", "player-live:" + server, "-player.button.favorite", "1"], playing: false)
        func shown(_ id: String) -> XCUIElement {
            let button = app.buttons[id].firstMatch
            for _ in 0..<6 where !(button.exists && button.isHittable) {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.3)).tap()
                Thread.sleep(forTimeInterval: 1)
            }
            XCTAssertTrue(button.exists, id)
            return button
        }
        func channel(_ number: Int) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Channel \(number)")).firstMatch
        }
        func playing(_ number: Int, _ what: String) {
            shown("player.channels").tap()
            wait(what) { channel(number).exists && channel(number).isSelected }
        }
        func closeList() {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
            wait("the list closes") { !app.buttons["player.channels.close"].exists }
            Thread.sleep(forTimeInterval: 1)
        }
        func slide(from: Double, to: Double) {
            app.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0.4))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: to, dy: 0.42)), withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        Thread.sleep(forTimeInterval: 6)
        let ok = app.alerts.buttons["OK"]
        if ok.exists { ok.tap() }
        _ = shown("player.nextChannel"); shot("1-upright")
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 3)
        let next = shown("player.nextChannel"); shot("2-controls")
        XCTAssertTrue(app.buttons["player.previousChannel"].exists)
        XCTAssertFalse(app.buttons["player.next"].exists)
        next.tap()
        Thread.sleep(forTimeInterval: 2)
        playing(6, "Next Channel"); closeList()
        slide(from: 0.7, to: 0.35); shot("3-slid")
        Thread.sleep(forTimeInterval: 3)
        playing(7, "a slide left goes on"); closeList()
        slide(from: 0.5, to: 0.47)
        Thread.sleep(forTimeInterval: 2)
        playing(7, "a short slide goes nowhere"); closeList()
        shown("player.favorite").tap()
        Thread.sleep(forTimeInterval: 9)
        shown("player.channels").tap()
        let favorites = app.buttons["player.channels.favorites"].firstMatch
        Thread.sleep(forTimeInterval: 1); shot("4-list")
        wait("the favorites are in the list") { favorites.exists && favorites.isHittable }
        shot("4-list")
        favorites.tap()
        wait("only the favorite") { channel(7).exists && !channel(8).exists }
        shot("5-favorites")
        app.buttons["player.channels.recents"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 1); shot("6-recent")
        XCTAssertTrue(channel(7).exists)
        app.buttons["QA Live"].firstMatch.tap()
        wait("back to the playlist") { channel(8).exists }
        // A pick beside the picture leaves the list open.
        channel(8).tap()
        Thread.sleep(forTimeInterval: 9)
        favorites.tap()
        wait("the favorite") { channel(7).exists && !channel(9).exists }
        channel(7).tap()
        Thread.sleep(forTimeInterval: 2)
        // The only favorite plays, and the list still leads back.
        XCTAssertTrue(app.buttons["QA Live"].firstMatch.exists)
        shot("7-one-favorite")
        closeList()
        shown("player.close").tap()
        XCUIDevice.shared.orientation = .portrait
        let recent = app.buttons["live.recent.Channel 7"].firstMatch
        // The note about the recommended sources waits until the player has gone.
        if ok.waitForExistence(timeout: 4) { ok.tap() }
        Thread.sleep(forTimeInterval: 1); shot("8-live")
        wait("the Live page has the recent channels") { recent.exists && recent.isHittable }
        recent.tap()
        Thread.sleep(forTimeInterval: 4)
        _ = shown("player.nextChannel"); shot("9-played")
        app.terminate()
    }

    /// Selecting on the Favorites page (#8922, #8885): a tap ticks a card instead of opening it, the ticked ones go in a
    /// new folder together, and Remove takes them all off after asking. Not the player's, but its script has the server.
    @MainActor func testFavoritesSelectTogether() {
        let server = "http://127.0.0.1:" + (ProcessInfo.processInfo.environment["PLAYER_PORT"] ?? "8791")
        let app = launch(["-qaSubscription", server + "/config.json", "-qaSection", "favorites",
                          "-qaSeedFavorites", "qa-standard:1,qa-standard:2,qa-standard:3"], playing: false)
        let options = app.buttons["favorites.options"].firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 40))
        if app.alerts.firstMatch.waitForExistence(timeout: 4) { app.alerts.firstMatch.buttons["OK"].tap() }
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'favorites.select.'"))
        let menuRow = app.buttons["favorites.select"].firstMatch
        func select() {
            // The start-up notice can come late and take the tap.
            for _ in 0..<4 where !menuRow.exists {
                if app.alerts.buttons["OK"].exists { app.alerts.buttons["OK"].tap() }
                options.tap()
                _ = menuRow.waitForExistence(timeout: 3)
            }
            XCTAssertTrue(app.buttons["favorites.select"].firstMatch.waitForExistence(timeout: 5))
            app.buttons["favorites.select"].firstMatch.tap()
        }
        select()
        wait("the cards can be ticked") { cards.count == 3 }
        let folder = app.buttons["favorites.selected.folder"].firstMatch
        XCTAssertFalse(folder.isEnabled)
        cards.element(boundBy: 0).tap(); cards.element(boundBy: 1).tap()
        wait("two are ticked") { cards.element(boundBy: 0).isSelected && cards.element(boundBy: 1).isSelected && folder.isEnabled }
        folder.tap()
        XCTAssertTrue(app.buttons["New Folder\u{2026}"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["New Folder\u{2026}"].firstMatch.tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.typeText("Together")
        app.alerts.buttons["Create"].tap()
        wait("done selecting") { cards.count == 0 && options.exists }
        app.buttons["favorites.folder.Together"].firstMatch.tap()
        select()
        wait("the folder has both") { cards.count == 2 }
        app.buttons["favorites.selectAll"].firstMatch.tap()
        app.buttons["favorites.selected.remove"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Remove from Favorites"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Remove from Favorites"].firstMatch.tap()
        wait("the folder is empty") { cards.count == 0 && app.staticTexts["No Favorites in This Folder"].exists }
        app.terminate()
    }
}
#endif
