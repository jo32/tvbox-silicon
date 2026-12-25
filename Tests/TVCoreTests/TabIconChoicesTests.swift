import Foundation
import Testing
@testable import TVCore

// Edit Tab Bar › Icons (#5525): each section's picked icon, `sf:<symbol>` or `kubai:<artwork>`, saved as one JSON object.

private func suite(_ name: String = #function) -> UserDefaults {
    let id = "tab-icons-\(name)-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: id)!
    defaults.removePersistentDomain(forName: id)
    return defaults
}

@Test func tabGlyphReadsBothKindsAndNothingElse() {
    #expect(TabGlyph(raw: "sf:star.fill") == .system("star.fill"))
    #expect(TabGlyph(raw: "sf:play.rectangle.fill") == .system("play.rectangle.fill"))
    #expect(TabGlyph(raw: "sf:square.grid.2x2.fill") == .system("square.grid.2x2.fill"))
    #expect(TabGlyph(raw: "kubai:k-music-pink") == .kubai("k-music-pink"))
    #expect(TabGlyph(raw: "kubai:k-radio-tower-coral")?.raw == "kubai:k-radio-tower-coral")
    #expect(TabGlyph(raw: "sf:heart.fill")?.name == "heart.fill")
    for bad in ["", "star.fill", "sf:", "sf:.star", "sf:star.", "sf:star..fill", "sf:Star.Fill", "sf:star fill", "sf:star\nfill",
                "sf:星", "SF:star.fill", "kubai:", "kubai:k-", "kubai:music-pink", "kubai:k-music--pink", "kubai:k-music-pink-",
                "kubai:k-music-pink-motion", "kubai:k-Music-pink", "kubai:k-music_pink", "kubai:../k-music", "symbol:star.fill",
                "sf:" + String(repeating: "a", count: 65), "kubai:k-" + String(repeating: "a", count: 63)] {
        #expect(TabGlyph(raw: bad) == nil, "\(bad.debugDescription) should not read")
    }
    // The longest names still read.
    #expect(TabGlyph(raw: "sf:" + String(repeating: "a", count: 64)) != nil)
    #expect(TabGlyph(raw: "kubai:k-" + String(repeating: "a", count: 62)) != nil)
}

@Test func tabIconPicksRoundTripAndGoBackToDefault() {
    var icons = TabIconChoices()
    #expect(icons.isEmpty && icons.stored == "")
    icons.set(.system("tv.fill"), for: "Watch Now")
    icons.set(.kubai("k-music-pink"), for: "Music")
    icons.set(.system("clock.fill"), for: "Playback History")
    #expect(icons.glyph(for: "Watch Now") == .system("tv.fill"))
    #expect(icons.glyph(for: "Discover") == nil)
    // Sorted keys: the same picks always save the same string.
    #expect(icons.stored == #"{"Music":"kubai:k-music-pink","Playback History":"sf:clock.fill","Watch Now":"sf:tv.fill"}"#)
    #expect(TabIconChoices(stored: icons.stored) == icons)
    // A new pick replaces the old one; nil goes back to the section's own icon.
    icons.set(.kubai("k-tv-cyan"), for: "Watch Now")
    #expect(icons.glyph(for: "Watch Now") == .kubai("k-tv-cyan"))
    icons.set(nil, for: "Watch Now")
    icons.set(nil, for: "Music")
    icons.set(nil, for: "Playback History")
    #expect(icons.isEmpty && icons.stored == "")
    // A section name that isn't one changes nothing.
    icons.set(.system("star.fill"), for: "")
    icons.set(.system("star.fill"), for: " Music")
    icons.set(.system("star.fill"), for: "Music\n")
    icons.set(.system("star.fill"), for: "../Music")
    #expect(icons.isEmpty)
}

