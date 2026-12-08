#if !os(tvOS)
import XCTest

/// Exercises the real picker and per-song import store. Only the HTTP answers are deterministic.
@MainActor final class MusicTTMLSearchTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testExplicitSearchImportsAndPersistsOnlyForSelectedSong() throws {
        // Three launches, real menus, per-song isolation and persistent cleanup exceed the default budget.
        executionTimeAllowance = 300
        let app = try launch()
        defer { app.terminate() }
        try selectTTML(in: app)
        XCTAssertEqual(app.textFields["music.lyricsPicker.query"].value as? String, "Hush Room")
        XCTAssertFalse(result(in: app).exists, "Switching source must wait for an explicit search")
        try activate(app.buttons["music.lyricsPicker.search"], in: app)
        let candidate = result(in: app)
        XCTAssertTrue(candidate.waitForExistence(timeout: 10))
        XCTAssertTrue(candidate.label.contains("AMLL TTML DB"))
        XCTAssertTrue(candidate.label.contains("Demo Band"))
        capture("01-ttml-search-results", app)
        try activate(candidate, in: app)
        try assertPickerClosed(in: app)
        try openPicker(in: app)
        assertImported(in: app)
        try closePicker(in: app)

        // A second process must read the existing imported lyrics, including their source.
        app.terminate()
        app.launch()
        try openPicker(in: app)
        assertImported(in: app)
        capture("02-ttml-import-persisted", app)
        try closePicker(in: app)
        try activateVisibleButton("Next", in: app)
        try openPicker(in: app)
        XCTAssertEqual(app.textFields["music.lyricsPicker.query"].value as? String, "Blue Hour The Test Tones")
        XCTAssertFalse(app.buttons["music.lyricsPicker.import"].isSelected, "An import leaked to the next song")
        try closePicker(in: app)

