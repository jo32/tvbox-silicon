import CryptoKit
import Foundation
import Testing
@testable import TVCore

@Suite struct MusicCatalogTimedLyricsTests {
    @Test func neteaseV1RetainsItsWordAlignedAuxiliaryTracks() async throws {
        let transport = CatalogTimedLyricsTransport { request in
            let url = try #require(request.url)
            #expect(url.host == "music.163.com" && url.path == "/api/song/lyric/v1")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(query.contains(URLQueryItem(name: "id", value: "1901371647")))
            #expect(query.contains(URLQueryItem(name: "cp", value: "false")))
            for name in ["lv", "tv", "rv", "kv", "yv", "ytv", "yrv"] {
                #expect(query.contains(URLQueryItem(name: name, value: "0")))
            }
            #expect(request.value(forHTTPHeaderField: "Referer") == "https://music.163.com/")
            return try catalogTimedResponse([
                "code": 200, "lrc": ["lyric": "[00:01.00]Old alignment"],
                "yrc": ["lyric": "[2000,3000](2000,1000,0)Hello (3000,2000,0)world"],
                "tlyric": ["lyric": "[00:01.00]Old translation"], "ytlrc": ["lyric": "[00:02.00]你好世界"],
                "romalrc": ["lyric": "[00:01.00]Old romanization"], "yromalrc": ["lyric": "[00:02.00]ni hao shi jie"],
            ])
        }
        let lyrics = try #require(try await NeteaseMusicCatalog(transport: transport).lyrics(songID: "1901371647"))
        let line = try #require(lyrics.lines.first)
        #expect(line.text == "Hello world" && line.time == 2 && line.endTime == 5)
        #expect(line.words?.map(\.time) == [2, 3])
        #expect(line.translation == "你好世界" && line.romanization == "ni hao shi jie")
        let requests = await transport.requests
        let limits = await transport.limits
        #expect(requests.count == 1 && limits == [MusicHTTP.jsonLimit])
    }

    @Test(arguments: [false, true]) func neteaseFallsBackWhenV1IsMissingOrUnavailable(failure: Bool) async throws {
        let transport = CatalogTimedLyricsTransport { request in
            if request.url?.path == "/api/song/lyric/v1" {
                if failure { return MusicHTTPResponse(status: 503, body: Data()) }
                return try catalogTimedResponse(["code": 200, "uncollected": true])
            }
            #expect(request.url?.path == "/api/song/lyric")
            return try catalogTimedResponse([
                "code": 200, "lrc": ["lyric": "[00:02.00]Readable fallback"],
                "tlyric": ["lyric": "[00:02.00]逐行翻译"], "romalrc": ["lyric": "[00:02.00]zhu hang"],
            ])
        }
        let lyrics = try #require(try await NeteaseMusicCatalog(transport: transport).lyrics(songID: "1"))
        #expect(lyrics.lines.first?.text == "Readable fallback")
        #expect(lyrics.lines.first?.translation == "逐行翻译" && lyrics.lines.first?.romanization == "zhu hang")
        #expect(lyrics.lines.first?.words == nil)
        let requests = await transport.requests
        #expect(requests.count == 2)
    }

    @Test func neteaseLineOnlyV1IsACompleteAnswer() async throws {
        let transport = CatalogTimedLyricsTransport { _ in
            try catalogTimedResponse(["code": 200, "lrc": ["lyric": "[00:02.00]No word timing available"]])
        }
        let lyrics = try #require(try await NeteaseMusicCatalog(transport: transport).lyrics(songID: "347230"))
        #expect(lyrics.lines.first?.words == nil)
        let requests = await transport.requests
        #expect(requests.count == 1)
    }

