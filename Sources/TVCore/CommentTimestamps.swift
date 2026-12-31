import Foundation

/// Times written in a comment, such as "03:25" or "1:02:03", which a tap can jump to in the video (#10938).
public enum CommentTimestamps {
    public struct Stamp: Equatable, Sendable {
        /// Where the time stands in the text.
        public let range: Range<String.Index>
        public let seconds: Int
    }

    // Not part of a longer number, a decimal or an address.
    private static let pattern = try! NSRegularExpression(
        pattern: #"(?<![0-9:：./])(?:([0-9]{1,2})[:：])?([0-9]{1,3})[:：]([0-5][0-9])(?![0-9:：])"#)

    /// The times in `text`, in order. With a `duration` above 0, only those inside it.
    public static func find(in text: String, duration: Double = 0) -> [Stamp] {
        guard text.contains(":") || text.contains("：") else { return [] }
        let whole = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: whole.length)).compactMap { match in
            func number(_ index: Int) -> Int? {
                let part = match.range(at: index)
                return part.location == NSNotFound ? nil : Int(whole.substring(with: part))
            }
            guard let minutes = number(2), let seconds = number(3), let range = Range(match.range, in: text) else { return nil }
            let hours = number(1)
            if hours != nil, minutes >= 60 { return nil }
            let total = (hours ?? 0) * 3600 + minutes * 60 + seconds
            if duration > 0, Double(total) >= duration { return nil }
            return Stamp(range: range, seconds: total)
        }
    }
}
