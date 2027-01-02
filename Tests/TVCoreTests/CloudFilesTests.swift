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

    @Test func foldersComeFirstAndEpisodesInNumberOrder() {
        let files = [CloudFile(id: "3", name: "第10集.mp4", isFolder: false), CloudFile(id: "1", name: "第2集.mp4", isFolder: false),
                     CloudFile(id: "9", name: "Specials", isFolder: true), CloudFile(id: "2", name: "第1集.mp4", isFolder: false)]
        #expect(CloudFile.arranged(files).map(\.name) == ["Specials", "第1集.mp4", "第2集.mp4", "第10集.mp4"])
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

    /// One drive folder past five thousand entries pages by its `_total`, not a fixed page count that
    /// silently dropped the rest.
    @Test func aQuarkFolderPagesPastFiveThousand() async throws {
        QuarkStub.reset()
        let drive = QuarkFiles(.quark, session: QuarkStub.session, account: { "__pus=abc" })
        let files = try await drive.list("big")
        #expect(files.count == 5001 && files.last?.name == "F5001.mkv")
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

    @Test func anEmbyServerIsFoundByTheAddressItsWebAppOpensAt() async throws {
        EmbyStub.reset()
        let server = try #require(await Emby.probe(URL(string: "http://emby.test/emby/web/index.html#!/home")!, session: EmbyStub.session))
        #expect(server.isEmby && server.address == "http://emby.test/emby" && server.root == "/" && server.name == "Home")
        #expect(await Emby.probe(URL(string: "http://emby.test/site")!, session: EmbyStub.session) == nil)
        // Saved and loaded again, it is still a media server.
        #expect(try JSONDecoder().decode(AListServer.self, from: JSONEncoder().encode(server)).isEmby)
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
                                   "GET /emby/Users/u1/Items?Fields=Path,Container,MediaSources&Limit=200&ParentId=season&SortBy=SortName&StartIndex=0 tok-1"])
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

    /// A server whose proxy won't relay a .strm: the app opens the address it names itself, without the account's token (#11070).
    @Test func aRefusedStrmIsOpenedAtItsOwnAddressWithoutTheToken() async throws {
        EmbyStub.reset()
        let server = AListServer(id: "e", name: "Home", address: "http://emby.test/emby", username: "me", password: "pw", kind: .emby)
        let source = try await Emby(session: EmbyStub.session).source(server, id: "e6", name: "Film.mkv")
        #expect(source.url.absoluteString == "http://drive.test/redirect?pickcode=abc" && source.length == 1_048_576)
        #expect(source.headers.keys.sorted() == ["User-Agent"])
    }

    /// A season longer than one answer lists every episode: this server caps each answer
    /// at fifty however many are asked for, and the rest are asked for from where it
    /// stopped (#11856).
    @Test func anEmbySeasonLongerThanOneAnswerListsEveryEpisode() async throws {
        EmbyStub.reset()
        let server = AListServer(id: "e", name: "Home", address: "http://emby.test/emby", username: "me", password: "pw", kind: .emby)
        let episodes = try await Emby(session: EmbyStub.session).list(server, id: "long")
        #expect(episodes.count == 180)
        #expect(episodes.first?.name == "1. Episode 1.mkv" && episodes.last?.name == "180. Episode 180.mkv")
        #expect(EmbyStub.calls.filter { $0.contains("ParentId=long") }.count == 4)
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
    override class func canInit(with request: URLRequest) -> Bool { ["emby.test", "drive.test"].contains(request.url?.host()) }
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
        // A .strm's stream: the file it names, by ranges. The proxy before the server won't relay e6.
        if path == "/Videos/e6/stream" {
            client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: [:])!, cacheStoragePolicy: .notAllowed)
            client.urlProtocolDidFinishLoading(self)
            return
        }
        if url.host() == "drive.test" || path.hasPrefix("/Videos/") && path.hasSuffix("/stream") {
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
            case "/Users/u1/Items" where url.query?.contains("ParentId=long") == true:
                // 180 episodes, at most fifty an answer however many are asked for (#11856).
                let asked = Dictionary(uniqueKeysWithValues: (url.query ?? "").split(separator: "&").compactMap { pair -> (String, Int)? in
                    let parts = pair.split(separator: "=", maxSplits: 1)
                    return parts.count == 2 ? (String(parts[0]), Int(parts[1]) ?? 0) : nil
                })
                let start = asked["StartIndex"] ?? 0, count = max(0, min(50, asked["Limit"] ?? 50, 180 - start))
                return (200, ["Items": (0..<count).map { offset in
                    ["Id": "long\(start + offset + 1)", "Name": "Episode \(start + offset + 1)", "Type": "Episode",
                     "IndexNumber": start + offset + 1, "IsFolder": false, "Path": "/media/Long/E\(start + offset + 1).mkv"] as [String: Any]
                }, "TotalRecordCount": 180])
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
            case "/Users/u1/Items/e6":
                return (200, ["Id": "e6", "MediaType": "Video", "MediaSources": [["Id": "ms6", "Size": 31, "Container": "strm", "Protocol": "Http",
                                                                                 "Path": "http://drive.test/redirect?pickcode=abc"]]])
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