        // Clear the persistent test import through the same Automatic action as a user.
        app.terminate()
        app.launch()
        try openPicker(in: app)
        try activate(app.buttons["music.lyricsPicker.automatic"], in: app)
        try assertPickerClosed(in: app)
    }

    func testEmptySearchAndSearchFailureCanRetry() throws {
        let app = try launch()
        defer { app.terminate() }
        try selectTTML(in: app)
        try replaceQuery("empty", in: app)
        try activate(app.buttons["music.lyricsPicker.search"], in: app)
        XCTAssertTrue(app.staticTexts["music.lyricsPicker.empty"].waitForExistence(timeout: 10))
        try replaceQuery("failure", in: app)
        try activate(app.buttons["music.lyricsPicker.search"], in: app)
        XCTAssertTrue(app.buttons["music.lyricsPicker.retry"].waitForExistence(timeout: 10))
        capture("03-ttml-search-error", app)
        try activate(app.buttons["music.lyricsPicker.retry"], in: app)
        XCTAssertTrue(result(in: app).waitForExistence(timeout: 10), "Retry did not recover the failed search")
    }

    func testDownloadFailureCanRetryWithoutSavingTheFailure() throws {
        let app = try launch(fixture: "download-failure")
        defer { app.terminate() }
        try selectTTML(in: app)
        try activate(app.buttons["music.lyricsPicker.search"], in: app)
        try activate(result(in: app), in: app)
        let failed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@ AND enabled == true", "Unable to Download TTML Lyrics"), object: result(in: app))
        XCTAssertEqual(XCTWaiter.wait(for: [failed], timeout: 10), .completed)
        XCTAssertFalse(app.buttons["music.lyricsPicker.import"].isSelected)
        capture("04-ttml-download-error", app)
        try activate(result(in: app), in: app)
        try assertPickerClosed(in: app)
        try openPicker(in: app)
        assertImported(in: app)
        try activate(app.buttons["music.lyricsPicker.automatic"], in: app)
    }

    func testClosingPickerDiscardsLateSearchAnswer() throws {
        let app = try launch()
        defer { app.terminate() }
        try selectTTML(in: app)
        try replaceQuery("slow", in: app)
        try activate(app.buttons["music.lyricsPicker.search"], in: app)
        // A labeled SwiftUI ProgressView can expose a group instead of a native progress indicator.
        let searching = app.descendants(matching: .any).matching(identifier: "music.lyricsPicker.searching").firstMatch
        try requireNavigation(searching.waitForExistence(timeout: 10),
                              "The slow search did not remain in progress before closing the picker", in: app)
        try closePicker(in: app)
        try openPicker(in: app)
        try selectTTML(in: app)
        let lateResult = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: result(in: app))
        lateResult.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [lateResult], timeout: 5), .completed, "A closed picker's search replaced the new view")
        XCTAssertTrue(app.textFields["music.lyricsPicker.query"].exists)
    }

    func testClosingPickerCancelsDownloadBeforeItCanImport() throws {
        let app = try launch(fixture: "slow-download")
        defer { app.terminate() }
        try startSlowDownload(in: app)
        try closePicker(in: app)
        try openPicker(in: app)
        try assertNoLateImport(in: app)
    }

    func testSwitchingSourceCancelsDownloadBeforeItCanImport() throws {
        let app = try launch(fixture: "slow-download")
        defer { app.terminate() }
        try startSlowDownload(in: app)
        try selectSource("platforms", label: "Music Platforms", in: app)
        try assertNoLateImport(in: app)
    }

    func testCancellingLocalFileSelectionStillAllowsSearchAndDismissal() throws {
        let app = try launch()
        defer { app.terminate() }
        try selectTTML(in: app)
        try activate(app.buttons["music.lyricsPicker.import"], in: app)
        try activate(app.buttons["Cancel"].firstMatch, in: app)
        XCTAssertTrue(app.textFields["music.lyricsPicker.query"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.textFields["music.lyricsPicker.query"].value as? String, "Hush Room")
        try activate(app.buttons["music.lyricsPicker.search"], in: app)
        XCTAssertTrue(result(in: app).waitForExistence(timeout: 10))
        try closePicker(in: app)
        try openPicker(in: app)
        XCTAssertFalse(app.buttons["music.lyricsPicker.import"].isSelected)
    }

    private func launch(fixture: String = "results") throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "music", "-qaMusicDemo", "2",
                               "-qaTTMLSearchFixture", fixture, "-qaIsolatedData", "1",
                               "-qaVersion", "999.0", "-updates.announcedVersion", "999.0",
                               "-musicOnlineTTMLEnabled", "0", "-AppleLanguages", "(en)"]
        #if !os(macOS)
        app.launchArguments += ["-qaMusicPresent", "1", "-qaNowPlaying", "lyrics",
                                "-qaSubscription", "http://127.0.0.1:8776/empty-config.json"]
        #endif
        // On macOS use the real bottom-bar menu. qaMusicPresent followed by qaNowPlaying
        // can open and immediately toggle the same player closed during its window animation.
        app.launch()
        try openPicker(in: app)
        // Test runs can share Application Support. Keep an already-automatic picker open;
        // otherwise clear any imported or catalog choice through the real Automatic action.
        let automatic = app.buttons["music.lyricsPicker.automatic"]
        if !automatic.isSelected {
            try activate(automatic, in: app)
            try assertPickerClosed(in: app)
            try openPicker(in: app)
        }
        return app
    }

    private func openPicker(in app: XCUIApplication) throws {
        #if os(macOS)
        app.activate()
        try requireNavigation(app.wait(for: .runningForeground, timeout: 10),
                              "The app did not become the foreground application", in: app)
        // A later launch can restore only the process. Command-N must produce a real main window
        // before looking for playback controls; waiting for More cannot diagnose a missing window.
        let window = app.windows.firstMatch
        if !window.exists && !window.waitForExistence(timeout: 5) { app.typeKey("n", modifierFlags: .command) }
        try requireNavigation(window.exists || window.waitForExistence(timeout: 15),
                              "The app did not open a main window", in: app)
        try pausePlayback(in: app)
        #endif
        try activateVisibleButton("More", in: app)
        try activateVisibleButton("Choose Lyrics…", in: app)
        let query = app.textFields["music.lyricsPicker.query"]
        try requireNavigation(query.exists || query.waitForExistence(timeout: 15),
                              "Choose Lyrics did not open the picker", in: app)
    }

    #if os(macOS)
    private func pausePlayback(in app: XCUIApplication) throws {
        // Playback updates can keep XCTest waiting for idle long enough to pass the demo song's end.
        // Use the real transport so every launch and the explicit Next keep their selected song.
        let transport = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.visibleControl("Pause", in: app) != nil || self.visibleControl("Play", in: app) != nil
        }, object: app)
        try requireNavigation(XCTWaiter.wait(for: [transport], timeout: 15) == .completed,
                              "No visible playback control before opening the lyrics picker", in: app)
        if let pause = visibleControl("Pause", in: app) { try activate(pause, in: app) }
        let paused = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.visibleControl("Play", in: app) != nil && !app.buttons["Pause"].exists
        }, object: app)
        try requireNavigation(XCTWaiter.wait(for: [paused], timeout: 10) == .completed,
                              "Playback did not pause before opening the lyrics picker", in: app)
    }
    #endif

    private func closePicker(in app: XCUIApplication) throws {
        try activate(app.buttons["music.sheet.done.quote.bubble"], in: app)
        try assertPickerClosed(in: app)
    }

    private func assertPickerClosed(in app: XCUIApplication) throws {
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.textFields["music.lyricsPicker.query"])
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 15), .completed, "The lyrics picker did not close")
        XCTAssertEqual(app.state, .runningForeground)
    }

    private func selectTTML(in app: XCUIApplication) throws {
        try selectSource("ttml", label: "TTML Lyrics", in: app)
    }

    private func selectSource(_ source: String, label: String, in app: XCUIApplication) throws {
        // Segmented controls expose buttons on iOS and radio buttons on some macOS versions.
        let control = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "music.lyricsPicker.source." + source, label
        )).firstMatch
        try activate(control, in: app)
    }

    private func result(in app: XCUIApplication) -> XCUIElement {
        app.buttons["music.lyricsPicker.ttml.qa-ttml"]
    }

    private func assertImported(in app: XCUIApplication) {
        let imported = app.buttons["music.lyricsPicker.import"]
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: imported)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 15), .completed, "The TTML import was not saved")
        XCTAssertTrue(imported.label.contains("AMLL TTML DB"), "The imported lyrics lost their source")
    }

    private func startSlowDownload(in app: XCUIApplication) throws {
        try selectTTML(in: app)
        try activate(app.buttons["music.lyricsPicker.search"], in: app)
        try activate(result(in: app), in: app)
        let loading = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == false"), object: result(in: app))
        XCTAssertEqual(XCTWaiter.wait(for: [loading], timeout: 10), .completed)
    }

    private func assertNoLateImport(in app: XCUIApplication) throws {
        let imported = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: app.buttons["music.lyricsPicker.import"])
        imported.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [imported], timeout: 5), .completed, "A cancelled download saved an import")
        XCTAssertTrue(app.textFields["music.lyricsPicker.query"].exists, "A cancelled download dismissed the new view")
    }

    private func replaceQuery(_ text: String, in app: XCUIApplication) throws {
        let field = app.textFields["music.lyricsPicker.query"]
        try activate(field, in: app)
        #if os(macOS)
        let keyboardFocus = NSPredicate(format: "hasKeyboardFocus == true")
        let focusedField = app.textFields.matching(identifier: "music.lyricsPicker.query").matching(keyboardFocus).firstMatch
        let focusedChild = field.descendants(matching: .any).matching(keyboardFocus).firstMatch
        let editing = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            focusedField.exists || focusedChild.exists
        }, object: field)
        try requireNavigation(XCTWaiter.wait(for: [editing], timeout: 5) == .completed,
                              "The lyrics query did not gain keyboard focus", in: app)
        XCTAssertFalse(result(in: app).exists, "Focusing the query must not submit a TTML search")
        field.typeKey("a", modifierFlags: .command)
        field.typeText(text)
        #else
        // Clear using the native edit menu; tapping alone can leave the insertion point in the middle.
        field.press(forDuration: 1.2)
        let selectAll = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Select All")).firstMatch
        XCTAssertTrue(selectAll.waitForExistence(timeout: 8))
        if selectAll.isHittable { selectAll.tap() }
        else { selectAll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        field.typeText(XCUIKeyboardKey.delete.rawValue + text)
        #endif
        XCTAssertEqual(field.value as? String, text)
        XCTAssertFalse(result(in: app).exists, "Editing the query must not submit a TTML search")
    }

    private func activateVisibleButton(_ label: String, in app: XCUIApplication) throws {
        if let control = visibleControl(label, in: app) {
            try activate(control, in: app)
            return
        }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.visibleControl(label, in: app) != nil
        }, object: app)
        try requireNavigation(XCTWaiter.wait(for: [ready], timeout: 15) == .completed,
                              "No visible \(label) control", in: app)
        let control = try XCTUnwrap(visibleControl(label, in: app))
        try activate(control, in: app)
    }

    private func visibleControl(_ label: String, in app: XCUIApplication) -> XCUIElement? {
        // Native macOS menu controls expose their name as title, which a label predicate misses.
        // XCTest name matching handles that for both the menu button and its menu items.
        #if os(macOS)
        let queries = [app.menuButtons, app.popUpButtons, app.buttons, app.menuItems]
        let names = label == "More" ? [label, "ellipsis"] : [label]
        #else
        let queries = [app.buttons]
        let names = [label]
        #endif
        for query in queries {
            for name in names {
                let control = query[name]
                if control.exists && control.isEnabled && control.isHittable { return control }
            }
        }
        return nil
    }

    private func activate(_ element: XCUIElement, in app: XCUIApplication) throws {
        try requireNavigation(element.exists || element.waitForExistence(timeout: 15), "Missing UI element: \(element)", in: app)
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }

    private enum NavigationFailure: Error { case unavailable(String) }

    private func requireNavigation(_ available: Bool, _ message: String, in app: XCUIApplication,
                                   file: StaticString = #filePath, line: UInt = #line) throws {
        guard available else {
            // Keep evidence before XCTest stops this test or a caller terminates the app.
            captureNavigationFailure(message, app)
            XCTFail(message, file: file, line: line)
            throw NavigationFailure.unavailable(message)
        }
    }

    private func captureNavigationFailure(_ message: String, _ app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "00-navigation-failure-screen"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        var details = "\(message)\nApp state: \(app.state.rawValue)\nArguments: \(app.launchArguments)\n\n\(app.debugDescription)"
        details += "\nWindows:\n\(app.windows.debugDescription)\nButtons:\n\(app.buttons.debugDescription)"
        #if os(macOS)
        details += "\nMenu buttons:\n\(app.menuButtons.debugDescription)\nPop-up buttons:\n\(app.popUpButtons.debugDescription)"
        details += "\nMenu items:\n\(app.menuItems.debugDescription)"
        #endif
        let accessibility = XCTAttachment(string: details)
        accessibility.name = "00-navigation-failure-accessibility"
        accessibility.lifetime = .keepAlways
        add(accessibility)
        print(details)
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif
