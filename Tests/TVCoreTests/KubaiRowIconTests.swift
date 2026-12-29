import Foundation
import Testing
@testable import TVCore

// Settings-style rows (FormLabel, SettingsRow, SettingsActionRow, …) lead with `SettingsIcon`, which draws the glossy,
// colourful Kubai still that `KubaiSymbols.settings` (App/SettingsView.swift) names for the row's SF Symbol, and menu
// items (`Label(title, menuIcon:)`) draw the Kubai line icon `MenuIcon.kubai` (App/MenuIcons.swift) names. A symbol
// missing from either table quietly falls back to a plain SF Symbol: the owner caught that three times (#5128 on 12-07,
// a subscription's page on 12-14, the leaderboard and Picture Aspect Ratio rows on 12-16). The views can't run in a unit
// test, so this reads their source. When it fails, add the symbol to the table with Kubai art: a still `k-<icon>-<colour>`
// in App/Assets.xcassets/Kubai for rows, a line symbol `m-<icon>` in App/Assets.xcassets/KubaiMenu for menus.

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// The helpers that lead a row with `SettingsIcon(symbol:tint:)`.
private let rowHelpers = ["FormLabel", "FormLink", "FormActionLabel", "SettingsRow", "SettingsLinkRow", "SettingsActionRow",
                          "SettingsWebRow", "SettingsIcon", "SourceVariableRowLabel", "BackupActionLabel", "AddSheetRow",
                          "PlayerPanelRow", "PlayerPanelTile", "panelRow"]
/// Row symbols that stay SF on purpose: the Show All / Show Less disclosure on Account's contributed code is a control.
private let rowKeepsSF: Set<String> = ["chevron.down", "chevron.up"]
/// Symbols that rows get from a switch rather than a literal at the call: (file, the declaration that starts the switch).
private let symbolSwitches = [
    ("App/CloudDriveView.swift", "var symbol: String {"),            // Cloud drive rows
    ("App/HomeView.swift", "var symbol: String {"),                  // Settings › Watch Now sections
    ("App/AccountView.swift", "static func statusSymbol("),         // Account › feedback status rows
    ("App/PlaybackTagStyleView.swift", "static func symbol(_ kind:"), // Player info tag rows
    ("App/ColorThemes.swift", "var symbol: String {"),               // Custom colour theme rows
    ("App/BackupViews.swift", "static func symbol(_ part: BackupPart)"), // Copy from iPhone or iPad's parts to send
    ("App/MusicLibraryGroup.swift", "var symbol: String {"),        // Music › My Library chips and tiles
]

private func source(_ path: String) throws -> String {
    try String(contentsOf: root.appending(path: path), encoding: .utf8)
}

private func matches(_ pattern: String, in text: String, lines: Bool = false) -> [[String]] {
    let regex = try! NSRegularExpression(pattern: pattern, options: lines ? .anchorsMatchLines : [])
    let ns = text as NSString
    return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
        (0..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? "" : ns.substring(with: match.range(at: $0)) }
    }
}

