import AVFoundation
import Foundation
import Testing
@testable import TVCore

@Suite(.serialized) struct CloudFilesTests {
    @Test func aSavedFileIsGoneOnlyWhenItsFolderListsWithoutIt() {
        let files = [CloudFile(id: "a", name: "E01.mkv", isFolder: false), CloudFile(id: "b", name: "Extras", isFolder: true)]
        #expect(!CloudFiles.isGone("a", from: files))
        #expect(CloudFiles.isGone("c", from: files))
        // A folder with the saved file's id is not the file.
        #expect(CloudFiles.isGone("b", from: files))
    }

    @Test func theGoneMessageNamesTheFileAndWhereItStopped() {
        #expect(CloudFiles.goneMessage("E01.mkv", stoppedAt: 1790).contains("29:50"))
        #expect(CloudFiles.goneMessage("E01.mkv", stoppedAt: 4000).contains("1:06:40"))
        #expect(CloudFiles.goneMessage("E01.mkv", stoppedAt: nil).contains("E01.mkv"))
        #expect(!CloudFiles.goneMessage("E01.mkv", stoppedAt: 0).contains("0:00"))
    }

    @Test func foldersComeFirstAndEpisodesInNumberOrder() {
        let files = [CloudFile(id: "3", name: "第10集.mp4", isFolder: false), CloudFile(id: "1", name: "第2集.mp4", isFolder: false),
                     CloudFile(id: "9", name: "Specials", isFolder: true), CloudFile(id: "2", name: "第1集.mp4", isFolder: false)]
        #expect(CloudFile.arranged(files).map(\.name) == ["Specials", "第1集.mp4", "第2集.mp4", "第10集.mp4"])
    }

    /// A folder of films lists every subfolder, not only the first 20 (#4619), in folder order
    /// however the listings finish.
    @Test func everySubfolderIsListedInOrder() async {
        let folders = (0..<25).map { CloudFile(id: "\($0)", name: "Film \($0)", isFolder: true) }
        let answers = await CloudFilesSource.batched(folders, width: CloudFilesSource.subfolderWidth) { folder in
            // Later folders answer first.
            try? await Task.sleep(for: .milliseconds(25 - (Int(folder.id) ?? 0)))
            return folder.id
        }
        #expect(answers == folders.map(\.id))
        #expect(await CloudFilesSource.batched([], width: 8) { $0.id } == [])
    }

    @Test func filesAreKnownByTheirExtension() {
        #expect(CloudFile(id: "a", name: "Movie.MKV", isFolder: false).kind == .video)
        #expect(CloudFile(id: "a", name: "song.flac", isFolder: false).isPlayable)
        #expect(!CloudFile(id: "a", name: "Movie.srt", isFolder: false).isPlayable)
        #expect(CloudFile(id: "a", name: "Season 1.mp4", isFolder: true).kind == .folder)
        #expect(CloudFile.playsNatively("a.mp4") && !CloudFile.playsNatively("a.mkv") && !CloudFile.playsNatively("a.rmvb"))
        // An audiobook file is audio the device opens as it is, like the .m4a it is made of.
        #expect(CloudFile(id: "a", name: "Book.M4B", isFolder: false).kind == .audio)
        #expect(CloudFile(id: "a", name: "Book.m4b", isFolder: false).isPlayable && CloudFile.playsNatively("Book.m4b"))
        // Every picture the comic reader takes is a picture in a drive too (#9121).
        for name in ["a.avif", "a.heif", "a.tif", "a.tiff", "a.jxl", "a.HEIC"] {
            #expect(CloudFile(id: "a", name: name, isFolder: false).kind == .image)
        }
    }

    /// Subtitles kept in a `Subs` or `字幕` subfolder beside the episodes are found (#8779); any other subfolder
    /// is not listed looking for them, and never more than four.
    @Test func subtitleSubfoldersAreKnownByTheirName() {
        let files = [CloudFile(id: "1", name: "S01E01.mkv", isFolder: false),
                     CloudFile(id: "2", name: "Subs", isFolder: true),
                     CloudFile(id: "3", name: "字幕", isFolder: true),
                     CloudFile(id: "4", name: "Season 2", isFolder: true),
                     CloudFile(id: "5", name: "Extras", isFolder: true),
                     // A file named like one is not a folder to list.
                     CloudFile(id: "6", name: "Subtitles", isFolder: false)]
        #expect(CloudFiles.subtitleFolders(files).map(\.id) == ["2", "3"])
        let many = (0..<6).map { CloudFile(id: "\($0)", name: $0.isMultiple(of: 2) ? "subs" : "字幕文件", isFolder: true) }
        #expect(CloudFiles.subtitleFolders(many).count == 4)
        #expect(CloudFiles.subtitleFolders([CloudFile(id: "7", name: " SUBTITLE ", isFolder: true)]).map(\.id) == ["7"])
    }

    /// Subtitles gathered from a folder and its `Subs` subfolders are offered once each and bounded (#8779),
    /// whichever path gathered them.
    @Test func gatheredSubtitlesAreOfferedOnceAndBounded() {
        let one = ExternalSubtitle(name: "S01E01.chs.srt", url: URL(string: "tvbox-files://file?id=1")!)
        let many = (0..<600).map { ExternalSubtitle(name: "S01E01.\($0).srt", url: URL(string: "tvbox-files://file?id=\($0)")!) }
        #expect(CloudFiles.boundedSubtitles([one, one]).map(\.name) == ["S01E01.chs.srt"])
        #expect(CloudFiles.boundedSubtitles(many).count == 500)
        #expect(CloudFiles.boundedSubtitles([]).isEmpty)
    }

    @Test func aFileIsPlayedAndResumedByItsDriveAndID() throws {
        let file = CloudFile(id: "/Local/剧集/S01E01 #1.mp4", name: "S01E01 #1.mp4", isFolder: false)
        let server = AListServer(id: "abc", name: "NAS", address: "http://nas:5244")
        let channel = CloudFiles.channel(file, in: .alist(server), folder: "/Local/剧集", folderName: "剧集")
        let context = try #require(channel.historyContext)
        #expect(context.sourceKey == CloudFiles.sourceKey && context.episodeFlag == "alist.abc" && context.videoID == "/Local/剧集")
        #expect(channel.skipScope == context.id && CloudFiles.isFile(channel.url))
        let items = try #require(URLComponents(url: channel.url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.first { $0.name == "id" }?.value == file.id)
        #expect(items.first { $0.name == "drive" }?.value == "alist.abc")
        // Continue Watching rebuilds the same address from the history entry.
        #expect(CloudFiles.channel(context, resumePosition: 42).url == channel.url)
    }

    @Test func tvboxAListConfigurationsListServers() throws {
        let fongMi = Data("""
        [{"name":"小雅","server":"http://alist.xiaoya.pro","password":"secret","login":{"username":"guest","password":"pw"}},
         {"server":"https://pan.example.com/Movies%20HD","path":""},
         {"name":"no server"}]
        """.utf8)
        let servers = try #require(AListServer.list(from: fongMi))
        #expect(servers.count == 2)
        #expect(servers[0].name == "小雅" && servers[0].address == "http://alist.xiaoya.pro" && servers[0].root == "/")
        #expect(servers[0].folderPassword == "secret" && servers[0].username == "guest" && servers[0].password == "pw")
        #expect(servers[1].name == "pan.example.com" && servers[1].address == "https://pan.example.com" && servers[1].root == "/Movies HD")
        let wrapped = Data(#"{"drives":[{"name":"A","server":"http://a.test:5244","path":"/x/y/"}]}"#.utf8)
        #expect(AListServer.list(from: wrapped)?.first?.root == "/x/y")
        // A subscription that lists drives as well is still a subscription.
        let subscription = Data(#"{"sites":[],"drives":[{"name":"A","server":"http://a.test"}]}"#.utf8)
        #expect(AListServer.list(from: subscription) == nil)
        #expect(AListServer.list(from: Data(#"{"sites":[{"key":"a"}]}"#.utf8)) == nil)
    }

    @Test func linksNamingLocalhostGoToTheServersAddress() {
        let server = AListServer(name: "NAS", address: "http://192.168.1.10:5244/alist")
        let link = URL(string: "http://localhost:5244/alist/p/Local/a.mp4?sign=x")!
        #expect(AList.reachable(link, server: server).absoluteString == "http://192.168.1.10:5244/alist/p/Local/a.mp4?sign=x")
        let cdn = URL(string: "https://cdn.example.com/a.mp4")!
        #expect(AList.reachable(cdn, server: server) == cdn)
    }

    @Test func cookiesSetByAnAnswerJoinTheJar() throws {
        var jar = CookieJar("__pus=abc; __kp=1")
        let url = URL(string: "https://drive-pc.quark.cn/1/clouddrive/file/download")!
        jar.update(try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                headerFields: ["Set-Cookie": "__puus=fresh; Domain=.quark.cn; Path=/; HttpOnly"])))
        #expect(jar.header == "__pus=abc; __kp=1; __puus=fresh")
        jar.update(try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Set-Cookie": "__puus=newer; Path=/"])))
        #expect(jar["__puus"] == "newer")
    }

    @Test func quarkListingsBecomeFiles() throws {
        let file = try #require(QuarkFiles.file(["fid": "f1", "file_name": "夫妇.mp4", "dir": false, "size": 47675088, "updated_at": 1644424774426]))
        #expect(file.id == "f1" && file.size == 47675088 && !file.isFolder)
        #expect(file.modified == Date(timeIntervalSince1970: 1644424774.426))
        #expect(QuarkFiles.file(["fid": "d", "file_name": "来自：分享", "dir": true])?.isFolder == true)
    }

    @Test func aVideoTooLargeToDownloadPlaysTheTranscodedCopy() async throws {
        QuarkStub.reset()
        let drive = QuarkFiles(.quark, session: QuarkStub.session, account: { "__pus=abc" })
        let url = try await drive.stream("big", name: "夫妇.mp4")
        #expect(url.scheme == CloudStreams.scheme)
        #expect(QuarkStub.calls == ["/1/clouddrive/file/download", "/1/clouddrive/file/v2/play"])
        // The player's Subtitles menu says the copy has none of the file's subtitles (#1343).
        #expect(CloudStreams.isDriveCopy(url))
        // And the player says the drive refused the original, and why: a transcode loses Dolby Vision and HDR.
        #expect(CloudStreams.driveCopy(url) == .init(drive: L10n.text("Quark"), refused: true, reason: L10n.text("download size limit")))
        CloudStreams.stop(url)
        #expect(!CloudStreams.isDriveCopy(url) && CloudStreams.driveCopy(url) == nil)
        // A song has no transcoded copy, so the refusal is the viewer's to read.
        await #expect(throws: TVError.self) { try await drive.stream("big", name: "歌.mp3") }
    }

    /// What the player says of a drive's copy: refused with a reason it knows, refused for another, or not asked for.
    @Test func aDriveCopySaysWhyTheOriginalIsntPlaying() {
        let limit = CloudStreams.DriveCopy(drive: "Quark", refusal: "Quark: download file size limit[0f72b197]")
        #expect(limit.refused && limit.reason == L10n.text("download size limit"))
        #expect(limit.notice == L10n.text("%@ only gave its transcoded copy: it refused the original (%@).", "Quark", L10n.text("download size limit")))
        #expect(limit.summary == L10n.text("Transcoded copy · original refused (%@)", L10n.text("download size limit")))
        // The drive's own words, with the file's id, never reach the screen.
        #expect(!limit.notice.contains("0f72b197") && !limit.summary.contains("0f72b197"))
        let other = CloudStreams.DriveCopy(drive: "UC", refusal: "UC: something else")
        #expect(other.refused && other.reason == nil)
        #expect(other.notice == L10n.text("%@ only gave its transcoded copy: it refused the original.", "UC"))
        let chosen = CloudStreams.DriveCopy(drive: "Quark", refused: false)
        #expect(chosen.notice == L10n.text("%@ plays its transcoded copy, not the original file.", "Quark"))
        #expect(chosen.summary == L10n.text("Transcoded copy, not the original"))
    }

    /// Quark sends most transcoded copies as HLS (`format: m3u8`, `.../media.m3u8`): AVPlayer reads the playlist
    /// itself, with the account's cookies on every request. Read as the bytes of one file, the first range came
    /// back as the playlist (HTTP 200) and the video failed ("request failed offset=0 HTTP 416", -17761).
    @Test func aTranscodedCopyInHLSPlaysAsHLS() async throws {
        QuarkStub.reset()
        let drive = QuarkFiles(.quark, session: QuarkStub.session, account: { "__pus=abc" })
        let url = try await drive.stream("hls", name: "夫妇.mp4")
        #expect(url.host() == "video-play.quark.test" && url.pathExtension == "m3u8")
        #expect(CloudStreams.playlistHeaders(for: url)?["Cookie"]?.contains("__pus=abc") == true)
        #expect(CloudStreams.playlistHeaders(for: url)?["Referer"] == "https://pan.quark.cn/")
        #expect(try #require(CloudStreams.asset(for: url)).url == url)
        #expect(CloudStreams.isDriveCopy(url))
        CloudStreams.stop(url)
        #expect(CloudStreams.playlistHeaders(for: url) == nil && CloudStreams.asset(for: url) == nil)
    }

    /// A Telegram channel's Quark share (#18495 in the group): its videos are listed from the public share page without
    /// an account, every season folder's in episode order (not only the first season's); playing one saves that
    /// video into the account's drive.
    @Test func aQuarkShareListsItsVideosAndSavesTheOnePlayed() async throws {
        QuarkStub.reset()
        let drive = QuarkFiles(.quark, session: QuarkStub.session, account: { "__pus=abc" })
        let link = try #require(QuarkShareLink(url: URL(string: "https://pan.quark.cn/s/520498521b86")!))
        let share = try await drive.sharedVideos(link)
        #expect(share.stoken == "st/a+b=" && share.videos.map(\.name) == ["E1.mkv", "E2.mkv", "E10.mkv", "S2E1.mkv", "S2E2.mkv"])
        // The seasons are read together, so in either order.
        #expect(QuarkStub.calls.sorted() == ["/1/clouddrive/share/sharepage/detail 0 anonymous",
                                    "/1/clouddrive/share/sharepage/detail s1 anonymous", "/1/clouddrive/share/sharepage/detail s2 anonymous",
                                    "/1/clouddrive/share/sharepage/token anonymous"])