@Test func tabIconPicksSaveToTheirOwnDefaultsAndResetLeavesTheTabOrder() {
    let first = suite(), second = suite("other")
    first.set("Discover,Music|Sources", forKey: "phoneTabOrder")
    var icons = TabIconChoices(defaults: first)
    #expect(icons.isEmpty)
    icons.set(.system("star.fill"), for: "Discover")
    icons.save(to: first)
    #expect(first.string(forKey: TabIconChoices.key) == #"{"Discover":"sf:star.fill"}"#)
    #expect(TabIconChoices(defaults: first).glyph(for: "Discover") == .system("star.fill"))
    #expect(TabIconChoices(defaults: second).isEmpty)
    #expect(second.object(forKey: TabIconChoices.key) == nil)
    TabIconChoices.reset(defaults: first)
    #expect(first.object(forKey: TabIconChoices.key) == nil)
    #expect(first.string(forKey: "phoneTabOrder") == "Discover,Music|Sources")
    // Saving no picks removes the key rather than leaving an empty value.
    first.set(#"{"Music":"sf:music.note"}"#, forKey: TabIconChoices.key)
    TabIconChoices().save(to: first)
    #expect(first.object(forKey: TabIconChoices.key) == nil)
}

@Test func damagedTabIconValuesReadAsWhatTheyCan() {
    for damaged in ["not json", "[1,2,3]", "\"sf:star.fill\"", "{", "null", "{\"Music\": 5}", "{\"Music\": null}", "{\"Music\": [\"sf:star.fill\"]}"] {
        #expect(TabIconChoices(stored: damaged).isEmpty, "\(damaged) should read as no picks")
    }
    // Good entries survive beside bad ones.
    let mixed = TabIconChoices(stored: #"{"Music":"sf:music.note","Discover":"star.fill","Bad\nName":"sf:star.fill","Sources":"kubai:k-grid-violet-motion","Live TV":"kubai:k-tv-cyan"}"#)
    #expect(mixed.glyphs == ["Music": .system("music.note"), "Live TV": .kubai("k-tv-cyan")])
    // A value far longer than any full set is not read at all.
    let huge = "{\"Music\":\"sf:music.note\",\"x\":\"" + String(repeating: "a", count: TabIconChoices.maxStoredLength) + "\"}"
    #expect(TabIconChoices(stored: huge).isEmpty)
    // A wrong type in the defaults (a restored or hand-edited value) reads as no picks.
    let defaults = suite()
    defaults.set(42, forKey: TabIconChoices.key)
    #expect(TabIconChoices(defaults: defaults).isEmpty)
}

@Test func tabIconPicksStopAtTheirLimit() {
    let names = (0..<40).map { "Section \($0)" }
    var raw: [String: TabGlyph] = [:]
    for name in names { raw[name] = .system("star.fill") }
    let read = TabIconChoices(raw)
    #expect(read.glyphs.count == TabIconChoices.maxEntries)
    // The same value always keeps the same entries: the first in the sections' sorted order.
    #expect(Set(read.glyphs.keys) == Set(names.sorted().prefix(TabIconChoices.maxEntries)))
    #expect(TabIconChoices(stored: TabIconChoices(raw).stored) == read)
    var full = read
    let kept = names.sorted()[0], left = names.sorted()[TabIconChoices.maxEntries]
    full.set(.system("heart.fill"), for: left)
    #expect(full.glyph(for: left) == nil)
    // A section already picked can still change.
    full.set(.system("heart.fill"), for: kept)
    #expect(full.glyph(for: kept) == .system("heart.fill"))
    full.set(nil, for: kept)
    full.set(.system("heart.fill"), for: left)
    #expect(full.glyph(for: left) == .system("heart.fill"))
}

// MARK: The app's side, read from its source (the views can't run in a unit test)

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func source(_ path: String) throws -> String {
    try String(contentsOf: root.appending(path: path), encoding: .utf8)
}

/// From `marker` to the first `end` after it: a table's closing bracket, or a property's closing brace.
private func block(after marker: String, in text: String, end close: String = "\n    ]") throws -> Substring {
    let start = try #require(text.range(of: marker), "missing `\(marker)`")
    let end = try #require(text.range(of: close, range: start.upperBound..<text.endIndex))
    return text[start.upperBound..<end.lowerBound]
}

private func strings(in text: Substring, pattern: String = #""([^"]+)""#) -> [String] {
    let regex = try! NSRegularExpression(pattern: pattern)
    let ns = String(text) as NSString
    return regex.matches(in: String(text), range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
}

@Test func tabIconPaletteHasArtworkAndASymbolForEveryKubaiIcon() throws {
    let more = try source("App/MoreView.swift")
    let kubai = strings(in: try block(after: "static let kubai: [String] = [", in: more))
    let symbols = strings(in: try block(after: "static let symbols: [String] = [", in: more))
    #expect(kubai.count >= 30 && symbols.count >= 30)
    #expect(Set(kubai).count == kubai.count && Set(symbols).count == symbols.count, "the palette lists an icon twice")
    // Icon Style's Kubai → SF Symbol table and its colours, as `IconStyle.symbol(for:)` reads a `k-<icon>-<colour>` name.
    let library = try source("App/SourcesLibraryView.swift")
    let plain = Set(strings(in: try block(after: "private static let plainSymbols: [String: String] = [", in: library),
                            pattern: #""([a-z0-9-]+)": ""#))
    let colours = Set(strings(in: try block(after: "private static let colors: [String: Color] = [", in: library),
                              pattern: #""([a-z]+)": "#))
    #expect(plain.count > 100 && colours.count > 10, "IconStyle's tables moved: update this test")
    let catalog = root.appending(path: "App/Assets.xcassets/Kubai")
    for name in kubai {
        #expect(TabGlyph.isKubaiName(name), "\(name) isn't a name a pick can save")
        #expect(FileManager.default.fileExists(atPath: catalog.appending(path: "\(name).imageset/\(name).png").path),
                "\(name) is missing from the asset catalog")
        var parts = name.dropFirst(2).split(separator: "-").map(String.init)
        if let last = parts.last, colours.contains(last), parts.count > 1 { parts.removeLast() }
        #expect(plain.contains(parts.joined(separator: "-")), "\(name) has no symbol in IconStyle for the tab bar to draw")
    }
    for name in symbols { #expect(TabGlyph.isSymbolName(name), "\(name) isn't a name a pick can save") }
    // Every section's own artwork is offered, so a viewer can always pick it back.
    let own = strings(in: try block(after: "var kubai: String {", in: more, end: "\n    }\n"), pattern: #":\s*"(k-[^"]+)""#)
    #expect(own.count >= 15)
    for name in own { #expect(kubai.contains(name), "the palette leaves out \(name), a section's own artwork") }
}

@Test func everySectionNameCanTakeAnIcon() throws {
    let rootView = try source("App/RootView.swift")
    let cases = rootView[try #require(rootView.range(of: "enum AppSection")).lowerBound...].prefix(1_600)
    let names = strings(in: cases, pattern: #"= "([^"]+)""#)
    #expect(names.contains("Watch Now") && names.contains("Playback History") && names.count >= 18)
    for name in names { #expect(TabIconChoices.isSectionName(name), "\(name) can't take an icon") }
}

@Test func tabBarSidebarAndMoreDrawThePickedIcon() throws {
    let rootView = try source("App/RootView.swift")
    let more = try source("App/MoreView.swift")
    // The tab bar and the iPad sidebar (both `tabLabel`), the System Symbols glyph and the editor's miniature bar.
    #expect(rootView.contains("Image(systemName: item.symbol(in: TabIconChoices(stored: storedTabIcons)))"))
    #expect(more.contains("section.symbol(in: TabIconChoices(stored: storedIcons))"))
    #expect(more.contains("Image(systemName: item.symbol(in: icons))"))
    // More's Kubai tiles and rows: no section draws `section.kubai` straight any more.
    #expect(!more.contains("GlyphTile(symbol: section.kubai"))
    #expect(more.components(separatedBy: "GlyphTile(symbol: section.tileGlyph(in:").count - 1 >= 3)
    // Edit Tab Bar opens the icons; the picks are their own setting, not part of the tab order.
    // The More tab, which isn't part of that order, has its own row there (#9955).
    #expect(more.contains("TabIconsSheet(sections: tabs.bar + tabs.more + moreTab)"))
}
