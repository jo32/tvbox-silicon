import Foundation
import Testing

/// The Mac's Settings shows one category at a time, so a search result or the assistant must open the category that
/// draws the row: `MacSettingsCategory.for` and `macSettingsContent` have to agree on every anchored row.
@Test func macSettingsRowsSitInTheCategoryTheirSearchResultOpens() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let source = try String(contentsOf: root.appending(path: "App/SettingsView.swift"), encoding: .utf8)
    func body(from start: String, to end: String) throws -> Substring {
        let from = try #require(source.range(of: start)).upperBound
        return source[from..<(try #require(source.range(of: end, range: from..<source.endIndex)).lowerBound)]
    }

    // "case .a, .b: .page" and "case \"key\": .page", with the two defaults.
    let map = try body(from: "static func `for`(_ target: SettingsSearchTarget) -> MacSettingsCategory {", to: "\n    }\n")
    var rows: [String: String] = [:], keys: [String: String] = [:]
    for match in map.matches(of: /case ((?:\.\w+[,\s]*)+):\s*\.(\w+)/) {
        for name in match.1.matches(of: /\.(\w+)/) { rows[String(name.1)] = String(match.2) }
    }
    for match in map.matches(of: /case ((?:"\w+"[,\s]*)+):\s*\.(\w+)/) {
        for name in match.1.matches(of: /"(\w+)"/) { keys[String(name.1)] = String(match.2) }
    }
    #expect(rows.count > 40 && keys.count > 8)

    let content = try body(from: "private var macSettingsContent: some View {", to: "\n    }\n")
    var category = "", seen = 0
    for line in content.split(separator: "\n") {
        if let match = line.firstMatch(of: /if showing\(\.(\w+)\)/) { category = String(match.1) }
        if let match = line.firstMatch(of: /\.settingsAnchor\(\.playbackRow\("(\w+)"\)\)/) {
            seen += 1
            #expect(keys[String(match.1), default: "playback"] == category, "playback.\(match.1) is drawn in \(category)")
        } else if let match = line.firstMatch(of: /\.settingsAnchor\(\.(\w+)\)/) {
            seen += 1
            #expect(rows[String(match.1), default: "account"] == category, "\(match.1) is drawn in \(category)")
        }
    }
    #expect(seen > 50)
}