        QuarkStub.reset()
        let line = try #require(QuarkShareLink(url: URL(string: link.address(file: "v2"))!))
        #expect(line.file == "v2" && line.id == link.id)
        let saved = try await drive.saveSharedVideo(line)
        #expect(saved.id == "mine-v2" && saved.name == "E2.mkv")
        #expect(QuarkStub.calls.contains("/1/clouddrive/share/sharepage/save v2") && QuarkStub.calls.last == "/1/clouddrive/task")
        #expect(!QuarkStub.calls.contains { $0.hasSuffix("anonymous") })
    }

    /// Playing a listed episode reads its own folder, not the whole share again.
    @Test func playingASharedEpisodeReadsItsFolderAlone() async throws {
        QuarkStub.reset()
        let drive = QuarkFiles(.quark, session: QuarkStub.session, account: { "__pus=abc" })
        let link = try #require(QuarkShareLink(url: URL(string: "https://pan.quark.cn/s/520498521b86")!))
        let share = try await drive.sharedVideos(link)
        #expect(share.videos.map(\.folder) == [["Season 1"], ["Season 1"], ["Season 1"], ["Season 2"], ["Season 2"]])
        QuarkStub.reset()
        let line = try #require(QuarkShareLink(url: URL(string: link.address(file: "v2"))!))
        _ = try await drive.saveSharedVideo(line)
        #expect(QuarkStub.calls.filter { $0.contains("/detail") }.count == 1)
    }

    /// Searching a share again within minutes asks it nothing new; a folder that failed is asked again.
    @Test func aShareSearchKeepsItsListingsAWhile() async throws {
        let asked = Listings()
        let listings = ShareListings { _, folder in
            await asked.add(folder)
            if folder == "/bad" { throw TVError.invalidURL }
            return []
        }
        let drive = CloudFilesDrive.alist(AListServer(name: "NAS", address: "http://nas:5005", kind: .webdav)), now = Date()
        _ = try await listings.list(drive, folder: "/", now: now)
        _ = try await listings.list(drive, folder: "/", now: now + ShareListings.keeps - 1)
        #expect(await asked.all == ["/"])
        _ = try await listings.list(drive, folder: "/", now: now + ShareListings.keeps + 1)
        _ = try? await listings.list(drive, folder: "/bad", now: now)
        _ = try? await listings.list(drive, folder: "/bad", now: now)
        #expect(await asked.all == ["/", "/", "/bad", "/bad"])
    }

    /// One share folder past a thousand entries pages by its `_total`, not a fixed page count that
    /// silently dropped the rest.
    @Test func aQuarkShareFolderPagesPastAThousand() async throws {
        QuarkStub.reset(); QuarkStub.largeSeason = true
        let drive = QuarkFiles(.quark, session: QuarkStub.session, account: { "__pus=abc" })
        let link = try #require(QuarkShareLink(url: URL(string: "https://pan.quark.cn/s/520498521b86")!))
        let share = try await drive.sharedVideos(link)
        #expect(share.videos.count == 3 + 1001 && share.videos.last?.name == "S2E1001.mkv")
    }

    /// A same-named file of a different size in the top folder is another film: the share is saved afresh
    /// instead of playing that file. The same size is the copy saved from an earlier tap, and is reused.
    @Test func aQuarkShareReusesOnlyASameSizedCopy() async throws {
        let drive = QuarkFiles(.quark, session: QuarkStub.session, account: { "__pus=abc" })
        let share = try #require(QuarkShareLink(url: URL(string: "https://pan.quark.cn/s/520498521b86")!))
        let line = try #require(QuarkShareLink(url: URL(string: share.address(file: "v2"))!))
        QuarkStub.reset()  // top folder holds E2.mkv at 999 bytes, the share's is 200
        #expect(try await drive.saveSharedVideo(line).id == "mine-v2")
        #expect(QuarkStub.calls.contains("/1/clouddrive/share/sharepage/save v2"))
        QuarkStub.reset(); QuarkStub.rootCopySize = 200
        #expect(try await drive.saveSharedVideo(line).id == "old-e2")
        #expect(!QuarkStub.calls.contains { $0.hasPrefix("/1/clouddrive/share/sharepage/save") })
    }

    /// One drive folder past five thousand entries pages by its `_total`, not a fixed page count that
    /// silently dropped the rest.
    @Test func aQuarkFolderPagesPastFiveThousand() async throws {
        QuarkStub.reset()
        let drive = QuarkFiles(.quark, session: QuarkStub.session, account: { "__pus=abc" })
        let files = try await drive.list("big")
        #expect(files.count == 5001 && files.last?.name == "F5001.mkv")
    }

    @Test func aGuestThatMayNotBrowseSignsInOnce() async throws {
        AListStub.reset()
        let server = AListServer(id: "s", name: "Stub", address: "https://alist.test", username: "me", password: "pw")
        let client = AList(session: AListStub.session)
        let files = CloudFile.arranged(try await client.list(server, path: "/", password: nil))
        #expect(files.map(\.name) == ["Movies", "a.mp4"] && files[1].id == "/a.mp4" && files[0].isFolder)
        #expect(AListStub.calls == ["/api/fs/list -", "/api/auth/login -", "/api/fs/list token-1"])
        // The token is kept: the next listing goes straight through.
        _ = try await client.list(server, path: "/Movies", password: nil)
        #expect(AListStub.calls.last == "/api/fs/list token-1")
        // Without an account the server's refusal is the viewer's to answer.
        await #expect(throws: CloudFilesError.signInRequired("Stub")) {
            try await AList(session: AListStub.session).list(AListServer(name: "Stub", address: "https://alist.test"), path: "/", password: nil)
        }
    }

    @Test func aProtectedFolderAsksForItsPasswordAndKeepsIt() async throws {
        AListStub.reset()
        let server = AListServer(id: "p", name: "Stub", address: "https://alist.test", username: "me", password: "pw")
        let client = AList(session: AListStub.session)
        await #expect(throws: CloudFilesError.passwordRequired) { try await client.list(server, path: "/Private", password: nil) }
        #expect(try await client.list(server, path: "/Private", password: "1234").count == 2)
        // Its subfolders open with it too.
        #expect(try await client.list(server, path: "/Private/Deeper", password: nil).count == 2)
    }

    @Test func drivesSearchAsSources() async throws {
        QuarkStub.reset()
        let quark = try await QuarkFiles(.quark, session: QuarkStub.session, account: { "__pus=abc" }).search("庆余年 1", page: 2, size: 50)
        #expect(quark.files.map(\.name) == ["庆余年", "庆余年 第1集.mp4", "庆余年 海报.pdf"] && quark.total == 120)
        AListStub.reset()
        let server = AListServer(id: "q", name: "Stub", address: "https://alist.test", username: "me", password: "pw")
        let client = AList(session: AListStub.session)
        let found = try await client.search(server, "剧", page: 1, size: 50)
        #expect(found.files.map(\.id) == ["/Local/剧集/第一季", "/a.mp4"] && found.files[0].isFolder && found.total == 2)
        // A server without a search index says how to get one.
        await #expect(throws: TVError.self) { try await client.search(server, "nothing", page: 1, size: 50) }
        EmbyStub.reset()
        let emby = AListServer(id: "e", name: "Home", address: "http://emby.test/emby", username: "me", password: "pw", kind: .emby)
        let films = try await Emby(session: EmbyStub.session).search(emby, "Pilot", page: 2, size: 50)
        #expect(films.files.count == 3 && films.total == 53)
        #expect(EmbyStub.calls.last == "GET /emby/Users/u1/Items?Fields=Path,MediaSources&IncludeItemTypes=Movie,Series,Video,MusicVideo&Limit=50&Recursive=true&SearchTerm=Pilot&StartIndex=50 tok-1")
    }

    /// A WebDAV or SMB share has no index, so its search walks it (#9124): matches at any depth
    /// within the bounds, a folder linking back to an ancestor listed once, a folder that fails to
    /// list skipped, and the root failing thrown rather than answered empty.
    @Test func aShareSearchWalksItsFoldersWithinBounds() async throws {
        let tree: [String: [CloudFile]] = [
            "/dav": [CloudFile(id: "/dav/庆余年", name: "庆余年", isFolder: true),
                     CloudFile(id: "/dav/庆余年 海报.jpg", name: "庆余年 海报.jpg", isFolder: false),
                     CloudFile(id: "/dav/loop", name: "loop", isFolder: true),
                     CloudFile(id: "/dav/broken", name: "broken", isFolder: true)],
            "/dav/庆余年": [CloudFile(id: "/dav/庆余年/庆余年 第1集.mkv", name: "庆余年 第1集.mkv", isFolder: false),
                           CloudFile(id: "/dav/庆余年/庆余年 第2集.mkv", name: "庆余年 第2集.mkv", isFolder: false)],
            // A link back to the root and to itself: neither is listed again.
            "/dav/loop": [CloudFile(id: "/dav", name: "dav", isFolder: true),
                          CloudFile(id: "/dav/loop", name: "loop", isFolder: true),
                          CloudFile(id: "/dav/loop/庆余年 番外.mkv", name: "庆余年 番外.mkv", isFolder: false)],
        ]
        let listed = Listings()
        let found = try await CloudFilesSource.walkSearch("庆余年", root: "/dav", page: 1,
                                                          plays: { $0.name.hasSuffix(".mkv") }) { folder in
            await listed.add(folder)
            guard let files = tree[folder] else { throw TVError.invalidURL }
            return files
        }
        #expect(found.files.map(\.name) == ["庆余年", "庆余年 第1集.mkv", "庆余年 第2集.mkv", "庆余年 番外.mkv"] && found.pages == 1)
        #expect(await listed.all.sorted() == ["/dav", "/dav/broken", "/dav/loop", "/dav/庆余年"])
        // Every word must be in the name, and a page past the matches is empty with the page count kept.
        let second = try await CloudFilesSource.walkSearch("庆余年 第2集", root: "/dav", page: 2,
                                                           plays: { $0.name.hasSuffix(".mkv") }) { tree[$0] ?? [] }
        #expect(second.files.isEmpty && second.pages == 1)
        await #expect(throws: TVError.self) {
            try await CloudFilesSource.walkSearch("庆余年", root: "/gone", page: 1, plays: { _ in true }) { _ in
                throw TVError.invalidURL
            }
        }
        // Depth is bounded: a match below `searchDepth` is not reached.
        let deep = try await CloudFilesSource.walkSearch("target", root: "0", page: 1, plays: { _ in true }) { folder in
            let depth = Int(folder) ?? 0
            return [CloudFile(id: "\(depth + 1)", name: depth == CloudFilesSource.searchDepth + 1 ? "target" : "f\(depth + 1)", isFolder: true)]
        }
        #expect(deep.files.isEmpty)
    }

    /// Punctuation in a share's names is not part of the title, and an episode file named only by
    /// its number is found with the name of the folder that holds it (#2328).
    @Test func aShareSearchFoldsPunctuationAndReadsThePath() async throws {
        let tree: [String: [CloudFile]] = [
            "/dav": [CloudFile(id: "/dav/Iron.Man.2008", name: "Iron.Man.2008", isFolder: true),
                     CloudFile(id: "/dav/Spider Man.mkv", name: "Spider Man.mkv", isFolder: false)],
            "/dav/Iron.Man.2008": [CloudFile(id: "/dav/Iron.Man.2008/S01E01.mkv", name: "S01E01.mkv", isFolder: false)],
        ]
        let iron = try await CloudFilesSource.walkSearch("Iron Man", root: "/dav", page: 1,
                                                        plays: { $0.name.hasSuffix(".mkv") }) { tree[$0] ?? [] }
        #expect(iron.files.map(\.name) == ["Iron.Man.2008"])
        let episode = try await CloudFilesSource.walkSearch("iron man S01E01", root: "/dav", page: 1,
                                                           plays: { $0.name.hasSuffix(".mkv") }) { tree[$0] ?? [] }
        #expect(episode.files.map(\.name) == ["S01E01.mkv"])
        // The share's own name isn't about any of its files.
        for query in ["dav", "dav S01E01", "dav spider"] {
            let none = try await CloudFilesSource.walkSearch(query, root: "/dav", page: 1,
                                                            plays: { $0.name.hasSuffix(".mkv") }) { tree[$0] ?? [] }
            #expect(none.files.isEmpty)
        }
        let spider = try await CloudFilesSource.walkSearch("Spider-Man", root: "/dav", page: 1,
                                                          plays: { $0.name.hasSuffix(".mkv") }) { tree[$0] ?? [] }
        #expect(spider.files.map(\.name) == ["Spider Man.mkv"])
    }

    /// A library larger than one search's bounds: the next search goes on where the last one stopped (#9544).
    @Test func aShareSearchGoesFurtherEachTime() async throws {
        let many = CloudFilesSource.searchListings, drive = CloudFilesDrive.alist(AListServer(name: "NAS", address: "http://nas:5005", kind: .webdav))
        let asked = Listings()
        let share = ShareListings { _, folder in
            await asked.add(folder)
            if folder == "/" { return (0..<many + 50).map { CloudFile(id: "/\($0)", name: "day \($0)", isFolder: true) } }
            if folder == "/\(many + 40)" { return [CloudFile(id: folder + "/film", name: "铁拳教育", isFolder: true)] }
            return []
        }
        @Sendable func search(_ page: Int) async throws -> [String] {
            try await CloudFilesSource.walkSearch("铁拳教育", root: "/", page: page, plays: { _ in true },
                                                  kept: { await share.kept(drive, folder: $0) }) { try await share.list(drive, folder: $0) }.files.map(\.id)
        }
        #expect(try await search(1).isEmpty)
        #expect(await asked.all.count == many)
        // A later page of the same answer asks for nothing more.
        #expect(try await search(2).isEmpty)
        #expect(await asked.all.count == many)
        #expect(try await search(1) == ["/\(many + 40)/film"])
        // No folder was asked for twice.
        let all = await asked.all
        #expect(Set(all).count == all.count && all.count == many + 52)
    }

    @Test func aDriveSourceNamesFilesAndFoldersByTheirIDs() throws {
        let file = CloudFile(id: "/Local/剧集/S01E01 #1|a%b.mp4", name: "S01E01 #1|a%b.mp4", isFolder: false, size: 2048)
        let entry = CloudFilesSource.Entry(file)
        #expect(CloudFilesSource.Entry(entry.token) == entry && !entry.token.contains("#") && entry.token.split(separator: "|").count == 3)
        #expect(CloudFilesSource.Entry("x|a|b") == nil && CloudFilesSource.Entry("f||b") == nil)
        // Found by a search, a folder opens as details; browsing, as a listing.
        let folder = CloudFile(id: "d1", name: "庆余年", isFolder: true)
        #expect(CloudFilesSource.video(folder, opensAsListing: false)["vod_tag"] == nil)
        #expect(CloudFilesSource.video(folder, opensAsListing: true)["vod_tag"] == .string("folder"))
        let video = try #require(Video(json: CloudFilesSource.video(file, opensAsListing: false), origin: URL(string: "https://example.invalid")!))
        #expect(video.name == "S01E01 #1|a%b" && !video.isFolder && video.remarks == ByteCountFormatter.string(fromByteCount: 2048, countStyle: .file))
        // An episode keeps its file through TVBox's play list, whatever its name holds.
        let fields: [String: JSONValue] = ["vod_id": .string("v"), "vod_play_from": .string(CloudFilesSource.lineName("A$B")),
                                           "vod_play_url": .string(CloudFilesSource.episode(file))]
        let episode = try #require(Video(json: fields, origin: URL(string: "https://example.invalid")!)?.episodes.first)
        #expect(CloudFilesSource.Entry(episode.address) == entry && episode.name == "S01E01 ＃1|a%b" && episode.flag == "A＄B")
    }

    @Test func aFolderPlaysItsFilesThenEachSubfoldersAsLines() {
        let drive = CloudFilesDrive.quark
        let lines = CloudFilesSource.playlist("Show", [CloudFile(id: "s1", name: "Season 1", isFolder: true), CloudFile(id: "n", name: "notes.txt", isFolder: false),
                                                       CloudFile(id: "t", name: "Trailer.mp4", isFolder: false)],
                                              subfolders: [(name: "Season 1", files: [CloudFile(id: "e1", name: "E01.mkv", isFolder: false)]),
                                                           (name: "Extras", files: [CloudFile(id: "x", name: "cover.jpg", isFolder: false)])], drive: drive)
        #expect(lines.map(\.name) == ["Show", "Season 1"] && lines.map { $0.files.map(\.id) } == [["t"], ["e1"]])
    }

    @Test func driveSourcesAreBuiltInAndRunHere() {
        let site = CloudFilesSource.site(.quark)
        #expect(site.isCloudFiles && site.isBuiltIn && site.searchable && site.canBrowse(jarURL: nil))
        #expect(site.key == "builtin.files.quark")
        let webdav = AListServer(name: "NAS", address: "http://nas:5005", kind: .webdav)
        // AList's own `/dav` address is its WebDAV share; a folder of its pages, or a real share, isn't (#8884).
        #expect(AListServer(name: "A", address: "http://nas:5244", root: "/dav").isOwnWebDAV)
        #expect(AListServer(name: "A", address: "http://nas:5244", root: "/dav/Films").isOwnWebDAV)
        #expect(!AListServer(name: "A", address: "http://nas:5244", root: "/david").isOwnWebDAV)
        #expect(!AListServer(name: "A", address: "http://nas:5005", root: "/dav", kind: .webdav).isOwnWebDAV)
        #expect(CloudFilesDrive.alist(webdav).searches && CloudFilesDrive.uc.searches)
        // Guangya, China Mobile Cloud and Xunlei can only answer a search empty: their source
        // still browses, but is not marked searchable, so Global Search never asks it.
        for drive in [CloudFilesDrive.guangya, .yun139, .xunlei] {
            let site = CloudFilesSource.site(drive)
            #expect(site.isCloudFiles && !site.searchable && site.canBrowse(jarURL: nil))
        }
    }

    /// A folder chosen for a drive source's home page stays chosen across launches, is told apart from
    /// the same folder of another drive, and toggling it again takes it off (#8450, #5070). The kept
    /// record holds only the drive key, folder id and name — no sign-in or cookie.
    @Test func chosenHomeFoldersKeepAndToggle() throws {
        let defaults = UserDefaults(suiteName: "cloud-home-folders-tests")!
        defaults.removePersistentDomain(forName: "cloud-home-folders-tests")
        defer { defaults.removePersistentDomain(forName: "cloud-home-folders-tests") }
        #expect(CloudHomeFolders.folders(drive: .quark, defaults: defaults).isEmpty)
        #expect(CloudFilesSource.home([]) == .root)

        CloudHomeFolders.toggle(drive: .quark, folder: "folder-1", name: "Films", defaults: defaults)
        CloudHomeFolders.toggle(drive: .uc, folder: "folder-1", name: "Films", defaults: defaults)
        CloudHomeFolders.toggle(drive: .quark, folder: "folder-2", name: "Shows", defaults: defaults)
        let films = CloudHomeFolder(drive: "quark", folder: "folder-1", name: "Films")
        let shows = CloudHomeFolder(drive: "quark", folder: "folder-2", name: "Shows")
        #expect(CloudHomeFolders.folders(drive: .quark, defaults: defaults) == [films, shows])
        #expect(CloudHomeFolders.contains(drive: .uc, folder: "folder-1", defaults: defaults))
        #expect(CloudFilesSource.home([films, shows]) == .folders([films, shows]))

        let raw = try #require(defaults.data(forKey: CloudHomeFolders.key))
        let records = try #require(JSONSerialization.jsonObject(with: raw) as? [[String: Any]])
        #expect(records.allSatisfy { Set($0.keys) == ["drive", "folder", "name"] })

        CloudHomeFolders.toggle(drive: .quark, folder: "folder-2", name: "Shows", defaults: defaults)
        #expect(CloudFilesSource.home(CloudHomeFolders.folders(drive: .quark, defaults: defaults)) == .folder(films))
        CloudHomeFolders.toggle(drive: .quark, folder: "folder-1", name: "Films", defaults: defaults)
        #expect(CloudFilesSource.home(CloudHomeFolders.folders(drive: .quark, defaults: defaults)) == .root)
    }

    /// A real AList or OpenList server, for example Scripts' local one: TVBOX_ALIST_URL plus
    /// TVBOX_ALIST_FOLDER (a folder holding an MP4) and optionally TVBOX_ALIST_USER/PASSWORD.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TVBOX_ALIST_URL"] != nil))
    func aRealAListServerListsAndPlays() async throws {
        let environment = ProcessInfo.processInfo.environment
        var server = try #require(await AList.probe(URL(string: environment["TVBOX_ALIST_URL"]!)!))
        server.username = environment["TVBOX_ALIST_USER"] ?? ""; server.password = environment["TVBOX_ALIST_PASSWORD"] ?? ""
        try await AList.shared.check(server)
        let folder = environment["TVBOX_ALIST_FOLDER"] ?? server.root
        let files = CloudFile.arranged(try await AList.shared.list(server, path: folder, password: nil))
        let video = try #require(files.first { $0.name.hasSuffix(".mp4") })
        try await plays(AList.shared.stream(server, path: video.id, name: video.name))
        // Its address added as a subscription adds the server instead.
        guard case .alist(let added) = try await HTTPClient().subscriptionImport(URL(string: environment["TVBOX_ALIST_URL"]! + folder)!) else {
            Issue.record("not recognised as an AList server"); return
        }
        #expect(added.first?.address == server.address && added.first?.root == folder)
    }

    @Test func aNASWebDAVShareListsWithItsAccount() async throws {
        WebDAVStub.reset()
        let client = WebDAV(session: WebDAVStub.session)
        let server = try #require(try await client.probe(URL(string: "http://dav.test/NAS")!, username: "me", password: "pw"))
        #expect(server.isWebDAV && server.address == "http://dav.test" && server.root == "/NAS" && server.name == "dav.test")
        let files = CloudFile.arranged(try await client.list(server, path: server.root))
        #expect(files.map(\.name) == ["剧集", "S01E01 #1.mp4"] && files.map(\.id) == ["/NAS/剧集", "/NAS/S01E01 #1.mp4"])
        #expect(files[0].isFolder && !files[1].isFolder && files[1].size == 1_048_576)
        #expect(files[1].modified == Date(timeIntervalSince1970: 1_793_346_000))
        #expect(WebDAVStub.calls == ["PROPFIND /NAS/ 0 Basic bWU6cHc=", "PROPFIND /NAS/ 1 Basic bWU6cHc="])
        // Without an account the share's refusal is the viewer's to answer; a wrong one says so.
        await #expect(throws: CloudFilesError.signInRequired("dav.test")) { try await client.probe(URL(string: "http://dav.test/NAS")!) }
        await #expect(throws: TVError.self) { try await client.probe(URL(string: "http://dav.test/NAS")!, username: "me", password: "no") }
        // A web server that doesn't speak WebDAV isn't a share.
        #expect(try await client.probe(URL(string: "http://dav.test/site")!) == nil)
        // Nor is an address nothing answers at; but a certificate the device doesn't trust says so (#864).
        #expect(try await client.probe(URL(string: "http://dav.test/offline")!) == nil)
        do {
            _ = try await client.probe(URL(string: "https://dav.test/selfsigned/Movies%20Library")!, username: "me", password: "pw")
            Issue.record("an untrusted certificate went unreported")
        } catch { #expect(error.localizedDescription.contains("dav.test") && error.localizedDescription.contains("http://")) }
        // A share already saved (check/list) says the same, not a generic SSL error.
        for root in ["/selfsigned"] {
            do {
                _ = try await client.probe(URL(string: "https://dav.test" + root)!, username: "me", password: "pw")
                Issue.record("an untrusted certificate went unreported in probe")
            } catch { #expect(error.localizedDescription.contains("dav.test") && error.localizedDescription.contains("http://")) }
            let saved = AListServer(name: "NAS", address: "https://dav.test", root: root, username: "me", password: "pw", kind: .webdav)
            do {
                try await client.check(saved)
                Issue.record("an untrusted certificate went unreported for a saved share")
            } catch { #expect(error.localizedDescription.contains("dav.test") && error.localizedDescription.contains("http://")) }
            await #expect(throws: TVError.self) { try await client.list(saved, path: root) }
        }
    }

    /// #10083: a share adopted from another device by iCloud sync has its user name but no password, and was told the
    /// password was wrong. It asks to sign in; a password that is wrong still says so.
    @Test func aShareWithoutItsPasswordAsksToSignIn() async throws {
        let client = WebDAV(session: WebDAVStub.session)
        var server = AListServer(name: "NAS", address: "http://dav.test", root: "/NAS", username: "me", kind: .webdav)
        await #expect(throws: CloudFilesError.signInRequired("NAS")) { try await client.list(server, path: "/NAS") }
        server.password = "wrong"
        await #expect(throws: TVError.self) { try await client.list(server, path: "/NAS") }
    }

    /// #3505: a share whose http:// address redirects to https:// (as some hosted ones do) turned the right account
    /// away, because URLSession drops `Authorization` on a redirect. It keeps it within the host now, and the share is
    /// saved at the address it moved to.
    @Test func aShareThatRedirectsKeepsItsAccount() async throws {
        WebDAVStub.reset()
        let client = WebDAV(session: WebDAVStub.session)
        let server = try #require(try await client.probe(URL(string: "http://tls.test/NAS/")!, username: "me", password: "pw"))
        #expect(server.address == "https://tls.test" && server.root == "/NAS")
        #expect(WebDAVStub.calls == ["PROPFIND /NAS/ 0 Basic bWU6cHc=", "PROPFIND /NAS/ 0 Basic bWU6cHc="])
        #expect(try await client.list(server, path: server.root).count == 2)
        #expect(WebDAVStub.calls.count == 3)
        // Another host isn't given the account.
        WebDAVStub.reset()
        await #expect(throws: TVError.self) { try await client.probe(URL(string: "http://away.test/NAS/")!, username: "me", password: "pw") }
        #expect(WebDAVStub.calls.last == "PROPFIND /NAS/ 0 -")
    }

    @Test func aWebDAVFilePlaysByRangedReadsWithTheAccount() async throws {
        WebDAVStub.reset()
        let server = AListServer(name: "NAS", address: "http://dav.test", root: "/NAS", username: "me", password: "pw", kind: .webdav)
        let source = try await WebDAV(session: WebDAVStub.session).source(server, path: "/NAS/S01E01 #1.mp4", name: "S01E01 #1.mp4")
        #expect(source.url.absoluteString == "http://dav.test/NAS/S01E01%20%231.mp4" && source.length == 1_048_576)
        #expect(source.headers == ["Authorization": "Basic bWU6cHc="])
        #expect(WebDAVStub.calls == ["PROPFIND /NAS/S01E01%20%231.mp4 0 Basic bWU6cHc="])
        // Its history entry goes back to the share.
        let channel = CloudFiles.channel(CloudFile(id: "/NAS/S01E01 #1.mp4", name: "S01E01 #1.mp4", isFolder: false), in: .alist(server), folder: "/NAS", folderName: "NAS")
        #expect(channel.historyContext?.episodeFlag == "alist." + server.id)
    }

    /// A drive opened as a source (Watch Now) names only its page's folder: the subtitles beside the file, and in its
    /// Subs folder, were never looked for (#10164).
    @Test func aDriveSourceFindsTheSubtitlesBesideItsFile() async throws {
        let tree: [String: [CloudFile]] = [
            "show": [CloudFile(id: "s1", name: "Season #1", isFolder: true), CloudFile(id: "zm", name: "字幕", isFolder: true), CloudFile(id: "e0", name: "E00.mkv", isFolder: false)],
            "zm": [CloudFile(id: "a", name: "E00.srt", isFolder: false)],
            "s1": [CloudFile(id: "e1", name: "E01.mkv", isFolder: false), CloudFile(id: "b", name: "E01.ass", isFolder: false), CloudFile(id: "subs", name: "Subs", isFolder: true)],
            "subs": [CloudFile(id: "c", name: "E01.en.srt", isFolder: false)],
            "/films": [CloudFile(id: "/films/A.srt", name: "A.srt", isFolder: false)],
        ]
        func names(_ video: CloudFile, line: String, in drive: CloudFilesDrive) async -> [String] {
            let context = PlaybackHistoryContext(origin: URL(string: "https://a.example")!, sourceKey: CloudFilesSource.site(drive).key, sourceName: "",
                                                 videoID: CloudFilesSource.Entry(video).token, videoName: "", poster: nil, episodeID: "0-0", episodeName: "", episodeFlag: line)
            return await CloudFiles.subtitles(besideSource: context, in: drive) { folder in try #require(tree[folder]) }.map(\.name)
        }
        let show = CloudFile(id: "show", name: "Show", isFolder: true)
        #expect(await names(show, line: "Show", in: .pan115) == ["E00.srt"])
        #expect(await names(show, line: CloudFilesSource.lineName("Season #1"), in: .pan115) == ["E01.ass", "E01.en.srt"])
        // A file by itself: a server's path says where it is, a drive's id doesn't.
        let film = CloudFile(id: "/films/A.mkv", name: "A.mkv", isFolder: false)
        #expect(await names(film, line: "NAS", in: .alist(AListServer(name: "NAS", address: "http://dav.test", kind: .webdav))) == ["A.srt"])
        #expect(await names(film, line: "115", in: .pan115).isEmpty)
        #expect(await names(show, line: "Show", in: .alist(AListServer(name: "Emby", address: "http://emby.test", kind: .emby))).isEmpty)
    }

    /// #10690: a `.strm` on a WebDAV share was "other", so it neither scraped as a title nor
    /// played. It is a video now, playable only where its contents are read back, and the address
    /// it names keeps the share's account only on the share's own host.
    @Test func aStrmOnAWebDAVShareIsAVideoThatPlaysItsAddress() throws {
        let share = AListServer(name: "NAS", address: "https://dav.test", root: "/NAS", username: "me", password: "pw", kind: .webdav)
        let file = CloudFile(id: "/NAS/Film.strm", name: "Film.strm", isFolder: false)
        #expect(file.kind == .video && file.isPlayable)
        #expect(CloudFilesDrive.alist(share).plays(file))
        #expect(!CloudFilesDrive.pan115.plays(file))
        #expect(!CloudFilesDrive.alist(AListServer(name: "A", address: "http://nas:5244")).plays(file))
        let base = URL(string: "https://dav.test/NAS/Film.strm")!
        // Comments and blank lines first, as generators write them; another host gets no account.
        let away = WebDAV.strmAddress(in: Data("#EXTM3U\n\nhttps://cdn.test/film.m3u8?token=1\n".utf8), base: base, server: share)
        #expect(away?.absoluteString == "https://cdn.test/film.m3u8?token=1")
        // A path on the share itself plays with the share's account, as a playlist there does.
        let home = WebDAV.strmAddress(in: Data("/NAS/Film.mp4\n".utf8), base: base, server: share)
        #expect(home?.absoluteString == "https://me:pw@dav.test/NAS/Film.mp4")
        // Not an address a player opens, and nothing named at all.
        #expect(WebDAV.strmAddress(in: Data("file:///NAS/Film.mp4".utf8), base: base, server: share) == nil)
        #expect(WebDAV.strmAddress(in: Data("# only a comment\n".utf8), base: base, server: share) == nil)
    }

    @Test func serversSavedBeforeWebDAVAreAList() throws {
        let saved = Data(#"[{"id":"a","name":"NAS","address":"http://nas:5244","root":"/","username":"","password":"","folderPassword":""}]"#.utf8)
        #expect(try JSONDecoder().decode([AListServer].self, from: saved).first?.isWebDAV == false)
        let share = AListServer(name: "NAS", address: "http://nas:5005", kind: .webdav)
        #expect(try JSONDecoder().decode(AListServer.self, from: JSONEncoder().encode(share)).isWebDAV)
    }

    /// A real WebDAV share: TVBOX_WEBDAV_URL (with the folder to start in) holding an MP4, and
    /// TVBOX_WEBDAV_USER/PASSWORD when it wants an account.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TVBOX_WEBDAV_URL"] != nil))
    func aRealWebDAVShareListsAndPlays() async throws {
        let environment = ProcessInfo.processInfo.environment
        let server = try #require(try await WebDAV.shared.probe(URL(string: environment["TVBOX_WEBDAV_URL"]!)!,
                                                                 username: environment["TVBOX_WEBDAV_USER"] ?? "", password: environment["TVBOX_WEBDAV_PASSWORD"] ?? ""))
        try await WebDAV.shared.check(server)
        let files = CloudFile.arranged(try await WebDAV.shared.list(server, path: server.root))
        let video = try #require(files.first { $0.name.hasSuffix(".mp4") })
        try await plays(WebDAV.shared.stream(server, path: video.id, name: video.name))
    }

    @Test func smbAddressesNameTheServerAndTheFolderToStartIn() throws {
        // Typed as Windows shows it, or as Finder's Connect to Server takes it.
        #expect(SMB.address(#"\\nas\video\Films"#)?.absoluteString == "smb://nas/video/Films")
        #expect(SMB.address("http://nas:5005/video") == nil)
        let typed = try #require(SMB.address("smb://192.168.1.10:4445/影视/Season 1"))
        let split = try #require(SMB.split(typed))
        #expect(split.address == "smb://192.168.1.10:4445" && split.root == "/影视/Season 1")
        #expect(SMB.split(try #require(SMB.address("smb://nas")))?.root == "/")
        // The first folder is the share; the top lists the shares.
        #expect(SMB.share(of: "/") == nil)
        #expect(SMB.share(of: "/video").map { [$0.share, $0.inside] } == ["video", ""])
        #expect(SMB.share(of: "/video/Films/clip.mkv").map { [$0.share, $0.inside] } == ["video", "Films/clip.mkv"])
        // Saved and loaded again it is still a share, whose search walks its folders (#9124).
        let server = AListServer(name: "nas", address: "smb://nas", root: "/video", kind: .smb)
        #expect(try JSONDecoder().decode(AListServer.self, from: JSONEncoder().encode(server)).isSMB)
        #expect(CloudFilesDrive.alist(server).searches)
    }

    @Test func smb1SignsInWithNTLMHashesAndReadsTheServersListings() throws {
        func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
        // RFC 1320 and [MS-NLMP] 4.2.4.1.1.
        #expect(hex(NTLMCrypto.md4(Data("abc".utf8))) == "a448017aaf21d8525fc10ae87aa6729d")
        #expect(hex(NTLMCrypto.md4(Data())) == "31d6cfe0d16ae931b73c59d7e0c089c0")
        #expect(hex(SMB1Client.ntowfv2(user: "User", password: "Password", domain: "Domain")) == "0c868a403bfd7a93a3001ef22ef02e3f")
        #expect(hex(NTLMCrypto.rc4(key: Data("Key".utf8), data: Data("Plaintext".utf8))) == "bbf316e8d940af0ad3")

        // Two SMB_FIND_FILE_BOTH_DIRECTORY_INFO entries: a hidden folder, then a 5 GB file.
        func entry(_ name: String, attributes: UInt32, size: UInt64, last: Bool) -> Data {
            let utf16 = Data(name.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
            var entry = SMB1Writer()
            entry.u32(last ? 0 : UInt32(94 + utf16.count)); entry.u32(0); entry.u64(0); entry.u64(0)
            entry.u64(133_000_000_000_000_000); entry.u64(0); entry.u64(size); entry.u64(size); entry.u32(attributes)
            entry.u32(UInt32(utf16.count)); entry.u32(0); entry.u8(0); entry.u8(0); entry.append(Data(count: 24)); entry.append(utf16)
            return entry.data
        }
        let entries = SMB1Client.entries(entry("$RECYCLE.BIN", attributes: 0x16, size: 0, last: false) + entry("第1集.mkv", attributes: 0x20, size: 5 << 30, last: true), count: 2)
        #expect(entries.map(\.name) == ["$RECYCLE.BIN", "第1集.mkv"])
        #expect(entries[0].isFolder && entries[0].isHidden && entries[0].isSystem && !entries[1].isFolder && entries[1].size == 5 << 30)
        #expect(entries[1].modified.map { abs($0.timeIntervalSince1970 - 1_655_526_400) < 1 } == true)
        // A short answer gives what it holds.
        #expect(SMB1Client.entries(entry("a", attributes: 0, size: 0, last: false).dropLast(), count: 3).isEmpty)

        // NetrShareEnum's answer at level 1: "影视" (disk) and "IPC$" (special IPC), with remarks.
        var stub = SMB1Writer()
        stub.u32(1); stub.u32(1); stub.u32(0x2_0000); stub.u32(2); stub.u32(0x2_0004); stub.u32(2)
        stub.u32(0x2_0008); stub.u32(0); stub.u32(0x2_000C); stub.u32(0x2_0010); stub.u32(0x8000_0003); stub.u32(0x2_0014)
        for text in ["影视", "", "IPC$", "IPC Service"] {
            let units = Array(text.utf16) + [0]
            stub.align(4); stub.u32(UInt32(units.count)); stub.u32(0); stub.u32(UInt32(units.count))
            units.forEach { stub.u16($0) }
        }
        stub.align(4); stub.u32(2); stub.u32(0); stub.u32(0)
        let shares = try SMB1Client.shareList(stub.data)
        #expect(shares.map(\.name) == ["影视", "IPC$"] && shares.map(\.type) == [0, 0x8000_0003])
        // The request names the server.
        #expect(SMB1Client.shareEnumStub(host: "nas").count == 4 + 12 + 12 + 20 + 4 + 8)
    }

    /// A real SMB share: TVBOX_SMB_URL (smb://host[:port]/share) holding Films/clip.mp4, Films/clip.mkv and
    /// "Films/Season 1/第1集 random.bin", whose copy is at TVBOX_SMB_RANDOM; TVBOX_SMB_USER/PASSWORD for its account.
    /// impacket's smbserver.py makes one: `smbserver.py -smb2support -port 4445 -username u -password p video <folder>`;
    /// without -smb2support it speaks only SMB 1, and TVBOX_SMB_DIALECT=1 checks that SMB 1 was used. TVBOX_SMB_MANY is
    /// how many files the share's Many folder holds, more than one answer lists.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TVBOX_SMB_URL"] != nil))
    func aRealSMBShareListsReadsAndPlays() async throws {
        let environment = ProcessInfo.processInfo.environment
        let address = try #require(SMB.address(environment["TVBOX_SMB_URL"]!))
        let user = environment["TVBOX_SMB_USER"] ?? "", password = environment["TVBOX_SMB_PASSWORD"] ?? ""
        let server = try #require(try await SMB.shared.probe(address, username: user, password: password))
        #expect(server.isSMB && server.root.split(separator: "/").count == 1)
        let share = String(server.root.dropFirst())
        #expect(try await SMB.shared.speaksSMB1(server, share: share) == (environment["TVBOX_SMB_DIALECT"] == "1"))
        // Without a share in the address, browsing starts at the server's shares.
        let shares = try await SMB.shared.list(AListServer(name: "nas", address: server.address, username: user, password: password, kind: .smb), path: "/")
        // Share names don't mind case (impacket lists them in capitals).
        #expect(shares.contains { ("/" + $0.name).lowercased() == server.root.lowercased() && $0.isFolder } && !shares.contains { $0.name.hasSuffix("$") })
        let top = CloudFile.arranged(try await SMB.shared.list(server, path: server.root))
        // Hidden files stay out of sight.
        #expect(top.contains { $0.name == "Films" && $0.isFolder } && !top.contains { $0.name.hasPrefix(".") })
        // The server closed the idle session: the next call opens a new one instead of failing.
        await SMB.shared.dropConnections()
        let films = try await SMB.shared.list(server, path: server.root + "/Films")
        #expect(Set(films.map(\.name)).isSuperset(of: ["clip.mp4", "clip.mkv", "Season 1"]))
        let random = try #require(try await SMB.shared.list(server, path: server.root + "/Films/Season 1").first)
        #expect(random.name == "第1集 random.bin" && random.size == 7_340_033)
        if let many = environment["TVBOX_SMB_MANY"].flatMap(Int.init) {
            let files = try await SMB.shared.list(server, path: server.root + "/Many")
            #expect(files.count == many && Set(files.map(\.name)).count == many)
        }

        // Ranges read through the loopback address are the file's bytes, across reads and at the end.
        let source = try await SMB.shared.source(server, path: random.id, name: random.name)
        #expect(source.length == 7_340_033)
        if let copy = environment["TVBOX_SMB_RANDOM"].flatMap({ FileManager.default.contents(atPath: $0) }) {
            for (from, to) in [(0, 99), (1_048_000, 3_200_000), (7_340_000, 7_340_032)] {
                var request = URLRequest(url: source.url)
                request.setValue("bytes=\(from)-\(to)", forHTTPHeaderField: "Range")
                let (data, response) = try await URLSession.shared.data(for: request)
                #expect((response as? HTTPURLResponse)?.statusCode == 206)
                #expect(data == copy[from...to], "bytes \(from)-\(to)")
            }
        }

        let mp4 = try #require(films.first { $0.name == "clip.mp4" })
        try await plays(SMB.shared.stream(server, path: mp4.id, name: mp4.name))
        // An MKV is read for Remux, like a drive's.
        let mkv = try #require(films.first { $0.name == "clip.mkv" })
        let stream = try await SMB.shared.stream(server, path: mkv.id, name: mkv.name)
        #expect(await CloudStreams.needsRemux(stream))
        CloudStreams.stop(stream)

        // A wrong password, and a share that isn't there, are told in words.
        if !user.isEmpty {
            await #expect(throws: TVError.self) {
                try await SMB.shared.check(AListServer(name: "nas", address: server.address, root: server.root, username: user, password: "wrong", kind: .smb))
            }
        }
        await #expect(throws: TVError.self) {
            try await SMB.shared.check(AListServer(name: "nas", address: server.address, root: "/nosuchshare", username: user, password: password, kind: .smb))
        }
        // Nothing listens there.
        await #expect(throws: TVError.self) {
            try await SMB.shared.check(AListServer(name: "nas", address: "smb://127.0.0.1:9", root: "/video", kind: .smb))
        }
    }

    @Test func anEmbyServerIsFoundByTheAddressItsWebAppOpensAt() async throws {
        EmbyStub.reset()
        let server = try #require(await Emby.probe(URL(string: "http://emby.test/emby/web/index.html#!/home")!, session: EmbyStub.session))
        #expect(server.isEmby && server.address == "http://emby.test/emby" && server.root == "/" && server.name == "Home")
        #expect(await Emby.probe(URL(string: "http://emby.test/site")!, session: EmbyStub.session) == nil)
        // Saved and loaded again, it is still a media server.
        #expect(try JSONDecoder().decode(AListServer.self, from: JSONEncoder().encode(server)).isEmby)
    }

    /// A server that refuses the anonymous probe (#10736) is found by one sign-in with the account the
    /// viewer filled in — one, however many address forms were tried, so a wrong password is not retried
    /// into a lockout. Without an account it stays unfound, as before.
    @Test func anEmbyServerRefusingTheAnonymousProbeIsFoundByOneSignIn() async throws {
        EmbyStub.reset()
        EmbyStub.refusesInfo = true
        defer { EmbyStub.refusesInfo = false }
        #expect(await Emby.probe(URL(string: "http://emby.test")!, session: EmbyStub.session) == nil)
        #expect(!EmbyStub.calls.contains { $0.contains("AuthenticateByName") })
        let server = try #require(await Emby.probe(URL(string: "http://emby.test")!, username: "me", password: "pw",
                                                   session: EmbyStub.session))
        #expect(server.isEmby && server.address == "http://emby.test")
        #expect(EmbyStub.calls.filter { $0.contains("AuthenticateByName") }.count == 1)
        EmbyStub.reset()
        #expect(await Emby.probe(URL(string: "http://emby.test")!, username: "me", password: "no",
                                 session: EmbyStub.session) == nil)
        #expect(EmbyStub.calls.filter { $0.contains("AuthenticateByName") }.count == 1)
    }

    /// Emby lists an episode's other versions only when they are asked for by name (#9643): a season's page asks.
    @Test func aSeasonsPageAsksEmbyForEveryVersion() async throws {
        EmbyStub.reset()
        let server = AListServer(name: "Home", address: "http://emby.test/emby", username: "me", password: "pw", kind: .emby)
        let client = Emby(session: EmbyStub.session)
        _ = try? await client.list(server, id: "season")
        #expect(!EmbyStub.calls.contains { $0.contains("AlternateMediaSources") })
        _ = try? await client.folder(server, id: "season")
        #expect(EmbyStub.calls.contains { $0.contains("/Items?Fields=Path,Container,MediaSources,AlternateMediaSources&ParentId=season") })
    }

    @Test func aZSpaceNasAtPort8021UsesItsEmbyMediaServer() async throws {
        EmbyStub.reset()
        var server = try #require(await Emby.probe(URL(string: "http://emby.test:8021")!, session: EmbyStub.session))
        #expect(server.isEmby && server.address == "http://emby.test:8021" && server.name == "极影视")
        #expect(EmbyStub.requestedURLs.map(\.port) == [8021])

        server.username = "me"
        server.password = "pw"
        let client = Emby(session: EmbyStub.session)
        try await client.check(server)
        let films = try await client.list(server, id: "films")
        #expect(films.map(\.name) == ["Arrival (2016).mkv", "Heat (1995).mp4"])

        let url = try await client.stream(server, id: "e2", name: "Pilot.mp4")
        defer { CloudStreams.stop(url) }
        #expect(url.scheme == CloudStreams.scheme)
        let source = try #require(await CloudStreams.source(for: url))
        #expect(source.url.host() == "emby.test" && source.url.port == 8021)
        #expect(EmbyStub.calls.contains("POST /Users/AuthenticateByName -"))
        #expect(EmbyStub.calls.contains { $0.hasPrefix("GET /Users/u1/Views ") })
        #expect(EmbyStub.calls.contains { $0.hasPrefix("GET /Users/u1/Items/e2 ") })
        #expect(EmbyStub.requestedURLs.allSatisfy { $0.port == 8021 })
    }

    @Test func aZSpaceNasCanExposeItsEmbyInfoUnderTheEmbyPrefix() async throws {
        EmbyStub.reset()
        EmbyStub.infoPath = "/System/Info"
        defer { EmbyStub.infoPath = "/System/Info/Public" }
        var server = try #require(await Emby.probe(URL(string: "http://emby.test:8021")!, session: EmbyStub.session))
        #expect(server.isEmby && server.address == "http://emby.test:8021/emby" && server.name == "极影视")
        #expect(EmbyStub.requestedURLs.map { $0.path } == ["/System/Info/Public", "/System/Info", "/emby/System/Info/Public", "/emby/System/Info"])
        server.username = "me"; server.password = "pw"
        try await Emby(session: EmbyStub.session).check(server)
        #expect(EmbyStub.calls.contains("POST /emby/Users/AuthenticateByName -"))
    }

    @Test func embyLibrariesListAsFoldersAndEpisodesInOrder() async throws {
        EmbyStub.reset()
        let server = AListServer(id: "e", name: "Home", address: "http://emby.test/emby", username: "me", password: "pw", kind: .emby)
        let client = Emby(session: EmbyStub.session)
        let libraries = try await client.list(server, id: server.root)
        // Live TV isn't a folder of files.
        #expect(libraries.map(\.name) == ["Shows", "Films", "Home Videos"] && libraries[0].isFolder && libraries[0].id == "shows")
        // The artwork has no token in it (history and backups keep it): the poster loader sends the sign-in's as headers.
        #expect(libraries[0].artwork?.absoluteString == "http://emby.test/emby/Items/shows/Images/Primary?tag=t1&maxHeight=240")
        let episodes = CloudFile.arranged(try await client.list(server, id: "season"))
        #expect(episodes.map(\.name) == ["2. Pilot.mp4", "10. Finale.mkv", "Film (2024).mkv"])
        #expect(episodes.allSatisfy { CloudFilesDrive.alist(server).plays($0) })
        #expect(EmbyStub.calls == ["POST /emby/Users/AuthenticateByName -", "GET /emby/Users/u1/Views tok-1",
                                   "GET /emby/Users/u1/Items?Fields=Path,Container,MediaSources&ParentId=season&SortBy=SortName tok-1"])
        // The server restarted and forgot the token: sign in again, once.
        EmbyStub.forgetTokens()
        _ = try await client.list(server, id: server.root)
        #expect(EmbyStub.calls.suffix(3) == ["GET /emby/Users/u1/Views tok-1", "POST /emby/Users/AuthenticateByName -", "GET /emby/Users/u1/Views tok-2"])
        // Without an account, or with a wrong one, the viewer is told.
        await #expect(throws: CloudFilesError.signInRequired("Home")) {
            try await Emby(session: EmbyStub.session).check(AListServer(name: "Home", address: "http://emby.test/emby", kind: .emby))
        }
        await #expect(throws: TVError.self) {
            try await Emby(session: EmbyStub.session).check(AListServer(name: "Home", address: "http://emby.test/emby", username: "me", password: "no", kind: .emby))
        }
    }

    /// A film or series library lists every film or series in it, however its folders nest them, as the
    /// server's own apps do; other libraries list folder by folder (#1063).
    @Test func embyFilmAndSeriesLibrariesListAllTheirTitles() async throws {
        EmbyStub.reset()
        let server = AListServer(id: "e", name: "Home", address: "http://emby.test/emby", username: "me", password: "pw", kind: .emby)
        let client = Emby(session: EmbyStub.session)
        // Opened before the root (a page brought back), the libraries are looked up first, once.
        let films = CloudFile.arranged(try await client.list(server, id: "films"))
        #expect(films.map(\.name) == ["Arrival (2016).mkv", "Heat (1995).mp4"] && films[0].artwork != nil)
        let wide = "EnableImageTypes=Primary&Fields=Path,Container&ImageTypeLimit=1"
        #expect(EmbyStub.calls.suffix(2) == ["GET /emby/Users/u1/Views tok-1",
                                             "GET /emby/Users/u1/Items?\(wide)&IncludeItemTypes=Movie&ParentId=films&Recursive=true&SortBy=SortName tok-1"])
        _ = try await client.list(server, id: "shows")
        #expect(EmbyStub.calls.last == "GET /emby/Users/u1/Items?\(wide)&IncludeItemTypes=Series&ParentId=shows&Recursive=true&SortBy=SortName tok-1")
        // Home videos, and a series' seasons, keep their folders.
        _ = try await client.list(server, id: "home")
        #expect(EmbyStub.calls.last == "GET /emby/Users/u1/Items?Fields=Path,Container,MediaSources&ParentId=home&SortBy=SortName tok-1")
        _ = try await client.list(server, id: "crime")
        #expect(EmbyStub.calls.last == "GET /emby/Users/u1/Items?Fields=Path,Container,MediaSources&ParentId=crime&SortBy=SortName tok-1")
        #expect(EmbyStub.calls.filter { $0.contains("/Views") }.count == 1)
    }

    /// A film library's page as a source lists 50 titles at a time, so a large library opens without waiting
    /// on one answer for all of it (#1208); other folders list whole on their first page.
    @Test func embyLibrariesOpenAPageAtATime() async throws {
        EmbyStub.reset()
        let server = AListServer(id: "e", name: "Home", address: "http://emby.test/emby", username: "me", password: "pw", kind: .emby)
        let client = Emby(session: EmbyStub.session)
        let second = try await client.page(server, id: "films", page: 2, size: 50)
        #expect(second.pages == 3 && second.files.count == 2)
        let wide = "EnableImageTypes=Primary&Fields=Path,Container&ImageTypeLimit=1"
        #expect(EmbyStub.calls.last == "GET /emby/Users/u1/Items?\(wide)&IncludeItemTypes=Movie&Limit=50&ParentId=films&Recursive=true&SortBy=SortName&StartIndex=50 tok-1")
        let home = try await client.page(server, id: "home", page: 1, size: 50)
        #expect(home.pages == 1 && EmbyStub.calls.last == "GET /emby/Users/u1/Items?Fields=Path,Container,MediaSources&ParentId=home&SortBy=SortName tok-1")
        let after = try await client.page(server, id: "home", page: 2, size: 50)
        #expect(after.files.isEmpty && after.pages == 1)
        let roots = try await client.page(server, id: "/", page: 1, size: 50)
        #expect(roots.files.map(\.name) == ["Shows", "Films", "Home Videos"] && roots.pages == 1)
    }

    /// Requests made together sign in once; an account the server turned away isn't asked again for a while,
    /// unless the viewer tries it on the form, and every server sees the same device (#1253).
    @Test func embySignsInOnceAndDoesNotHammerARefusal() async throws {
        EmbyStub.reset()
        let server = AListServer(id: "e", name: "Home", address: "http://emby.test/emby", username: "me", password: "pw", kind: .emby)
        let client = Emby(session: EmbyStub.session)
        async let a = client.list(server, id: "season")
        async let b = client.list(server, id: "home")
        async let c = client.list(server, id: "/")
        _ = try await (a, b, c)
        #expect(EmbyStub.calls.filter { $0.hasPrefix("POST") }.count == 1)

        let wrong = AListServer(id: "w", name: "Home", address: "http://emby.test/emby", username: "me", password: "no", kind: .emby)
        for _ in 0..<5 { _ = try? await client.list(wrong, id: "/") }
        #expect(EmbyStub.calls.filter { $0.hasPrefix("POST") }.count == 2)
        // Trying it on the form asks the server again; a corrected password signs in at once.
        _ = try? await client.check(wrong)
        #expect(EmbyStub.calls.filter { $0.hasPrefix("POST") }.count == 3)
        var fixed = wrong; fixed.password = "pw"
        _ = try await client.list(fixed, id: "/")
        #expect(EmbyStub.calls.filter { $0.hasPrefix("POST") }.count == 4)

        let other = AListServer(id: "o", name: "Other", address: "http://emby.test/emby", kind: .emby)
        let device = { (server: AListServer) in Emby.headers(server, token: nil)["Authorization"]?.components(separatedBy: "DeviceId=").last?.prefix(45) }
        #expect(device(server) == device(other) && Emby.deviceID.hasPrefix("yingxia-") && Emby.deviceID != "yingxia-e")
    }

    @Test func anEmbyFilePlaysAsTheServerStoresIt() async throws {
        EmbyStub.reset()
        let server = AListServer(id: "e", name: "Home", address: "http://emby.test/emby", username: "me", password: "pw", kind: .emby)
        let source = try await Emby(session: EmbyStub.session).source(server, id: "e2", name: "2. Pilot.mp4")
        #expect(source.url.absoluteString == "http://emby.test/emby/Videos/e2/stream?static=true&MediaSourceId=ms2" && source.length == 1_048_576)
        #expect(source.headers["X-Emby-Token"] == "tok-1" && source.headers["Authorization"]?.contains(#"Token="tok-1""#) == true)
        // A subtitle kept beside it comes from the server's own address for it.
        let subtitle = try await Emby(session: EmbyStub.session).source(server, id: "e2#ms2#3", name: "subtitle.ass")
        #expect(subtitle.url.absoluteString == "http://emby.test/emby/Videos/e2/ms2/Subtitles/3/Stream.ass" && subtitle.headers["X-Emby-Token"] == "tok-2")
        // Its history entry goes back to the server.
        let channel = CloudFiles.channel(CloudFile(id: "e2", name: "2. Pilot.mp4", isFolder: false), in: .alist(server), folder: "season", folderName: "Season 1")
        #expect(channel.historyContext?.episodeFlag == "alist.e" && channel.historyContext?.videoID == "season")
        #expect(Emby.type(path: nil, container: "mov,mp4,m4a,3gp,3g2,mj2") == "mp4" && Emby.type(path: "/a/b.strm", container: "matroska,webm") == "mkv")
    }

    /// Episodes kept as .strm files, or whose files the server doesn't show this user, list and play (#764).
    @Test func embyVideosWithoutAFileExtensionStillPlay() async throws {
        EmbyStub.reset()
        let server = AListServer(id: "e", name: "Home", address: "http://emby.test/emby", username: "me", password: "pw", kind: .emby)
        let client = Emby(session: EmbyStub.session)
        let files = CloudFile.arranged(try await client.list(server, id: "remote"))
        #expect(files.map(\.name) == ["1. Remote.mp4", "2. Hidden.mkv", "3. Probed.mp4", "Booklet"])
        #expect(files.map { CloudFilesDrive.alist(server).plays($0) } == [true, true, true, false])
        // A .strm's media source has the .strm's own size; the server's stream of the address it names has the file's.
        let source = try await client.source(server, id: "e3", name: "1. Remote.mp4")
        #expect(source.url.absoluteString == "http://emby.test/emby/Videos/e3/stream?static=true&MediaSourceId=ms3" && source.length == 734_003_200)
        #expect(EmbyStub.calls.suffix(2) == ["GET /emby/Users/u1/Items/e3 tok-1", "GET /emby/Videos/e3/stream?static=true&MediaSourceId=ms3 tok-1"])
        // Found by a search, its type comes from the address, query and all, and the .strm's size isn't shown.
        let found = try #require(Emby.file(["Id": "e3", "Name": "Remote", "MediaType": "Video",
                                            "MediaSources": [["Protocol": "Http", "Size": 31, "Container": "strm", "Path": "http://nas:5244/d/Remote.mkv?sign=a.b"]]],
                                           server: server))
        #expect(found.name == "Remote.mkv" && found.size == 0)
        #expect(Emby.type(path: "/media/Show/S01E01.strm", container: "strm") == nil)
    }

    /// A real Emby or Jellyfin server: TVBOX_EMBY_URL and the account TVBOX_EMBY_USER/PASSWORD.
    /// Plays the first video of each kind of file it finds in the libraries, or for one the player
    /// repackages, reads its first bytes.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TVBOX_EMBY_URL"] != nil))
    func aRealEmbyServerListsAndPlays() async throws {
        let environment = ProcessInfo.processInfo.environment
        var server = try #require(await Emby.probe(URL(string: environment["TVBOX_EMBY_URL"]!)!))
        server.username = environment["TVBOX_EMBY_USER"] ?? ""; server.password = environment["TVBOX_EMBY_PASSWORD"] ?? ""
        try await Emby.shared.check(server)
        var folders = [server.root], videos: [String: CloudFile] = [:]
        while let folder = folders.first, folders.count < 50 {
            folders.removeFirst()
            for file in try await Emby.shared.list(server, id: folder) {
                if file.isFolder { folders.append(file.id) }
                else if file.kind == .video { videos[(file.name as NSString).pathExtension.lowercased()] = videos[(file.name as NSString).pathExtension.lowercased()] ?? file }
            }
        }
        #expect(!videos.isEmpty)
        for video in videos.values {
            let url = try await Emby.shared.stream(server, id: video.id, name: video.name)
            // An MKV or AVI is the player's to repackage; its first bytes say it reads as one.
            if CloudFile.playsNatively(video.name) { try await plays(url) } else { #expect(await CloudStreams.needsRemux(url)); CloudStreams.stop(url) }
        }
    }

    /// A real Quark account: TVBOX_QUARK_ACCOUNTS names a copy of the app's accounts.json. Plays the
    /// first MP4 in TVBOX_QUARK_FOLDER (the root by default) as it is, then as Quark's transcoded copy.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TVBOX_QUARK_ACCOUNTS"] != nil))
    func aRealQuarkDriveListsAndPlays() async throws {
        let environment = ProcessInfo.processInfo.environment
        let accounts = try JSONDecoder().decode(CloudDriveAccounts.self, from: Data(contentsOf: URL(fileURLWithPath: environment["TVBOX_QUARK_ACCOUNTS"]!)))
        let drive = QuarkFiles(.quark, account: { accounts.quarkCookie })
        let files = try await drive.list(environment["TVBOX_QUARK_FOLDER"] ?? "0")
        // Its search finds a file by a word of its name.
        let named = try #require(files.first { !$0.isFolder })
        let found = try await drive.search(String(named.name.prefix(2)), page: 1, size: 50)
        #expect(found.files.contains { $0.id == named.id } && found.total >= found.files.count)
        let video = try #require(files.first { !$0.isFolder && $0.name.lowercased().hasSuffix(".mp4") })
        try await plays(drive.stream(video.id, name: video.name))
        // Named as a container `Remux` repackages, the original plays through it.
        try await plays(drive.stream(video.id, name: (video.name as NSString).deletingPathExtension + ".mkv"))
        // Named as one neither opens, it plays Quark's transcoded copy, usually HLS.
        try await plays(drive.stream(video.id, name: (video.name as NSString).deletingPathExtension + ".3gp"))
    }

    private func plays(_ url: URL) async throws {
        let asset = try #require(CloudStreams.asset(for: url))
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.play()
        var waited = 0
        while player.currentTime().seconds < 3, item.status != .failed, waited < 300 { try await Task.sleep(for: .milliseconds(100)); waited += 1 }
        #expect(item.status != .failed, "\(String(describing: item.error))")
        #expect(player.currentTime().seconds >= 3, "stuck at \(player.currentTime().seconds)")
        #expect(item.presentationSize.width > 0)
        player.pause()
        CloudStreams.stop(url)
    }
}

