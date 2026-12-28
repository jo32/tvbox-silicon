import Foundation
import Testing
@testable import TVCore

@Test func listeningSpeedStepsByTwentieths() {
    #expect(MusicListeningSpeed.stepped(1, faster: true) == 1.05)
    #expect(MusicListeningSpeed.stepped(1.05, faster: false) == 1)
    #expect(MusicListeningSpeed.stepped(4, faster: true) == nil)
    #expect(MusicListeningSpeed.stepped(0.25, faster: false) == nil)
    #expect(MusicListeningSpeed.label(1.05).hasSuffix("×"))
}

@MainActor @Test func nextEpisodeIsCachedFromHalfway() {
    #expect(!DownloadLibrary.nextIsDue(position: 1199, duration: 2400))
    #expect(DownloadLibrary.nextIsDue(position: 1200, duration: 2400))
    #expect(!DownloadLibrary.nextIsDue(position: 30, duration: 0))
    #expect(!DownloadLibrary.nextIsDue(position: .nan, duration: 100))
}

@Test func refusedNamesSayWhy() {
    let texts = ["name_too_long", "name_refused", "bad_name"].map { AccountService.Failure.name($0).errorDescription ?? "" }
    #expect(Set(texts).count == 3 && !texts.contains(""))
    #expect(texts[0].contains("24"))
}
