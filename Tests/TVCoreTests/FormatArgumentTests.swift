import Foundation
import Testing

/// `String(format:)` takes `CVarArg`s, so `x > 0 ? a / x : 0` and `optional ?? 0` can pass the bare `0` as an Int
/// where the format reads a double (`%f`): Foundation then logs a fault and the text comes out wrong. 1.8.55's Sharper
/// Picture line did it about once a second on the Mac. A double's fallback is written `0.0`.
struct FormatArgumentTests {
    @Test func noIntegerZeroStandsInForADouble() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let floating = /%[-+ 0#]*[0-9]*(\.[0-9]+)?[fFeEgG]/
        let bareZero = /(\?\?\s*0|:\s*0)\s*[,)]/
        var offenders: [String] = []
        for folder in ["Sources", "App"] {
            let enumerator = FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil)
            while let url = enumerator?.nextObject() as? URL {
                guard url.pathExtension == "swift" else { continue }
                let text = try String(contentsOf: url, encoding: .utf8)
                for call in Self.calls(in: text) where call.format.contains(floating) && call.arguments.contains(bareZero) {
                    offenders.append("\(url.lastPathComponent): \(call.format)")
                }
            }
        }
        #expect(offenders.isEmpty, "write 0.0 for a double's fallback in \(offenders)")
    }

    /// Each `String(format: "...", ...)` in `text`: its format and the text of its arguments.
    static func calls(in text: String) -> [(format: String, arguments: Substring)] {
        var calls: [(String, Substring)] = []
        var rest = text[...]
        while let start = rest.range(of: "String(format: \"") {
            var index = start.upperBound, escaped = false
            while index < rest.endIndex, escaped || rest[index] != "\"" { escaped = !escaped && rest[index] == "\\"; index = rest.index(after: index) }
            guard index < rest.endIndex else { break }
            let format = String(rest[start.upperBound..<index])
            var depth = 1, end = rest.index(after: index)
            while end < rest.endIndex, depth > 0 {
                if rest[end] == "(" { depth += 1 } else if rest[end] == ")" { depth -= 1 }
                end = rest.index(after: end)
            }
            calls.append((format, rest[rest.index(after: index)..<end]))
            rest = rest[end...]
        }
        return calls
    }

    @Test func theCheckFindsTheMistake() {
        let source = #"let a = String(format: "lead %.0f ms", shown > 0 ? lead / shown : 0); let b = String(format: "%.1f fps", rate ?? 0.0)"#
        let found = Self.calls(in: source)
        #expect(found.map(\.format) == ["lead %.0f ms", "%.1f fps"])
        #expect(found[0].arguments.contains(/(\?\?\s*0|:\s*0)\s*[,)]/))
        #expect(!found[1].arguments.contains(/(\?\?\s*0|:\s*0)\s*[,)]/))
    }
}
