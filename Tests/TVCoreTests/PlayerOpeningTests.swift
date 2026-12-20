import CoreGraphics
import Foundation
import Testing
import TVCore

@Suite("Full Screen Orientation and Play Automatically")
struct PlayerOpeningTests {
    @Test func automaticFollowsThePictureAsBefore() {
        let automatic = FullScreenOrientation.automatic
        #expect(automatic.landscape(pictureLandscape: true))
        #expect(!automatic.landscape(pictureLandscape: false))
        // Size not known yet: wide, as Full Screen always assumed.
        #expect(automatic.landscape(pictureLandscape: nil))
    }

    @Test func landscapeAndPortraitTurnEveryVideoOneWay() {
        for picture in [true, false, nil] as [Bool?] {
            #expect(FullScreenOrientation.landscape.landscape(pictureLandscape: picture))
            #expect(!FullScreenOrientation.portrait.landscape(pictureLandscape: picture))
        }
    }

    @Test func screenPlayerOnAutomaticTurnsOnlyDownloads() {
        let wide = CGSize(width: 1280, height: 720), tall = CGSize(width: 720, height: 1280), square = CGSize(width: 500, height: 500)
        let automatic = FullScreenOrientation.automatic
        #expect(automatic.screenPlayerLandscape(pictureSize: wide, download: true) == true)
        #expect(automatic.screenPlayerLandscape(pictureSize: tall, download: true) == false)
        #expect(automatic.screenPlayerLandscape(pictureSize: square, download: true) == nil)
        #expect(automatic.screenPlayerLandscape(pictureSize: .zero, download: true) == nil)
        // Live TV, a link: the screen stays as the phone holds it, as before.
        #expect(automatic.screenPlayerLandscape(pictureSize: wide, download: false) == nil)
        #expect(automatic.screenPlayerLandscape(pictureSize: tall, download: false) == nil)
        #expect(FullScreenOrientation.landscape.screenPlayerLandscape(pictureSize: tall, download: false) == true)
        #expect(FullScreenOrientation.portrait.screenPlayerLandscape(pictureSize: wide, download: true) == false)
    }

    @Test func storedChoiceDefaultsToAutomatic() throws {
        let suiteName = "FullScreenOrientationTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        #expect(FullScreenOrientation.current(defaults: defaults) == .automatic)
        defaults.set("portrait", forKey: FullScreenOrientation.key)
        #expect(FullScreenOrientation.current(defaults: defaults) == .portrait)
        defaults.set("sideways", forKey: FullScreenOrientation.key)
        #expect(FullScreenOrientation.current(defaults: defaults) == .automatic)
    }

    @Test func aSeriesStartsOnlyWithPlaySeriesAutomatically() {
        #expect(PageAutoPlay.starts(episodes: 1, autoPlays: true, series: false))
        #expect(!PageAutoPlay.starts(episodes: 36, autoPlays: true, series: false))
        #expect(PageAutoPlay.starts(episodes: 36, autoPlays: true, series: true))
        #expect(!PageAutoPlay.starts(episodes: 1, autoPlays: false, series: true))
        #expect(!PageAutoPlay.starts(episodes: 36, autoPlays: false, series: true))
        #expect(!PageAutoPlay.seriesStandard)
    }

    @Test func continueWatchingResumesOnReturnOnlyWithPlayAutomatically() {
        #expect(PageAutoPlay.resumes(returning: false, autoPlays: false))
        #expect(PageAutoPlay.resumes(returning: false, autoPlays: true))
        #expect(!PageAutoPlay.resumes(returning: true, autoPlays: false))
        #expect(PageAutoPlay.resumes(returning: true, autoPlays: true))
    }

    private func episodes(_ flag: String, _ count: Int) -> [Episode] {
        (1...count).map { Episode(id: "\(flag)-\($0)", name: "第 \($0) 集", address: "https://media.example/\(flag)/\($0).mp4", flag: flag, videoID: "v1") }
    }

    private func history(_ episode: Episode, position: Double, duration: Double) -> PlaybackHistoryEntry {
        let context = PlaybackHistoryContext(origin: URL(string: "https://example.com")!, sourceKey: "qa", sourceName: "QA", videoID: "v1",
                                             videoName: "测试影片", episodeID: episode.id, episodeName: episode.name, episodeFlag: episode.flag)
        return PlaybackHistoryEntry(context: context, position: position, duration: duration, updatedAt: Date())
    }

    @Test func autoPlayPicksTheEpisodeStoppedAtElseTheFirst() {
        let line = episodes("线路一", 5), other = episodes("线路二", 5)
        let all = line + other
        // Never watched: the line shown's first episode.
        #expect(PageAutoPlay.episode(history: nil, line: line, all: all) == line[0])
        // No episodes on the line shown: the first of any line.
        #expect(PageAutoPlay.episode(history: nil, line: [], all: all) == line[0])
        // Stopped partway through episode 3: episode 3 (its position is the history's).
        #expect(PageAutoPlay.episode(history: history(line[2], position: 600, duration: 2700), line: line, all: all) == line[2])
        // Episode 3 finished: episode 4.
        #expect(PageAutoPlay.episode(history: history(line[2], position: 2700, duration: 2700), line: line, all: all) == line[3])
        // The line's last finished: the line from the start.
        #expect(PageAutoPlay.episode(history: history(line[4], position: 2700, duration: 2700), line: line, all: all) == line[0])
        #expect(PageAutoPlay.episode(history: nil, line: [], all: []) == nil)
    }
}