    @Test func qqResolvesTheMIDAndDecodesTheNativeWordTimeline() async throws {
        let transport = CatalogTimedLyricsTransport { request in
            #expect(request.url?.host == "u.y.qq.com")
            #expect(request.value(forHTTPHeaderField: "Referer") == "https://y.qq.com/")
            let body = try catalogTimedRequestBody(request)
            if body["songinfo"] != nil {
                #expect(body[path: "songinfo", "module"]?.string == "music.pf_song_detail_svr")
                #expect(body[path: "songinfo", "method"]?.string == "get_song_detail_yqq")
                #expect(body[path: "songinfo", "param", "song_mid"]?.string == "0039MnYb0qxYhV")
                return try catalogTimedResponse([
                    "code": 0, "songinfo": ["code": 0, "data": ["track_info": ["mid": "0039MnYb0qxYhV", "id": 97773]]],
                ])
            }
            #expect(body[path: "lyric", "module"]?.string == "music.musichallSong.PlayLyricInfo")
            #expect(body[path: "lyric", "method"]?.string == "GetPlayLyricInfo")
            #expect(body[path: "lyric", "param", "songID"]?.int == 97773)
            for name in ["crypt", "qrc", "trans", "roma"] { #expect(body[path: "lyric", "param"]?[name]?.int == 1) }
            return try catalogTimedResponse([
                "code": 0, "lyric": ["code": 0, "data": ["songID": 97773, "crypt": 1,
                    "lyric": CatalogTimedLyricsFixtures.qrc, "trans": CatalogTimedLyricsFixtures.translation]],
            ])
        }
        let lyrics = try #require(try await QQMusicCatalog(transport: transport).lyrics(songID: "0039MnYb0qxYhV"))
        #expect(lyrics.lines.map(\.text) == ["Hello world", "Again"])
        #expect(lyrics.lines.first?.words?.map(\.time) == [2, 3])
        #expect(lyrics.lines.first?.words?.map(\.endTime) == [3, 5])
        #expect(lyrics.lines.map(\.translation) == ["你好世界", "再来"])
        let requests = await transport.requests
        let limits = await transport.limits
        #expect(requests.count == 2 && limits == [MusicHTTP.jsonLimit, MusicHTTP.jsonLimit])
    }

    @Test func qqNumericIDNeedsNoMIDLookupAndLineOnlyLyricsStayLineOnly() async throws {
        let transport = CatalogTimedLyricsTransport { request in
            let body = try catalogTimedRequestBody(request)
            #expect(body["songinfo"] == nil)
            #expect(body[path: "lyric", "param", "songID"]?.int == 97773)
            return try catalogTimedResponse([
                "code": 0, "lyric": ["code": 0, "data": ["songID": 97773, "crypt": 1, "lyric": CatalogTimedLyricsFixtures.lrc]],
            ])
        }
        let lyrics = try #require(try await QQMusicCatalog(transport: transport).lyrics(songID: "97773"))
        #expect(lyrics.lines.first?.text == "Hello world" && lyrics.lines.first?.words == nil)
        let requests = await transport.requests
        #expect(requests.count == 1)
    }

    @Test(arguments: ["network", "provider", "identity", "corrupt", "missing"])
    func qqKeepsTheWebLRCFallbackWhenNativeLyricsFail(reason: String) async throws {
        let transport = CatalogTimedLyricsTransport { request in
            if request.url?.host == "u.y.qq.com" {
                if reason == "network" { throw URLError(.cannotConnectToHost) }
                if reason == "provider" { return try catalogTimedResponse(["code": 0, "lyric": ["code": 2001]]) }
                return try catalogTimedResponse([
                    "code": 0, "lyric": ["code": 0, "data": ["songID": reason == "identity" ? 999 : 97773,
                        "crypt": 1, "lyric": reason == "identity" ? CatalogTimedLyricsFixtures.qrc : (reason == "missing" ? "" : "0011223344556677")]],
                ])
            }
            #expect(request.url?.path == "/lyric/fcgi-bin/fcg_query_lyric_new.fcg")
            return try catalogTimedResponse(["retcode": 0, "lyric": "[00:02.00]Don&apos;t stop", "trans": "[00:02.00]别停"])
        }
        let lyrics = try #require(try await QQMusicCatalog(transport: transport).lyrics(songID: "97773"))
        #expect(lyrics.lines.first?.text == "Don't stop" && lyrics.lines.first?.translation == "别停")
        #expect(lyrics.lines.first?.words == nil)
        let requests = await transport.requests
        #expect(requests.count == 2)
    }

    @Test func qqRejectsAMIDLookupForADifferentRecording() async throws {
        let transport = CatalogTimedLyricsTransport { request in
            if request.url?.host == "u.y.qq.com" {
                let body = try catalogTimedRequestBody(request)
                #expect(body["songinfo"] != nil && body["lyric"] == nil)
                return try catalogTimedResponse([
                    "code": 0, "songinfo": ["code": 0, "data": ["track_info": ["mid": "other-recording", "id": 999]]],
                ])
            }
            return try catalogTimedResponse(["retcode": 0, "lyric": "[00:02.00]Correct web fallback"])
        }
        let lyrics = try #require(try await QQMusicCatalog(transport: transport).lyrics(songID: "requested-mid"))
        #expect(lyrics.lines.first?.text == "Correct web fallback")
        let requests = await transport.requests
        #expect(requests.count == 2)
    }

    @Test(arguments: [MusicPlatform.qq, MusicPlatform.netease])
    func cancellationDoesNotStartTheFallback(platform: MusicPlatform) async throws {
        let transport = CatalogTimedLyricsTransport { _ in throw CancellationError() }
        do {
            if platform == .qq { _ = try await QQMusicCatalog(transport: transport).lyrics(songID: "97773") }
            else { _ = try await NeteaseMusicCatalog(transport: transport).lyrics(songID: "1") }
            Issue.record("The catalog should propagate cancellation")
        } catch {
            #expect(MusicProviderError(error) == .cancelled)
        }
        let requests = await transport.requests
        #expect(requests.count == 1)
    }

    @Test(arguments: [MusicPlatform.qq, MusicPlatform.netease])
    func suspendedNativeRequestLeavesTimeForLRCWithinTheCatalogDeadline(platform: MusicPlatform) async throws {
        let transport = CatalogTimedLyricsTransport { request in
            if request.url?.host == "u.y.qq.com" {
                let body = try catalogTimedRequestBody(request)
                if body["songinfo"] != nil {
                    // Both QQ requests must share three seconds, rather than getting three seconds each.
                    try await Task.sleep(for: .seconds(2))
                    return try catalogTimedResponse([
                        "code": 0, "songinfo": ["code": 0, "data": ["track_info": ["mid": "requested-mid", "id": 97773]]],
                    ])
                }
                try await Task.sleep(for: .seconds(60))
                Issue.record("The suspended native QQ request should be cancelled")
                return try catalogTimedResponse(["code": 0])
            }
            if request.url?.path == "/api/song/lyric/v1" {
                try await Task.sleep(for: .seconds(60))
                Issue.record("The suspended native NetEase request should be cancelled")
                return try catalogTimedResponse(["code": 200])
            }
            if platform == .qq {
                #expect(request.url?.path == "/lyric/fcgi-bin/fcg_query_lyric_new.fcg")
                return try catalogTimedResponse(["retcode": 0, "lyric": "[00:02.00]Readable after native timeout"])
            }
            #expect(request.url?.path == "/api/song/lyric")
            return try catalogTimedResponse(["code": 200, "lrc": ["lyric": "[00:02.00]Readable after native timeout"]])
        }
        let clock = ContinuousClock()
        let start = clock.now
        let result = try await MusicHTTP.withTimeout(6) {
            if platform == .qq { return try await QQMusicCatalog(transport: transport).lyrics(songID: "requested-mid") }
            return try await NeteaseMusicCatalog(transport: transport).lyrics(songID: "1")
        }
        let elapsed = start.duration(to: clock.now)
        let lyrics = try #require(result)
        #expect(lyrics.synced && lyrics.lines.first?.text == "Readable after native timeout")
        #expect(lyrics.lines.first?.words == nil)
        #expect(elapsed >= .seconds(3) && elapsed < .milliseconds(4500))
        let requests = await transport.requests
        #expect(requests.count == (platform == .qq ? 3 : 2))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ONLINE_TTML_SMOKE"] == "1"))
    func catalogLiveNetEaseAndQQHaveRealWordTimelines() async throws {
        for (platform, songID) in [(MusicPlatform.netease, "1901371647"), (.qq, "97773"), (.qq, "0039MnYb0qxYhV")] {
            let source: any MusicLyricsSource
            if platform == .qq { source = QQMusicCatalog() }
            else { source = NeteaseMusicCatalog() }
            let result = try await MusicHTTP.withTimeout(6) { try await source.lyrics(songID: songID) }
            let lyrics = try #require(result, "Expected native lyrics for \(platform.rawValue):\(songID)")
            let wordCount = lyrics.lines.reduce(0) { $0 + ($1.words?.count ?? 0) }
            #expect(lyrics.platform == platform && lyrics.synced)
            #expect(wordCount > 0, "Expected native word timing for \(platform.rawValue):\(songID)")
            #expect(lyrics.lines.contains { $0.words?.contains { $0.endTime > $0.time } == true })
            print("catalogLive \(platform.rawValue):\(songID) synced=\(lyrics.synced) lines=\(lyrics.lines.count) words=\(wordCount)")
        }
    }

    @Test func recordedQQCiphertextMatchesTheIndependentReferenceAndParses() throws {
        // Recorded GetPlayLyricInfo response for numeric song ID 97773 (crypt=1, qrc=1).
        // The digest was obtained independently; the full lyric text is deliberately not a fixture.
        let decoded = try #require(MusicQRCDecoder.decode(CatalogTimedLyricsFixtures.recorded))
        let digest = SHA256.hash(data: Data(decoded.utf8)).map { String(format: "%02x", $0) }.joined()
        #expect(digest == "bea14676d61414e02f0a8e234909f319480c6d5c492dc7729782636bb473f90c")
        let lyrics = try #require(MusicLyrics.parseQRC(decoded, platform: .qq))
        #expect(lyrics.synced && lyrics.lines.count == 63)
        #expect(lyrics.lines.first?.time == 0 && lyrics.lines.first?.endTime == 2.25)
        #expect(lyrics.lines.last?.time == 262.863 && lyrics.lines.last?.endTime == 266.173)
        #expect(lyrics.lines.allSatisfy { $0.words?.isEmpty == false })
    }

    @Test func nativeAuxiliaryQRCAndLRCTracksKeepTheirOwnAlignment() throws {
        let json = try JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: [
            "crypt": 0, "lyric": "[2000,3000]Hello (2000,1000)world(3000,2000)",
            "trans": "[2000,3000]你好世界", "roma": "[00:02.00]ni hao shi jie",
        ]))
        let lyrics = try #require(QQMusicCatalog.parseNativeLyrics(json))
        #expect(lyrics.lines.first?.translation == "你好世界" && lyrics.lines.first?.romanization == "ni hao shi jie")
        #expect(lyrics.lines.first?.words?.map(\.time) == [2, 3])
    }

