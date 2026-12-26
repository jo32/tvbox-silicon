import Foundation
import Testing

/// iPadOS 26's sidebar is a leading safe-area inset over a full-width page. A GeometryReader around
/// Settings takes that full width, so a pushed page is centred as if the sidebar were closed and its
/// left side sits under the sidebar (#9431). iPhone and iPad never read the reader's size.
@Test func settingsFormOnIOSDoesNotUseGeometryReader() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let source = try String(contentsOf: root.appending(path: "App/SettingsView.swift"), encoding: .utf8)
    let start = try #require(source.range(of: "func settingsForm(_ title: String, glow: Bool = false) -> some View {"))
    let rest = source[start.lowerBound...]
    let end = try #require(rest.range(of: "\n    #if os(macOS)\n    @ViewBuilder fileprivate func toolbarTitleLeftOut"))
    let function = String(rest[..<end.lowerBound])
    let iosStart = try #require(function.range(of: "#if os(iOS)"))
    let iosRest = function[iosStart.upperBound...]
    let iosEnd = try #require(iosRest.range(of: "#else"))
    let iosBody = String(iosRest[..<iosEnd.lowerBound])
    #expect(!iosBody.contains("GeometryReader {"),
            "settingsForm on iOS must lay out in the safe area beside the iPad sidebar, not in a GeometryReader")
    #expect(iosBody.contains("Layout.settingsWidth"),
            "settingsForm on iOS still caps the form at the reading width")
}
