import Foundation
import Testing
@testable import TVCore

// Lyrics options (#4604, #5176, #4848, #5169, #2026): appearance and floating settings, the next line, the own lyrics server.

private func suite(_ name: String) throws -> (UserDefaults, String) {
    let id = "MusicLyricsOptionsTests.\(name).\(UUID().uuidString)"
    return (try #require(UserDefaults(suiteName: id)), id)
}

private func line(_ time: Double, _ text: String, background: Bool? = nil) -> MusicLyricLine {
    var line = MusicLyricLine(time: time, text: text)
    line.isBackground = background
    return line
}

private actor APITransport: MusicTransport {
    typealias Handler = @Sendable (URL) async throws -> MusicHTTPResponse
    let handler: Handler
    private(set) var urls: [URL] = []
    init(_ handler: @escaping Handler) { self.handler = handler }
    func send(_ request: URLRequest, limit: Int) async throws -> MusicHTTPResponse {
        let url = try #require(request.url)
        urls.append(url)
        return try await handler(url)
    }
}

private actor LyricsCallbackBox {
    private(set) var texts: [String] = []
    func record(_ lyrics: MusicLyrics) { texts.append(lyrics.lines.first?.text ?? "") }
}

private func query(_ url: URL, _ name: String) -> String? {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
}

private let apiTrack = MusicTrack(platform: .netease, songID: "42", title: "Silver Rain", artists: ["A&B", "C"], album: "Night + Day", duration: 201.4)

// MARK: Appearance

@Test func lyricsAppearanceDefaultsToEachStylesOwnLook() throws {
    let (defaults, id) = try suite("defaults")
    defer { defaults.removePersistentDomain(forName: id) }
    let loaded = MusicLyricsAppearance.load(defaults)
    #expect(loaded == .standard)
    #expect(loaded.isStandard)
    #expect(loaded.scale == 1 && loaded.lineSpacing == 1 && loaded.font.isEmpty && !loaded.showsNextLine)
    #expect(loaded.blurStrength == 1)
    #expect(loaded.sungColor == nil && loaded.upcomingColor == nil && loaded.highlightColor == nil)
}

@Test func lyricsAppearanceRoundTripsAndResetLeavesNoKeys() throws {
    let (defaults, id) = try suite("roundtrip")
    defer { defaults.removePersistentDomain(forName: id) }
    defaults.set("keep", forKey: "unrelated")
    let custom = MusicLyricsAppearance(font: "kaiti", scale: 1.3, lineSpacing: 1.5,
                                       sungColor: MusicLyricsColor(hex: "#FFD60A"), upcomingColor: MusicLyricsColor(hex: "#FFFFFF80"),
                                       highlightColor: MusicLyricsColor(hex: "FF453A"), showsNextLine: true, blurStrength: 0,
                                       weight: "light", alignment: "center")
    custom.save(defaults)
    #expect(MusicLyricsAppearance.load(defaults) == custom)
    #expect(defaults.string(forKey: MusicLyricsAppearance.sungColorKey) == "#FFD60AFF")
    #expect(defaults.double(forKey: MusicLyricsAppearance.blurKey) == 0)
    MusicLyricsAppearance.standard.save(defaults)
    for key in MusicLyricsAppearance.keys { #expect(defaults.object(forKey: key) == nil, "\(key) left behind") }
    #expect(defaults.string(forKey: "unrelated") == "keep")
}

@Test func lyricsAppearanceDropsUnknownWeightAndAlignment() {
    // A value this build doesn't offer reads as the style's own look, not a broken picker (#10038).
    #expect(MusicLyricsAppearance(weight: "black", alignment: "justify").weight.isEmpty)
    #expect(MusicLyricsAppearance(weight: "black", alignment: "justify").alignment.isEmpty)
    #expect(MusicLyricsAppearance(weight: "light", alignment: "center").weight == "light")
}

@Test func lyricsAppearanceKeepsTheOldTextSizeSetting() throws {
    let (defaults, id) = try suite("oldsize")
    defer { defaults.removePersistentDomain(forName: id) }
    // #2888's text size was saved as a Double under "lyricsFontSize" before the other options existed.
    defaults.set(1.15, forKey: "lyricsFontSize")
    #expect(MusicLyricsAppearance.load(defaults).scale == 1.15)
    defaults.set(Double.nan, forKey: "lyricsFontSize")
    #expect(MusicLyricsAppearance.load(defaults).scale == 1)
    defaults.set(40.0, forKey: MusicLyricsAppearance.spacingKey)
    #expect(MusicLyricsAppearance.load(defaults).lineSpacing == 3)
}

@Test func springLyricsBlurDefaultsToLegacyStrengthAndScalesLinearly() {
    let standard = MusicLyricsAppearance.standard
    // Before the setting, MusicSpringLyrics blurred a line (min(5, rows away) + 1) x size x 0.018: the default keeps it.
    for distance in 0...8 {
        for size in [28.0, 32.0] {
            #expect(standard.springBlurRadius(distance: distance, size: size) == Double(min(5, distance) + 1) * size * 0.018)
            #expect(MusicLyricsAppearance.springBlurRadius(strength: 1, distance: distance, size: size)
                    == standard.springBlurRadius(distance: distance, size: size))
        }
    }
    let zero = MusicLyricsAppearance(blurStrength: 0)
    #expect(zero.springBlurRadius(distance: 4, size: 28) == 0)
    let half = MusicLyricsAppearance(blurStrength: 0.5)
    let double = MusicLyricsAppearance(blurStrength: 2)
    #expect(half.springBlurRadius(distance: 2, size: 28) == standard.springBlurRadius(distance: 2, size: 28) * 0.5)
    #expect(double.springBlurRadius(distance: 2, size: 28) == standard.springBlurRadius(distance: 2, size: 28) * 2)
    #expect(standard.springBlurRadius(distance: 4, size: 28, current: true) == 0)
    #expect(standard.springBlurRadius(distance: 4, size: 28, browsing: true) == 0)
    #expect(standard.springBlurRadius(distance: 0, size: 0) == 0)
    #expect(MusicLyricsAppearance(blurStrength: .nan).blurStrength == 1)
    #expect(MusicLyricsAppearance(blurStrength: -1).blurStrength == 0)
    #expect(MusicLyricsAppearance(blurStrength: 3).blurStrength == 2)
}

@Test func lyricsColorsParseAndFormatHex() {
    #expect(MusicLyricsColor(hex: "#fff")?.hex == "#FFFFFFFF")
    #expect(MusicLyricsColor(hex: "ff453a")?.hex == "#FF453AFF")
    #expect(MusicLyricsColor(hex: " #11223380 ")?.alpha == Double(0x80) / 255)
    for bad in ["", "#", "#12345", "#GGGGGG", "#1234567890", "red"] { #expect(MusicLyricsColor(hex: bad) == nil, "\(bad)") }
    #expect(MusicLyricsColor(red: 2, green: -1, blue: .nan).hex == "#FF0000FF")
    #expect(MusicLyricsColor.presets.count >= 8)
}

@Test func floatingLyricsAreOffByDefaultAndRoundTrip() throws {
    let (defaults, id) = try suite("floating")
    defer { defaults.removePersistentDomain(forName: id) }
    let loaded = MusicFloatingLyricsSettings.load(defaults)
    #expect(!loaded.enabled && !loaded.locked && loaded.twoLines)
    let changed = MusicFloatingLyricsSettings(enabled: true, locked: true, twoLines: false)
    changed.save(defaults)
    #expect(MusicFloatingLyricsSettings.load(defaults) == changed)
}

// MARK: Next line (#4848)

@Test func nextLineSkipsBreaksBackgroundVoicesAndSimultaneousLines() {
    let lyrics = MusicLyrics(lines: [line(1, "One"), line(1, "One (duet)"), line(3, " "), line(4, "(ooh)", background: true),
                                     line(5, "Two"), line(7, "Three")], synced: true, platform: .qq)
    #expect(lyrics.nextLine(after: nil) == 0)
    #expect(lyrics.nextLine(after: 0) == 4)
    #expect(lyrics.nextLine(after: 4) == 5)
    #expect(lyrics.nextLine(after: 5) == nil)
    #expect(lyrics.nextLine(after: 99) == nil)
    let preview = lyrics.preview(current: 0, showsNext: true)
    #expect(preview.current == 0 && preview.next == 4)
    #expect(lyrics.preview(current: 0, showsNext: false).next == nil)
    // A blank break being "sung" shows nothing as the current line, but still the line coming.
    let gap = lyrics.preview(current: 2, showsNext: true)
    #expect(gap.current == nil && gap.next == 4)
}

@Test func untimedLyricsHaveNoNextLine() {
    let lyrics = MusicLyrics(lines: [line(0, "One"), line(0, "Two")], synced: false, platform: .qq)
    #expect(lyrics.nextLine(after: nil) == nil)
    #expect(lyrics.nextLine(after: 0) == nil)
}

@Test func lyricWindowShowsTheNextLineInsteadOfThePreviousInTwoLines() {
    // Studio on iPhone shows two lines with one before the current; with the next line on it shows current + next.
    #expect(MusicLyrics.window(current: 5, count: 2, total: 10, before: 1, showsNext: false) == 4..<6)
    #expect(MusicLyrics.window(current: 5, count: 2, total: 10, before: 1, showsNext: true) == 5..<7)
    // Three or more lines already show the next one: unchanged.
    #expect(MusicLyrics.window(current: 5, count: 3, total: 10, before: 1, showsNext: true) == 4..<7)
    #expect(MusicLyrics.window(current: nil, count: 2, total: 10, before: 1, showsNext: true) == 0..<2)
    #expect(MusicLyrics.window(current: 9, count: 2, total: 10, before: 1, showsNext: true) == 8..<10)
    #expect(MusicLyrics.window(current: 0, count: 4, total: 2, before: 1, showsNext: false) == 0..<2)
    #expect(MusicLyrics.window(current: 0, count: 2, total: 0, before: 1, showsNext: true).isEmpty)
}

@Test func previewLyricsAreWordTimedAndKeepTheirText() {
    let preview = MusicLyrics.preview(["Every word lights up", "晴天的风"], seconds: 3)
    #expect(preview.synced && preview.lines.count == 2)
    #expect(preview.lines.map { $0.words?.map(\.text).joined() } == ["Every word lights up", "晴天的风"])
    #expect(preview.lines[0].words?.count == 4 && preview.lines[1].words?.count == 4)
    #expect(preview.lines[1].time == 3 && preview.lines[1].words?.last?.endTime == 3 + 2.4)
    #expect(preview.index(at: 3.5) == 1)
}

// MARK: Own lyrics server (#2026)

@Test func lyricsAPIIsOffByDefaultAndNeedsHTTPS() throws {
    let (defaults, id) = try suite("api")
    defer { defaults.removePersistentDomain(forName: id) }
    #expect(MusicLyricsAPISettings.load(defaults) == MusicLyricsAPISettings())
    #expect(!MusicLyricsAPISettings.load(defaults).isActive)
    let settings = MusicLyricsAPISettings(enabled: true, address: " https://lrc.example.com/lyrics ")
    settings.save(defaults)
    #expect(MusicLyricsAPISettings.load(defaults).address == "https://lrc.example.com/lyrics")
    #expect(MusicLyricsAPISettings.load(defaults).isActive)
    for bad in ["http://lrc.example.com/lyrics", "https://user:pw@lrc.example.com/", "https:///lyrics", "ftp://x.example",
                "https://lrc.example.com/#frag", "lrc.example.com", String(repeating: "a", count: 3000)] {
        #expect(!MusicLyricsAPISettings.isValidAddress(bad), "\(bad)")
    }
    #expect(MusicLyricsAPISettings.isValidAddress("https://lrc.example.com/api/get?track_name={title}&artist_name={artist}&duration={duration}"))
    #expect(!MusicLyricsAPISettings(enabled: false, address: "https://lrc.example.com/lyrics").isActive)
}

@Test func lyricsAPIAddressGetsTheSongAsQueryItemsOrPlaceholders() throws {
    let plain = try #require(MusicLyricsAPISettings(enabled: true, address: "https://lrc.example.com/jsonapi?key=1").url(for: apiTrack))
    #expect(query(plain, "key") == "1")
    #expect(query(plain, "title") == "Silver Rain")
    #expect(query(plain, "artist") == "A&B, C")
    #expect(query(plain, "album") == "Night + Day")
    #expect(query(plain, "duration") == "201")
    #expect(plain.absoluteString.contains("Night%20%2B%20Day"))
    let template = MusicLyricsAPISettings(enabled: true, address: "https://lrc.example.com/api/get?track_name={title}&artist_name={artist}&album_name={album}&duration={duration}")
    let filled = try #require(template.url(for: apiTrack))
    #expect(query(filled, "track_name") == "Silver Rain")
    #expect(query(filled, "artist_name") == "A&B, C")
    #expect(query(filled, "album_name") == "Night + Day")
    #expect(query(filled, "duration") == "201")
    #expect(MusicLyricsAPISettings(enabled: true, address: "http://lrc.example.com/").url(for: apiTrack) == nil)
}

@Test func lyricsAPIParsesLRCTextAndCommonJSONShapes() throws {
    let lrc = "[ti:Silver Rain]\n[00:01.00]First line\n[00:03.50]Second line"
    let text = try #require(MusicLyricsAPISource.parse(Data(lrc.utf8), platform: .qq))
    #expect(text.synced && text.lines.map(\.text) == ["First line", "Second line"])
    // LrcApi's /jsonapi: a list of matches.
    let list = #"[{"id":"1","title":"Silver Rain","lyrics":"plain words"},{"id":"2","lyrics":"[00:02.00]Timed"}]"#
    let fromList = try #require(MusicLyricsAPISource.parse(Data(list.utf8), platform: .qq))
    #expect(fromList.synced && fromList.lines.first?.text == "Timed")
    // LRCLIB's /api/get.
    let lrclib = #"{"id":3,"plainLyrics":"Plain","syncedLyrics":"[00:04.00]Synced"}"#
    #expect(MusicLyricsAPISource.parse(Data(lrclib.utf8), platform: .qq)?.lines.first?.text == "Synced")
    // NetEase-style nesting, with a translation.
    let nested = #"{"code":200,"lrc":{"lyric":"[00:01.00]Hello"},"tlyric":{"lyric":"[00:01.00]你好"}}"#
    let fromNested = try #require(MusicLyricsAPISource.parse(Data(nested.utf8), platform: .netease))
    #expect(fromNested.lines.first?.translation == "你好")
    // A wrapper object.
    let wrapped = #"{"status":200,"data":[{"lrc":"[00:05.00]Wrapped"}]}"#
    #expect(MusicLyricsAPISource.parse(Data(wrapped.utf8), platform: .qq)?.lines.first?.text == "Wrapped")
    // TTML text.
    let ttml = #"<tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1s" end="3s"><span begin="1s" end="2s">Silver </span><span begin="2s" end="3s">rain</span></p></div></body></tt>"#
    #expect(MusicLyricsAPISource.parse(Data(ttml.utf8), platform: .qq)?.lines.first?.words?.count == 2)
    // TTML with a translation beside it in JSON keeps the translation, like LRC does.
    let translatedTTML = #"{"ttml":"<tt xmlns=\"http://www.w3.org/ns/ttml\"><body><div><p begin=\"1s\" end=\"3s\">Silver rain</p></div></body></tt>","tlyric":"[00:01.00]银雨"}"#
    let withTranslation = try #require(MusicLyricsAPISource.parse(Data(translatedTTML.utf8), platform: .qq))
    #expect(withTranslation.lines.first?.text == "Silver rain" && withTranslation.lines.first?.translation == "银雨")
    for bad in ["", "{}", "[]", #"{"error":"not found"}"#, "{broken"] {
        #expect(MusicLyricsAPISource.parse(Data(bad.utf8), platform: .qq) == nil, "\(bad)")
    }
}

@Test func lyricsAPIReplacesCatalogLyricsAndNamesTheServer() async throws {
    let transport = APITransport { url in
        if url.host == "lrc.example.com" {
            #expect(query(url, "title") == "Silver Rain")
            return MusicHTTPResponse(status: 200, body: Data("[00:01.00]From my server".utf8))
        }
        return MusicHTTPResponse(status: 200, body: Data(#"{"code":200,"lrc":{"lyric":"[00:01.00]Catalog"}}"#.utf8))
    }
    let loader = MusicLyricsLoader(transport: transport, onlineSettings: MusicOnlineTTMLSettings(), onlineCache: MusicOnlineTTMLCache(),
                                   apiSettings: MusicLyricsAPISettings(enabled: true, address: "https://lrc.example.com/lyrics"))
    let lyrics = try #require(await loader.lyrics(for: apiTrack, playing: .netease))
    #expect(lyrics.lines.first?.text == "From my server")
    #expect(lyrics.sourceName == "lrc.example.com")
}

@Test func lyricsAPIMissesFailuresAndUntimedTextKeepCatalogLyrics() async throws {
    for answer in [MusicHTTPResponse(status: 404, body: Data()), MusicHTTPResponse(status: 500, body: Data("[00:01.00]x".utf8)),
                   MusicHTTPResponse(status: 200, body: Data("just words".utf8)),
                   MusicHTTPResponse(status: 200, body: Data("[00:01.00]cut".utf8), truncated: true)] {
        let transport = APITransport { url in
            if url.host == "lrc.example.com" { return answer }
            return MusicHTTPResponse(status: 200, body: Data(#"{"code":200,"lrc":{"lyric":"[00:01.00]Catalog"}}"#.utf8))
        }
        let loader = MusicLyricsLoader(transport: transport, onlineSettings: MusicOnlineTTMLSettings(), onlineCache: MusicOnlineTTMLCache(),
                                       apiSettings: MusicLyricsAPISettings(enabled: true, address: "https://lrc.example.com/lyrics"))
        #expect(await loader.lyrics(for: apiTrack, playing: .netease)?.lines.first?.text == "Catalog")
    }
}

@Test func lyricsAPIUntimedTextIsTheFallbackWhenCatalogsHaveNothing() async throws {
    // LRCLIB answers plainLyrics with no syncedLyrics; the parser keeps it, so the loader must not drop it.
    let transport = APITransport { url in
        if url.host == "lrc.example.com" {
            return MusicHTTPResponse(status: 200, body: Data(#"{"plainLyrics":"First plain\nSecond plain","syncedLyrics":null}"#.utf8))
        }
        return MusicHTTPResponse(status: 404, body: Data())
    }
    let loader = MusicLyricsLoader(transport: transport, onlineSettings: MusicOnlineTTMLSettings(), onlineCache: MusicOnlineTTMLCache(),
                                   apiSettings: MusicLyricsAPISettings(enabled: true, address: "https://lrc.example.com/lyrics"))
    let lyrics = try #require(await loader.lyrics(for: apiTrack, playing: .netease))
    #expect(!lyrics.synced && lyrics.lines.map(\.text) == ["First plain", "Second plain"])
    #expect(lyrics.sourceName == "lrc.example.com")
    // The callback path returns it too, without reporting it as catalog lyrics.
    let box = LyricsCallbackBox()
    let viaCallback = await loader.lyrics(for: apiTrack, playing: .netease, onCatalogLyrics: { await box.record($0) })
    #expect(viaCallback?.lines.first?.text == "First plain")
    #expect(await box.texts.isEmpty)
}

@Test func lyricsAPIUntimedTextDoesNotCancelOrReplaceCatalogLyrics() async throws {
    // The untimed answer lands first; the slower timed catalog load must still run and win.
    let transport = APITransport { url in
        if url.host == "lrc.example.com" {
            return MusicHTTPResponse(status: 200, body: Data("just words".utf8))
        }
        try await Task.sleep(for: .milliseconds(200))
        return MusicHTTPResponse(status: 200, body: Data(#"{"code":200,"lrc":{"lyric":"[00:01.00]Catalog"}}"#.utf8))
    }
    let loader = MusicLyricsLoader(transport: transport, onlineSettings: MusicOnlineTTMLSettings(), onlineCache: MusicOnlineTTMLCache(),
                                   apiSettings: MusicLyricsAPISettings(enabled: true, address: "https://lrc.example.com/lyrics"))
    let box = LyricsCallbackBox()
    let lyrics = await loader.lyrics(for: apiTrack, playing: .netease, onCatalogLyrics: { await box.record($0) })
    #expect(lyrics?.synced == true && lyrics?.lines.first?.text == "Catalog")
    #expect(await box.texts == ["Catalog"])
}

@Test func lyricsAPIOffOrInvalidSendsNothing() async throws {
    let transport = APITransport { url in
        #expect(url.host != "lrc.example.com")
        return MusicHTTPResponse(status: 200, body: Data(#"{"code":200,"lrc":{"lyric":"[00:01.00]Catalog"}}"#.utf8))
    }
    for settings in [MusicLyricsAPISettings(enabled: false, address: "https://lrc.example.com/lyrics"),
                     MusicLyricsAPISettings(enabled: true, address: "http://lrc.example.com/lyrics")] {
        let loader = MusicLyricsLoader(transport: transport, onlineSettings: MusicOnlineTTMLSettings(), onlineCache: MusicOnlineTTMLCache(),
                                       apiSettings: settings)
        #expect(await loader.onlineLyrics(for: apiTrack, playing: .netease) == nil)
    }
    #expect(await transport.urls.isEmpty)
}

@Test func lyricsAutoHideWaitsForTheSettingLyricsPlaybackAndLines() {
    #expect(MusicLyricsAutoHide.key == "musicLyricsAutoHide")
    #expect(MusicLyricsAutoHide.canHide(enabled: true, lyricsOpen: true, playing: true, hasLines: true))
    #expect(!MusicLyricsAutoHide.canHide(enabled: false, lyricsOpen: true, playing: true, hasLines: true))
    #expect(!MusicLyricsAutoHide.canHide(enabled: true, lyricsOpen: false, playing: true, hasLines: true))
    #expect(!MusicLyricsAutoHide.canHide(enabled: true, lyricsOpen: true, playing: false, hasLines: true))
    #expect(!MusicLyricsAutoHide.canHide(enabled: true, lyricsOpen: true, playing: true, hasLines: false))
    #expect(!MusicLyricsAutoHide.canHide(enabled: true, lyricsOpen: true, playing: true, hasLines: true, timingShown: true))
    #expect(!MusicLyricsAutoHide.canHide(enabled: true, lyricsOpen: true, playing: true, hasLines: true, voiceOver: true))
}

@Test func lyricsAPIGivesUpAfterItsShortTimeout() async throws {
    let transport = APITransport { url in
        if url.host == "lrc.example.com" { try await Task.sleep(for: .seconds(30)) }
        return MusicHTTPResponse(status: 404, body: Data())
    }
    let source = MusicLyricsAPISource(settings: MusicLyricsAPISettings(enabled: true, address: "https://lrc.example.com/lyrics"), transport: transport)
    let started = Date()
    #expect(await source.lyrics(for: apiTrack, playing: .netease) == nil)
    #expect(Date().timeIntervalSince(started) < 10)
}
