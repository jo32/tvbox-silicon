import Foundation

/// Comments drawn with their colour flowing along the text (渐变弹幕, #6251); off unless chosen. A colour for each
/// character, so an emoji among them keeps its own look and the outline is as it always is.
public enum DanmakuGradient {
    public static let key = "danmakuGradient"
    /// Soft tones that stay light over a dark picture: apricot, green and lavender.
    static let tones: [UInt32] = [0xF2C6A0, 0xA9DDB3, 0xBDB4F0]

    /// Drawn this way now. With Colored Comments off every comment is plain white, for a picture colours vanish into,
    /// and this stays out of it.
    public static func enabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key) && defaults.object(forKey: DanmakuFilter.colorsKey) as? Bool ?? true
    }

    /// The colours of a comment's characters, first to last. A white comment runs through the three tones, starting at
    /// one its text picks, so a comment looks the same each time and neighbours differ. A coloured one keeps the colour
    /// it was sent in and lightens towards its end.
    public static func colors(for text: String, color: UInt32) -> [UInt32] {
        let count = text.count
        guard count > 0 else { return [] }
        let stops: [UInt32]
        if color & 0xFFFFFF == 0xFFFFFF {
            let first = text.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % tones.count }
            stops = (0..<tones.count).map { tones[(first + $0) % tones.count] }
        } else {
            stops = [color & 0xFFFFFF, mix(color, 0xFFFFFF, 0.5)]
        }
        guard count > 1 else { return [stops[0]] }
        return (0..<count).map { index in
            let place = Double(index) / Double(count - 1) * Double(stops.count - 1)
            let left = min(Int(place), stops.count - 2)
            return mix(stops[left], stops[left + 1], place - Double(left))
        }
    }

    static func mix(_ from: UInt32, _ to: UInt32, _ part: Double) -> UInt32 {
        [UInt32(16), 8, 0].reduce(0) { result, shift in
            let a = Double(from >> shift & 0xFF), b = Double(to >> shift & 0xFF)
            return result | UInt32((a + (b - a) * part).rounded()) << shift
        }
    }
}
