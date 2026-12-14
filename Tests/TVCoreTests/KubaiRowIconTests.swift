import Foundation
import Testing

// Settings-style rows (FormLabel, SettingsRow, SettingsActionRow, …) lead with `SettingsIcon`, which draws the glossy,
// colourful Kubai still that `KubaiSymbols.settings` (App/SettingsView.swift) names for the row's SF Symbol. A symbol
// missing from that table quietly falls back to a plain SF Symbol on a grey tile, and grey artwork looks just as plain:
// the owner caught both twice (#5128 on 12-07, again on a subscription's page on 12-14). The views can't run in a unit
// test, so this reads their source. When it fails, add the symbol to `KubaiSymbols.settings` with a colourful still
// (`k-<icon>-<colour>`, made with the Kubai pipeline) in App/Assets.xcassets/Kubai.

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// The helpers that lead a row with `SettingsIcon(symbol:tint:)`.
private let rowHelpers = ["FormLabel", "FormLink", "FormActionLabel", "SettingsRow", "SettingsLinkRow", "SettingsActionRow",
                          "SettingsWebRow", "SettingsIcon", "SourceVariableRowLabel", "BackupActionLabel", "AddSheetRow"]
/// Symbols whose rows may stay grey: Apple's own logo (Sign in with Apple).
private let greyAllowed: Set<String> = ["apple.logo"]
/// Symbols that rows get from a switch rather than a literal at the call: (file, the declaration that starts the switch).
private let symbolSwitches = [
    ("App/CloudDriveView.swift", "var symbol: String {"),            // Cloud drive rows
    ("App/HomeView.swift", "var symbol: String {"),                  // Settings › Watch Now sections
    ("App/AccountView.swift", "private func statusSymbol("),         // Account › feedback status rows
    ("App/PlaybackTagStyleView.swift", "static func symbol(_ kind:"), // Player info tag rows
    ("App/ColorThemes.swift", "var symbol: String {"),               // Custom colour theme rows
]

private func source(_ path: String) throws -> String {
    try String(contentsOf: root.appending(path: path), encoding: .utf8)
}

private func matches(_ pattern: String, in text: String) -> [[String]] {
    let regex = try! NSRegularExpression(pattern: pattern)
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

@Test func everyRowSymbolHasColourfulKubaiArtwork() throws {
    let (settings, tinted) = try kubaiTables()
    let symbols = try rowSymbols()
    #expect(symbols.count > 300, "the row scan found too few rows (\(symbols.count)): did a helper get renamed?")
    for (place, symbol) in symbols {
        let artwork = settings[symbol]
        #expect(artwork != nil, "\(place): row symbol \"\(symbol)\" has no Kubai artwork in KubaiSymbols.settings (it would draw a plain SF Symbol)")
        if let artwork, !greyAllowed.contains(symbol) {
            #expect(!artwork.hasSuffix("-gray"), "\(place): row symbol \"\(symbol)\" maps to grey artwork \(artwork); use a colourful still")
        }
        for variant in tinted[symbol] ?? [] where !greyAllowed.contains(symbol) {
            #expect(!variant.hasSuffix("-gray"), "\(place): \"\(symbol)\" has grey tinted artwork \(variant)")
        }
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
