import Foundation
import Testing

/// Pages pushed from Settings on the Mac keep the toolbar's backing and fade under it (#9194, #9308): the
/// section root's bandless toolbar doesn't reach them, and a grouped form takes no scroll edge style, so only
/// the source shows whether each pushed page asks for the edge itself.
@Test func settingsPagesAskForTheirToolbarEdge() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    for file in ["App/SettingsView.swift", "App/FeedbackView.swift", "App/GlassKit.swift"] {
        let text = try String(contentsOf: root.appending(path: file), encoding: .utf8)
        #expect(text.contains("settingsToolbarEdge"), "\(file) no longer asks for the settings toolbar edge")
    }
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