    @Test func qrcXMLRetainsEntitiesLineBreaksAndZeroDurationPunctuation() throws {
        let text = #"<QrcInfos><LyricInfo><Lyric_1 LyricContent="[2000,1000]A&amp;B(2000,500)!(2500,0) C(2500,500)&#10;[4000,500]End(4000,500)"/></LyricInfo></QrcInfos>"#
        let lyrics = try #require(MusicLyrics.parseQRC(text, platform: .qq))
        #expect(lyrics.lines.map(\.text) == ["A&B! C", "End"])
        #expect(lyrics.lines.first?.words?.map(\.text) == ["A&B", "! C"])
        #expect(lyrics.lines.first?.words?.map(\.time) == [2, 2.5])
        let normalized = text.replacingOccurrences(of: "&#10;", with: "\n")
        #expect(MusicLyrics.parseQRC(normalized, platform: .qq)?.lines.map(\.text) == ["A&B! C", "End"])
    }

    @Test(arguments: [
        "[2000,1000]Bad(2000,-1)Good(2000,1000)",
        "[2000,1000]Good(2000,500)Bad(2500,-1)End(2500,500)",
        "[2000,1000]Bad(-2000,1000)Good(2000,1000)",
        "[2000,1000]Bad(2000.5,1000)Good(2000,1000)",
        "[2000,1000]Bad(2000,0.5)Good(2000,1000)",
        "[2000,1000]Bad(.5,1000)Good(2000,1000)",
        "[2000,1000]Bad(2e3,1000)Good(2000,1000)",
        "[2000,1000]Bad(+2000,1000)Good(2000,1000)",
        "[2000,1000]Bad(2000,+1)Good(2000,1000)",
        "[2000,1000]Bad(2000,nope)Good(2000,1000)",
        "[2000,1000]Bad(2000,NaN)Good(2000,1000)",
        "[2000,1000]Bad(2000,)Good(2000,1000)",
        "[2000,1000]Bad( 2000 , 1)Good(2000,1000)",
        "[2000,1000]Bad(2000,1000,0)Good(2000,1000)",
        "[2000,1000]Bad(2000,1000Good(2000,1000)",
        "[2000,1000]Bad(2000,-1)!(2000,0)Good(2000,1000)",
        "[2000,1000]Good(2000,1000)Bad(3000,-1)!(3000,0)",
    ])
    func malformedTimingCannotHideBesideValidQRCWords(body: String) {
        let xml = "<QrcInfos><LyricInfo><Lyric_1 LyricContent=\"\(body)\"/></LyricInfo></QrcInfos>"
        for text in [body, xml] {
            #expect(MusicLyrics.parseQRC(text, platform: .qq) == nil)
            #expect(MusicLyrics.parse(text, platform: .qq) == nil)
        }
    }

