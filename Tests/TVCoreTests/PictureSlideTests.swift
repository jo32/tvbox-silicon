import Foundation
import Testing
@testable import TVCore

@Test func aShortDramaSlidesToTheNextEpisodeUntilTheViewerChooses() {
    // Named by its source, or a few minutes an episode among many on its line.
    #expect(PictureSlide.isShortDrama(category: "短剧,爱情", duration: 0, episodesInLine: 1))
    #expect(PictureSlide.isShortDrama(category: "爽剧", duration: 1500, episodesInLine: 80))
    #expect(PictureSlide.isShortDrama(category: nil, duration: 120, episodesInLine: 60))
    #expect(PictureSlide.isShortDrama(category: "电视剧", duration: 360, episodesInLine: 20))
    // An ordinary series, a handful of short episodes, and an unknown length are not.
    #expect(!PictureSlide.isShortDrama(category: "电视剧", duration: 2700, episodesInLine: 40))
    #expect(!PictureSlide.isShortDrama(category: nil, duration: 120, episodesInLine: 12))
    #expect(!PictureSlide.isShortDrama(category: nil, duration: 0, episodesInLine: 60))
    #expect(!PictureSlide.isShortDrama(category: nil, duration: .nan, episodesInLine: 60))

    // Full screen and never chosen: episodes, whatever the stored defaults would say.
    #expect(PictureSlide.effective(levels: true, episodes: false, rightEpisodes: false,
                                   shortDrama: true, fullScreen: true, chosen: false) == .episodes)
    // The viewer's own pick stands, a watch page keeps the setting, and so does every other video.
    #expect(PictureSlide.effective(levels: true, episodes: false, rightEpisodes: false,
                                   shortDrama: true, fullScreen: true, chosen: true) == .levels)
    #expect(PictureSlide.effective(levels: false, episodes: false, rightEpisodes: false,
                                   shortDrama: true, fullScreen: true, chosen: true) == .off)
    #expect(PictureSlide.effective(levels: true, episodes: false, rightEpisodes: true,
                                   shortDrama: true, fullScreen: true, chosen: true) == .rightEpisodes)
    #expect(PictureSlide.effective(levels: true, episodes: false, rightEpisodes: false,
                                   shortDrama: true, fullScreen: false, chosen: false) == .levels)
    #expect(PictureSlide.effective(levels: true, episodes: false, rightEpisodes: false,
                                   shortDrama: false, fullScreen: true, chosen: false) == .levels)
}

@Test func anyStoredSlideKeyCountsAsTheViewerChoosing() throws {
    let suite = try #require(UserDefaults(suiteName: "PictureSlideChoiceTests"))
    suite.removePersistentDomain(forName: "PictureSlideChoiceTests")
    #expect(!PictureSlide.choiceMade(in: suite))
    suite.set(false, forKey: PictureSlide.episodesKey)
    #expect(PictureSlide.choiceMade(in: suite))
    suite.removePersistentDomain(forName: "PictureSlideChoiceTests")
}
