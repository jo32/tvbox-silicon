import Foundation
import Testing

/// A page pushed from Settings on the Mac keeps its toolbar title in a narrow window: without one macOS 26 draws the
/// toolbar's backing only under the pointer (#9194, #9308). Only the source shows it.
@Test func onlySettingsItselfLeavesItsToolbarTitleOut() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let text = try String(contentsOf: root.appending(path: "App/SettingsView.swift"), encoding: .utf8)
    #expect(text.contains(".toolbarTitleLeftOut(glow && "))
}

/// On the Mac a `Form` without a style is laid out in two columns: rows start in the middle, run off the right edge and
/// under the sheet's buttons, and a long form doesn't scroll. iPhone and iPad look right either way, so only the source
/// shows it. Every form names its style, itself (`formStyle`) or through `settingsForm`.
@Test func everyFormNamesItsStyle() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    // Only on iPhone and iPad, or styled by the page around it.
    let exempt: Set = ["PlayerPanel.swift", "TMDBViews.swift", "XunleiSignInView.swift", "SettingsView.swift", "SubtitleStyleView.swift"]
    let app = root.appending(path: "App")
    let files = try #require(FileManager.default.enumerator(atPath: app.path)).compactMap { $0 as? String }
    var forms = 0
    for file in files where file.hasSuffix(".swift") {
        let lines = try String(contentsOf: app.appending(path: file), encoding: .utf8).components(separatedBy: "\n")
        for (number, line) in lines.enumerated() where line.trimmingCharacters(in: .whitespaces).hasPrefix("Form {") {
            forms += 1
            if exempt.contains((file as NSString).lastPathComponent) { continue }
            let indent = line.prefix { $0 == " " }.count
            // The form and what is chained after it: everything not indented less than it.
            let own = lines[number...].prefix { $0.trimmingCharacters(in: .whitespaces).isEmpty || $0.prefix { $0 == " " }.count >= indent }
            #expect(own.contains { $0.contains(".formStyle(") || $0.contains(".settingsForm(") },
                    "App/\(file):\(number + 1): this Form needs .formStyle(.grouped), or the Mac lays it out in two columns")
        }
    }
    #expect(forms > 25, "too few forms found (\(forms)): did the scan break?")
}

/// Settings searches from the same drawer as the catalog pages, so its field is glass on iOS 26 like theirs
/// (#4122); only the source shows the placement.
@Test func settingsSearchUsesTheCatalogDrawer() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let text = try String(contentsOf: root.appending(path: "App/SettingsView.swift"), encoding: .utf8)
    #expect(text.contains(".navigationBarDrawer(displayMode: .always)"), "Settings search no longer uses the catalog drawer")
    #expect(text.contains("placement: searchPlacement"), "Settings search no longer asks for its placement")
}

/// `.borderedProminent` labels its fill in white, and the app-wide tint is near-white in Dark Mode: such a button reads white
/// on white (#1097, and again in Year in Review). `prominentButton()` or a tint of its own keeps it readable.
@Test func filledButtonsNeverTakeTheAppWideTint() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let app = root.appending(path: "App")
    let files = try #require(FileManager.default.enumerator(atPath: app.path)).compactMap { $0 as? String }
    // Shows a test player only.
    let exempt: Set = ["MPVSpikeView.swift", "SettingsView.swift"]
    for file in files where file.hasSuffix(".swift") && !exempt.contains((file as NSString).lastPathComponent) {
        let lines = try String(contentsOf: app.appending(path: file), encoding: .utf8).components(separatedBy: "\n")
        for (number, line) in lines.enumerated() where line.contains(".buttonStyle(.borderedProminent)") {
            #expect((line + (number + 1 < lines.count ? lines[number + 1] : "")).contains(".tint("),
                    "App/\(file):\(number + 1): use .prominentButton(), or this button is white on white in Dark Mode")
        }
    }
}
