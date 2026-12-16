import Foundation
import Testing
@testable import TVCore

struct MPVTrackTests {
    /// mpv's `track-list` as libmpv formats it for MPV_FORMAT_STRING.
    static let json = """
    [{"id":1,"type":"video","src-id":0,"image":false,"albumart":false,"default":true,"forced":false,"external":false,\
    "selected":true,"codec":"hevc","ff-index":0},
    {"id":1,"type":"audio","src-id":1,"title":"Director","lang":"eng","default":true,"forced":false,"external":false,\
    "selected":true,"codec":"ac3","demux-channel-count":6,"ff-index":1},
    {"id":2,"type":"audio","src-id":2,"lang":"jpn","default":false,"external":false,"selected":false,\
    "codec":"dts","codec-profile":"DTS-HD MA","demux-channel-count":8,"ff-index":2},
    {"id":1,"type":"sub","src-id":3,"title":"简体","lang":"chi","default":false,"selected":false,"codec":"subrip","ff-index":3},
    {"id":2,"type":"sub","src-id":4,"lang":"chi","image":true,"selected":true,"codec":"hdmv_pgs_subtitle","ff-index":4}]
    """

    @Test func readsTheTrackList() {
        let tracks = MPVTrack.list(Self.json)
        #expect(tracks.count == 5)
        let audio = tracks.filter { $0.kind == .audio }, subtitles = tracks.filter { $0.kind == .sub }
        #expect(audio.map(\.id) == [1, 2])
        #expect(audio.first(where: \.selected)?.id == 1)
        #expect(subtitles.last?.image == true && subtitles.last?.selected == true)
        #expect(MPVTrack.list("not json").isEmpty)
        #expect(MPVTrack.list(nil).isEmpty)
    }

    @Test func namesTracksAsTheAVPlayerMenusDo() {
        let tracks = MPVTrack.list(Self.json)
        let audio = tracks.filter { $0.kind == .audio }, subtitles = tracks.filter { $0.kind == .sub }
        #expect(audio[0].language == "en" && audio[0].format == "AC-3 5.1" && audio[0].label.title == "Director")
        #expect(audio[1].language == "ja" && audio[1].format == "DTS-HD MA 7.1")
        #expect(subtitles[0].format == "SRT" && subtitles[1].format == "PGS")
        #expect(subtitles.map(\.label.language) == ["zh", "zh"])
    }

    @Test func aPickRememberedInOneEngineIsFoundInTheOther() {
        let subtitles = MPVTrack.list(Self.json).filter { $0.kind == .sub }
        // Remembered from AVPlayer's menu: a Chinese PGS track without a title.
        let choice = SubtitleChoice(scope: "show", name: "Chinese", language: "zh", format: "PGS")
        #expect(choice.match(subtitles.map(\.label), in: "show") == 1)
        let audio = MPVTrack.list(Self.json).filter { $0.kind == .audio }
        let dub = AudioChoice(scope: "other show", name: "Japanese", language: "ja")
        #expect(dub.match(audio.map(\.label), in: "show") == 1)
    }

    /// AetherEngine's tracks come through the memberwise initializer and must read as mpv's own do (#6588).
    @Test func anotherEnginesTrackIsTheSameTrack() {
        let director = MPVTrack(id: 1, kind: .audio, title: "Director", lang: "eng", codec: "ac3", channels: 6,
                                isDefault: true, selected: true)
        #expect(director == MPVTrack.list(Self.json)[1])
        #expect(director.format == "AC-3 5.1" && director.language == "en")
        #expect(PlayerEngine(rawValue: "aether") == .aether && PlayerEngine.aether.title == "AetherEngine")
    }
}
