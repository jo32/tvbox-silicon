import Foundation
import Testing

// Toolbar and navigation-bar buttons draw Kubai line icons, as the menus do (owner, 12-14): a view names the SF Symbol
// it means and goes through `MenuIcon` (`Image(kubaiLine:)`, `Label(_, menuIcon:)`, `Button(_, menuIcon:)`), whose one
// table (App/MenuIcons.swift) picks the Kubai symbol. The views can't run in a unit test, so this reads their source:
// every `.toolbar { }` block, `ToolbarItem`/`ToolbarItemGroup` and the toolbar-only views below must not draw a raw SF
// Symbol (`Image(systemName:)`, `systemImage:`), and a name they hand to `MenuIcon` must be in its table, or it would
// quietly stay SF. Symbols Kubai has nothing for go in `keptSF` with the reason.

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// SF Symbols a toolbar may keep.
private let keptSF: Set<String> = [
    "chevron.left", "chevron.backward",  // Back buttons look like the system's own Back.
]

/// Single uses kept on purpose, as "File.swift symbol".
private let keptUses: Set<String> = [
    // The More tab's layout switch belongs to the tab bar work (its own change).
    "MoreView.swift list.bullet", "MoreView.swift square.grid.2x2",
]

/// Views drawn only as toolbar items, outside any `.toolbar { }` block of their own.
private let toolbarViews = ["AssistantToolbarButton", "IncognitoMenu", "DiscoverGridSizeMenu"]

/// The source with comments and the insides of string literals blanked to spaces, so braces in them don't count.
private func code(_ text: String) -> [UInt8] {
    var out = Array(text.utf8)
    let s = out
    var i = 0
    func blank(_ from: Int, _ to: Int) { for k in from..<min(to, s.count) where s[k] != 10 { out[k] = 32 } }
    while i < s.count {
        if s[i] == 47, i + 1 < s.count, s[i + 1] == 47 {  // //
            var j = i; while j < s.count, s[j] != 10 { j += 1 }
            blank(i, j); i = j
        } else if s[i] == 47, i + 1 < s.count, s[i + 1] == 42 {  // /*
            var j = i + 2; while j + 1 < s.count, !(s[j] == 42 && s[j + 1] == 47) { j += 1 }
            blank(i, j + 2); i = j + 2
        } else if s[i] == 34 {  // "
            if i + 2 < s.count, s[i + 1] == 34, s[i + 2] == 34 {
                var j = i + 3; while j + 2 < s.count, !(s[j] == 34 && s[j + 1] == 34 && s[j + 2] == 34) { j += 1 }
                blank(i + 3, j); i = j + 3
            } else {
                var j = i + 1
                while j < s.count, s[j] != 34, s[j] != 10 { j += s[j] == 92 ? 2 : 1 }
                blank(i + 1, j); i = j + 1
            }
        } else { i += 1 }
    }
    return out
}

/// The index of the bracket closing the one at `start` (`{` or `(`).
private func closing(_ s: [UInt8], _ start: Int) -> Int {
    var depth = 0
    for k in start..<s.count {
        if s[k] == 123 || s[k] == 40 { depth += 1 } else if s[k] == 125 || s[k] == 41 { depth -= 1; if depth == 0 { return k } }
    }
    return s.count
}