/// A Quark drive whose account may not download its files as they are, only play the transcoded copy.
final class QuarkStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var log: [String] = []
    static var calls: [String] { lock.withLock { log } }
    /// The size of the same-named copy already in the drive's top folder (the share's E2.mkv is 200 bytes).
    nonisolated(unsafe) static var rootCopySize = 999
    /// Season 2 holds 1001 videos, past the old 20-page share listing.
    nonisolated(unsafe) static var largeSeason = false
    static func reset() { lock.withLock { log = [] }; rootCopySize = 999; largeSeason = false }
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [QuarkStub.self]
        return URLSession(configuration: configuration)
    }()
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "drive-pc.quark.cn" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let client else { return }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        var entry = url.path
        if url.path == "/1/clouddrive/share/sharepage/detail" { entry += " " + (value("pdir_fid") ?? "-") }
        if url.path == "/1/clouddrive/share/sharepage/save" { entry += " " + ((Self.body(request)["fid_list"] as? [String])?.joined() ?? "-") }
        if url.path.contains("/share/"), request.value(forHTTPHeaderField: "Cookie") == nil { entry += " anonymous" }
        Self.lock.withLock { Self.log.append(entry) }
        let answer: [String: Any]
        switch url.path {
        case "/1/clouddrive/share/sharepage/token":
            answer = ["status": 200, "code": 0, "data": ["stoken": "st/a+b="]]
        case "/1/clouddrive/share/sharepage/detail" where value("stoken") == "st/a+b=" && value("pdir_fid") == "0":
            answer = ["status": 200, "code": 0, "metadata": ["_total": 2], "data": ["list": [
                ["fid": "s2", "file_name": "Season 2", "dir": true], ["fid": "s1", "file_name": "Season 1", "dir": true]]]]
        case "/1/clouddrive/share/sharepage/detail" where value("stoken") == "st/a+b=" && value("pdir_fid") == "s1":
            answer = ["status": 200, "code": 0, "metadata": ["_total": 4], "data": ["list": [
                ["fid": "v10", "file_name": "E10.mkv", "dir": false, "share_fid_token": "t10"],
                ["fid": "v2", "file_name": "E2.mkv", "dir": false, "size": 200, "obj_category": "video", "share_fid_token": "t2"],
                ["fid": "srt", "file_name": "E2.srt", "dir": false, "share_fid_token": "ts"],
                ["fid": "v1", "file_name": "E1.mkv", "dir": false, "share_fid_token": "t1"]]]]
        case "/1/clouddrive/file/sort" where value("pdir_fid") == "big":
            let page = Int(value("_page") ?? "1") ?? 1
            let first = (page - 1) * 100 + 1
            let last = min(page * 100, 5001)
            let rows: [[String: Any]] = first <= last ? (first...last).map {
                ["fid": "f\($0)", "file_name": "F\($0).mkv", "dir": false, "size": 1]
            } : []
            answer = ["status": 200, "code": 0, "metadata": ["_total": 5001], "data": ["list": rows]]
        case "/1/clouddrive/share/sharepage/detail" where value("stoken") == "st/a+b=" && value("pdir_fid") == "s2":
            if Self.largeSeason {
                let page = Int(value("_page") ?? "1") ?? 1
                let first = (page - 1) * 50 + 1
                let last = min(page * 50, 1001)
                let rows: [[String: Any]] = first <= last ? (first...last).map {
                    ["fid": "w\($0)", "file_name": "S2E\($0).mkv", "dir": false, "share_fid_token": "tw\($0)"]
                } : []
                answer = ["status": 200, "code": 0, "metadata": ["_total": 1001], "data": ["list": rows]]
            } else {
                answer = ["status": 200, "code": 0, "metadata": ["_total": 2], "data": ["list": [
                    ["fid": "w2", "file_name": "S2E2.mkv", "dir": false, "share_fid_token": "tw2"],
                    ["fid": "w1", "file_name": "S2E1.mkv", "dir": false, "share_fid_token": "tw1"]]]]
            }
        case "/1/clouddrive/file/sort":
            // A same-named file already sits in the top folder; only a size match makes it this share's copy.
            answer = ["status": 200, "code": 0, "metadata": ["_total": 1], "data": ["list": [
                ["fid": "old-e2", "file_name": "E2.mkv", "dir": false, "size": Self.rootCopySize]]]]
        case "/1/clouddrive/share/sharepage/save" where Self.body(request)["fid_token_list"] as? [String] == ["t2"]:
            answer = ["status": 200, "code": 0, "data": ["task_id": "task-1"]]
        case "/1/clouddrive/task" where value("task_id") == "task-1":
            answer = value("retry_index") == "0" ? ["status": 200, "code": 0, "data": ["status": 0]]
                : ["status": 200, "code": 0, "data": ["status": 2, "save_as": ["save_as_top_fids": ["mine-v2"]]]]
        case "/1/clouddrive/file/download":
            answer = ["status": 400, "code": 23018, "message": "download file size limit[0f72b19798924b5191194e364cf4265e]"]
        case "/1/clouddrive/file/search":
            answer = ["status": 200, "code": 0, "metadata": ["_total": 120], "data": ["list": [
                ["fid": "d1", "file_name": "庆余年", "dir": true],
                ["fid": "f1", "file_name": "庆余年 第1集.mp4", "dir": false, "size": 1000],
                ["fid": "f2", "file_name": "庆余年 海报.pdf", "dir": false, "size": 10],
            ]]]
        case "/1/clouddrive/file/v2/play" where Self.body(request)["fid"] as? String == "hls":
            answer = ["status": 200, "code": 0, "data": ["video_list": [
                ["resolution": "high", "accessable": false, "supports_format": "p_qv"],
                ["resolution": "low", "accessable": true, "supports_format": "p_qv", "video_info": [
                    "url": "https://video-play.quark.test/sz3/media.m3u8?auth_key=1", "size": 5308125, "format": "m3u8",
                    "file_format": "m3u8", "duration": 95, "width": 480, "height": 270]],
            ]]]
        case "/1/clouddrive/file/v2/play":
            answer = ["status": 200, "code": 0, "data": ["video_list": [
                ["resolution": "super", "accessable": false],
                ["resolution": "normal", "accessable": true, "video_info": ["url": "https://video-play.quark.test/a.mp4", "size": 1000]],
            ]]]
        default:
            answer = ["status": 404, "code": 404, "message": "not found"]
        }
        client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: answer))
        client.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    /// A POST's JSON body, which URLSession hands a protocol as a stream.
    private static func body(_ request: URLRequest) -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; data.append(buffer, count: count) }
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}

/// An AList server that wants a sign-in from guests and protects /Private with "1234".
final class AListStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var log: [String] = []
    static var calls: [String] { lock.withLock { log } }
    static func reset() { lock.withLock { log = [] } }
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AListStub.self]
        return URLSession(configuration: configuration)
    }()
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "alist.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let client else { return }
        let token = request.value(forHTTPHeaderField: "Authorization")
        Self.lock.withLock { Self.log.append("\(url.path) \(token ?? "-")") }
        var body: [String: Any] = [:]
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; data.append(buffer, count: count) }
            body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        }
        let answer: [String: Any]
        switch url.path {
        case "/api/auth/login":
            answer = body["password"] as? String == "pw" ? ["code": 200, "data": ["token": "token-1"]] : ["code": 400, "message": "password is incorrect"]
        case "/api/fs/search" where body["keywords"] as? String == "nothing":
            answer = ["code": 500, "message": "search not available"]
        case "/api/fs/search":
            answer = ["code": 200, "data": ["total": 2, "content": [["parent": "/Local/剧集/", "name": "第一季", "is_dir": true, "size": 0],
                                                                   ["parent": "/", "name": "a.mp4", "is_dir": false, "size": 10]]]]
        case "/api/fs/list" where token == nil:
            answer = ["code": 401, "message": "Guest user is disabled, login please"]
        case "/api/fs/list" where (body["path"] as? String ?? "").hasPrefix("/Private") && body["password"] as? String != "1234":
            answer = ["code": 403, "message": "password is incorrect or you have no permission"]
        case "/api/fs/list":
            answer = ["code": 200, "data": ["content": [["name": "a.mp4", "size": 10, "is_dir": false, "modified": "2026-10-22T03:57:19.905+08:00"],
                                                    ["name": "Movies", "size": 0, "is_dir": true, "modified": "2026-10-22T03:57:19+08:00"]]]]
        default:
            answer = ["code": 404, "message": "not found"]
        }
        client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: answer))
        client.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// A NAS's WebDAV share at dav.test: /NAS wants the account me/pw, and /site is a web page that isn't WebDAV.
final class WebDAVStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var log: [String] = []
    static var calls: [String] { lock.withLock { log } }
    static func reset() { lock.withLock { log = [] } }
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebDAVStub.self]
        return URLSession(configuration: configuration)
    }()
    override class func canInit(with request: URLRequest) -> Bool { ["dav.test", "tls.test", "away.test"].contains(request.url?.host() ?? "") }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let client else { return }
        let path = url.path(percentEncoded: true), account = request.value(forHTTPHeaderField: "Authorization")
        let depth = request.value(forHTTPHeaderField: "Depth") ?? "-"
        Self.lock.withLock { Self.log.append("\(request.httpMethod ?? "-") \(path) \(depth) \(account ?? "-")") }
        // tls.test answers http:// with a 308 to https:// (away.test to another host), as URLSession follows it: the
        // method, body and Depth stay, the account goes.
        if url.scheme == "http", let host = url.host(), host != "dav.test" {
            let target = URL(string: (host == "tls.test" ? "https://tls.test" : "https://dav.test") + path)!
            var next = request
            next.url = target
            next.setValue(nil, forHTTPHeaderField: "Authorization")
            let moved = HTTPURLResponse(url: url, statusCode: 308, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
            client.urlProtocol(self, wasRedirectedTo: next, redirectResponse: moved)
            return
        }
        let folder = #"<D:response><D:href>/NAS/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype><D:getlastmodified>Fri, 30 Oct 2026 07:40:00 GMT</D:getlastmodified></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"#
        let file = #"<D:response><D:href>http://dav.test/NAS/S01E01%20%231.mp4</D:href><D:propstat><D:prop><D:resourcetype/><D:getcontentlength>1048576</D:getcontentlength><D:getlastmodified>Fri, 30 Oct 2026 07:40:00 GMT</D:getlastmodified></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat><D:propstat><D:prop><D:quota/></D:prop><D:status>HTTP/1.1 404 Not Found</D:status></D:propstat></D:response>"#
        let subfolder = #"<D:response><D:href>/NAS/%E5%89%A7%E9%9B%86/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"#
        if path.hasPrefix("/selfsigned") { client.urlProtocol(self, didFailWithError: URLError(.serverCertificateUntrusted)); return }
        if path.hasPrefix("/offline") { client.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)); return }
        let status: Int, responses: [String]
        if path.hasPrefix("/site") { (status, responses) = (405, []) }
        else if account != "Basic bWU6cHc=" { (status, responses) = (401, []) }
        else if path == "/NAS/" { (status, responses) = (207, depth == "0" ? [folder] : [folder, subfolder, file]) }
        else if path == "/NAS/S01E01%20%231.mp4" { (status, responses) = (207, [file]) }
        else { (status, responses) = (404, []) }
        let body = status == 207 ? #"<?xml version="1.0" encoding="utf-8"?><D:multistatus xmlns:D="DAV:">"# + responses.joined() + "</D:multistatus>" : ""
        client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/xml"])!, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: Data(body.utf8))
        client.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// An Emby server at emby.test/emby with the account me/pw. Each sign-in hands out a new token,
/// and only tokens since the last `forgetTokens()` are taken.
final class EmbyStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var log: [String] = []
    nonisolated(unsafe) private static var requests: [URL] = []
    nonisolated(unsafe) static var infoPath = "/System/Info/Public"
    /// The server refuses the anonymous probe outright, as in #10736.
    nonisolated(unsafe) static var refusesInfo = false
    nonisolated(unsafe) private static var issued = 0, valid = 0
    static var calls: [String] { lock.withLock { log } }
    static var requestedURLs: [URL] { lock.withLock { requests } }
    static func reset() { lock.withLock { log = []; requests = []; issued = 0; valid = 0 } }
    static func forgetTokens() { lock.withLock { valid = issued } }
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [EmbyStub.self]
        return URLSession(configuration: configuration)
    }()
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "emby.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let client else { return }
        let path = url.path.hasPrefix("/emby/") ? String(url.path.dropFirst("/emby".count)) : url.path
        let target = url.path + (url.query.map { "?" + $0 } ?? ""), token = request.value(forHTTPHeaderField: "X-Emby-Token")
        var body: [String: Any] = [:]
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; data.append(buffer, count: count) }
            body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        }
        // A .strm's stream: the file it names, by ranges.
        if path.hasPrefix("/Videos/") && path.hasSuffix("/stream") {
            Self.lock.withLock {
                Self.log.append("\(request.httpMethod ?? "-") \(target) \(token ?? "-")")
                Self.requests.append(url)
            }
            let ranged = request.value(forHTTPHeaderField: "Range") == "bytes=0-0"
            let length = path.contains("/e3/") ? 734_003_200 : 1_048_576
            client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: ranged ? 206 : 200, httpVersion: "HTTP/1.1",
                                                                  headerFields: ranged ? ["Content-Range": "bytes 0-0/\(length)"] : [:])!,
                               cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: Data([0x1A]))
            client.urlProtocolDidFinishLoading(self)
            return
        }
        let (status, answer): (Int, Any) = Self.lock.withLock {
            Self.log.append("\(request.httpMethod ?? "-") \(target) \(token ?? "-")")
            Self.requests.append(url)
            let signedIn = token.flatMap { Int($0.dropFirst(4)) }.map { $0 > Self.valid && $0 <= Self.issued } ?? false
            if Self.refusesInfo, path.hasPrefix("/System/Info") { return (403, [:]) }
            if (url.port == 8021 && url.path == (Self.infoPath == "/System/Info" ? "/emby/System/Info" : "/System/Info/Public")) ||
                (url.port != 8021 && path == "/System/Info/Public") {
                let zspace = url.port == 8021
                return (200, ["Id": "abc", "Version": zspace ? "4.7.0.0" : "4.10.2.0", "ServerName": zspace ? "极影视" : "Home"])
            }
            switch path {
            case "/Users/AuthenticateByName":
                guard body["Username"] as? String == "me", body["Pw"] as? String == "pw" else { return (401, [:]) }
                Self.issued += 1
                return (200, ["AccessToken": "tok-\(Self.issued)", "User": ["Id": "u1"]])
            case _ where !signedIn: return (401, [:])
            case "/Users/u1/Views":
                return (200, ["Items": [["Id": "shows", "Name": "Shows", "IsFolder": true, "CollectionType": "tvshows", "ImageTags": ["Primary": "t1"]],
                                        ["Id": "tv", "Name": "Live TV", "IsFolder": true, "CollectionType": "livetv"],
                                        ["Id": "films", "Name": "Films", "IsFolder": true, "CollectionType": "movies"],
                                        ["Id": "home", "Name": "Home Videos", "IsFolder": true, "CollectionType": "homevideos"]]])
            case "/Users/u1/Items" where url.query?.contains("ParentId=films") == true:
                // Films in folders of their own (Crime/Heat/Heat.mp4): only a recursive listing reaches them.
                guard url.query?.contains("Recursive=true") == true else { return (200, ["Items": [["Id": "crime", "Name": "Crime", "Type": "Folder", "IsFolder": true]]]) }
                return (200, ["Items": [["Id": "m1", "Name": "Arrival", "Type": "Movie", "ProductionYear": 2016, "IsFolder": false, "Container": "mkv",
                                         "ImageTags": ["Primary": "p1"]],
                                        ["Id": "m2", "Name": "Heat", "Type": "Movie", "ProductionYear": 1995, "IsFolder": false, "Path": "/m/Crime/Heat/Heat.mp4"]],
                              "TotalRecordCount": url.query?.contains("Limit=") == true ? 120 : 2])
            case "/Users/u1/Items" where url.query?.contains("ParentId=remote") == true:
                return (200, ["Items": [["Id": "e3", "Name": "Remote", "Type": "Episode", "IndexNumber": 1, "IsFolder": false, "MediaType": "Video",
                                         "Path": "/media/Show/S01E01.strm"],
                                        ["Id": "e4", "Name": "Hidden", "Type": "Episode", "IndexNumber": 2, "IsFolder": false, "MediaType": "Video", "Container": "mkv"],
                                        ["Id": "e5", "Name": "Probed", "Type": "Episode", "IndexNumber": 3, "IsFolder": false, "MediaType": "Video",
                                         "Path": "/media/Show/S01E03.strm", "Container": "strm"],
                                        ["Id": "b", "Name": "Booklet", "Type": "Book", "IsFolder": false, "MediaType": "Book"]]])
            case "/Users/u1/Items/e3":
                return (200, ["Id": "e3", "MediaType": "Video", "MediaSources": [["Id": "ms3", "Size": 31, "Container": "strm", "Protocol": "Http",
                                                                                 "Path": "http://nas:5244/d/S01E01.mkv?sign=abc"]]])
            case "/Users/u1/Items":
                return (200, ["Items": [["Id": "e10", "Name": "Finale", "Type": "Episode", "IndexNumber": 10, "IsFolder": false, "Path": "/media/Show/S01E10.mkv"],
                                        ["Id": "e2", "Name": "Pilot", "Type": "Episode", "IndexNumber": 2, "IsFolder": false, "Container": "mov,mp4,m4a,3gp,3g2,mj2"],
                                        ["Id": "m", "Name": "Film", "Type": "Movie", "ProductionYear": 2024, "IsFolder": false, "Container": "mkv"]]])
            case "/Users/u1/Items/e2":
                return (200, ["Id": "e2", "MediaType": "Video", "MediaSources": [["Id": "ms2", "Size": 1_048_576, "Container": "mp4"]]])
            default: return (404, [:])
            }
        }
        client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: answer))
        client.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// The folders a walk listed, in the order it asked for them.
private actor Listings {
    private(set) var all: [String] = []
    func add(_ folder: String) { all.append(folder) }
}
