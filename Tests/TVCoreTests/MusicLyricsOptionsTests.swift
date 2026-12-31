import Foundation
import Testing
@testable import TVCore

// Lyrics options (#4604, #5176, #4848, #5169, #2026): appearance and floating settings, the next line, the own lyrics server.

private func line(_ time: Double, _ text: String, background: Bool? = nil) -> MusicLyricLine {
    var line = MusicLyricLine(time: time, text: text)
    line.isBackground = background
    return line
}
