import Foundation
import Testing
@testable import TVCore

// Similar Songs radio (#7286) and Find Instrumental Version (#7432).

// MARK: - Radio

// MARK: - Instrumental

// MARK: - Live

/// Against the real catalogs and the subscription's music script, never by default:
/// `TVBOX_MUSIC_LIVE=1 SOURCES_URL=<subscription> swift test --filter MusicRadioLiveTests`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TVBOX_MUSIC_LIVE"] == "1"), .serialized) struct MusicRadioLiveTests {
}
