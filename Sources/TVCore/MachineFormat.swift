import Foundation

/// Numbers written into formats another program parses (HLS and DASH playlists, mpv properties) must always use a
/// dot and ASCII digits, whatever the device's region says. `String(format:)` without a locale uses `Locale.current`,
/// so a decimal-comma region writes `#EXTINF:0,333,` (two commas, the duration truncated to 0) and
/// `FRAME-RATE=29,970` (an extra attribute separator). `PlaybackInfo.number` already follows this rule for bitrate
/// labels; machine-readable formats need it too (#9188).
enum MachineFormat {
    static let locale = Locale(identifier: "en_US_POSIX")

    static func string(_ format: String, _ arguments: CVarArg...) -> String {
        String(format: format, locale: locale, arguments: arguments)
    }
}
