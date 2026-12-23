import Foundation

/// A playback error that comes from this device's sound output, not from the stream: every song and video then stops at
/// its first sound, whatever source it came from (#8946).
public enum SoundOutputFailure {
    /// Core Audio's hardware errors, as AVFoundation passes them on: 'what' (unspecified), '!dev' (bad device) and
    /// 'stop' (not running).
    static let codes: Set<Int> = [2_003_329_396, 560_227_702, 1_937_010_544]

    /// Whether `error`, or an error under it, is one of them.
    public static func isBehind(_ error: (any Error)?) -> Bool { chain(error).contains { codes.contains($0.code) } }

    /// The error's codes from the outside in, for the diagnostic log: "-11800 > 2003329396".
    public static func summary(_ error: (any Error)?) -> String {
        let all = chain(error)
        return all.isEmpty ? "-" : all.map { String($0.code) }.joined(separator: " > ")
    }

    private static func chain(_ error: (any Error)?) -> [NSError] {
        var found: [NSError] = [], next = error.map { $0 as NSError }
        while let error = next, found.count < 5 {
            found.append(error)
            next = error.userInfo[NSUnderlyingErrorKey].flatMap { $0 as? NSError }
        }
        return found
    }
}
