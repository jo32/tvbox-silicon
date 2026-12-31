import Foundation
import Testing

/// On macOS 15 the pushed detail page's system Back chevron has no glass platter: over dark artwork in Light Mode
/// it was drawn near-black and could not be seen (#11095, a repeat of #10094). A circular button with its own dark
/// disc and white glyph stays legible whatever the toolbar's appearance is. The macOS view can't run in a unit test,
/// so these read its source.

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func source(_ path: String) throws -> String {
    try String(contentsOf: root.appending(path: path), encoding: .utf8)
}

@Suite struct MacCircularBackButtonTests {
    @Test func discoverDetailUsesCircularBackButtonOnMac() throws {
        let detail = try source("App/DiscoverDetailView.swift")
        let lines = detail.split(separator: "\n").map(String.init)
        guard let index = lines.firstIndex(where: { $0.contains(".artUnderToolbar(dark ? .dark : .light)") }) else {
            Issue.record("the macOS art-under-toolbar branch is missing")
            return
        }
        #expect(lines[index + 1].contains(".macCircularBackButton()"),
                "the macOS art-under-toolbar branch must use the circular Back button")
    }

    @Test func circularBackButtonHidesSystemChevronAndDrawsDisc() throws {
        let glass = try source("App/GlassKit.swift")
        guard let start = glass.range(of: "private struct MacCircularBackButton: ViewModifier") else {
            Issue.record("MacCircularBackButton is missing")
            return
        }
        let tail = glass[start.upperBound...]
        guard let end = tail.range(of: "\n@MainActor private final class ToolbarAppearanceController") else {
            Issue.record("MacCircularBackButton is not bounded")
            return
        }
        let body = String(tail[..<end.lowerBound])
        #expect(body.contains(".navigationBarBackButtonHidden(true)"), "the invisible system chevron must be hidden")
        #expect(body.contains("ToolbarItem(placement: .navigation)"), "the button must sit at the leading toolbar edge")
        #expect(body.contains("Button { dismiss() }"), "the button must pop the pushed page")
        #expect(body.contains("chevron.left"), "the button must keep the familiar Back glyph")
        #expect(body.contains("foregroundStyle(.white)"), "the glyph must be white on every theme")
        #expect(body.contains("background(.black.opacity(0.62), in: Circle())"), "the disc must contrast with dark artwork")
        #expect(body.contains("Circle().strokeBorder(.white.opacity(0.28)"), "the disc needs a light rim")
        #expect(body.contains("L10n.text(\"Back\")"), "the button needs a localized accessibility label")
        #expect(body.contains(".accessibilityIdentifier(\"discover.detail.back\")"))
    }

    @Test func circularBackButtonIsMacOnly() throws {
        let glass = try source("App/GlassKit.swift")
        let lines = glass.split(separator: "\n", omittingEmptySubsequences: false)
        var activeMac = 0
        var depths: [Bool] = []
        var found = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#if ") {
                depths.append(trimmed == "#if os(macOS)")
                if trimmed == "#if os(macOS)" { activeMac += 1 }
            } else if trimmed == "#else" {
                if let last = depths.popLast() { depths.append(!last) }
                activeMac = depths.filter { $0 }.count
            } else if trimmed.hasPrefix("#elseif ") {
                if let last = depths.popLast() { depths.append(!last && trimmed == "#elseif os(macOS)") }
                activeMac = depths.filter { $0 }.count
            } else if trimmed.hasPrefix("#endif") {
                depths.popLast()
                activeMac = depths.filter { $0 }.count
            }
            if line.contains("private struct MacCircularBackButton: ViewModifier") {
                found = true
                #expect(activeMac > 0, "the Back button must be compiled only on macOS")
                break
            }
        }
        #expect(found)
    }

    @Test func backLabelExistsInEveryLocalization() throws {
        for language in ["en", "zh-Hans", "zh-Hant", "ja", "ko"] {
            let strings = try source("Sources/TVCore/Resources/\(language).lproj/Localizable.strings")
            #expect(strings.contains("\"Back\" = "), "\(language) is missing the Back key")
        }
    }
}
