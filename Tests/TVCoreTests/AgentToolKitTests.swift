import Foundation
import Testing
@testable import TVCore

// The pure parts of the assistant's app tools (App/Agent/Tools): arguments, ids, caps, scripts' lines and diffs.

@Test func agentIDsRoundTripAndRefuseOthers() throws {
    let id = AgentToolKit.encodeID("v", ["abc", "src_1", "/vod/42?x=一"])
    #expect(id.hasPrefix("v_"))
    #expect(!id.contains("=") && !id.contains("+") && !id.contains("/"))
    #expect(try AgentToolKit.decodeID(id, prefix: "v", count: 3) == ["abc", "src_1", "/vod/42?x=一"])
    #expect(throws: AgentToolError.self) { try AgentToolKit.decodeID(id, prefix: "s", count: 3) }
    #expect(throws: AgentToolError.self) { try AgentToolKit.decodeID(id, prefix: "v", count: 2) }
    #expect(throws: AgentToolError.self) { try AgentToolKit.decodeID("v_!!!", prefix: "v", count: 3) }
    // Short, whatever the parts: the model copies ids into its calls.
    let long = AgentToolKit.encodeID("v", ["abc", "src_1", "https://example.com/vod/" + String(repeating: "x", count: 200)])
    #expect(long.count == 12)
    #expect(AgentToolKit.encodeID("v", ["abc", "src_1", "/vod/42?x=一"]) == id)
    // An id from before handles (base64url JSON) still reads.
    let old = "v_" + Data(#"["abc","src_1","\/vod\/1"]"#.utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    #expect(try AgentToolKit.decodeID(old, prefix: "v", count: 3) == ["abc", "src_1", "/vod/1"])
    // A handle nobody made says to look again.
    do { _ = try AgentToolKit.decodeID("v_0123456789", prefix: "v", count: 3); Issue.record("decoded an unknown handle") }
    catch let error as AgentToolError { #expect(error.message.contains("no longer known")) }
    // A digest is stable and never shows its input.
    #expect(AgentToolKit.digest("https://a.example/x?token=secret") == AgentToolKit.digest("https://a.example/x?token=secret"))
    #expect(AgentToolKit.digest("a").count == 16)
    #expect(AgentToolKit.digest("a") != AgentToolKit.digest("b"))
    #expect(AgentToolKit.digest("") == "cbf29ce484222325")
}

@Test func agentResultsAreCapped() {
    let (items, more) = AgentToolKit.capped(Array(1...45), limit: 30)
    #expect(items == Array(1...30) && more == 15)
    #expect(AgentToolKit.capped([1, 2], limit: 30).more == 0)
    #expect(AgentToolKit.capped([1, 2], limit: -1).items.isEmpty)
    #expect(AgentToolKit.clip("  abcdef  ", 4) == "abc…")
    #expect(AgentToolKit.clip("abc", 4) == "abc")
}

@Test func agentPaginationHasOffsetsAndTotals() {
    let first = AgentToolKit.paginated(Array(1...45), offset: 0, limit: 30)
    #expect(first.items == Array(1...30))
    #expect(first.total == 45 && first.more == 15 && first.nextOffset == 30)

    let last = AgentToolKit.paginated(Array(1...45), offset: 30, limit: 30)
    #expect(last.items == Array(31...45))
    #expect(last.total == 45 && last.more == 0 && last.nextOffset == nil)

    let pastEnd = AgentToolKit.paginated(Array(1...45), offset: 100, limit: 30)
    #expect(pastEnd.items.isEmpty)
    #expect(pastEnd.total == 45 && pastEnd.more == 0 && pastEnd.nextOffset == nil)

    let negative = AgentToolKit.paginated(Array(1...45), offset: -10, limit: -1)
    #expect(negative.items.isEmpty)
    #expect(negative.total == 45 && negative.more == 45 && negative.nextOffset == nil)

    let exact = AgentToolKit.paginated(Array(1...30), offset: 0, limit: 30)
    #expect(exact.items.count == 30 && exact.more == 0 && exact.nextOffset == nil)
}

@Test func scriptPatchReplacesExactlyWhereMeant() throws {
    let text = "a = 1\nb = 2\na = 1\n"
    #expect(throws: AgentToolError.self) { try AgentScriptText.replacing("a = 1", with: "a = 3", in: text) }
    let both = try AgentScriptText.replacing("a = 1", with: "a = 3", in: text, expected: 2)
    #expect(both.text == "a = 3\nb = 2\na = 3\n" && both.count == 2)
    #expect(throws: AgentToolError("`find` occurs 2 times, not 3.")) { try AgentScriptText.replacing("a = 1", with: "", in: text, expected: 3) }
    #expect(try AgentScriptText.replacing("b = 2\n", with: "", in: text).text == "a = 1\na = 1\n")
    #expect(throws: AgentToolError.self) { try AgentScriptText.replacing("zzz", with: "", in: text) }
    #expect(throws: AgentToolError.self) { try AgentScriptText.replacing("", with: "x", in: text) }
}

@Test func scriptExcerptNeverCutsALongLineSilently() throws {
    // A constant longer than the old 400-character cut comes back whole when it fits the byte budget.
    let constant = "let k = \"" + String(repeating: "x", count: 900) + "\""
    let whole = try AgentScriptText.excerpt("a = 1\n" + constant + "\nb = 2\n", from: nil, to: nil)
    #expect(whole.text.contains(constant) && !whole.truncated && whole.longLines.isEmpty && whole.nextColumn == nil)

    // Longer than the budget: shown in parts, named in longLines, and the parts join back to the exact line.
    let long = String(repeating: "0123456789", count: 200)
    var parts: [String] = [], column: Int?
    for _ in 0..<10 {
        let part = try AgentScriptText.excerpt(long + "\n", from: 1, to: 1, column: column, maxBytes: 500)
        #expect(part.longLines == [.init(line: 1, length: 2_000)])
        parts.append(String(part.text.dropFirst("1| ".count)))
        column = part.nextColumn
        if column == nil { #expect(!part.truncated); break }
        #expect(part.truncated)
    }
    #expect(column == nil && parts.joined() == long)

    // A long line after a short one is left for the next read whole, not cut into this one.
    let mixed = try AgentScriptText.excerpt("a = 1\n" + long + "\n", from: nil, to: nil, maxBytes: 500)
    #expect(mixed.last == 1 && mixed.truncated && mixed.longLines.isEmpty)
    #expect(throws: AgentToolError.self) { try AgentScriptText.excerpt(long, from: 1, to: 1, column: 2_002) }
}
