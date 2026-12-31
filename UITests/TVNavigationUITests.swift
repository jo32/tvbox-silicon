#if os(tvOS)
import XCTest

/// Apple TV navigation with the Siri Remote against Scripts/qa-server.py (Scripts/test-tv-ui.sh).
final class TVNavigationUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func browse(_ section: String, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", section, "-qaIsolatedData", "1", "-qaVersion", "99",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + extra
        app.launch()
        return app
    }

    // The sidebar can still own focus after a cold launch into a QA section.
    private func enterPage(_ app: XCUIApplication) {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        XCUIRemote.shared.press(.right)
        XCTAssertTrue(focused.exists)
    }

    func testBrowsePagesStartWithoutKeyboard() {
        for section in ["favorites", "history"] {
            let app = browse(section, extra: ["-qaResetHistory", "1"])
            let title = section == "favorites" ? "No Favorites Yet" : "No Playback History Yet"
            XCTAssertTrue(shown(title, in: app).waitForExistence(timeout: 20), section)
            XCTAssertFalse(app.searchFields.firstMatch.exists)
            XCTAssertFalse(app.buttons["browse.search"].exists)
            app.terminate()
        }
        for section in ["live", "history", "favorites", "music"] {
            let app = browse(section, extra: ["-qaSeedHistory", "qa-standard:1", "-qaSeedFavorites", "qa-standard:1"])
            let button = app.buttons[section == "music" ? "music.search" : "browse.search"]
            XCTAssertTrue(button.waitForExistence(timeout: 30), section)
            enterPage(app)
            XCTAssertFalse(button.hasFocus, section)
            if section == "history" { XCTAssertTrue(app.buttons["history.resume.1"].hasFocus) }
            if section == "music" { XCTAssertTrue(app.buttons["music.playlists"].hasFocus) }
            XCTAssertFalse(app.searchFields.firstMatch.exists, section)
            app.terminate()
        }
    }

    func testBrowseSearchRequiresSelection() {
        let app = browse("sites")
        let remote = XCUIRemote.shared
        let button = app.buttons["browse.search"]
        let field = app.searchFields.firstMatch
        let browseAll = app.buttons["sources.browseAll"]
        XCTAssertTrue(browseAll.waitForExistence(timeout: 30))
        if !browseAll.hasFocus { enterPage(app) }
        XCTAssertTrue(browseAll.hasFocus)
        remote.press(.select)
        XCTAssertTrue(button.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["sources.order.toggle"].hasFocus)
        XCTAssertFalse(field.exists)
        remote.press(.up)
        for cancel in [true, false] {
            XCTAssertTrue(button.hasFocus)
            XCTAssertFalse(field.exists)
            remote.press(.select)
            XCTAssertTrue(field.waitForExistence(timeout: 8))
            if cancel {
                remote.press(.menu)
            } else {
                let done = app.buttons["browse.search.done"]
                for _ in 0..<4 where !done.hasFocus { remote.press(.down) }
                XCTAssertTrue(done.hasFocus)
                remote.press(.select)
            }
            XCTAssertTrue(field.waitForNonExistence(timeout: 8))
            XCTAssertTrue(button.hasFocus)
        }
        remote.press(.menu)
        XCTAssertTrue(browseAll.waitForExistence(timeout: 8))
        XCTAssertFalse(field.exists)
    }

    /// Back on a video page whose details are still loading returns to the source. With nothing
    /// focusable on the page, tvOS used to hand the press to the system, which left the app.
    func testBackWhileDetailsLoadReturnsToTheSource() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "sites", "-qaPage", "open-detail:qa-stall:1", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/stall-config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-qaVersion", "99"]
        app.launch()
        let remote = XCUIRemote.shared
        let open = app.buttons["qa.open-detail"]
        XCTAssertTrue(open.waitForExistence(timeout: 60), "The QA page did not appear")
        // Focus starts in the tab sidebar on the left; move right into the page until Select opens the video.
        // The page's skeleton: the placeholder where Play will be holds focus while the details load.
        let loading = app.descendants(matching: .any)["detail.loading"]
        for _ in 0..<4 where !loading.exists {
            remote.press(.right); sleep(1)
            remote.press(.select)
            _ = loading.waitForExistence(timeout: 5)
        }
        XCTAssertTrue(loading.exists, "The video page did not open")
        sleep(3)
        remote.press(.menu)
        sleep(3)
        XCTAssertEqual(app.state, .runningForeground, "Back left the app")
        XCTAssertFalse(loading.exists, "Back did not leave the loading video page")
        XCTAssertTrue(open.waitForExistence(timeout: 10), "Back did not return to the previous page")
    }

    /// Back once a video page has given up returns to the source. When the details failed, the error card's buttons
    /// sat below the full-screen hero, and with no episodes there was no Play: nothing on the page took focus, and
    /// Back did nothing.
    func testBackAfterDetailsFailReturnsToTheSource() throws { try backAfterTheVideoPageGivesUp(source: "qa-broken", focused: "detail.retry") }
    func testBackFromAVideoWithoutEpisodesReturnsToTheSource() throws { try backAfterTheVideoPageGivesUp(source: "qa-no-episodes", focused: "detail.goBack") }

    private func backAfterTheVideoPageGivesUp(source: String, focused identifier: String) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "sites", "-qaPage", "open-detail:\(source):1", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/stall-config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-qaVersion", "99"]
        app.launch()
        let remote = XCUIRemote.shared
        let open = app.buttons["qa.open-detail"]
        XCTAssertTrue(open.waitForExistence(timeout: 60), "The QA page did not appear")
        let action = app.buttons[identifier]
        for _ in 0..<4 where !action.exists {
            remote.press(.right); sleep(1)
            remote.press(.select)
            _ = action.waitForExistence(timeout: 10)
        }
        XCTAssertTrue(action.exists, "The video page did not offer \(identifier)")
        sleep(2)
        XCTAssertTrue(action.hasFocus, "\(identifier) did not take focus")
        remote.press(.menu)
        sleep(3)
        XCTAssertEqual(app.state, .runningForeground, "Back left the app")
        XCTAssertTrue(open.waitForExistence(timeout: 10), "Back did not return to the previous page")
    }

    /// Back while a live stream is still loading closes the player. AVKit's player kept the press to itself
    /// until the picture started, so a stream that never loaded could only be left by quitting the app (#22).
    func testBackWhileLiveLoadsClosesThePlayer() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "live", "-qaPage", "player-stall", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/stall-config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let waiting = app.descendants(matching: .any)["player.waiting"]
        XCTAssertTrue(waiting.waitForExistence(timeout: 60), "The player did not open")
        sleep(3)
        XCUIRemote.shared.press(.menu)
        sleep(3)
        XCTAssertEqual(app.state, .runningForeground, "Back left the app")
        XCTAssertFalse(waiting.exists, "Back did not close the loading player")
        XCTAssertFalse(app.staticTexts["Can't play this right now"].exists, "The stream failed before Back was pressed")
    }

    /// Back still closes a loading episode once the transport bar has taken focus: it shows the episode
    /// buttons, focus moves onto one, and AVKit then kept the press to itself until the picture started.
    /// Select over a playing live channel opens the channel list on the channel playing (#8742, #6686); moving left goes to
    /// its group, another group shows its channels, and a pick plays it. Back closes the list and keeps the player, and
    /// up and down still change channel.
    func testSelectOpensTheLiveChannelList() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "live", "-qaPage", "player-live:http://127.0.0.1:8776", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/stall-config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        func row(_ number: Int) -> XCUIElement { app.buttons["live.list.Channel \(number)"] }
        // The clicks are offered once the picture shows and AVKit's bar has gone.
        sleep(20)
        remote.press(.select)
        XCTAssertTrue(row(5).waitForExistence(timeout: 8), "Select did not open the channel list")
        sleep(1)
        XCTAssertTrue(row(5).hasFocus, "The list did not open on the channel playing")
        remote.press(.menu); sleep(2)
        XCTAssertFalse(row(5).exists, "Back did not close the list")
        remote.press(.down); sleep(8)
        remote.press(.select)
        XCTAssertTrue(row(6).waitForExistence(timeout: 8))
        sleep(1)
        XCTAssertTrue(row(6).hasFocus, "Down did not change the channel")
        remote.press(.left); sleep(1)
        XCTAssertTrue(app.buttons["News"].hasFocus, "Left did not go to the channel's group")
        remote.press(.down); sleep(1)
        XCTAssertTrue(row(11).waitForExistence(timeout: 5), "The next group did not show its channels")
        remote.press(.right); sleep(1)
        remote.press(.select); sleep(8)
        XCTAssertFalse(row(11).exists, "Picking a channel did not close the list")
        remote.press(.select)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'live.list.Channel 1' AND isSelected == true")).firstMatch
            .waitForExistence(timeout: 8), "The picked channel is not playing")
        // The recent channels stand above the groups (#10109, #10028), and the groups stay while one of them plays.
        let recent = app.buttons["Recent"]
        remote.press(.left); sleep(1)
        for _ in 0..<5 where !recent.hasFocus { remote.press(.up); sleep(1) }
        XCTAssertTrue(recent.hasFocus, "The recent channels are not above the groups")
        sleep(1)
        if let folder = ProcessInfo.processInfo.environment["PLAYER_SHOTS"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder + "/tv-recent.png"))
        }
        XCTAssertTrue(row(6).exists, "A channel watched before is not in the recent channels")
        XCTAssertFalse(row(1).exists)
        remote.press(.right); sleep(1)
        for _ in 0..<3 where !row(6).hasFocus { remote.press(.down); sleep(1) }
        remote.press(.select); sleep(8)
        remote.press(.select)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'live.list.Channel 6' AND isSelected == true")).firstMatch
            .waitForExistence(timeout: 8), "The recent channel is not playing")
        XCTAssertTrue(app.buttons["News"].exists, "The playlist's groups went away")
    }

    func testBackWhileAnEpisodeLoadsClosesThePlayerFromTheTransportBar() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "sites", "-qaPage", "play-source:qa-stream-stall", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/stall-config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-qaVersion", "99"]
        app.launch()
        let waiting = app.descendants(matching: .any)["player.waiting"]
        XCTAssertTrue(waiting.waitForExistence(timeout: 60), "The player did not open")
        sleep(3)
        let remote = XCUIRemote.shared
        remote.press(.select)
        sleep(2)
        remote.press(.down)
        sleep(2)
        remote.press(.menu)
        sleep(3)
        XCTAssertEqual(app.state, .runningForeground, "Back left the app")
        XCTAssertFalse(waiting.exists, "Back did not close the loading player")
        XCTAssertFalse(app.staticTexts["Can't play this right now"].exists, "The stream failed before Back was pressed")
    }

    /// Back with the picture bare closes the player at once while Press Back Twice to Stop is off. The player answers
    /// AVKit's question before it closes, and closes itself: AVKit's own close left it on screen.
    func testBackClosesThePlayingPicture() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "home", "-qaPlayURL", "http://127.0.0.1:8776/clip.mp4", "-qaIsolatedData", "1",
                               "-qaPlaybackProbe", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-qaVersion", "99"]
        app.launch()
        let waiting = app.descendants(matching: .any)["player.waiting"]
        let player = app.descendants(matching: .any)["player.qa.position"]
        _ = waiting.waitForExistence(timeout: 15)
        for _ in 0..<30 where waiting.exists { sleep(1) }
        sleep(6)
        XCTAssertTrue(player.exists, "The player is not open")
        XCUIRemote.shared.press(.menu)
        sleep(3)
        XCTAssertFalse(app.descendants(matching: .any)["player.backAgain"].exists)
        XCTAssertFalse(player.exists, "Back did not close the player")
        XCTAssertEqual(app.state, .runningForeground, "Back left the app")
    }

    /// Press Back Twice to Stop (#1907, #2456): with the picture bare, the first Back only says so; a Back that hides
    /// the transport bar does just that; a second Back soon after the first closes the player.
    func testBackTwiceToStopKeepsTheFirstBack() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "home", "-qaPlayURL", "http://127.0.0.1:8776/clip.mp4", "-qaIsolatedData", "1",
                               "-tv.backTwiceToStop", "YES", "-qaPlaybackProbe", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-qaVersion", "99"]
        app.launch()
        let remote = XCUIRemote.shared
        func snap(_ name: String) { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot) }
        let waiting = app.descendants(matching: .any)["player.waiting"]
        let hint = app.descendants(matching: .any)["player.backAgain"]
        // In the player only (`-qaPlaybackProbe`): gone once it closes.
        let player = app.descendants(matching: .any)["player.qa.position"]
        _ = waiting.waitForExistence(timeout: 15)
        for _ in 0..<30 where waiting.exists { sleep(1) }
        // The transport bar shows as the picture starts; let it go.
        sleep(6)
        snap("before-back")
        XCTAssertTrue(player.exists, "The player is not open")
        remote.press(.menu)
        let said = hint.waitForExistence(timeout: 2)
        snap("first-back")
        XCTAssertTrue(said, "The first Back did not say a second one stops (player open: \(player.exists))")
        XCTAssertTrue(player.exists, "The first Back closed the player")
        // Past the window, the next Back only says it again.
        sleep(4)
        XCTAssertFalse(hint.exists, "The note stayed")
        let bar = app.descendants(matching: .any)["player.qa.bar"]
        func expect(_ element: XCUIElement, _ value: String) {
            if element.value as? String == value { return }
            let match = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
            XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 2), .completed)
        }
        // With the controls up, Back goes from a button to the timeline, then hides them, and none of that counts (#7558).
        remote.press(.select)
        expect(bar, "true")
        remote.press(.up)
        let button = app.cells.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 2))
        remote.press(.menu)
        XCTAssertTrue(button.waitForNonExistence(timeout: 2))
        expect(bar, "true")
        XCTAssertFalse(hint.exists)
        remote.press(.menu)
        expect(bar, "false")
        snap("bar-back")
        XCTAssertFalse(hint.exists, "Hiding the bar counted toward stopping")
        XCTAssertTrue(player.exists)
        // That Select paused, as AVKit has it. Playing again, the next one brings the controls up too.
        remote.press(.playPause)
        expect(app.descendants(matching: .any)["player.qa.paused"], "false")
        sleep(6)
        expect(bar, "false")
        // Opening controls between two Back presses must cancel the first one.
        remote.press(.menu)
        XCTAssertTrue(hint.waitForExistence(timeout: 2))
        remote.press(.select)
        // Wait for the hint's fade, but press Back before AVKit auto-hides the controls.
        usleep(350_000)
        XCTAssertFalse(hint.exists)
        XCTAssertEqual(bar.value as? String, "true")
        remote.press(.menu)
        expect(bar, "false")
        XCTAssertFalse(hint.exists)
        remote.press(.menu)
        XCTAssertTrue(hint.waitForExistence(timeout: 2))
        remote.press(.menu); sleep(3)
        snap("second-back")
        XCTAssertFalse(hint.exists)
        XCTAssertEqual(app.state, .runningForeground, "Back left the app")
        XCTAssertFalse(player.exists, "The second Back did not close the player")
    }

    /// Subtitle Files lists files only; it says where the video's own subtitles are, which people looked for here (#1524).
    func testSubtitleFilesSaysWhereTheVideosOwnSubtitlesAre() throws {
        let app = XCUIApplication()
        // A stream with subtitle tracks of its own, served on port 8777 (an HLS stream from the remuxer, say); the plain QA
        // clip has none, and then there is no note.
        let stream = "http://127.0.0.1:8777/master.m3u8"
        guard (try? Data(contentsOf: URL(string: stream)!)) != nil else { throw XCTSkip("Serve a stream with subtitle tracks at \(stream)") }
        app.launchArguments = ["-qaSection", "home", "-qaPlayURL", stream, "-qaIsolatedData", "1",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        func focus() -> String { focused.exists ? focused.label : "none" }
        func snap(_ name: String) { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot) }
        let waiting = app.descendants(matching: .any)["player.waiting"]
        _ = waiting.waitForExistence(timeout: 15)
        for _ in 0..<30 where waiting.exists { sleep(1) }
        sleep(2)
        // The bar's buttons are above the timeline: Up reaches them, Right walks along them.
        remote.press(.up); sleep(2)
        var trail = [focus()]
        for _ in 0..<12 where !focus().hasPrefix("Subtitle Files") { remote.press(.right); sleep(1); trail.append(focus()) }
        snap("bar")
        XCTAssertTrue(focus().hasPrefix("Subtitle Files"), "Subtitle Files was not reached: \(trail)")
        remote.press(.select); sleep(2)
        snap("subtitle-files")
        let note = "The video's own subtitles are under the speech bubble button."
        XCTAssertTrue(app.descendants(matching: .any)[note].exists || app.staticTexts.containing(NSPredicate(format: "label == %@", note)).count > 0,
                      "The note is missing")
    }

    /// Subtitle Style in the transport bar changes the look on the playing video (#3734, #3560): it used to open
    /// Settings' editor over the player, which took the player off screen, so the video stopped and loaded again.
    func testSubtitleStyleChangesWithoutReloading() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "home", "-qaPlayURL", "http://127.0.0.1:8776/clip.mp4", "-qaIsolatedData", "1",
                               "-autoPlayNextEpisode", "NO", "-qaPlaybackProbe", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        func focus() -> String { focused.exists ? focused.label : "none" }
        func snap(_ name: String) { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot) }
        let waiting = app.descendants(matching: .any)["player.waiting"]
        let player = app.descendants(matching: .any)["player.qa.position"]
        _ = waiting.waitForExistence(timeout: 15)
        for _ in 0..<30 where waiting.exists { sleep(1) }
        sleep(1)
        remote.press(.up); sleep(2)
        var trail = [focus()]
        for _ in 0..<16 where !focus().hasPrefix("Subtitle Style") { remote.press(.right); sleep(1); trail.append(focus()) }
        snap("bar")
        XCTAssertTrue(focus().hasPrefix("Subtitle Style"), "Subtitle Style was not reached: \(trail)")
        remote.press(.select); sleep(2)
        snap("menu")
        trail = [focus()]
        for _ in 0..<6 where !focus().hasPrefix("Size") { remote.press(.down); sleep(1); trail.append(focus()) }
        XCTAssertTrue(focus().hasPrefix("Size"), "Size was not reached: \(trail)")
        remote.press(.select); sleep(2)
        trail = [focus()]
        for _ in 0..<10 where !focus().hasPrefix("160%") { remote.press(.down); sleep(1); trail.append(focus()) }
        snap("sizes")
        XCTAssertTrue(focus().hasPrefix("160%"), "160% was not reached: \(trail)")
        let before = Double(player.value as? String ?? "") ?? -1
        remote.press(.select)
        // The player stays: no waiting screen, and the position keeps going on from where it was.
        var reloaded = false
        for _ in 0..<6 { if waiting.exists || !player.exists { reloaded = true }; sleep(1) }
        snap("after")
        let after = Double(player.value as? String ?? "") ?? -1
        XCTAssertFalse(reloaded, "The video loaded again")
        XCTAssertGreaterThan(after, before, "Playback did not go on (\(before) -> \(after))")
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// A danmaku server's page with two or more servers: the remote reaches Move to Top, Move Up and Remove (#3644,
    /// #3973). The whole page used to be one focusable view around its rows, so none of them could be selected.
    func testDanmakuServerPageRowsTakeFocus() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "settings", "-qaPage", "danmaku-style", "-qaIsolatedData", "1",
                               "-danmakuServers", "(\"https://one.example\", \"https://two.example\", \"https://three.example\")",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        func focus() -> String { focused.exists ? focused.label : "none" }
        func snap(_ name: String) { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot) }
        sleep(4)
        // A notice about a newer version can cover the page at launch, with its OK in focus.
        if app.buttons["OK"].exists { remote.press(.select); sleep(2) }
        var trail = [focus()]
        for _ in 0..<30 where !focus().hasPrefix("Danmaku Servers") { remote.press(.down); sleep(1); trail.append(focus()) }
        XCTAssertTrue(focus().hasPrefix("Danmaku Servers"), "Danmaku Servers was not reached: \(trail)")
        remote.press(.select); sleep(2)
        trail = [focus()]
        for _ in 0..<8 where !focus().contains("three.example") { remote.press(.down); sleep(1); trail.append(focus()) }
        snap("servers")
        XCTAssertTrue(focus().contains("three.example"), "The third server was not reached: \(trail)")
        remote.press(.select); sleep(2)
        let first = focus()
        snap("server page")
        XCTAssertTrue(first.hasPrefix("Move to Top"), "Focus is not on Move to Top: \(first)")
        remote.press(.down); sleep(1)
        let second = focus()
        remote.press(.down); sleep(1)
        let third = focus()
        snap("remove focused")
        XCTAssertTrue(second.hasPrefix("Move Up"), "Down from Move to Top did not reach Move Up: \(second)")
        XCTAssertTrue(third.hasPrefix("Remove"), "Down from Move Up did not reach Remove: \(third)")
        // Back still goes back, not out of the app.
        remote.press(.menu); sleep(2)
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(focus().contains("three.example"), "Back did not return to the servers: \(focus())")
    }

    /// A source page searches from the remote: the search keyboard has no return key, so a Search
    /// button below it runs the query that was typed, and typing alone does not search.
    func testSourcePageSearchesWithTheSearchButton() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "sites", "-qaPage", "site:qa-standard", "-qaSearchDraft", "hello", "-qaVersion", "99", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        XCTAssertTrue(shown("测试影片 01", in: app).waitForExistence(timeout: 60), "The source page did not load")
        // `-qaSearchDraft` stands in for typing (UI tests cannot type into the tvOS search keyboard).
        let submit = app.buttons["site.search.submit"]
        XCTAssertTrue(submit.waitForExistence(timeout: 10), "A typed query did not show the Search button")
        XCTAssertFalse(shown("hello 01", in: app).exists, "The search ran before it was submitted")
        XCTAssertFalse(app.searchFields.firstMatch.exists)
        enterPage(app)
        for _ in 0..<4 where !submit.hasFocus { remote.press(.up) }
        if app.buttons["browse.search"].hasFocus { remote.press(.down) }
        XCTAssertTrue(submit.hasFocus)
        remote.press(.select)
        XCTAssertTrue(shown("hello 01", in: app).waitForExistence(timeout: 20), "Pressing Search did not show results")
        XCTAssertFalse(submit.exists, "The Search button stayed after its query ran")
    }
    /// A video with several sources and one file each: the rail ends above Play, so Right from the
    /// Play row once found nothing and the source chips were unreachable with the remote.
    func testRemoteReachesTheSourceChips() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "sites", "-qaPage", "open-detail:qa-standard:drive", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let open = app.buttons["qa.open-detail"]
        XCTAssertTrue(open.waitForExistence(timeout: 60), "The QA page did not appear")
        let chips = ["夸父原1", "夸父智1", "嘟嘟无限2"].map { app.buttons[$0] }
        let second = chips[1]
        for _ in 0..<4 where !second.exists {
            remote.press(.right); sleep(1); remote.press(.select)
            _ = second.waitForExistence(timeout: 8)
        }
        XCTAssertTrue(second.exists, "The video page did not open")
        sleep(2)
        // Play takes focus once the details load; Download is under it, as on the Bilibili page, and the episodes are
        // under the hero.
        XCTAssertTrue(app.buttons["Play"].hasFocus, "Play did not take focus when the details loaded")
        let file = app.buttons["[18.35GB] 玩-居-宗 01.mkv"]
        remote.press(.down); sleep(1)
        XCTAssertTrue(app.buttons["detail.download"].hasFocus || app.buttons["detail.favorite"].hasFocus, "Down from Play did not reach Download or Favorite")
        // The rows under the hero are lazy: the file's row exists only once it is on screen.
        func inRail() -> Bool { (file.exists && file.hasFocus) || chips.contains { $0.exists && $0.hasFocus } }
        for _ in 0..<4 where !inRail() { remote.press(.down); sleep(1) }
        XCTAssertTrue(inRail(), "Down from Download did not reach the episode rail")
        if file.exists && file.hasFocus { remote.press(.up); sleep(1) }
        XCTAssertTrue(chips.contains { $0.hasFocus }, "Up from the file did not reach the source chips")
        for _ in 0..<3 where !second.hasFocus {
            remote.press(chips[0].hasFocus ? .right : .left); sleep(1)
        }
        remote.press(.select); sleep(1)
        XCTAssertTrue(second.isSelected, "Select did not switch the source")
        // Left from the chips goes back to the left column.
        for _ in 0..<3 where chips.contains(where: { $0.hasFocus }) { remote.press(.left); sleep(1) }
        XCTAssertFalse(chips.contains { $0.hasFocus } || file.hasFocus, "Left did not leave the episode rail")
    }
    /// The Bilibili source's home rows are Discover's: Left from a row's first cover opens See All, which lists the row
    /// (the home's rows give way to it).
    func testBilibiliRowSeeAllOpensFromTheLeft() throws {
        let app = XCUIApplication()
        // A version no release is newer than: the What's New screen would cover the page.
        app.launchArguments = ["-qaSection", "sites", "-qaPage", "site:builtin.bilibili", "-qaIsolatedData", "1", "-qaVersion", "99",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        func snap(_ name: String) { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot) }
        // See All is a hidden sliver until Left reveals it: wait for the rows.
        let mores = app.buttons.matching(identifier: "watchnow.more")
        let popular = app.staticTexts["Popular"]
        XCTAssertTrue(popular.waitForExistence(timeout: 90), "The home has no Popular row")
        sleep(3)
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        // Focus starts in the tab sidebar: Right into the page, then Down past the sign-in card and
        // the chips to a cover, taller than any control.
        remote.press(.right); sleep(2)
        for _ in 0..<8 where !(focused.exists && focused.frame.height > 150) { remote.press(.down); sleep(1) }
        XCTAssertTrue(focused.frame.height > 150, "Down did not reach a row of covers: \(focused.identifier) \(focused.frame)")
        snap("cover")
        let seeAll = mores.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        for _ in 0..<4 where !seeAll.exists { remote.press(.left); sleep(1) }
        snap("see all")
        XCTAssertTrue(seeAll.exists, "Left from the row's first cover did not reach See All")
        remote.press(.select); sleep(5)
        snap("listed")
        XCTAssertFalse(popular.exists, "See All did not open the row's list")
    }

    /// The address row on Add Subscription opens its alert and the app keeps answering the remote. On tvOS 27 any
    /// alert or sheet over a page pushed in a tab froze the app: `openRoute` was a new closure on every update, so
    /// the stack never settled (#272).
    func testAddSubscriptionAddressOpensWithoutFreezing() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "settings", "-qaIsolatedData", "1",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let add = app.buttons["Add Subscription"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 60), "Settings did not appear")
        sleep(3)
        // A notice about a newer version can cover the page at launch, with its OK in focus.
        if app.buttons["OK"].exists { remote.press(.select); sleep(2) }
        remote.press(.right); sleep(1)
        for _ in 0..<20 where !add.hasFocus { remote.press(.down); usleep(600_000) }
        XCTAssertTrue(add.hasFocus, "Add Subscription did not take focus")
        remote.press(.select)
        let address = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Subscription URL'")).firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 10), "Add Subscription did not open")
        sleep(2)
        for _ in 0..<4 where !address.hasFocus { remote.press(.up); usleep(600_000) }
        remote.press(.select)
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 10), "The address alert did not appear")
        remote.press(.menu); sleep(2)
        XCTAssertFalse(app.alerts.firstMatch.exists, "Back did not close the address alert")
        XCTAssertTrue(address.exists, "Back from the alert left Add Subscription")
        remote.press(.menu); sleep(2)
        XCTAssertTrue(add.waitForExistence(timeout: 10), "Back did not return to Settings")
        XCTAssertEqual(app.state, .runningForeground)
    }
    /// A typed address stays when the alert closes by anything but Cancel. tvOS 18 also shows the alert's text field
    /// as a button under it, the first one Down reaches; selecting it closed the alert and dropped the address (#291).
    func testAddSubscriptionKeepsTheTypedAddress() throws {
        let typed = "http://127.0.0.1:8776/config.json"
        let app = XCUIApplication()
        // On tvOS 18, XCTest's runtime-issue hook crashed the app on a UIKit log fault when the text field took focus.
        app.launchEnvironment = ["OS_ACTIVITY_MODE": "disable"]
        app.launchArguments = ["-qaSection", "settings", "-qaIsolatedData", "1",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let add = app.buttons["Add Subscription"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 60), "Settings did not appear")
        sleep(3)
        if app.buttons["OK"].exists { remote.press(.select); sleep(2) }
        remote.press(.right); sleep(1)
        for _ in 0..<20 where !add.hasFocus { remote.press(.down); usleep(600_000) }
        remote.press(.select)
        let address = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Subscription URL'")).firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 10), "Add Subscription did not open")
        sleep(2)
        for _ in 0..<4 where !address.hasFocus { remote.press(.up); usleep(600_000) }
        remote.press(.select)
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "The address alert did not appear")
        sleep(1)
        // Select opens the keyboard on the focused text field; Menu returns to the alert with the text kept.
        remote.press(.select); sleep(3)
        app.typeText(typed); sleep(1)
        remote.press(.menu); sleep(2)
        XCTAssertTrue(alert.exists, "Leaving the keyboard closed the alert")
        let fieldButton = alert.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Subscription URL'")).firstMatch
        let close = fieldButton.exists ? fieldButton : alert.buttons["Done"].firstMatch
        for _ in 0..<3 where !close.hasFocus { remote.press(.down); usleep(700_000) }
        for _ in 0..<2 where !close.hasFocus { remote.press(.right); usleep(700_000) }
        XCTAssertTrue(close.hasFocus, "\(close.label) did not take focus")
        remote.press(.select); sleep(2)
        XCTAssertFalse(alert.exists, "\(close.label) did not close the alert")
        XCTAssertTrue(address.label.hasSuffix(typed), "The typed address was not kept: \(address.label)")
    }
    func testBackFromSettingsQRCodeRestoresNavigation() throws {
        let app = browse("settings", extra: ["-qaResetHistory", "1", "-qaSeedHistory", "qa-standard:1"])
        let remote = XCUIRemote.shared
        let group = app.buttons["Telegram Group"].firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 20))
        remote.press(.right)
        for _ in 0..<8 where !group.hasFocus { remote.press(.down); usleep(500_000) }
        XCTAssertTrue(group.hasFocus)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Scan with your iPhone to join the group."].waitForExistence(timeout: 10))
        sleep(1)
        remote.press(.menu); sleep(2)
        XCTAssertTrue(group.hasFocus)
        remote.press(.menu); sleep(2)
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        XCTAssertTrue(focused.staticTexts["Settings"].exists)
        remote.press(.menu); sleep(2)
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(app.buttons["home.upNext.resume"].waitForExistence(timeout: 10))
    }

    func testBackFromEmptyPageOverWatchNow() throws {
        let app = browse("home", extra: ["-qaPage", "open-empty"])
        let remote = XCUIRemote.shared
        let open = app.buttons["Open empty page"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        for _ in 0..<3 where !open.hasFocus { remote.press(.right); sleep(1) }
        XCTAssertTrue(open.hasFocus)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Empty page"].waitForExistence(timeout: 10))
        sleep(2)
        remote.press(.menu); sleep(2)
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(open.waitForExistence(timeout: 5))
    }

    /// Back after a pushed page's focused control is removed returns one level instead of
    /// leaving the app (#11357): the page had focus, then nothing did.
    func testBackAfterFocusedControlVanishes() throws {
        let app = browse("home", extra: ["-qaPage", "open-vanishing"])
        let remote = XCUIRemote.shared
        let open = app.buttons["Open vanishing page"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        for _ in 0..<3 where !open.hasFocus { remote.press(.right); sleep(1) }
        XCTAssertTrue(open.hasFocus)
        remote.press(.select)
        let remove = app.buttons["Remove this button"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        for _ in 0..<3 where !remove.hasFocus { remote.press(.right); sleep(1) }
        XCTAssertTrue(remove.hasFocus)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Vanishing page"].waitForExistence(timeout: 10))
        sleep(2)
        remote.press(.menu); sleep(2)
        XCTAssertEqual(app.state, .runningForeground, "Back left the app")
        XCTAssertTrue(open.waitForExistence(timeout: 5), "Back did not return one level")
    }

    /// Back on a title's page opened with Up Next's Show Details returns to Watch Now.
    func testBackFromUpNextDetailsReturnsToWatchNow() throws {
        let app = launchWatchNowWithHistory()
        let remote = XCUIRemote.shared
        let details = app.buttons["home.upNext.details"]
        XCTAssertTrue(details.waitForExistence(timeout: 60), "Up Next did not appear")
        sleep(3)
        for _ in 0..<4 where !details.hasFocus { remote.press(.right); sleep(1) }
        XCTAssertTrue(details.hasFocus, "Show Details did not take focus")
        remote.press(.select)
        try backFromDetails(app, to: details)
    }

    /// Back on a title's page opened from a Continue Watching card's menu returns to Watch Now.
    func testBackFromContinueWatchingDetailsReturnsToWatchNow() throws {
        let app = launchWatchNowWithHistory()
        let remote = XCUIRemote.shared
        let card = app.buttons["history.resume.1"]
        XCTAssertTrue(card.waitForExistence(timeout: 60), "Continue Watching did not appear")
        sleep(3)
        // Focus starts in the tab sidebar: Right into Up Next, then Down to the row.
        let resume = app.buttons["home.upNext.resume"]
        for _ in 0..<4 where !resume.hasFocus { remote.press(.right); sleep(1) }
        for _ in 0..<4 where !card.hasFocus { remote.press(.down); sleep(1) }
        XCTAssertTrue(card.hasFocus, "The card did not take focus")
        remote.press(.select, forDuration: 1.5)
        let show = app.buttons["Show Details"]
        XCTAssertTrue(show.waitForExistence(timeout: 5), "The card's menu did not open")
        for _ in 0..<3 where !show.hasFocus { remote.press(.up); usleep(700_000) }
        remote.press(.select)
        try backFromDetails(app, to: card)
    }

    private func launchWatchNowWithHistory() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "home", "-qaIsolatedData", "1", "-qaResetHistory", "1", "-qaSeedHistory", "qa-standard:1",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-qaVersion", "99"]
        app.launch()
        return app
    }

    private func backFromDetails(_ app: XCUIApplication, to origin: XCUIElement) throws {
        let favorite = app.buttons["detail.favorite"]
        XCTAssertTrue(favorite.waitForExistence(timeout: 30), "The title's page did not open")
        sleep(3)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.lifetime = .keepAlways; add(shot)
        XCUIRemote.shared.press(.menu)
        sleep(3)
        XCTAssertEqual(app.state, .runningForeground, "Back left the app")
        XCTAssertFalse(favorite.exists, "Back did not leave the title's page")
        XCTAssertTrue(origin.waitForExistence(timeout: 10) && origin.isHittable, "Back did not return to Watch Now")
    }

    /// Down from the download queue reaches the finished episodes under it while other episodes are still downloading.
    func testRemoteReachesDownloadedEpisodesWhileOthersDownload() throws {
        let app = XCUIApplication()
        // Episodes 1 and 2 arrive at once, 3 and 4 take minutes (Scripts/qa-server.py).
        app.launchArguments = ["-qaSection", "downloads", "-qaIsolatedData", "1", "-qaDownload", "qa-downloads:1:4", "-downloadsSimultaneous", "4",
                               "-qaSubscription", "http://127.0.0.1:8776/downloads-config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        // What's New covers the page on a fresh install.
        if app.buttons["OK"].waitForExistence(timeout: 20) { remote.press(.select); sleep(2) }
        let episodes = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play 第'"))
        XCTAssertTrue(app.buttons["Pause"].firstMatch.waitForExistence(timeout: 60), "Nothing was downloading")
        // Episodes 1 and 2 finish in a moment. Below a queue as tall as the screen, a lazy list never built them.
        sleep(10)
        XCTAssertTrue(app.buttons["Pause"].firstMatch.exists, "Nothing was still downloading")
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        remote.press(.right); sleep(1)
        var trail: [String] = []
        for _ in 0..<14 where !episodes.allElementsBoundByIndex.contains(where: { $0.hasFocus }) {
            trail.append(focused.exists ? focused.label : "-")
            remote.press(.down); usleep(800_000)
        }
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.lifetime = .keepAlways; add(shot)
        XCTAssertTrue(episodes.allElementsBoundByIndex.contains(where: { $0.hasFocus }),
                      "Down never reached the downloaded episodes; focus went \(trail.joined(separator: " > "))")
    }

    /// Down from the storage card reaches a show when fewer are cached than fit in a row (#1324). It moved to the sort
    /// buttons at the right and stopped there, with no show under them; Up still goes back the same way.
    func testRemoteReachesASingleCachedShow() throws {
        let app = XCUIApplication()
        // Episode 1 arrives at once (Scripts/qa-server.py): one film, one card at the left.
        app.launchArguments = ["-qaSection", "downloads", "-qaIsolatedData", "1", "-qaDownload", "qa-downloads:1:1",
                               "-qaSubscription", "http://127.0.0.1:8776/downloads-config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        if app.buttons["OK"].waitForExistence(timeout: 20) { remote.press(.select); sleep(2) }
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play '")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 60), "The episode was never cached")
        sleep(3)
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        remote.press(.right); sleep(1)
        var trail: [String] = []
        for _ in 0..<4 where !card.hasFocus {
            remote.press(.down); usleep(800_000)
            trail.append(focused.exists ? focused.label : "-")
        }
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.lifetime = .keepAlways; add(shot)
        XCTAssertTrue(card.hasFocus, "Down never reached the cached show; focus went \(trail.joined(separator: " > "))")
        // Up goes to the sort buttons above the shows, then to the storage card.
        let top = card.frame.minY
        remote.press(.up); sleep(1)
        XCTAssertTrue(!card.hasFocus && focused.frame.maxY <= top && !focused.label.hasPrefix("Storage"),
                      "Up from the show did not reach the sort buttons: \(focused.label)")
        remote.press(.up); sleep(1)
        XCTAssertTrue(focused.label.hasPrefix("Storage"), "Up from the sort buttons did not reach the storage card: \(focused.label)")
    }

    /// Delete All on Apple TV asks for a second press instead of a dialog, which hangs a pushed tvOS page (#272). Moving
    /// off the button takes the question back; the second press empties the cache (#1704).
    func testDeleteAllAsksForASecondPress() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "downloads", "-qaIsolatedData", "1", "-qaDownload", "qa-downloads:1:1",
                               "-qaSubscription", "http://127.0.0.1:8776/downloads-config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        if app.buttons["OK"].waitForExistence(timeout: 20) { remote.press(.select); sleep(2) }
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play '")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 60), "The episode was never cached")
        sleep(3)
        let deleteAll = app.buttons["downloads.deleteAll"]
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        remote.press(.right); sleep(1)
        for _ in 0..<4 where !card.hasFocus { remote.press(.down); usleep(800_000) }
        XCTAssertTrue(card.hasFocus, "Down never reached the cached show")
        // Up to the header's buttons, then right to Delete All, the last of them.
        remote.press(.up); sleep(1)
        var trail: [String] = []
        for _ in 0..<4 where !deleteAll.hasFocus {
            trail.append(focused.exists ? focused.label : "-")
            remote.press(.right); usleep(800_000)
        }
        XCTAssertTrue(deleteAll.hasFocus, "Right along the header never reached Delete All; focus went \(trail.joined(separator: " > "))")
        XCTAssertEqual(deleteAll.label, "Delete All")
        remote.press(.select); sleep(1)
        XCTAssertEqual(deleteAll.label, "Press Again to Delete All", "The first press did not ask again")
        XCTAssertTrue(card.exists, "The first press already deleted the show")
        let asking = XCTAttachment(screenshot: app.screenshot()); asking.lifetime = .keepAlways; add(asking)
        remote.press(.left); sleep(1)
        remote.press(.right); sleep(1)
        XCTAssertTrue(deleteAll.hasFocus, "Right did not come back to Delete All")
        XCTAssertEqual(deleteAll.label, "Delete All", "Moving off the button did not take the question back")
        remote.press(.select); sleep(1)
        remote.press(.select); sleep(3)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.lifetime = .keepAlways; add(shot)
        XCTAssertFalse(card.exists, "The second press did not delete the cached show")
    }

    /// Up from anywhere in Global Search's results reaches the search field beside the sidebar button. The field was
    /// 560 points wide at the left, nothing sat above most of the results, and once a search had run the field could
    /// not be reached to search again.
    func testUpFromSearchResultsReachesTheSearchField() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "search", "-qaQuery", "hello", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        if app.buttons["OK"].waitForExistence(timeout: 20) { remote.press(.select); sleep(2) }
        let field = app.buttons["search.field"]
        let results = shown("hello 01", in: app).waitForExistence(timeout: 60)
        if !results { let shot = XCTAttachment(screenshot: app.screenshot()); shot.lifetime = .keepAlways; add(shot) }
        XCTAssertTrue(results, "The search showed no results")
        sleep(3)
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        // Into the results, out to their right end and down a row: the posters furthest from the field.
        // Focus may start in the tab sidebar; right moves it into the page.
        remote.press(.right); sleep(1)
        var down: [String] = []
        for _ in 0..<6 where !focused.label.contains("hello") {
            down.append("\(focused.elementType.rawValue):\(focused.identifier):\(focused.label)")
            remote.press(.down); sleep(1)
        }
        let near = XCTAttachment(screenshot: app.screenshot()); near.lifetime = .keepAlways; add(near)
        XCTAssertTrue(focused.label.contains("hello"), "Focus did not reach the results; went \(down.joined(separator: " > ")) then \(focused.debugDescription.prefix(600))")
        for _ in 0..<8 { remote.press(.right); usleep(600_000) }
        remote.press(.down); sleep(1)
        if !focused.label.contains("hello") { remote.press(.up); sleep(1) }
        let far = XCTAttachment(screenshot: app.screenshot()); far.lifetime = .keepAlways; add(far)
        XCTAssertTrue(focused.label.contains("hello"), "Focus left the results; it is on \(focused.label)")
        var trail: [String] = []
        for _ in 0..<10 where !field.hasFocus {
            trail.append(focused.exists ? focused.label : "-")
            remote.press(.up); usleep(800_000)
        }
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.lifetime = .keepAlways; add(shot)
        XCTAssertTrue(field.hasFocus, "Up never reached the search field; focus went \(trail.joined(separator: " > "))")
        remote.press(.select)
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10), "Selecting the field did not open the keyboard")
    }

    /// A search whose results fit in one row (#481): Down from the search field, and from the far end of the rows
    /// above the results, reaches them. Without Yingxia's own sources, which
    /// would add more results.
    func testDownReachesASingleRowOfSearchResults() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "search", "-qaQuery", "few", "-qaIsolatedData", "1", "-qaNoCloudSources", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        if app.buttons["OK"].waitForExistence(timeout: 20) { remote.press(.select); sleep(2) }
        let field = app.buttons["search.field"]
        let results = shown("few 01", in: app).waitForExistence(timeout: 60)
        let first = XCTAttachment(screenshot: app.screenshot()); first.lifetime = .keepAlways; add(first)
        XCTAssertTrue(results, "The search showed no results")
        XCTAssertFalse(shown("few 03", in: app).exists, "The fixture should give two results per source")
        // Wait for the slow source too, so the rows above the results stop changing.
        sleep(5)
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        remote.press(.right); sleep(1)
        for _ in 0..<8 where !field.hasFocus { remote.press(.up); usleep(800_000) }
        XCTAssertTrue(field.hasFocus, "Up never reached the search field")
        var trail: [String] = []
        for _ in 0..<8 where !focused.label.contains("few") {
            trail.append("\(focused.identifier):\(focused.label)")
            remote.press(.down); sleep(1)
        }
        let down = XCTAttachment(screenshot: app.screenshot()); down.lifetime = .keepAlways; add(down)
        XCTAssertTrue(focused.label.contains("few"), "Down from the field never reached the results; went \(trail.joined(separator: " > "))")
        // Now from the far right of each row above the results.
        for _ in 0..<8 where !field.hasFocus { remote.press(.up); usleep(800_000) }
        remote.press(.down); sleep(1)
        for _ in 0..<8 { remote.press(.right); usleep(600_000) }
        trail = []
        for _ in 0..<8 where !focused.label.contains("few") {
            trail.append("\(focused.identifier):\(focused.label)")
            remote.press(.down); sleep(1)
        }
        let far = XCTAttachment(screenshot: app.screenshot()); far.lifetime = .keepAlways; add(far)
        XCTAssertTrue(focused.label.contains("few"), "Down from the right end never reached the results; went \(trail.joined(separator: " > "))")
    }

    /// Back on the sidebar of any section other than Watch Now goes to Watch Now; only Back on Watch Now's sidebar
    /// leaves the app (#499). Back from a page still moves to the sidebar first (#404).
    func testBackOnTheSidebarGoesToWatchNowBeforeLeaving() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "sites", "-qaIsolatedData", "1", "-qaResetHistory", "1", "-qaSeedHistory", "qa-standard:1",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-qaVersion", "99"]
        app.launch()
        let remote = XCUIRemote.shared
        if app.buttons["OK"].waitForExistence(timeout: 20) { remote.press(.select); sleep(2) }
        let sources = app.buttons["sources.browseAll"], watchNow = app.buttons["home.upNext.resume"]
        XCTAssertTrue(sources.waitForExistence(timeout: 60), "Sources did not appear")
        sleep(3)
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        func focus() -> String { focused.exists ? "\(focused.elementType.rawValue):\(focused.identifier):\(focused.label)" : "none" }
        func snap(_ name: String) { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot) }
        // Focus starts in the page (Browse All Sources); Back moves it to the sidebar and Sources stays.
        let inPage = focus()
        remote.press(.menu); sleep(2)
        snap("sidebar on Sources")
        XCTAssertEqual(app.state, .runningForeground, "Back from the page (focus was \(inPage)) left the app")
        XCTAssertTrue(sources.exists, "Back from the page (focus was \(inPage)) left Sources; focus is \(focus())")
        let onSidebar = focus()
        // Back on Sources' sidebar goes to Watch Now.
        remote.press(.menu)
        let landed = watchNow.waitForExistence(timeout: 10)
        sleep(2)
        snap("Watch Now")
        XCTAssertEqual(app.state, .runningForeground, "Back on Sources' sidebar (focus was \(onSidebar)) left the app")
        XCTAssertTrue(landed && !sources.exists, "Back on Sources' sidebar (focus was \(onSidebar)) did not go to Watch Now; focus is \(focus())")
        let onWatchNow = focus()
        // Back on Watch Now's sidebar leaves.
        var presses = 0, trail: [String] = []
        for _ in 0..<4 where app.state == .runningForeground {
            remote.press(.menu); presses += 1
            for _ in 0..<6 where app.state == .runningForeground { sleep(1) }
            if app.state == .runningForeground { trail.append(focus()); snap("after \(presses)") }
        }
        XCTAssertEqual(presses, 1, "Back on Watch Now's sidebar (focus was \(onWatchNow)) left after \(presses) presses: \(trail) state \(app.state.rawValue)")
    }

    /// 选集 in the player: the info panel (down from the transport bar) has an Episodes tab with the lines and the line's
    /// episodes, the one playing focused; choosing another episode plays it in the same player.
    func testPlayerEpisodesTabPlaysAnotherEpisode() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "sites", "-qaPage", "play-source:qa-standard", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json", "-autoPlayNextEpisode", "NO",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        func focus() -> String { focused.exists ? "\(focused.elementType.rawValue):\(focused.identifier):\(focused.label)" : "none" }
        func snap(_ name: String) { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot) }
        let waiting = app.descendants(matching: .any)["player.waiting"]
        // The fixture clip starts at once: the wait may be over before it is looked for.
        _ = waiting.waitForExistence(timeout: 15)
        for _ in 0..<30 where waiting.exists { sleep(1) }
        XCTAssertFalse(waiting.exists, "The picture did not start")
        sleep(2)
        remote.press(.select); sleep(2)
        snap("transport bar")
        let panel = app.descendants(matching: .any)["player.episodes.panel"]
        var trail: [String] = []
        for _ in 0..<4 where !panel.exists {
            remote.press(.down); sleep(2); trail.append(focus()); snap("down \(trail.count)")
            if !panel.exists, focused.label == "Episodes" { remote.press(.select); sleep(2); snap("selected Episodes") }
        }
        XCTAssertTrue(panel.exists, "No Episodes tab: \(trail)")
        sleep(1)
        let first = focus()
        snap("episodes tab")
        XCTAssertTrue(first.contains("1"), "Focus did not start on the episode playing: \(first)")
        remote.press(.right); sleep(1)
        let second = focus()
        XCTAssertTrue(second.contains("2"), "Right did not reach episode 2: \(second)")
        // Up reaches the lines; the other line's episodes show once it is chosen.
        remote.press(.up); sleep(1)
        remote.press(.right); sleep(1)
        let line = focus()
        remote.press(.select); sleep(2)
        snap("other line")
        XCTAssertTrue(line.contains("线路二"), "Up and Right did not reach the second line: \(line)")
        remote.press(.down); sleep(1)
        let alternate = focus()
        XCTAssertTrue(alternate.contains("备用"), "Down did not reach the other line's episode: \(alternate)")
        // Choosing it plays it: the player stays and the panel closes.
        remote.press(.select); sleep(6)
        snap("after choosing")
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertFalse(panel.exists, "The Episodes tab stayed open after choosing an episode")
    }

    /// The Episodes tab of a show with one line, opened on a later episode: its tiles are drawn, and Down reaches the one playing.
    func testPlayerEpisodesTabShowsASingleLine() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "sites", "-qaPage", "play-source:qa-standard", "-qaIsolatedData", "1",
                               "-qaVideoID", "12", "-qaEpisodeName", "第03集",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json", "-autoPlayNextEpisode", "NO",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        func focus() -> String { focused.exists ? "\(focused.elementType.rawValue):\(focused.identifier):\(focused.label)" : "none" }
        func snap(_ name: String) { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot) }
        let waiting = app.descendants(matching: .any)["player.waiting"]
        _ = waiting.waitForExistence(timeout: 15)
        for _ in 0..<30 where waiting.exists { sleep(1) }
        XCTAssertFalse(waiting.exists, "The picture did not start")
        sleep(2)
        remote.press(.select); sleep(2)
        let panel = app.descendants(matching: .any)["player.episodes.panel"]
        for _ in 0..<4 where !panel.exists { remote.press(.down); sleep(2) }
        XCTAssertTrue(panel.exists, "No Episodes tab")
        sleep(1)
        snap("episodes tab")
        let tile = app.buttons["第03集"]
        XCTAssertTrue(tile.exists, "The episode playing has no tile")
        for _ in 0..<2 where !tile.hasFocus { remote.press(.down); sleep(1) }
        snap("episode focused")
        XCTAssertTrue(tile.hasFocus, "Down did not reach the episode playing: \(focus())")
    }

    /// Who watched a title, with the Siri Remote, against the live servers (Clayface, TMDB movie 1400940, has an audience):
    /// Right from the title page's actions reaches the audience row, which opens the Audience page; a person opens their
    /// profile, whose top (member card, points) Up scrolls back to; Menu then steps back to Discover. The row sat below the
    /// actions' foot in a focus section of its own, out of Right's path, and nothing on the profile above its rows took focus.
    func testAudienceFromTheTitlePageToAProfileAndBackToDiscover() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "discover", "-qaIsolatedData", "1", "-qaDiscoverOpen", "movie:1400940",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        func focus() -> String { focused.exists ? "\(focused.elementType.rawValue):\(focused.identifier):\(focused.label)" : "none" }
        func snap(_ name: String) { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot) }
        // The website's message about recommended sources, when it shows.
        if app.buttons["OK"].waitForExistence(timeout: 15) { remote.press(.select); sleep(2) }

        // 1. The title page, then Right to the audience row.
        let find = app.buttons["discover.findSources"]
        XCTAssertTrue(find.waitForExistence(timeout: 60), "The title page did not open")
        let audience = app.buttons["discover.detail.audience"]
        XCTAssertTrue(audience.waitForExistence(timeout: 30), "The title page has no audience row")
        sleep(3)
        for _ in 0..<5 where !audience.hasFocus { remote.press(.right); sleep(1) }
        snap("title page, audience row focused")
        XCTAssertTrue(audience.hasFocus, "Right did not reach the audience row; focus is \(focus())")

        // 2. It opens the Audience page, where a person takes focus.
        remote.press(.select)
        let person = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'audience.person.'")).firstMatch
        XCTAssertTrue(person.waitForExistence(timeout: 30), "The Audience page did not open")
        sleep(3)
        // Focus starts on the header's poster (XCUITest doesn't report focus on a plain focusable view, but nothing else
        // has it and the page is at its top); Down reaches the people.
        snap("audience page")
        let header = app.descendants(matching: .any)["audience.header"]
        XCTAssertTrue(header.exists && header.frame.minY > 0, "The Audience page did not open at its top: \(header.frame)")
        XCTAssertFalse(personFocused0(app).exists, "Focus did not start at the top of the Audience page")
        let personFocused = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'audience.person.' AND hasFocus == true")).firstMatch
        for _ in 0..<4 where !personFocused.exists { remote.press(.down); sleep(1) }
        snap("audience page, person focused")
        XCTAssertTrue(personFocused.exists, "No person on the Audience page took focus; focus is \(focus())")

        // 3. A profile: down into its rows, then Up back to the member card at the top.
        remote.press(.select)
        let card = app.descendants(matching: .any)["audience.profile.card"]
        XCTAssertTrue(card.waitForExistence(timeout: 30), "The profile did not open")
        sleep(5)
        snap("profile opened")
        for _ in 0..<4 { remote.press(.down); sleep(1) }
        snap("profile scrolled down, focus \(focus())")
        let watched = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'discover.title.profile.watched.'")).firstMatch
        if watched.exists { XCTAssertGreaterThan(watched.frame.height, 300, "Watched Lately is not Discover's poster row") }
        for _ in 0..<8 where !card.hasFocus { remote.press(.up); sleep(1) }
        sleep(1)
        snap("profile top")
        XCTAssertTrue(card.hasFocus, "Up did not reach the top of the profile; focus is \(focus())")
        // The points under the card show in full.
        let days = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Days Active'")).firstMatch
        XCTAssertTrue(days.exists && days.frame.minY > 0 && days.frame.maxY < app.frame.maxY, "The profile's points are cut off: \(days.frame)")

        // 4. Menu steps back: the Audience page, the title page, Discover.
        remote.press(.menu); sleep(3)
        XCTAssertFalse(card.exists, "Menu did not leave the profile; focus is \(focus())")
        XCTAssertTrue(person.exists, "Menu did not return to the Audience page")
        remote.press(.menu); sleep(3)
        XCTAssertTrue(find.exists && audience.exists, "Menu did not return to the title page; focus is \(focus())")
        remote.press(.menu); sleep(3)
        snap("back on Discover")
        XCTAssertEqual(app.state, .runningForeground, "Menu left the app")
        XCTAssertFalse(find.exists, "Menu did not leave the title page; focus is \(focus())")
        XCTAssertTrue(app.buttons["discover.pageDot.0"].waitForExistence(timeout: 10), "Menu did not return to Discover")
    }

    /// Back with the sidebar open over Discover's title page returns to Discover. It went to Watch Now, and choosing
    /// Discover again showed the title page again: there was no way back to Discover's first page.
    func testBackOnTheSidebarOverATitlePageReturnsToDiscover() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "discover", "-qaIsolatedData", "1", "-qaDiscoverOpen", "movie:1400940",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        func focus() -> String { focused.exists ? "\(focused.elementType.rawValue):\(focused.identifier):\(focused.label)" : "none" }
        func snap(_ name: String) { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot) }
        if app.buttons["OK"].waitForExistence(timeout: 15) { remote.press(.select); sleep(2) }
        let find = app.buttons["discover.findSources"]
        XCTAssertTrue(find.waitForExistence(timeout: 60), "The title page did not open")
        sleep(3)
        // Into the page, then Left past its first column to the sidebar.
        remote.press(.right); sleep(1)
        for _ in 0..<3 { remote.press(.left); sleep(1) }
        let onSidebar = focus()
        snap("sidebar over the title page")
        remote.press(.menu); sleep(3)
        snap("after Back")
        XCTAssertEqual(app.state, .runningForeground, "Back on the sidebar (focus was \(onSidebar)) left the app")
        XCTAssertFalse(find.exists, "Back on the sidebar (focus was \(onSidebar)) did not leave the title page")
        let discover = app.buttons["discover.pageDot.0"]
        XCTAssertTrue(discover.waitForExistence(timeout: 10),
                      "Back on the sidebar (focus was \(onSidebar)) did not return to Discover; focus is \(focus())")
        // On Discover's first page, Back on the sidebar goes to Watch Now as before.
        remote.press(.menu); sleep(3)
        snap("second Back")
        XCTAssertEqual(app.state, .runningForeground, "The second Back left the app")
        XCTAssertFalse(discover.exists, "The second Back on the sidebar did not go to Watch Now; focus is \(focus())")
    }

    private func personFocused0(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'audience.person.' AND hasFocus == true")).firstMatch
    }

    /// Poster titles are part of their card's label, so look for the text anywhere in a label.
    /// Settings > Subtitle Style > Font Color > Red: the number follows each press, and so does the colour's own page
    /// on the way back. Both stood still until the page was opened again (#10170).
    func testSubtitleColorNumbersFollowThePresses() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "settings", "-qaPage", "subtitle-style", "-qaIsolatedData", "1", "-qaVersion", "999.0", "-updates.announcedVersion", "999.0",
                               "-qaSubscription", "http://127.0.0.1:8776/stall-config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        func focus() -> String { focused.exists ? focused.label : "none" }
        func go(to label: String) {
            for _ in 0..<24 where !focus().hasPrefix(label) { remote.press(.down); usleep(400_000) }
            XCTAssertTrue(focus().hasPrefix(label), "\(label) did not take focus: \(focus())")
        }
        XCTAssertTrue(shown("Use Custom Style", in: app).waitForExistence(timeout: 60), "The style page did not appear")
        sleep(2)
        for _ in 0..<3 where !focus().hasPrefix("Subtitles") { remote.press(.right); sleep(1) }
        go(to: "Font Color")
        remote.press(.select); sleep(2)
        go(to: "Red")
        XCTAssertTrue(focus().contains("100%"), focus())
        remote.press(.select); sleep(2)
        go(to: "Smaller")
        remote.press(.select); sleep(1)
        XCTAssertTrue(shown("95%", in: app).exists, "The number did not follow the first press")
        remote.press(.select); sleep(1)
        XCTAssertTrue(shown("90%", in: app).exists, "The number did not follow the second press")
        remote.press(.menu); sleep(2)
        go(to: "Red")
        XCTAssertTrue(focus().contains("90%"), "The colour's page kept the old number: \(focus())")
    }

    private func shown(_ text: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }
}
#endif
