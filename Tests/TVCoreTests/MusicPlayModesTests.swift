import Foundation
import Testing
@testable import TVCore

// #7890: one button picks how songs play (in order, shuffled, the same song again), the other whether the list starts
// over. #7417: a song with no words says Instrumental, not No Lyrics. #7896: Cloud Files audio files as songs.

private func defaults() -> UserDefaults {
    let name = "MusicPlayModesTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

private func json(_ text: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }

@Test func playOrderStepsThroughInOrderShuffleAndRepeatOne() {
    #expect(MusicPlayOrder.inOrder.next(canShuffle: true, canRepeatOne: true) == .shuffle)
    #expect(MusicPlayOrder.shuffle.next(canShuffle: true, canRepeatOne: true) == .repeatOne)
    #expect(MusicPlayOrder.repeatOne.next(canShuffle: true, canRepeatOne: true) == .inOrder)
    // One song has nothing to shuffle; an audiobook's chapters don't repeat.
    #expect(MusicPlayOrder.inOrder.next(canShuffle: false, canRepeatOne: true) == .repeatOne)
    #expect(MusicPlayOrder.inOrder.next(canShuffle: true, canRepeatOne: false) == .shuffle)
    #expect(MusicPlayOrder.shuffle.next(canShuffle: true, canRepeatOne: false) == .inOrder)
    #expect(MusicPlayOrder.inOrder.next(canShuffle: false, canRepeatOne: false) == .inOrder)
    #expect(MusicPlayOrder.repeatOne.symbol == "repeat.1" && MusicPlayOrder.shuffle.symbol == "shuffle")
    // In a menu In Order must not draw Shuffle's arrows again (#9261).
    #expect(Set(MusicPlayOrder.allCases.map(\.menuSymbol)).count == MusicPlayOrder.allCases.count)
}

@Test func playbackModeStepsThroughAllFourModes() {
    #expect(MusicPlaybackMode.inOrder.next(canShuffle: true, canRepeat: true) == .shuffle)
    #expect(MusicPlaybackMode.shuffle.next(canShuffle: true, canRepeat: true) == .repeatOne)
    #expect(MusicPlaybackMode.repeatOne.next(canShuffle: true, canRepeat: true) == .repeatAll)
    #expect(MusicPlaybackMode.repeatAll.next(canShuffle: true, canRepeat: true) == .inOrder)
    #expect(MusicPlaybackMode.inOrder.next(canShuffle: false, canRepeat: true) == .repeatOne)
    #expect(MusicPlaybackMode.shuffle.next(canShuffle: true, canRepeat: false) == .inOrder)
    #expect(MusicPlaybackMode.inOrder.symbol == "shuffle" && MusicPlaybackMode.shuffle.symbol == "shuffle")
    #expect(MusicPlaybackMode.repeatOne.symbol == "repeat.1" && MusicPlaybackMode.repeatAll.symbol == "repeat")
}

@Test func playbackModesPreserveExistingRepeatSettings() {
    #expect(MusicPlaybackMode.inOrder.settings == MusicPlayModes())
    #expect(MusicPlaybackMode.shuffle.settings == MusicPlayModes())
    #expect(MusicPlaybackMode.repeatOne.settings == MusicPlayModes(repeatsOne: true))
    #expect(MusicPlaybackMode.repeatAll.settings == MusicPlayModes(listRepeats: true))
    #expect(MusicPlaybackMode.current(shuffled: true, modes: MusicPlayModes(listRepeats: true), canRepeat: true) == .shuffle)
    #expect(MusicPlaybackMode.current(shuffled: false, modes: MusicPlayModes(repeatsOne: true), canRepeat: true) == .repeatOne)
}

@Test func repeatOneAndTheListRepeatAreSeparate() {
    var modes = MusicPlayModes()
    #expect(modes.repeatMode == .off && modes.queueRepeat == .off)
    modes.listRepeats = true
    #expect(modes.repeatMode == .all && modes.queueRepeat == .all)
    // Repeat One on: the song repeats when it ends, and Next still goes round the list.
    modes.repeatsOne = true
    #expect(modes.repeatMode == .one && modes.queueRepeat == .all)
    modes.listRepeats = false
    #expect(modes.repeatMode == .one && modes.queueRepeat == .off)
    // The Lock Screen asks for Off, All or One.
    modes.set(.all)
    #expect(modes == MusicPlayModes(repeatsOne: false, listRepeats: true))
    modes.set(.one)
    #expect(modes == MusicPlayModes(repeatsOne: true, listRepeats: true))
    modes.set(.off)
    #expect(modes == MusicPlayModes())
}

@Test func savedRepeatFromBeforeKeepsItsMeaning() {
    for (old, expected) in [("off", MusicPlayModes()), ("all", MusicPlayModes(listRepeats: true)),
                            ("one", MusicPlayModes(repeatsOne: true)), (nil, MusicPlayModes())] as [(String?, MusicPlayModes)] {
        let store = defaults()
        if let old { store.set(old, forKey: "musicRepeat") }
        #expect(MusicPlayModes.load(store) == expected, "\(old ?? "nothing")")
        // Written in the new form at once, and read back from it.
        #expect(store.object(forKey: "musicListRepeat") != nil)
        #expect(MusicPlayModes.load(store) == expected)
    }
    let store = defaults()
    MusicPlayModes(repeatsOne: true, listRepeats: true).save(store)
    store.set("off", forKey: "musicRepeat")
    #expect(MusicPlayModes.load(store) == MusicPlayModes(repeatsOne: true, listRepeats: true))
}

@Test func repeatOneWithTheListRepeatingStillGoesRound() {
    let tracks = (0..<3).map { MusicTrack(platform: .qq, songID: "s\($0)", title: "s\($0)", artists: ["X"], duration: 200) }
    let last = MusicQueue(tracks: tracks, start: 2)
    let modes = MusicPlayModes(repeatsOne: true, listRepeats: true)
    #expect(last.afterSongEnds(repeat: modes.repeatMode) == .replay)
    #expect(last.nextIndex(repeat: modes.queueRepeat) == 0)
    #expect(last.nextIndex(repeat: MusicPlayModes(repeatsOne: true).queueRepeat) == nil)
}

// MARK: Instrumental (#7417)

@Test func instrumentalPlaceholderSheetsAreRecognised() {
    #expect(MusicLyrics.isInstrumentalPlaceholder("[00:00.00]纯音乐，请欣赏"))
    #expect(MusicLyrics.isInstrumentalPlaceholder("[00:00.00] 作曲 : 某人\n[00:01.00]此歌曲为没有填词的纯音乐，请您欣赏"))
    #expect(MusicLyrics.isInstrumentalPlaceholder("純音樂，請欣賞"))
    #expect(!MusicLyrics.isInstrumentalPlaceholder("[00:01.00]晴天的第一句"))
    #expect(!MusicLyrics.isInstrumentalPlaceholder("[00:01.00]纯音乐\n[00:05.00]可这是一句歌词"))
    #expect(!MusicLyrics.isInstrumentalPlaceholder(""))
}

@Test func catalogsSayWhenASongIsInstrumental() throws {
    #expect(QQMusicCatalog.lyricsAnswer(try json(#"{"retcode":0,"lyric":"[00:00.00]此歌曲为没有填词的纯音乐，请您欣赏"}"#)) == .instrumental)
    #expect(QQMusicCatalog.lyricsAnswer(try json(#"{"retcode":0,"lyric":"[00:01.00]Don&apos;t stop"}"#)).lyrics?.lines.first?.text == "Don't stop")
    #expect(QQMusicCatalog.lyricsAnswer(try json(#"{"retcode":-1901}"#)) == .none)
    #expect(NeteaseMusicCatalog.lyricsAnswer(try json(#"{"code":200,"pureMusic":true,"lrc":{"lyric":"[99:00.00]纯音乐，请欣赏\n"}}"#)) == .instrumental)
    #expect(NeteaseMusicCatalog.lyricsAnswer(try json(#"{"code":200,"lrc":{"lyric":"[00:00.00]纯音乐，请欣赏"}}"#)) == .instrumental)
    #expect(NeteaseMusicCatalog.lyricsAnswer(try json(#"{"code":200,"nolyric":true}"#)) == .none)
    // A sheet with words is lyrics, whatever else it says.
    #expect(NeteaseMusicCatalog.lyricsAnswer(try json(#"{"code":200,"lrc":{"lyric":"[00:01.00]一句歌词"}}"#)).lyrics != nil)
}

@Test func anotherCatalogsLyricsWinOverOnesPlaceholder() async {
    struct Source: MusicLyricsSource {
        let platform: MusicPlatform
        let answer: MusicLyricsAnswer
        func lyrics(songID: String) async throws -> MusicLyrics? { answer.lyrics }
        func lyricsAnswer(songID: String) async throws -> MusicLyricsAnswer { answer }
    }
    var track = MusicTrack(platform: .qq, songID: "q", title: "Dreamscape", artists: ["DDRKirby(ISQ)"], duration: 200)
    track.ids[.netease] = "n"
    let words = MusicLyrics.parse("[00:01.00]words", platform: .netease)!
    let both = MusicLyricsLoader(sources: [Source(platform: .qq, answer: .instrumental), Source(platform: .netease, answer: .lyrics(words))])
    #expect(await both.catalogAnswer(for: track, playing: .qq) == .lyrics(words))
    let placeholderOnly = MusicLyricsLoader(sources: [Source(platform: .qq, answer: .instrumental), Source(platform: .netease, answer: .none)])
    #expect(await placeholderOnly.catalogAnswer(for: track, playing: .qq) == .instrumental)
    #expect(await placeholderOnly.catalogLyrics(for: track, playing: .qq) == nil)
    let nothing = MusicLyricsLoader(sources: [Source(platform: .qq, answer: .none)])
    #expect(await nothing.catalogAnswer(for: track, playing: .qq) == .none)
}

@Test func aTrackSaysItIsInstrumentalOnlyByItsVersionOrLanguage() {
    #expect(MusicTrack(platform: .qq, songID: "1", title: "晴天 (伴奏)", artists: ["周杰伦"]).isInstrumental)
    #expect(MusicTrack(platform: .qq, songID: "2", title: "Song (Instrumental)", artists: ["X"]).isInstrumental)
    var listed = MusicTrack(platform: .qq, songID: "3", title: "Dreamscape", artists: ["X"])
    #expect(!listed.isInstrumental)
    listed.language = .instrumental
    #expect(listed.isInstrumental)
    // A title that merely uses the word is not a version tag.
    #expect(!MusicTrack(platform: .qq, songID: "4", title: "纯音乐的告白", artists: ["X"]).isInstrumental)
}

// MARK: Cloud Files songs (#7896)

@Test func cloudFileRefsRoundTripAnyIDAndName() throws {
    let ref = MusicCloudFiles.Ref(drive: "alist.a&b=c", file: "/音乐/周杰伦 - 晴天 (Live) #1?.flac", name: "周杰伦 - 晴天 (Live) #1?.flac")
    #expect(MusicCloudFiles.Ref.decode(ref.encoded) == ref)
    #expect(MusicCloudFiles.Ref.decode("drive=quark&id=") == nil)
    #expect(MusicCloudFiles.Ref.decode("") == nil)
}

@Test func cloudFileNamesGiveTitleAndArtist() {
    #expect(MusicCloudFiles.names(fromFileName: "周杰伦 - 晴天.flac") == ("晴天", ["周杰伦"]))
    #expect(MusicCloudFiles.names(fromFileName: "01. Artist - Title.mp3") == ("Title", ["Artist"]))
    #expect(MusicCloudFiles.names(fromFileName: "03 - Title.m4a") == ("Title", []))
    #expect(MusicCloudFiles.names(fromFileName: "Title.mp3") == ("Title", []))
    #expect(MusicCloudFiles.names(fromFileName: "1984.mp3") == ("1984", []))
    #expect(MusicCloudFiles.names(fromFileName: "Half - .mp3") == ("Half -", []))
}

@Test func cloudAudioFilesBecomeOwnSongs() {
    let files = [CloudFile(id: "f1", name: "Artist - One.mp3", isFolder: false), CloudFile(id: "v", name: "movie.mp4", isFolder: false),
                 CloudFile(id: "d", name: "Album", isFolder: true), CloudFile(id: "f2", name: "Two.flac", isFolder: false),
                 CloudFile(id: "f3", name: "Three.ape", isFolder: false)]
    let songs = MusicCloudFiles.tracks(files, in: .quark)
    // Audio only, and only what plays on Apple devices as the drive hands it over.
    #expect(songs.map(\.title) == ["One", "Two"])
    let first = songs[0]
    #expect(first.isOwn && first.ids[.cloud] != nil && first.artists == ["Artist"])
    #expect(MusicCloudFiles.Ref.decode(first.ids[.cloud]!) == MusicCloudFiles.Ref(drive: "quark", file: "f1", name: "Artist - One.mp3"))
    #expect(MusicPlatform.cloud.isOwn)
    // No path or link is kept: the song names its drive by key and its file by id.
    #expect(!first.id.contains("http"))
}
