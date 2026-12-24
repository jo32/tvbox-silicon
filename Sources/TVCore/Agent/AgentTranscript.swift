import Foundation

/// The assistant's conversation as text for the viewer to paste into another chat or keep (#8931): the words of both
/// sides, and the titles the tools found. Tool calls and their JSON are left out.
public enum AgentTranscript {
    /// One turn as the viewer reads it.
    public struct Turn: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let isViewer: Bool
        public var text: String
        /// "Title · 2024 · Source", for what the assistant found before it said this.
        public var found: [String]
    }

    /// Whose turns follow each other are one: the assistant often speaks before and after a tool.
    public static func turns(_ messages: [AgentMessage], includesFound: Bool) -> [Turn] {
        var turns: [Turn] = []
        func assistantTurn(_ id: UUID) -> Int {
            if let last = turns.last, !last.isViewer { return turns.count - 1 }
            turns.append(Turn(id: id, isViewer: false, text: "", found: []))
            return turns.count - 1
        }
        for message in messages {
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch message.role {
            case .user:
                if !text.isEmpty { turns.append(Turn(id: message.id, isViewer: true, text: text, found: [])) }
            case .assistant:
                guard !text.isEmpty else { continue }
                let index = assistantTurn(message.id)
                turns[index].text += (turns[index].text.isEmpty ? "" : "\n\n") + text
            case .tool:
                guard includesFound, let cards = message.cards, !cards.isEmpty else { continue }
                let index = assistantTurn(message.id)
                for card in cards {
                    let line = [card.title, card.subtitle ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
                    if !line.isEmpty, !turns[index].found.contains(line) { turns[index].found.append(line) }
                }
            }
        }
        return turns
    }

    public static func markdown(_ turns: [Turn]) -> String {
        turns.map { turn in
            var parts = ["## " + L10n.text(turn.isViewer ? "You" : "Assistant")]
            if !turn.text.isEmpty { parts.append(turn.text) }
            if !turn.found.isEmpty { parts.append(L10n.text("Found:") + "\n\n" + turn.found.map { "- " + $0 }.joined(separator: "\n")) }
            return parts.joined(separator: "\n\n")
        }.joined(separator: "\n\n") + "\n"
    }

    /// "Assistant 2026-12-24 1532.md"
    public static func fileName(_ date: Date, timeZone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX"); format.timeZone = timeZone; format.dateFormat = "yyyy-MM-dd HHmm"
        return L10n.text("Assistant") + " " + format.string(from: date) + ".md"
    }
}
