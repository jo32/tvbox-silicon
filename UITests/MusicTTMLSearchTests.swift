#if !os(tvOS)
import XCTest

/// Exercises the real picker and per-song import store. Only the HTTP answers are deterministic.
@MainActor final class MusicTTMLSearchTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testExplicitSearchImportsAndPersistsOnlyForSelectedSong() throws {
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
        XCTAssertTrue(app.progressIndicators["music.lyricsPicker.searching"].waitForExistence(timeout: 10))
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
        app.launchArguments = ["-qaSection", "music", "-qaMusicDemo", "2", "-qaMusicPresent", "1",
                               "-qaNowPlaying", "lyrics", "-qaTTMLSearchFixture", fixture, "-qaIsolatedData", "1",
                               "-qaVersion", "999.0", "-updates.announcedVersion", "999.0",
                               "-musicOnlineTTMLEnabled", "0", "-AppleLanguages", "(en)"]
        #if !os(macOS)
        app.launchArguments += ["-qaSubscription", "http://127.0.0.1:8776/empty-config.json"]
        #endif
        app.launch()
        try openPicker(in: app)
        // Test runs can share Application Support, so clean up any prior interrupted run.
        try activate(app.buttons["music.lyricsPicker.automatic"], in: app)
        try assertPickerClosed(in: app)
        try openPicker(in: app)
        return app
    }

    private func openPicker(in app: XCUIApplication) throws {
        #if os(macOS)
        app.activate()
        if !app.windows.firstMatch.waitForExistence(timeout: 5) { app.typeKey("n", modifierFlags: .command) }
        #endif
        try activateVisibleButton("More", in: app)
        let entry = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Choose Lyrics…")).firstMatch
        try activate(entry, in: app)
        XCTAssertTrue(app.textFields["music.lyricsPicker.query"].waitForExistence(timeout: 15))
    }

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
    }

    private func activateVisibleButton(_ label: String, in app: XCUIApplication) throws {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).allElementsBoundByIndex.contains { $0.isHittable }
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 60), .completed, "No visible \(label) button")
        let button = try XCTUnwrap(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).allElementsBoundByIndex.first { $0.isHittable })
        try activate(button, in: app)
    }

    private func activate(_ element: XCUIElement, in app: XCUIApplication) throws {
        XCTAssertTrue(element.waitForExistence(timeout: 15), "Missing UI element: \(element)")
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif
