import Foundation
import Testing
@testable import TVCore

struct PlaybackFailureTests {
    private let origin = URL(string: "https://example.com/config.json")!

    private func error(_ domain: String, _ code: Int, description: String? = nil, underlying: NSError? = nil) -> NSError {
        var info: [String: Any] = [:]
        if let description { info[NSLocalizedDescriptionKey] = description }
        if let underlying { info[NSUnderlyingErrorKey] = underlying }
        return NSError(domain: domain, code: code, userInfo: info)
    }

    private func context(flag: String, name: String, id: String = "e1", videoID: String = "v1") -> PlaybackHistoryContext {
        PlaybackHistoryContext(origin: origin, sourceKey: "src", sourceName: "Source",
                               videoID: videoID, videoName: "Show", episodeID: id, episodeName: name, episodeFlag: flag)
    }

    // MARK: Failure classification and technical details

    @Test func classifiesCommonPlaybackErrorsWithLocalizedMessagesAndDetails() {
        let offline = PlaybackFailure.describe(error("AVFoundationErrorDomain", -11800,
                                                     underlying: error(NSURLErrorDomain, NSURLErrorNotConnectedToInternet)),
                                               host: "cdn.example.com", language: "zh-Hans")
        #expect(offline.kind == .offline)
        #expect(!offline.allowsAutomaticLineSwitch)
        #expect(offline.symbol == "wifi.slash")
        #expect(offline.message == "没有网络连接，请检查网络后重试。")
        #expect(offline.details?.contains("AVFoundationErrorDomain -11800 → NSURLErrorDomain -1009") == true)
        #expect(offline.details?.contains("cdn.example.com") == true)

        let expired = PlaybackFailure.describe(error("AVFoundationErrorDomain", -11800,
                                                     underlying: error("CoreMediaErrorDomain", -12660)),
                                               httpStatus: 403, host: "cdn.example.com", language: "en")
        #expect(expired.kind == .expired)
        #expect(expired.allowsAutomaticLineSwitch)
        #expect(expired.symbol == "clock.badge.exclamationmark")
        #expect(expired.details?.contains("HTTP 403") == true)

        let server502 = PlaybackFailure.describe(nil, httpStatus: 502, host: "cdn.example.com", language: "en")
        #expect(server502.kind == .serverError)
        #expect(server502.message.contains("HTTP 502"))

        let tls = PlaybackFailure.describe(error(NSURLErrorDomain, NSURLErrorServerCertificateUntrusted), language: "en")
        #expect(tls.kind == .certificate)
        #expect(tls.symbol == "lock.slash")

        let local = PlaybackFailure.describe(error(NSURLErrorDomain, NSURLErrorCannotConnectToHost),
                                             host: "127.0.0.1", isLoopback: true, language: "en")
        #expect(local.kind == .localService)
        #expect(local.allowsAutomaticLineSwitch)
        #expect(local.details?.contains("127.0.0.1") == false)

        let timeout = PlaybackFailure.describe(error("CoreMediaErrorDomain", -15628), language: "en")
        #expect(timeout.kind == .network)
        #expect(timeout.symbol == "wifi.exclamationmark")

        let format = PlaybackFailure.describe(error("AVFoundationErrorDomain", -11828), language: "en")
        #expect(format.kind == .unsupportedFormat)
    }

    @Test func allPlaybackFailureMessagesAreTranslatedInEveryLanguage() {
        let samples: [(Error?, Int?, Bool)] = [
            (error(NSURLErrorDomain, NSURLErrorNotConnectedToInternet), nil, false),
            (error("CoreMediaErrorDomain", -12660), 403, false),
            (error(NSURLErrorDomain, NSURLErrorServerCertificateUntrusted), nil, false),
            (nil, 503, false),
            (error(NSURLErrorDomain, NSURLErrorCannotConnectToHost), nil, true),
            (error(NSURLErrorDomain, NSURLErrorTimedOut), nil, false),
            (error(NSURLErrorDomain, NSURLErrorCannotFindHost), nil, false),
            (error(NSURLErrorDomain, NSURLErrorCannotConnectToHost), nil, false),
            (error("AVFoundationErrorDomain", -11828), nil, false),
        ]
        for (err, status, loopback) in samples {
            let english = PlaybackFailure.describe(err, httpStatus: status, isLoopback: loopback, language: "en").message
            for language in ["zh-Hans", "zh-Hant", "ja", "ko"] {
                let localized = PlaybackFailure.describe(err, httpStatus: status, isLoopback: loopback, language: language).message
                #expect(!localized.isEmpty)
                #expect(localized != english)
            }
        }
    }

    @Test func codeChainDeduplicatesRepeatedAdjacentDomainAndCode() {
        let leaf = error(NSURLErrorDomain, -1004)
        let middle = error(NSURLErrorDomain, -1004, underlying: leaf)
        let top = error("AVFoundationErrorDomain", -11800, underlying: middle)
        #expect(PlaybackFailure.codeChain(top) == "AVFoundationErrorDomain -11800 → NSURLErrorDomain -1004")
    }

    // MARK: Same-episode alternate lines and bounded fallback

    @Test func findsAlternateLinesForTheSameEpisodeInWrappedOrder() {
        let episodes = [
            Episode(id: "a1", name: "第1集", address: "u1", flag: "Line A"),
            Episode(id: "a2", name: "第2集", address: "u2", flag: "Line A"),
            Episode(id: "b1", name: "第01集", address: "u3", flag: "Line B"),
            Episode(id: "b2", name: "第02集", address: "u4", flag: "Line B"),
            Episode(id: "c1", name: "第1集", address: "u5", flag: "Line C"),
            Episode(id: "c2", name: "第2集", address: "u6", flag: "Line C"),
        ]
        let playlist = EpisodePlaylist(episodes)
        let alternates = playlist.alternates(for: context(flag: "Line B", name: "第01集", id: "b1"))
        #expect(alternates.map(\.flag) == ["Line C", "Line A"])
        #expect(alternates.map(\.id) == ["c1", "a1"])
    }

    @Test func matchesSingleEpisodeFilmAcrossLinesWithDifferentFileNames() {
        let episodes = [
            Episode(id: "a", name: "Movie.4K.mkv", address: "u1", flag: "Quark"),
            Episode(id: "b", name: "HD中字", address: "u2", flag: "Direct"),
        ]
        let playlist = EpisodePlaylist(episodes)
        let alternates = playlist.alternates(for: context(flag: "Quark", name: "Movie.4K.mkv", id: "a"))
        #expect(alternates.map(\.id) == ["b"])
    }

    @Test func boundsAutomaticLineSwitchingAndSkipsDisallowedLines() {
        let candidates = [
            Episode(id: "b1", name: "第1集", address: "u2", flag: "BaiduQR"),
            Episode(id: "c1", name: "第1集", address: "u3", flag: "Line C"),
            Episode(id: "d1", name: "第1集", address: "u4", flag: "Line D"),
            Episode(id: "e1", name: "第1集", address: "u5", flag: "Line E"),
        ]
        var fallback = PlaybackLineFallback()
        let first = context(flag: "Line A", name: "第1集", id: "a1")

        let switch1 = fallback.nextAutomatic(for: first, candidates: candidates) { $0.flag != "BaiduQR" }
        #expect(switch1?.flag == "Line C")
        let second = context(flag: "Line C", name: "第1集", id: "c1")
        let switch2 = fallback.nextAutomatic(for: second, candidates: candidates) { $0.flag != "BaiduQR" }
        #expect(switch2?.flag == "Line D")
        // Third automatic switch stops at the bound (2).
        let third = context(flag: "Line D", name: "第1集", id: "d1")
        #expect(fallback.nextAutomatic(for: third, candidates: candidates) { $0.flag != "BaiduQR" } == nil)
        // Manual switch still offers an untried line (BaiduQR or Line E).
        #expect(fallback.nextManual(for: third, candidates: candidates)?.flag == "BaiduQR")

        // Moving to episode 2 resets the budget.
        let ep2 = context(flag: "Line A", name: "第2集", id: "a2")
        let ep2Candidates = [Episode(id: "c2", name: "第2集", address: "u6", flag: "Line C")]
        #expect(fallback.nextAutomatic(for: ep2, candidates: ep2Candidates)?.flag == "Line C")

        // Explicit reset clears tried flags and automatic count for retry.
        fallback.reset()
        #expect(fallback.triedFlags.isEmpty && fallback.automaticSwitches == 0)
    }

    @Test func singleEpisodeFilmWithDifferentLineNamesDoesNotLoopAndStopsAtBudget() {
        // Two-line film: "HD中字" on Line A, "正片" on Line B. Switching A -> B and calling track(B)
        // (as Store.playing didSet does) must keep A in triedFlags instead of looping A <-> B forever.
        let twoLineEpisodes = [
            Episode(id: "a1", name: "HD中字", address: "u1", flag: "Line A"),
            Episode(id: "b1", name: "正片", address: "u2", flag: "Line B"),
        ]
        let twoLinePlaylist = EpisodePlaylist(twoLineEpisodes)
        var twoLineFallback = PlaybackLineFallback()
        let ctxA = context(flag: "Line A", name: "HD中字", id: "a1")
        twoLineFallback.track(ctxA)
        let firstSwitch = twoLineFallback.nextAutomatic(for: ctxA, candidates: twoLinePlaylist.alternates(for: ctxA))
        #expect(firstSwitch?.flag == "Line B")

        let ctxB = context(flag: "Line B", name: "正片", id: "b1")
        twoLineFallback.track(ctxB)
        #expect(twoLineFallback.triedFlags == ["Line A", "Line B"])
        #expect(twoLineFallback.automaticSwitches == 1)
        // Line B fails: Line A is already tried, so automatic fallback stops instead of switching back to A.
        #expect(twoLineFallback.nextAutomatic(for: ctxB, candidates: twoLinePlaylist.alternates(for: ctxB)) == nil)

        // Four-line film with distinct names on every line: stops after the automatic budget (2).
        let fourLineEpisodes = [
            Episode(id: "a1", name: "HD中字", address: "u1", flag: "Line A"),
            Episode(id: "b1", name: "正片", address: "u2", flag: "Line B"),
            Episode(id: "c1", name: "蓝光", address: "u3", flag: "Line C"),
            Episode(id: "d1", name: "超清", address: "u4", flag: "Line D"),
        ]
        let fourLinePlaylist = EpisodePlaylist(fourLineEpisodes)
        var fallback = PlaybackLineFallback()
        var current = context(flag: "Line A", name: "HD中字", id: "a1")
        fallback.track(current)
        var visited = [current.episodeFlag]
        for _ in 0..<10 {
            guard let next = fallback.nextAutomatic(for: current, candidates: fourLinePlaylist.alternates(for: current)) else { break }
            visited.append(next.flag)
            current = context(flag: next.flag, name: next.name, id: next.id)
            fallback.track(current)
        }
        #expect(visited == ["Line A", "Line B", "Line C"])
        #expect(fallback.automaticSwitches == PlaybackLineFallback.limit)
        #expect(fallback.triedFlags == ["Line A", "Line B", "Line C"])
        // Manual switch still prefers the untried fourth line.
        #expect(fallback.nextManual(for: current, candidates: fourLinePlaylist.alternates(for: current))?.flag == "Line D")
    }

    @Test func detectsPluginLoopbackRefusalsAfterSuspension() {
        let local = URL(string: "http://127.0.0.1:19979/proxy?id=1")!
        let localhost = URL(string: "http://localhost:8080/video.m3u8")!
        let remote = URL(string: "https://cdn.example.com/video.m3u8")!
        #expect(PlaybackFailure.isLoopbackRefusal(local, errorCode: NSURLErrorCannotConnectToHost))
        #expect(PlaybackFailure.isLoopbackRefusal(localhost, errorCode: NSURLErrorNetworkConnectionLost))
        #expect(!PlaybackFailure.isLoopbackRefusal(local, errorCode: NSURLErrorTimedOut))
        #expect(!PlaybackFailure.isLoopbackRefusal(local, errorCode: nil))
        #expect(!PlaybackFailure.isLoopbackRefusal(remote, errorCode: NSURLErrorCannotConnectToHost))
    }

    @Test func tellsADeadLoopbackPortFromOneThatListens() async throws {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        #expect(descriptor >= 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, length) == 0 && getsockname(descriptor, $0, &length) == 0 }
        }
        #expect(bound && listen(descriptor, 4) == 0)
        let link = URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/video.mp4?id=1")!
        #expect(await !PlaybackFailure.loopbackPortRefuses(link))
        close(descriptor)
        #expect(await PlaybackFailure.loopbackPortRefuses(link))
        // Only loopback addresses are asked.
        #expect(await !PlaybackFailure.loopbackPortRefuses(URL(string: "https://cdn.example.com/video.mp4")!))
    }

    @Test func offlineGuardBlocksAutomaticLineSwitchFromRawErrorAlone() {
        let directOffline = error(NSURLErrorDomain, NSURLErrorNotConnectedToInternet)
        let nestedDataNotAllowed = error("AVFoundationErrorDomain", -11800,
                                         underlying: error(NSURLErrorDomain, NSURLErrorDataNotAllowed))
        #expect(!PlaybackFailure.describe(directOffline).allowsAutomaticLineSwitch)
        #expect(!PlaybackFailure.describe(nestedDataNotAllowed).allowsAutomaticLineSwitch)
        #expect(PlaybackFailure.describe(nil).allowsAutomaticLineSwitch)
        #expect(PlaybackFailure.describe(error(NSURLErrorDomain, NSURLErrorCannotConnectToHost)).allowsAutomaticLineSwitch)
        #expect(PlaybackFailure.describe(error("AVFoundationErrorDomain", -11828)).allowsAutomaticLineSwitch)
    }
}

struct PlaybackSourceFallbackTests {
    private let origin = URL(string: "https://example.com/config.json")!

    private func context(name: String, sourceKey: String, videoName: String = "Show", year: String? = nil) -> PlaybackHistoryContext {
        PlaybackHistoryContext(origin: origin, sourceKey: sourceKey, sourceName: "Source",
                               videoID: "v1", videoName: videoName, episodeID: "e1", episodeName: name,
                               episodeFlag: "line", year: year)
    }

    @Test func neverRetriesASourceAndStopsAtItsLimit() {
        var fallback = PlaybackSourceFallback()
        fallback.track(context(name: "第1集", sourceKey: "a", year: "2024"))
        #expect(!fallback.allows("a"))
        #expect(fallback.claim("b"))
        #expect(!fallback.claim("b"))
        #expect(fallback.claim("c"))
        #expect(fallback.claim("d"))
        #expect(!fallback.canAttempt)
        #expect(!fallback.allows("e"))
        #expect(!fallback.claim("e"))
    }

    @Test func keepsItsBudgetAcrossSourcesForTheSameEpisode() {
        var fallback = PlaybackSourceFallback()
        fallback.track(context(name: "第1集", sourceKey: "a", year: "2024"))
        #expect(fallback.claim("b"))
        // The new source spells the title differently, but the names still overlap.
        fallback.track(context(name: "第01集", sourceKey: "b", videoName: "Show 2024", year: "2024"))
        #expect(!fallback.allows("a"))
        #expect(!fallback.allows("b"))
        #expect(fallback.claim("c"))
        #expect(fallback.claim("d"))
        #expect(!fallback.canAttempt)
    }

    @Test func resetsForAnotherEpisodeOrYear() {
        var fallback = PlaybackSourceFallback()
        fallback.track(context(name: "第1集", sourceKey: "a", year: "2024"))
        #expect(fallback.claim("b"))
        fallback.track(context(name: "第2集", sourceKey: "b", year: "2024"))
        #expect(fallback.allows("a"))
        #expect(fallback.claim("a"))
        fallback.track(context(name: "第2集", sourceKey: "a", year: "2025"))
        #expect(fallback.allows("b"))
        fallback.reset()
        #expect(fallback.canAttempt)
        #expect(fallback.allows("a"))
    }
}

extension PlaybackSourceFallbackTests {
    @Test func adoptingASwitchedSourceKeepsItsBudget() {
        var fallback = PlaybackSourceFallback()
        fallback.track(context(name: "HD", sourceKey: "a", year: "2024"))
        #expect(fallback.claim("b"))
        // A single-episode film is named differently on the new source; adopting it
        // must not hand the budget back, or playback would ping-pong between sources.
        fallback.adopt(context(name: "正片", sourceKey: "b", videoName: "Show 2024", year: "2024"))
        #expect(!fallback.allows("a"))
        #expect(!fallback.allows("b"))
        #expect(fallback.claim("c"))
        #expect(fallback.claim("d"))
        #expect(!fallback.canAttempt)
    }

    @Test func exhaustingStopsFurtherAttempts() {
        var fallback = PlaybackSourceFallback()
        fallback.track(context(name: "第1集", sourceKey: "a", year: "2024"))
        fallback.exhaust()
        #expect(!fallback.canAttempt)
        #expect(!fallback.allows("b"))
        #expect(!fallback.claim("b"))
    }
}
