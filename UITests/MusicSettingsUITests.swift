import XCTest

/// Operates the production Music Settings sheet and its nested mirror editor.
/// A renderer snapshot cannot catch either sheet being dismissed by this button.
@MainActor final class MusicSettingsUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testAMLLAddressOpenEditSaveAndBackInEnglish() throws {
        try exerciseAddressEditor(language: "en")
    }

    func testAMLLAddressOpenEditSaveAndBackInSimplifiedChinese() throws {
        try exerciseAddressEditor(language: "zh-Hans")
    }

    private func exerciseAddressEditor(language: String) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "music", "-qaMusicSettings", "0", "-qaIsolatedData", "1",
                               "-qaVersion", "999.0", "-updates.announcedVersion", "999.0",
                               "-musicOnlineTTMLEnabled", "1", "-AppleLanguages", "(\(language))"]
        #if !os(macOS)
        // Music is a hidden tab until a subscription is present on iOS and tvOS.
        app.launchArguments += ["-qaSubscription", "http://127.0.0.1:8776/empty-config.json"]
        #endif
        app.launch()
        defer { app.terminate() }
        #if os(macOS)
        app.activate()
        // A subsequent launch can restore the process without restoring its window.
        if !app.windows.firstMatch.waitForExistence(timeout: 5) {
            app.typeKey("n", modifierFlags: .command)
        }
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15), "The app did not open a main window")
        #endif
        // Open the real entry point; an automatic QA presentation could reopen a dismissed parent.
        let settings = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@ OR label == %@",
                                                       "music.settings", "Music Settings", "音乐设置")).firstMatch
        let entryExists = settings.waitForExistence(timeout: 60)
        if !entryExists {
            capture("00-missing-settings-entry-\(language)", app)
            print(app.debugDescription)
        }
        XCTAssertTrue(entryExists, "The Music Settings entry did not appear")
        try activate(settings, in: app)
        let address = app.buttons["music.lyrics.address"]
        let settingsOpened = address.waitForExistence(timeout: 20)
        if !settingsOpened {
            capture("00-settings-did-not-open-\(language)", app)
            print(app.debugDescription)
        }
        XCTAssertTrue(settingsOpened, "Music Settings did not open after clicking its entry")
        capture("01-settings-\(language)", app)

        // Start from the official service using the actual editor action.
        try openEditor(app)
        try activate(app.buttons["music.lyrics.official"], in: app)
        try assertReturnedToSettings(app)
        let official = try XCTUnwrap(address.value as? String)

        // Repeated open/back must close only the editor, retaining the parent sheet.
        for attempt in 0..<2 {
            try openEditor(app)
            if attempt == 0 { try replaceMirror("https://discard.example/%p/%s.ttml", in: app) }
            capture("02-editor-before-back-\(language)-\(attempt)", app)
            try closeEditor(app)
            try assertReturnedToSettings(app)
            XCTAssertEqual(address.value as? String, official, "Back saved an uncommitted draft")
        }

        try openEditor(app)
        try replaceMirror("http://invalid.example/%s.ttml", in: app)
        XCTAssertFalse(app.buttons["music.lyrics.save"].isEnabled, "An insecure mirror was accepted")
        let mirror = "https://lyrics.example/%p/%s.ttml"
        try replaceMirror(mirror, in: app)
        XCTAssertTrue(app.buttons["music.lyrics.save"].isEnabled)
        try activate(app.buttons["music.lyrics.save"], in: app)
        try assertReturnedToSettings(app)
        XCTAssertNotEqual(address.value as? String, official, "Save did not change the selected provider")

        try openEditor(app)
        XCTAssertEqual(mirrorValue(in: app), mirror, "Reopening lost the saved mirror")
        capture("03-saved-mirror-reopened-\(language)", app)
        try activate(app.buttons["music.lyrics.official"], in: app)
        try assertReturnedToSettings(app)
        XCTAssertEqual(address.value as? String, official)
        try openEditor(app)
        XCTAssertTrue(mirrorValue(in: app).isEmpty, "Use Official Service did not clear the mirror")
        try closeEditor(app)
        try assertReturnedToSettings(app)
        capture("04-returned-to-settings-\(language)", app)
    }

    private func openEditor(_ app: XCUIApplication) throws {
        try activate(app.buttons["music.lyrics.address"], in: app)
        XCTAssertTrue(app.buttons["music.lyrics.save"].waitForExistence(timeout: 15), "Clicking the address did not open the editor")
        XCTAssertEqual(app.state, .runningForeground, "Clicking the address left the app")
    }

    private func closeEditor(_ app: XCUIApplication) throws {
        #if os(tvOS)
        XCUIRemote.shared.press(.menu)
        #else
        try activate(app.buttons["music.sheet.done.quote.bubble"], in: app)
        #endif
    }

    private func assertReturnedToSettings(_ app: XCUIApplication) throws {
        let editorClosed = NSPredicate(format: "exists == false")
        let closed = XCTNSPredicateExpectation(predicate: editorClosed, object: app.buttons["music.lyrics.save"])
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 15), .completed, "The mirror editor did not close")
        XCTAssertEqual(app.state, .runningForeground, "Closing the editor exited the app")
        XCTAssertTrue(app.buttons["music.lyrics.address"].waitForExistence(timeout: 10), "Closing the editor also dismissed Music Settings")
    }

    private func mirrorValue(in app: XCUIApplication) -> String {
        #if os(tvOS)
        return app.buttons["music.lyrics.mirror"].value as? String ?? ""
        #else
        let value = app.textFields["music.lyrics.mirror"].value as? String ?? ""
        return value.hasPrefix("http") ? value : ""
        #endif
    }

    private func replaceMirror(_ value: String, in app: XCUIApplication) throws {
        #if os(tvOS)
        let oldValue = mirrorValue(in: app)
        try activate(app.buttons["music.lyrics.mirror"], in: app)
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "The mirror text-entry alert did not open")
        XCUIRemote.shared.press(.select)
        // The system keyboard, rather than a QA draft flag, enters the address.
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: oldValue.count) + value)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "Leaving the keyboard dismissed the editor")
        let done = alert.buttons.matching(NSPredicate(format: "label == %@ OR label == %@", "Done", "完成")).firstMatch
        try activate(done, in: app)
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: alert)
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 10), .completed)
        #else
        let field = app.textFields["music.lyrics.mirror"]
        try activate(field, in: app)
        #if os(macOS)
        field.typeKey("a", modifierFlags: .command)
        field.typeText(value)
        #else
        let current = try XCTUnwrap(field.value as? String)
        if !current.isEmpty && current != field.placeholderValue {
            // A tap can put the caret in the middle, so backward deletion leaves a suffix.
            field.press(forDuration: 1.2)
            let selectAll = app.descendants(matching: .any).matching(NSPredicate(
                format: "(elementType == %lu OR elementType == %lu) AND (label == %@ OR label == %@)",
                XCUIElement.ElementType.menuItem.rawValue, XCUIElement.ElementType.button.rawValue,
                "Select All", "全选"
            )).firstMatch
            let appeared = selectAll.waitForExistence(timeout: 8)
            if !appeared { capture("00-native-select-all-missing", app) }
            let action = try XCTUnwrap(appeared ? selectAll : nil, "Native Select All is unavailable: \(app.debugDescription)")
            let menuFrame = action.frame
            XCTAssertFalse(menuFrame.isEmpty, "Native Select All has no visible bounds")
            XCTAssertTrue(app.frame.contains(menuFrame), "Native Select All is outside the app")
            if action.isHittable {
                action.tap()
            } else {
                // iOS can expose a visible edit-menu item as non-hittable.
                // Use its actual bounds; the raw empty/value checks below still apply.
                action.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            field.typeText(XCUIKeyboardKey.delete.rawValue)
            let remaining = try XCTUnwrap(field.value as? String)
            XCTAssertTrue(remaining.isEmpty || remaining == field.placeholderValue, "Select All + Delete left text: \(remaining)")
        }
        field.typeText(value)
        XCTAssertEqual(try XCTUnwrap(field.value as? String), value, "The raw input differs from the requested mirror")
        #endif
        #endif
        XCTAssertEqual(mirrorValue(in: app), value, "Text entry did not update the draft")
    }

    private func activate(_ element: XCUIElement, in app: XCUIApplication) throws {
        XCTAssertTrue(element.waitForExistence(timeout: 20), "Missing control: \(element)")
        #if os(tvOS)
        let remote = XCUIRemote.shared
        let focusPredicate = NSPredicate(format: "hasFocus == true")
        let sidebar = app.collectionViews.containing(.button, identifier: "music.note").firstMatch
        for _ in 0..<40 where !element.hasFocus {
            // Sidebar cells overlap content horizontally; enter Music before using geometry.
            if sidebar.exists {
                let sidebarFocus = sidebar.cells.matching(focusPredicate).firstMatch
                let musicCell = sidebar.cells.containing(.button, identifier: "music.note").firstMatch
                if sidebarFocus.exists && musicCell.exists {
                    if musicCell.hasFocus {
                        remote.press(.right)
                    } else {
                        remote.press(musicCell.frame.midY < sidebarFocus.frame.midY ? .up : .down)
                    }
                    continue
                }
            }
            let focused = app.descendants(matching: .any).matching(focusPredicate).firstMatch
            guard focused.exists else {
                remote.press(.right) // Enter content from the tab sidebar.
                continue
            }
            let target = element.frame, current = focused.frame
            let sharesColumn = target.minX < current.maxX && current.minX < target.maxX
            let sharesRow = target.minY < current.maxY && current.minY < target.maxY
            if sharesColumn && !sharesRow {
                // A wide search field has a distant center but overlaps the button below it.
                remote.press(target.midY < current.midY ? .up : .down)
            } else if abs(target.midX - current.midX) > abs(target.midY - current.midY) {
                remote.press(target.midX < current.midX ? .left : .right)
            } else {
                remote.press(target.midY < current.midY ? .up : .down)
            }
        }
        if !element.hasFocus { capture("00-could-not-focus-\(element.identifier)", app) }
        XCTAssertTrue(element.hasFocus, "The remote could not focus \(element.identifier): \(app.debugDescription)")
        remote.press(.select)
        #elseif os(macOS)
        element.click()
        #else
        for _ in 0..<8 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.isHittable, "The control cannot be tapped")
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