/// The toolbar parts of a file, as byte ranges of its text.
private func toolbarSpans(_ text: String) -> [Range<Int>] {
    let s = code(text), blanked = String(decoding: s, as: UTF8.self)
    var spans: [Range<Int>] = []
    let patterns = [#"\.toolbar\s*\{"#, #"\.toolbar\s*\(content:\s*\{"#, #"\bToolbarItem(Group)?\s*\("#]
        + toolbarViews.map { #"\bstruct "# + $0 + #"\b[^{]*\{"# }
    for pattern in patterns {
        let regex = try! NSRegularExpression(pattern: pattern)
        let ns = blanked as NSString
        for match in regex.matches(in: blanked, range: NSRange(location: 0, length: ns.length)) {
            // The view is ASCII up to here in practice, but count bytes to be safe.
            let start = ns.substring(to: match.range.location + match.range.length - 1).utf8.count
            spans.append(start..<closing(s, start))
        }
    }
    return spans
}

private func menuIconTable() throws -> Set<String> {
    let text = try String(contentsOf: root.appending(path: "App/MenuIcons.swift"), encoding: .utf8)
    let table = text.components(separatedBy: "static let kubai: [String: String] = [")[1].components(separatedBy: "\n    ]")[0]
    let regex = try NSRegularExpression(pattern: #""([^"]+)": ""#)
    return Set(regex.matches(in: table, range: NSRange(table.startIndex..., in: table)).map { (table as NSString).substring(with: $0.range(at: 1)) })
}

/// Every raw SF Symbol, and every name `MenuIcon` doesn't know, in the toolbars of one file's text, as
/// "File.swift:line what".
private func toolbarIconProblems(in text: String, file: String, table: Set<String>) -> Set<String> {
    let call = try! NSRegularExpression(pattern: #"(systemName|systemImage|kubaiLine|menuIcon)\s*:\s*([^,)\n{]*)"#)
    let literal = try! NSRegularExpression(pattern: #""([^"]+)""#)
    var problems: Set<String> = []
    let bytes = Array(text.utf8)
    for span in toolbarSpans(text) {
        let part = String(decoding: bytes[span], as: UTF8.self), ns = part as NSString
        for match in call.matches(in: part, range: NSRange(location: 0, length: ns.length)) {
            let kind = ns.substring(with: match.range(at: 1)), argument = ns.substring(with: match.range(at: 2))
            // The names a symbol argument can take: its literals, but not one it is compared with
            // (`layout == "grid" ? "list.bullet" : "square.grid.3x3"`).
            let arg = argument as NSString
            let names = literal.matches(in: argument, range: NSRange(location: 0, length: arg.length))
                .filter { !arg.substring(to: $0.range.location).trimmingCharacters(in: .whitespaces).hasSuffix("=") }
                .map { arg.substring(with: $0.range(at: 1)) }
            let offset = span.lowerBound + ns.substring(to: match.range.location).utf8.count
            let line = bytes[..<offset].filter { $0 == 10 }.count + 1
            let place = "\(file):\(line)"
            let raw = kind == "systemName" || kind == "systemImage"
            if names.isEmpty, raw { problems.insert("\(place) \(kind): \(argument.trimmingCharacters(in: .whitespaces))") }
            for name in names where !keptSF.contains(name) && !keptUses.contains("\(file) \(name)") {
                if raw { problems.insert("\(place) \(kind): \"\(name)\" (use Image(kubaiLine:) / menuIcon:)") }
                else if !table.contains(name) { problems.insert("\(place) \(kind): \"\(name)\" is not in MenuIcon.kubai") }
            }
        }
    }
    return problems
}

/// The same for every view in App/.
private func toolbarIconProblems() throws -> [String] {
    let table = try menuIconTable()
    let files = FileManager.default.enumerator(at: root.appending(path: "App"), includingPropertiesForKeys: nil)!
        .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    var problems: Set<String> = []
    for file in files {
        problems.formUnion(toolbarIconProblems(in: try String(contentsOf: file, encoding: .utf8), file: file.lastPathComponent, table: table))
    }
    return problems.sorted()
}

@Test func toolbarButtonsUseKubaiLineIcons() throws {
    let problems = try toolbarIconProblems()
    #expect(problems.isEmpty, "Toolbar icons that skip the Kubai table:\n\(problems.joined(separator: "\n"))")
}

@Test func toolbarIconGuardSeesTheToolbars() throws {
    // The guard reads what it should: Discover's toolbar and a toolbar-only view are found, and their icons are named.
    let discover = try String(contentsOf: root.appending(path: "App/DiscoverView.swift"), encoding: .utf8)
    let spans = toolbarSpans(discover), bytes = Array(discover.utf8)
    let text = spans.map { String(decoding: bytes[$0], as: UTF8.self) }.joined()
    #expect(text.contains("Image(kubaiLine: \"text.magnifyingglass\")"))
    #expect(text.contains("DiscoverGridSizeMenu") || text.contains("Poster Size"))
    #expect(try menuIconTable().contains("ellipsis"))
    // And it fails a raw SF Symbol, an unknown name and a Label's systemImage, but not a Back chevron or a comparison.
    let sample = """
        .toolbar {
            ToolbarItem { Button { } label: { Image(systemName: "gearshape") } }
            Button("A") { }.overlay { Label("B", systemImage: on ? "eye" : "eye.slash") }
            Image(kubaiLine: "no.such.symbol")
            Image(systemName: "chevron.left")
            Label("C", menuIcon: mode == "grid" ? "trash" : "xmark")
        }
        """
    let found = toolbarIconProblems(in: sample, file: "Sample.swift", table: try menuIconTable())
    #expect(found.count == 4, "\(found.sorted())")
}