    @Test(arguments: [false, true])
    func qrcKeepsOrdinaryParenthesesBackgroundsAndPendingPunctuation(xml: Bool) throws {
        let body = """
            [2000,1000]Lead (quietly, now)(2000,500) again (2024)(2500,500)
            [4000,1000](echo(4000,500) again)(4500,500)
            [6000,1000]（和声(6000,1000)）
            [8000,1000](whisper)(8000,0) lead(8000,1000)
            [10000,1000]End(10000,1000)!(11000,0)
            """
        let text = xml ? "<QrcInfos><LyricInfo><Lyric_1 LyricContent=\"\(body)\"/></LyricInfo></QrcInfos>" : body
        let lyrics = try #require(MusicLyrics.parseQRC(text, platform: .qq))
        #expect(lyrics.lines.map(\.text) == ["Lead (quietly, now) again (2024)", "(echo again)", "（和声）", "(whisper) lead", "End!"])
        #expect(lyrics.lines[0].words?.map(\.time) == [2, 2.5])
        #expect(lyrics.lines[1].isBackground == true && lyrics.lines[2].isBackground == true)
        #expect(lyrics.lines[3].words?.map(\.text) == ["(whisper) lead"])
        #expect(lyrics.lines[4].words?.map(\.endTime) == [11])
    }

    @Test(arguments: [false, true])
    func qqFallsBackWhenPlainNativeQRCHidesMalformedTiming(xml: Bool) async throws {
        let body = "[2000,1000]Bad(2000,-1)Good(2000,1000)"
        let native = xml ? "<QrcInfos><LyricInfo><Lyric_1 LyricContent=\"\(body)\"/></LyricInfo></QrcInfos>" : body
        let transport = CatalogTimedLyricsTransport { request in
            if request.url?.host == "u.y.qq.com" {
                let requestBody = try catalogTimedRequestBody(request)
                #expect(requestBody[path: "lyric", "param", "songID"]?.int == 97773)
                return try catalogTimedResponse([
                    "code": 0, "lyric": ["code": 0, "data": ["songID": 97773, "crypt": 0, "lyric": native]],
                ])
            }
            #expect(request.url?.path == "/lyric/fcgi-bin/fcg_query_lyric_new.fcg")
            return try catalogTimedResponse(["retcode": 0, "lyric": "[00:02.00]Readable fallback", "trans": "[00:02.00]可读回退"])
        }
        let lyrics = try #require(try await QQMusicCatalog(transport: transport).lyrics(songID: "97773"))
        #expect(lyrics.synced && lyrics.lines.map(\.text) == ["Readable fallback"])
        #expect(lyrics.lines.first?.words == nil && lyrics.lines.first?.translation == "可读回退")
        let requests = await transport.requests
        #expect(requests.map { $0.url?.host } == ["u.y.qq.com", "c.y.qq.com"])
    }

    @Test(arguments: [
        "[2000,2000]Back(3000,500)wards(2500,500)", "[2000,1000]Zero(2000,0)",
        "[2000,1000]Bad(2000,-1)", "[2000,1000]Bad(2000,1000)untimed",
        "<!DOCTYPE QrcInfos [<!ENTITY a SYSTEM 'file:///tmp/ignored'>]><QrcInfos/>",
        "<QrcInfos><LyricInfo><Lyric_1 LyricContent='[2000,1000]Missing(2000,1000)'/></LyricInfo>",
    ])
    func malformedQRCIsNotDisplayedAsLyrics(text: String) {
        #expect(MusicLyrics.parseQRC(text, platform: .qq) == nil)
    }

