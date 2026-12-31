import Foundation

/// Changing a script in parts, for the assistant's player layout tools.
extension AgentScriptText {
    public struct Edit: Equatable, Sendable {
        public let find: String, replace: String
        public init(find: String, replace: String) { self.find = find; self.replace = replace }
    }

    /// `text` after every edit, one after the other. One that doesn't fit throws, says which, and none counts.
    public static func applying(_ edits: [Edit], to text: String) throws -> String {
        guard !edits.isEmpty else { throw AgentToolError("`edits` is empty.") }
        var text = text
        for (index, edit) in edits.enumerated() {
            do { text = try replacing(edit.find, with: edit.replace, in: text).text }
            catch let error as AgentToolError { throw AgentToolError("Edit \(index + 1) of \(edits.count): \(error.message.replacingOccurrences(of: ", or pass `occurrences`", with: "")) No edit was made.") }
        }
        return text
    }

    /// The lines with `words` in them, whatever their case, numbered as `excerpt` numbers them.
    public static func search(_ words: String, in text: String, limit: Int = 40) -> (count: Int, lines: [String]) {
        let found = lines(text).enumerated().filter { $0.element.localizedCaseInsensitiveContains(words) }
        return (found.count, found.prefix(limit).map { "\($0.offset + 1)| \($0.element.prefix(300))" })
    }
}