/// `KubaiSymbols.settings` and every artwork `KubaiSymbols.tinted` can pick, read from the source.
private func kubaiTables() throws -> (settings: [String: String], tinted: [String: [String]]) {
    let text = try source("App/SettingsView.swift")
    let start = try #require(text.range(of: "static let settings: [String: String] = ["))
    let end = try #require(text.range(of: "\n    ]\n", range: start.upperBound..<text.endIndex))
    var settings: [String: String] = [:]
    for m in matches(#""([^"]+)": "(k-[^"]+)""#, in: String(text[start.upperBound..<end.lowerBound])) { settings[m[1]] = m[2] }
    let tintStart = try #require(text.range(of: "static let tinted: [String: [Color: String]] = ["))
    let tintEnd = try #require(text.range(of: "\n    ]\n", range: tintStart.upperBound..<text.endIndex))
    var tinted: [String: [String]] = [:]
    for line in text[tintStart.upperBound..<tintEnd.lowerBound].split(separator: "\n") {
        guard let symbol = matches(#"^\s*"([^"]+)":"#, in: String(line)).first?[1] else { continue }
        tinted[symbol] = matches(#""(k-[^"]+)""#, in: String(line)).map { $0[1] }
    }
    return (settings, tinted)
}

private func appSources() throws -> [(path: String, text: String)] {
    let app = root.appending(path: "App")
    let walker = try #require(FileManager.default.enumerator(atPath: app.path))
    return try walker.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }.sorted().map { ("App/" + $0, try source("App/" + $0)) }
}

/// The argument after `symbol:` up to the next top-level comma or the call's closing parenthesis.
private func argument(in text: String, from index: String.Index) -> String {
    var depth = 0, inString = false, i = index
    while i < text.endIndex {
        let c = text[i]
        if inString { if c == "\"" { inString = false } else if c == "\\" { i = text.index(after: i) } }
        else if c == "\"" { inString = true }
        else if c == "(" || c == "[" { depth += 1 }
        else if c == ")" || c == "]" { if depth == 0 { break }; depth -= 1 }
        else if c == "," && depth == 0 { break }
        i = text.index(after: i)
    }
    return String(text[index..<i])
}

/// The SF Symbol names a row is given at its call: string literals in the `symbol:` argument, leaving out the ones a
/// condition compares with (`provider == "apple" ? "apple.logo" : …`).
private func rowSymbols() throws -> [(place: String, symbol: String)] {
    var found: [(String, String)] = []
    let call = try NSRegularExpression(pattern: #"\b("# + rowHelpers.joined(separator: "|") + #")\s*\(\s*symbol:\s*"#)
    for (path, text) in try appSources() {
        let ns = text as NSString
        for match in call.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let start = try #require(Range(match.range, in: text)).upperBound
            let line = text[..<start].filter { $0 == "\n" }.count + 1
            for literal in matches(#"(==\s*|!=\s*)?"([^"\\]*)""#, in: argument(in: text, from: start)) where literal[1].isEmpty {
                found.append(("\(path):\(line)", literal[2]))
            }
        }
    }
    for (path, marker) in symbolSwitches {
        let text = try source(path)
        let start = try #require(text.range(of: marker), "\(path) no longer has `\(marker)`: update symbolSwitches")
        var depth = 0, i = start.lowerBound, opened = false
        while i < text.endIndex {
            if text[i] == "{" { depth += 1; opened = true } else if text[i] == "}" { depth -= 1; if opened && depth == 0 { break } }
            i = text.index(after: i)
        }
        // A case's value, after its colon (`case "fixed", "adopted": "checkmark.circle.fill"`), not the strings it matches.
        for literal in matches(#":\s*"([^"\\]*)""#, in: String(text[start.lowerBound..<i])) {
            found.append(("\(path) \(marker)", literal[1]))
        }
    }
    return found
}

@Test func everyRowSymbolHasKubaiArtwork() throws {
    let settings = try kubaiTables().settings
    let symbols = try rowSymbols()
    #expect(symbols.count > 300, "the row scan found too few rows (\(symbols.count)): did a helper get renamed?")
    for (place, symbol) in symbols where !rowKeepsSF.contains(symbol) {
        #expect(settings[symbol] != nil, "\(place): row symbol \"\(symbol)\" has no Kubai artwork in KubaiSymbols.settings (it would draw a plain SF Symbol)")
    }
}

@Test func everyKubaiArtworkIsInTheAssetCatalog() throws {
    let (settings, tinted) = try kubaiTables()
    let catalog = root.appending(path: "App/Assets.xcassets/Kubai")
    for artwork in Set(settings.values).union(tinted.values.flatMap { $0 }) {
        let png = catalog.appending(path: "\(artwork).imageset/\(artwork).png")
        #expect(FileManager.default.fileExists(atPath: png.path), "\(artwork) is named in KubaiSymbols but missing from the asset catalog")
    }
}

@Test func rowHelpersDrawTheirIconThroughSettingsIcon() throws {
    // Only `SettingsIcon` turns a symbol into a picture (its SF fallback is the System icon style). A row helper that draws
    // `Image(systemName: symbol)` itself skips the Kubai table.
    for (path, text) in try appSources() {
        for helper in rowHelpers where helper != "SettingsIcon" {
            guard let found = text.range(of: #"struct "# + helper + #"\b"#, options: .regularExpression) else { continue }
            let start = found
            var depth = 0, i = start.lowerBound, opened = false
            while i < text.endIndex {
                if text[i] == "{" { depth += 1; opened = true } else if text[i] == "}" { depth -= 1; if opened && depth == 0 { break } }
                i = text.index(after: i)
            }
            let body = text[start.lowerBound..<i]
            #expect(!body.contains("Image(systemName: symbol"), "\(path): \(helper) draws its symbol itself; lead with SettingsIcon(symbol:tint:)")
        }
    }
}

// MARK: Menus

/// Menu items that keep their SF Symbol on purpose: no fitting Kubai line icon (MenuIcons.swift), such as unfavourite,
/// unlock, Play Next and Add to Up Next.
private let menuKeepsSF: Set<String> = ["heart.slash", "lock", "lock.open", "square.on.square.slash",
                                        "text.line.first.and.arrowtriangle.forward", "text.line.last.and.arrowtriangle.forward"]

/// `MenuIcon.kubai`, read from the source: SF Symbol name → Kubai line icon name.
private func menuTable() throws -> [String: String] {
    let text = try source("App/MenuIcons.swift")
    let start = try #require(text.range(of: "static let kubai: [String: String] = ["))
    let end = try #require(text.range(of: "\n    ]\n", range: start.upperBound..<text.endIndex))
    var table: [String: String] = [:]
    for m in matches(#""([^"]+)": "([^"]+)""#, in: String(text[start.upperBound..<end.lowerBound])) { table[m[1]] = m[2] }
    return table
}

/// The body of every `{ … }` that opens at one of `opener`'s matches.
private func blocks(_ opener: String, in text: String) -> [(offset: Int, body: Substring)] {
    let ns = text as NSString
    return (try! NSRegularExpression(pattern: opener)).matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
        guard let range = Range(match.range, in: text) else { return nil }
        var depth = 1, i = range.upperBound
        while i < text.endIndex && depth > 0 {
            if text[i] == "{" { depth += 1 } else if text[i] == "}" { depth -= 1 }
            i = text.index(after: i)
        }
        return (match.range.location, text[range.upperBound..<i])
    }
}

@Test func everyMenuIconSymbolHasAKubaiLineIcon() throws {
    let table = try menuTable()
    let catalog = root.appending(path: "App/Assets.xcassets/KubaiMenu")
    for name in Set(table.values) {
        #expect(FileManager.default.fileExists(atPath: catalog.appending(path: "m-\(name).symbolset/m-\(name).svg").path),
                "MenuIcon.kubai names m-\(name), which is missing from App/Assets.xcassets/KubaiMenu")
    }
    var count = 0
    let call = try NSRegularExpression(pattern: #"(menuIcon:\s*|MenuIcon\.(?:image|uiImage|pageImage)\(\s*)"#)
    for (path, text) in try appSources() where path != "App/MenuIcons.swift" {
        let ns = text as NSString
        for match in call.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let start = try #require(Range(match.range, in: text)).upperBound
            let line = text[..<start].filter { $0 == "\n" }.count + 1
            for literal in matches(#"(==\s*|!=\s*)?"([^"\\]*)""#, in: argument(in: text, from: start)) where literal[1].isEmpty {
                count += 1
                if menuKeepsSF.contains(literal[2]) { continue }
                #expect(table[literal[2]] != nil, "\(path):\(line): menu icon \"\(literal[2])\" has no Kubai line icon in MenuIcon.kubai (it would draw a plain SF Symbol)")
            }
        }
    }
    #expect(count > 150, "the menu scan found too few menu icons (\(count)): did `menuIcon:` get renamed?")
}

/// The picker's source types name their symbols in a property, which the scan of `menuIcon:` literals can't see.
@Test func everySourceTypeInTheMenuHasAKubaiLineIcon() throws {
    let table = try menuTable()
    let text = try #require(try appSources().first { $0.0 == "App/SitesView.swift" }?.1)
    let kinds = try #require(blocks(#"extension RecommendationSourceKind \{"#, in: text).first?.body)
    let symbols = try #require(blocks(#"var symbol: String \{"#, in: String(kinds)).first?.body)
    let names = matches(#"case \.\w+: "([^"]+)""#, in: String(symbols)).map { $0[1] }
    #expect(names.count == RecommendationSourceKind.allCases.count)
    for name in names { #expect(table[name] != nil, "source type icon \(name) has no Kubai line icon") }
}

@Test func menusDrawKubaiLineIconsNotSFSymbols() throws {
    // A menu item written `Label(title, systemImage:)` skips MenuIcon and stays an SF Symbol; write `menuIcon:`.
    for (path, text) in try appSources() {
        for (offset, body) in blocks(#"\b(contextMenu\s*(\(menuItems:\s*)?\{|Menu\s*\{|Menu\([^\n{]*?\)\s*\{)"#, in: text) {
            for m in matches(#"systemImage:\s*"([^"\\]+)""#, in: String(body)) where !menuKeepsSF.contains(m[1]) {
                let line = (text as NSString).substring(to: offset).filter { $0 == "\n" }.count + 1
                Issue.record("\(path):\(line): a menu draws \"\(m[1])\" with systemImage:; use menuIcon: (and add the symbol to MenuIcon.kubai)")
            }
        }
    }
}

/// The players' buttons draw their Kubai icons through `PlayerIcon` (App/PlayerIcons.swift).
@Test func playerButtonsDrawKubaiIcons() throws {
    let table = try source("App/PlayerIcons.swift")
    let icons = matches(#"^ +"([^"]+)": "([^"]+)",$"#, in: table, lines: true)
    #expect(icons.count > 40)
    for icon in icons {
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "App/Assets.xcassets/KubaiPlayer/p-\(icon[2]).symbolset/p-\(icon[2]).svg").path),
                "PlayerIcon names p-\(icon[2]), which is missing from App/Assets.xcassets/KubaiPlayer")
    }
    for path in ["MobilePlayer", "PlayerView", "PlayerControls", "PlayerPanel", "PlayerEpisodes", "PlayerChannels", "TVPlayerEpisodes"] {
        #expect(try !source("App/\(path).swift").contains("Image(systemName:"), "App/\(path).swift: draw the player's pictures with PlayerIcon")
    }
}

@Test func sourcesOverviewRowsLeadWithKubaiArtwork() throws {
    // The Sources overview's tiles and rows (App/SourcesLibraryView.swift) draw a Kubai still through GlyphTile: every
    // page's `SourcesPage.icon`, and the literal artwork of All Sources. A name missing from the catalog draws nothing.
    let text = try source("App/SourcesLibraryView.swift")
    let start = try #require(text.range(of: "enum SourcesPage: String"))
    let iconStart = try #require(text.range(of: "    var icon: String {", range: start.upperBound..<text.endIndex))
    let iconEnd = try #require(text.range(of: "\n    }\n", range: iconStart.upperBound..<text.endIndex))
    let icons = matches(#"case \.(\w+): "([^"]+)""#, in: String(text[iconStart.upperBound..<iconEnd.lowerBound]))
    let casesLine = try #require(matches(#"enum SourcesPage: String[^\n]*\n\s*case ([^\n]+)"#, in: text).first)
    let cases = casesLine[1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    #expect(Set(icons.map { $0[1] }) == Set(cases), "every Sources page needs a Kubai icon")
    let literals = matches(#"(?:LibraryTile|OverviewRow)\(symbol: "([^"]+)""#, in: text).map { $0[1] }
    #expect(!literals.isEmpty, "the scan found no overview tiles: did LibraryTile get renamed?")
    // Every other tile or row names a page's icon.
    #expect(matches(#"(?:LibraryTile|OverviewRow)\(symbol: (?!"|page\.icon|SourcesPage\.\w+\.icon)"#, in: text).isEmpty,
            "an overview tile's icon must be Kubai artwork")
    let catalog = root.appending(path: "App/Assets.xcassets/Kubai")
    for artwork in Set(icons.map { $0[2] } + literals) {
        #expect(artwork.hasPrefix("k-"), "\(artwork) is not Kubai artwork")
        let png = catalog.appending(path: "\(artwork).imageset/\(artwork).png")
        #expect(FileManager.default.fileExists(atPath: png.path), "\(artwork) is missing from the asset catalog")
    }
}

@Test func kubaiGlyphOnlyPlaysMotionThatExists() throws {
    // Most Kubai stills have no `<name>-motion` strip (49 of 294 imagesets do): KubaiGlyph swapping to a
    // missing strip drew nothing while its row was hovered, pressed or focused (#7945), so play() must
    // check the asset exists first. The view can't run in a unit test, so this reads its source.
    let text = try source("App/SourcesLibraryView.swift")
    #expect(text.contains("guard !reduceMotion, !playing, hasMotion else { return }"),
            "KubaiGlyph.play() must not swap to a motion strip without checking it exists")
    #expect(text.contains("UIImage(named: name + \"-motion\") != nil"))
    #expect(text.contains("NSImage(named: name + \"-motion\") != nil"))
    // The report's three icons indeed have no motion strip, which is why they vanished on hover.
    let catalog = root.appending(path: "App/Assets.xcassets/Kubai")
    for artwork in ["k-circle-check-green", "k-key-round-orange", "k-toggle-green"] {
        #expect(FileManager.default.fileExists(atPath: catalog.appending(path: "\(artwork).imageset").path))
        #expect(!FileManager.default.fileExists(atPath: catalog.appending(path: "\(artwork)-motion.imageset").path),
                "\(artwork) gained a motion strip: update this test's examples")
    }
}