    /// A provider rounding one word a millisecond past its line's edge used to refuse the whole
    /// song's word timing. The word is clamped into its line; a line that cannot be read at all
    /// is skipped without taking the rest of the song with it.
    @Test func oneOverflowingWordDoesNotCostTheWholeSong() throws {
        let qrc = try #require(MusicLyrics.parseQRC("""
            [2000,1000]Early(1999,500)Late(2500,501)
            [4000,1000]Back(4500,500)wards(4250,500)
            [6000,1000]Fine(6000,1000)
            """, platform: .qq))
        #expect(qrc.lines.map(\.text) == ["EarlyLate", "Fine"])
        #expect(qrc.lines.first?.words?.map(\.time) == [2, 2.5])
        #expect(qrc.lines.first?.words?.map(\.endTime) == [2.499, 3])

        let yrc = try #require(MusicLyrics.parseYRC("""
            [2000,1000](1999,500,0)Early(2500,501,0)Late
            [4000,1000](4500,500,0)Back(4250,500,0)wards
            [6000,1000](6000,1000,0)Fine
            """, platform: .netease))
        #expect(yrc.lines.map(\.text) == ["EarlyLate", "Fine"])
        #expect(yrc.lines.first?.words?.map(\.time) == [2, 2.5])
        #expect(yrc.lines.first?.words?.map(\.endTime) == [2.499, 3])
    }

    @Test func qrcSizeAndXMLDepthAreBounded() {
        #expect(MusicLyrics.parseQRC(String(repeating: "a", count: MusicQRCDecoder.textLimit + 1), platform: .qq) == nil)
        let deep = "<QrcInfos>" + String(repeating: "<node>", count: 65) + String(repeating: "</node>", count: 65) + "</QrcInfos>"
        #expect(MusicLyrics.parseQRC(deep, platform: .qq) == nil)
    }

    @Test func decoderRejectsCorruptTruncatedOversizedAndExpandingPayloads() {
        for bad in ["", "zzzzzzzzzzzzzzzz", "0123456789abcde", "0011223344556677", String(CatalogTimedLyricsFixtures.qrc.dropLast(16))] {
            #expect(MusicQRCDecoder.decode(bad) == nil)
        }
        #expect(MusicQRCDecoder.decode(String(repeating: "0", count: (MusicQRCDecoder.encryptedLimit + 8) * 2)) == nil)
        #expect(MusicQRCDecoder.decode(CatalogTimedLyricsFixtures.bomb) == nil) // 1 MiB + 1 after decompression.
        #expect(MusicQRCDecoder.decode(CatalogTimedLyricsFixtures.lrc.lowercased()) == "[00:02.00]Hello world")
    }
}

private actor CatalogTimedLyricsTransport: MusicTransport {
    private let handler: @Sendable (URLRequest) async throws -> MusicHTTPResponse
    private(set) var requests: [URLRequest] = []
    private(set) var limits: [Int] = []
    init(_ handler: @escaping @Sendable (URLRequest) async throws -> MusicHTTPResponse) { self.handler = handler }
    func send(_ request: URLRequest, limit: Int) async throws -> MusicHTTPResponse {
        requests.append(request); limits.append(limit)
        return try await handler(request)
    }
}

private func catalogTimedResponse(_ object: [String: Any]) throws -> MusicHTTPResponse {
    MusicHTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: object))
}

private func catalogTimedRequestBody(_ request: URLRequest) throws -> JSONValue {
    let url = try #require(request.url)
    let encoded = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "data" })?.value)
    return try JSONDecoder().decode(JSONValue.self, from: Data(encoded.utf8))
}

private enum CatalogTimedLyricsFixtures {
    // Independent vectors for original test text; QQ DES variant + zero-padded zlib blocks.
    static let qrc = "EE7BEFB746F93831D42DCDF2E21F0D5D977DE00C85449A7CEDA273406896FA7A6B5070273A7BEC213AB73F37B5936DD83E26053508787B91CB233F6C446B1BBB06C0AA4F24F80F153FD9D9FEB6C5CCFFDDEB39B24B9CC70F0F621233FE8F841676F4A4A8087EC877FD726221F5F1B9CA1BBD0F6F76356297"
    static let lrc = "32DABB4C5E9846FA7375719E8F770D2966EE93BFA52973BF7123E32022E3AC4B"
    static let translation = "32DABB4C5E9846FADC55A6F93B781DF11072FA433F8EC32E064CA393B10C003C3731DA0562CADCC35E484D3014D31B27"

    static let bomb = """
        6335A7EE6200586D5CFD7432B5E92218FD790C75A6A86695A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226
        A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226
        A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226
        A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226
        A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226
        A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226
        A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226
        A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226
        A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226
        A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226
        A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226
        A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226
        A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226
        A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226
        A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226
        A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226A27B02AA779BF226
        A27B02AA779BF22689CD1A653E844548
        """.filter { !$0.isWhitespace }

    static let recorded = """
        E5D94A70C91F702238E3DD4AEC7EC2A6247F320388EA1F8FE34EFF03FEE92F3162F7FB86BE0BF323723C21013978A28263DC776F81A790E81444AFC154EAF7FF
        67A6A9F1BFD9C3E639F56DB7A3B34D94CBCA987D54B652B348AE080774EA7AD8DE88F15E4E1670CFC8D8EDCE993A5FC80F09BC43C220BEB94590CB0F2E206B03
        36E6A77EA220D98DA3E7C90AA775814C72EC1AC372F7B61F4EB11CA0629FA29AF1B1AA1A13C79C1D8DDA91CE980244EFF3D47E3EEF2E84F2C04855FFEA4BCF70
        442A50B0214F14F4CC468A8D11AFAF8C34026083A31B5C3FF9AE7A6000ECF86796637DA83595BED41E050942CF51117DAA7E526EA14B691FC95998D50CB01D02
        38E1109D29EFF9D14B7D97C16374F9A33153EBD5110B539EFBB046B7F2E65F7AC035E14B0875A4F3E06A899662BDEA404E21A0C5874B4158863E661BC397C3C5
        876C95C2A106EB6CD0F6F469861888AC53C5CAD27246F5C505121C09AE81E9A0DE2B2E2DF822677B15F3A603E60B9E27C5012689DFC133D1D79EBAEA146392FF
        C659C7C7A966DBD6094F2BCDC2FACEAF1C724C09769D68746F39A7D162A41250E2CBDBF34FA9FC0D91D211FCDB398F30B480A46085246B6EEF583142E8289943
        03074EA765FC796417F5448E21C2EF68ED0023EAD8CD785C8D6F4C8D4B3A6FE88AFBC0BB6568A375CCE51500256487D3C4CEC503D574CF12EF457ABCC39B1A0B
        07FA5B0E11EAF97562AC5881A6317D101A4D3E81699A3BDB95751E10219EEE5CD79A6CDE53A53FBAE4BDE9C0A5B5561A70DEECFBCEA77F73431EFB3E12772E43
        420863A78C84657D7DAE5869540912CD9F76AAAFCF58DE881BD2857E9307DE27D5E0436CE9C01B769368FDC56468E0D572478193CC39F2D5381C1EEB1B2B4FF8
        D592522937E11C349FF4F953989624EF6BFE072C5D9135F77C307D1A47A1552534D28480C4DAA1A9098F08213BA76341409C09E430915F9C31B4B54FAE13C951
        E6589A1C37BBE2D5C8D55B64FBD43F22E09EEA4423EACF167951E9F6D6F1C1F0805B0CF396329B70226779F8E79E6FF36E99AA20DCB5C9598AB5E661A1A762FD
        845BB0DBE0307534A1F0B0965A30F2D0BDF7EC72D5E50D20232434AD6B4DE2B9064BC80426BCD3A642CB671DA6C0118B57652A1130F70BB48BB9E5A59309ADF8
        5872F3AB7F53AA87B9772BF3396DE99E199D18AA27465AC25FB050198CF39FEE3F9177DFE45F6A9206B2848110CE4C807DD62201926220AD3DC034562D03E353
        095EF69A257571EE13D9A931F3E4281B9B086AAF47302D58D54F8324EAE34D03F0F8B20B998707D930862A0993FBA522002A4501F8EF86F473EEBB3B58DBD6E7
        2741B5152CCE02AD363C783B6F4F4B8C17F6DEDE1020AE5332CB7C67D35D1B7C043C8A7984D1CD890707663E054ACE9EE77CEF3C096EE6568F8A27B275646D73
        0A0B163DA335CEAE212F6E976ED61982318865818A2CFD7C4A0FD959024B95B2E6FE81020F4C65F6A4915ED215329C05ED825A8DD8A23EDBC42E1E5FBB165E33
        0D6C5DBC0234495B48FA9533DCD00A6673610240D4DEC07CE8E33F07262BB35A319E3E733D2F9BEEEC32DEA961F7644AC2D7B02A2D0E5D48C37630CA5C809B2D
        A3EF7C183ED49175D18B0EF73A16F16E871D10ADEE264AE1ED331D1CDB3B0DDB2ACD63282926988777F2E7B77E352624DF156BDE286CEB33D05342B04E0E53BB
        6050EEFD57529CE62848ED9D37F96782A60298D73F844871CD0B2DBD663C7DA44F7A9D91401278486BC80610632A4C3373A53C8B610D570145DCF69B1C97BE3C
        286C677F1A6A2BF9367C4C1AF5A7276B873A80AB3074B79D89449236D6CA3D8A4090CF84D22021CCB81AF21F2C9079CDEFBA58917E6DD6D8A63182BDF41669C0
        04F7C69FD7FB13A80A9396E223B56C9294C2FB394BCAC84A9DB5EA7651038C2B8F5E99ABE5D651BA235D829591DF83A2047BF14BFB3B639CCFF8550A83748D8E
        C6754E1AFF4BA8DAD0ED227A3D2BBB0E83ADE9B7876D80BF0F42767DDED388BFB4C42A17C227F4802240F9E1B3DE51FA69035D15C61286B8E1A7768EBC61A674
        04702DC95F076D86C22C57FE72C47C2D732C54B47FB816722125E949512FB3B57AFC669A2C46E7AAB97AECED710B7F18DB1958B43E198B9BBC185900CA0581B1
        DF3F640616C18D25337D7A0652C46E98427AF81751102FF559752A784948E4E67AED797F3F4BE7CAE8532CB72E2194AF0BC2EE29EE34FB7F1FCE0D1B7BAE550A
        02B3998D6A3A683C95E933B29B92F83986980842861BCE09EEB2C76B4E065A86CF7D16A645A52D75C906FD8F5FC01B43BCF90EF9959197908DCCB42E592A8F9B
        AF76DF528F6BD21AB5FA366E8800C005F4695FE269C7B851CFD181E8A79A6228958C5A815F8A515C31460E80BFDA978B4C56AA74B56639DC50B5701FBAE95E84
        4CAFFA06061CFEB752B93B59A2893045E76E3185C4C69B8BC6B2786FED2405C1A0BCCA8E4749CC25A79CF4FE0A4E65DDA2A92AC3AFD9B99C46BEEEB577F9C0D7
        14578BD1B9CEB51FEC8BB14FD8C5F0E9059A4AFBC963BB4890864E8C53A3F7921A1CC419AB36DE683F8CF2347D97FF12AAFD758A8922EA2AB9F13AA94BF18B0C
        25880BA19295885CA143AB46AD7B8485A09E7F182AD97A7ECDBB69407A56154CFDB7F46F8896B08AFEE63582138CCCFD14535CE853A9931010CB6326EAD65A66
        4CF154FDBE5F3C85BDB202A67EB44D7B2AF0EE81BA32195FD3E067969D22E1B80C116DEB5190B5660874913B9D8B6C7482B967A535EB4811E78642AC9E24612F
        41B382DB694D93E04E7E6408C250FD7BEF7CBC6E1E78491D2953A8B19141792899AF38A9084DCB2C3CB09A2EE0096AB726F48539ECDFF9E0109248A616CB65A3
        667C2B1AE4D9A54D53911E9EDA0421BC9E8252AD84F392D790599F52563477B65E0FFD52292DCC0A7506A7BFB9AB34FA985D0D1F85E8EDC6F830BE8A5AF19B36
        6BAE3DEDB8AD648222B48E97CAB2C15B0695587852B230FED5E4AE12E9CAE10EDEAF4482F959122E0A9F525A1015D20AFAEE817FA295A1BC80C74BB40D6C1E9F
        74DD084B13354754B031C341464B8A5483C733F7E1ED7651F2A0291FF63A7EE490812A3F050399EB8251766F1D9AA290CC05ADADD65D2C4004AC471A659263B9
        943914F82397B19BA55F03F5AE5C58265EFDE60F8F74945F61334A8DF165DB780DE92E09118FF6FCD1D359A6961BF14FDF7858C6F5A9126C0FD85D7BBE1F82A1
        DDC55B795BB866535E032CFDAF2F0EAFD013CE05FD7F63E2CDBF56C33200C10DB32C363F2F88E7F87390FEE47BBDC83523CDA3DCBFDE94ADB4FDC4FE3713CF1E
        B8B5DFE60A3319C7CC92FFA87238BA55B90791006C32CC3BA64334DA33E1CB2301EAFE60D69E812C40BA8432212AC8C642A94B6A669D6EA234A38C50355E621C
        A7A3784B36CFE436DA0C235C34A9E155A53F0D422A02A16B50FFBD969476401371ED87D09528ED71C3F4447C846DDC4994CFB0B6639A04904DADE4CDF496B4E3
        E0B79C731A122624B56647526F4810E9B6DE418A7621670EB41EF094CBE797A03CA2F0002C9FEFC401BE321485DF4B2E28C40DE34E0A5173C68249BE0684DF10
        2F761F540BA4F5B0E5FC223249E6B87E7791BB3F3E0857032244B7279971CD3D23E12390A059610434DACE60CA96CC27E8878F05A07F7900C7795B4777EB4E1A
        0E58EF9017FD85F2D21FCD801CFF2742B7AA983889509C8A30A07933492715DF73277618CD0152C8DB6C4C72614F0DD0E3B6BAE1AC04FAB73F1D6C861CAD370E
        D05C83FFBA2BAB0FEFCA36BA25523E3393BF70E4B204EB85133EF45DF313778B8FE4F788A60B33D962338C8262FE3C6682FD9C8824BDCE397B8B0D6F05C8E8FF
        158E02F380EE2EADFA91BAE40D0E0503CC989246626D2E92ABD4C8B6F80A6F5E3569527BFDAEBBD71DD85D31E93321D2EDE4CEE99B81D6B27B52CF719A532BDC
        934BF657CE449FF1B05262C670CA8A2B5CDCF69A03C630459A61E0D63CC79EA693ECE88ABDE2D7917355B35B060E08FC56D0F2D72DC1873CFE9CFF2AC08042D9
        7EDDF1A8CB1CD37A9104CDF27B5BDE00A88D4837128EC15AE3672A3705CDCA05262F73C8B9A9350DFEB81877CDE16362C46705185D7D1926ACC83DE96E4939D4
        4575AE705C69FBCD5907C861293E06F55120255F08B618B8BAF739F4AE3A499FD131FE52DBD664C72E92C0E60C567D6D5A5B2C660F81B434E44949E221757071
        8E80C29EC713D4BC048003EE9E475E67A544F3C6CF2F95EE2617C8C45FD47A3E7F0B702221218909F5254D967A0502F0521BEB01B3A97BA92F020044B5FE5932
        BD06EFFDD53C38B081E2AAC04AC387E7844CEA6609EAADCD75C72614995DFC0C91B0306D4C5902D20ADD611C381D57C728F0334AA63843D0855253054443912B
        F4B069A88D8D5D14F9B789D3FB7D273F820E66A4AECA4EF28B582B40E74644A031B1C209D04D41D51641F55FA059B7BC822D0E5685A0E8D9052ECAFD5229D5F2
        660EBAC37A496D7BF94DEEF0C59858F29261053B31272C93B23D236F99C223B0F7E8AF577ADFD1ECE6EEA03713DAFB559B907834A9C0F4DA62DBDC349B171366
        60125947683962A74F1DDE6F5BCBB7288CAD771D97F01C21C53A42079EA1AC9DF983463242E6B4A5E31A724817FBDE9439846F222335C9D4D67BE8AA5FA78DC0
        996990EAA5D1C479D54E727FFAA26507DB20FD6B2EABB49E72EE4611259F3A3035A47CB81FEB099904D8E21CCFF8AB565F2C2217B53BE3E87B23E4277935D5E5
        29BBD006ED8B6492CC39DFADA763C1C10A6196373263C7E120E952B218E5F1279EB8A41CB3E93C84D965EA9FE0C4CB964B3677F0BCE57C42E1F199327F6F6AA5
        6B5CE05CF144D5720F85E2B87A8B2C93DF965A1809C1703EE260064F263A58908E071453FFFF868CA58B3A1C397E9E57A23254A09C479767A51631D2A77A82F1
        CB283938CCACB7194CAAEE654A5F7B708702B2DB735D59EC93B10BA1947B69B910E66EC0C9AFB66BDC34C4AC4B88896CE4B0C31F8C0112B90F60184D49376C75
        88C55B7A5CF586A23FB3A00AAEEE842F398F57E778A0DBD61461E755584EE12188F0F2EF29EE7D9AB42E9F14A955F176A9D0C00CD96E067BE87102FEB7DEAE57
        1272F427B655D56492E9326C37E08ED422B2DFBE286A560FC747C05D79BA0D676A97E5E989BA8F7BD8A99CC0A4F8D1C3BE4124AE270FCCC820DF9A43C6E7CDB5
        9BA21C5AAACD0C07653DE11D0B5185AB4EA96BC3238933A154825A1E1D833AD2F60016D75BC2CC2F4438EC033067B3AF11DEDF5886F52609748093A21583688C
        D368E4FE575A14089A541919E9CB0D2732D948742DB97D5FB3B244C0C42054ACA371CBD22E4D885C3820ED7E9AF3F6BBBE4943A72CDE88E1C6F6ADEAB75FA0A4
        4EAE78212DF78D00E0E2EDE18F893A4829160BDF8FE14FD18B8736459CB3F1C88B5C9279E07B91FB326B054A8A25B980155DD5D4DF8FA3603D837991B3413805
        CF7195C348A01F0B76D21D87B40FC56C0025B7F508905EF8A9A6A75CD1A794A0DCEFE69C391D273CFB0C23DC06229B9FB3015AFE17E8943783DD4CF6F3E28BAB
        699473559E24817DED070E86BEBEAB8AAA5E768A881925583AAA0CF800367BC21FDC3D1671E7AC76A978AC6AEB6B6D0AA7552F1C36B4070F4844D9E975B43F9B
        2F9F7F70B0F43027A8614E1FEDEEBFBC267379B5F95E895B23C97CDC21D3D03219D2E905535BC47D3EAA29CCE961BF8B9D0440F5A30B95C3A8D8BFFA0DB1540B
        3F661B029C01649A6E951C6CF1316D80DD3D75FAC0B49429A67C888B49DC9ECBFE499AD7F52A96EBD8FC17F85A1CD630B8F8415307B7250A3E8D6C3DC1B2AEE7
        8629CE2BE2CFAABBCB9C95734D3D6B26ED6AB173FAC75BF65FAE27C5E9E48FAB5A392C67CCAEF1066B77587901F49E258F65F7123215FEB59BF95FBB6CBEF91B
        82109047720B4F50E48E2BD8724CDA3E29A3ABD9FD89FE85BA07273B944022191A527AB7C8BB624D3FC698D1BB44503F36930F134CD9F5E3992C533327760B52
        DD1B1834DA2D270F3357C4F4E7570D35AE8B05959310DD2AD320CD8FE7185574F3F6E492C423E4EB456D169402D618D734AE7AD5AD9AFADAC631ECA4ADE4DA33
        095C1703978503D714D8C455B1B0D107F56FCA47811C67877FAD8A4940DF9CD38FC366FB3CAC87CAA4E1D4222D473839F8FFC26427D3CAE97AF13817B2825023
        A74D57D5F67AD4BDE1BB3227EEFE6FAE74E4ECF9DF0C4AE80854184434969EB3842C0231CC3B34A5AF00F0634CAFD40F3D07EF0162B190D7CBEDFC13C35C176A
        3FA6C8ABCCC1B843C0D7DDB2A71BFA2B459961CDA39CF557C186694D6BFDFBA1AC8A661B5F2616C98059FC67B3071D89ABA2ED83605AA29C25B1C1C8616FE5B7
        979239268DDA2E805F09FCF25CB5BA9BC3D85AA848B1A4BB7132DD8B933EF7C212EA396836A576651BAB535CAE8D140228792799D738E47DEEBFD0A568902A14
        9B1C139F4A775CBF27683A3EBB38030F83C0B238FA406AA89F6CA5B3A2C902D6155B664303EA9AF427296C0D455D73FBA0EA59B014A7E638EEFC38483C6151B3
        84AA6B249D3AFB70B63F602AD8497D552F2F518F55D3F052F45B8FEA25A6364CCA13CE0E9357FADEA673BAEDEF9CF25BC0B25BBF9E4485FB0F5703D3EDB27FBD
        F8EEFE18933E8992C3AE656019EE768BC8D5F9F2220057BAB6D3EB1B4A73A040AFCA44C0958A2452F0DB99986E41BD13898CB4B627AF2FBD9BA70D24A16207C2
        AA0DD8CB445E8FC986B6C3602F978F07BF7A57129CC2236B67C0EBC87C0515868A1DE110CEF4F860D5C1F5B163E93A9625CC4E2E7B6AD80258C071A6629AA4E3
        6AD2AA0C040C74109EDEF7013C1891793F64AC2A0438D0E315866D807628BFFF519D257B7C2CDB43
        """.filter { !$0.isWhitespace }
}
