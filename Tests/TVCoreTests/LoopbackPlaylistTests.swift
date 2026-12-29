import Foundation
import Testing
@testable import TVCore

private func base64(_ text: String) -> String { Data(text.utf8).base64EncodedString() }
private func route(_ address: String) -> LoopbackPlaylist.Route? { LoopbackPlaylist.route(URL(string: address)!) }

/// Live playlists on Android TVBox's own server (127.0.0.1:9978), the largest live failure in error reports.
@Test func loopbackLivePlaylistsReadTheirOwnAddress() throws {
    let list = "https://example.com/tv/live.txt"
    // takagen99's form: the address in Base64, standard or URL-safe, sometimes with a trailing newline.
    #expect(route("http://127.0.0.1:9978/proxy?do=live&type=txt&ext=" + base64(list)) == .playlist(URL(string: list)!))
    let urlSafe = base64("https://example.com/a?b=1>").replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    #expect(route("http://127.0.0.1:9978/proxy?do=live&type=txt&ext=" + urlSafe) == .playlist(URL(string: "https://example.com/a?b=1%3E")!))
    #expect(route("http://127.0.0.1:9978/proxy?do=live&type=txt&ext=" + base64(list + "\n")) == .playlist(URL(string: list)!))
    // A plain address, with its own unencoded query, in `ext` or `url`.
    #expect(route("http://127.0.0.1:9978/proxy?do=live&type=txt&ext=https://example.com/m3u?id=1&key=2") == .playlist(URL(string: "https://example.com/m3u?id=1&key=2")!))
    #expect(route("http://127.0.0.1:9978/proxy?do=live&url=https://tv.example/m3u/Gather") == .playlist(URL(string: "https://tv.example/m3u/Gather")!))
    #expect(route("http://127.0.0.1:9978/proxy?do=live&url=https%3A%2F%2Ftv.example%2Fa.m3u&type=m3u") == .playlist(URL(string: "https://tv.example/a.m3u")!))
    // The playlist itself in Base64.
    #expect(route("http://127.0.0.1:9978/proxy?do=live&ext=" + base64("央视,#genre#\nCCTV1,https://a.example/1.m3u8")) == .text("央视,#genre#\nCCTV1,https://a.example/1.m3u8"))
    // Anything only the configuration's spider knows: its own `do=live` parameters, other actions.
    #expect(route("http://127.0.0.1:9978/proxy?do=live&u=Gather") == .spider(query: "do=live&u=Gather"))
    #expect(route("http://localhost:9978/proxy?do=xyz&id=1") == .spider(query: "do=xyz&id=1"))
    // Files on the Android device can't be read here.
    #expect(route("http://127.0.0.1:9978/file/TVBox/live.txt") == .deviceFile)
    #expect(route("http://127.0.0.1:9978/proxy?do=live&ext=" + base64("clan://localhost/TVBox/live.txt")) == .deviceFile)
    // Other addresses are fetched as they are.
    #expect(route("https://example.com/proxy?do=live&ext=" + base64(list)) == nil)
    #expect(route("http://127.0.0.1:8080/live.m3u") == nil)
    #expect(route("http://127.example.com/proxy?do=live&url=" + list) == nil)
    #expect(LoopbackPlaylist.normalize("proxy://do=live&type=txt&ext=abc") == "http://127.0.0.1:9978/proxy?do=live&type=txt&ext=abc")
    // Diagnostics name the kind, never the address.
    #expect(LoopbackPlaylist.label(URL(string: "http://127.0.0.1:9978/proxy?do=live&u=Gather")!) == "route=spider do=live")
    #expect(LoopbackPlaylist.label(URL(string: "http://127.0.0.1:9978/proxy?do=secret-name&x=1")!) == "route=spider do=other")
    #expect(LoopbackPlaylist.label(URL(string: "http://127.0.0.1:9978/file/TVBox/live.txt")!) == "route=file")
    #expect(LoopbackPlaylist.label(URL(string: "https://example.com/live.txt")!) == nil)
}

@Test func playlistsLoadAsAndroidPlayersReadThem() throws {
    let origin = URL(string: "https://example.com/live.txt")!
    // TVBox's JSON live format.
    let json = #"[{"group":"News","channels":[{"name":"One","urls":["https://a.example/1.m3u8","https://b.example/1.m3u8"]},{"name":"Two","urls":["proxy://do=x"]}]}]"#
    let channels = try Playlist.parse(json, origin: origin)
    #expect(channels.map(\.name) == ["One"] && channels[0].group == "News" && channels[0].alternates.count == 1)
    // Lists of streams Apple's player can't open say so, instead of "no HTTP channels".
    do { _ = try Playlist.parse("体育,#genre#\nA,rtmp://x.example/live/a\nB,rtsp://x.example/b", origin: origin); Issue.record("parsed") }
    catch { #expect(error.localizedDescription.contains("rtmp://, rtsp://")) }
    do { _ = try Playlist.parse("<!DOCTYPE html><html><body>Mirror</body></html>", origin: origin); Issue.record("parsed") }
    catch { #expect(error.localizedDescription.contains("web page")) }
    // A few bad bytes don't lose the list (OkHttp replaces them); a GBK list reads as GBK.
    var broken = Data("CCTV1,https://a.example/1.m3u8\n".utf8); broken.append(contentsOf: [0xFF, 0xFE]); broken.append(Data(",#genre#\n".utf8))
    #expect(try Playlist.parse(Playlist.text(broken), origin: origin).count == 1)
    let gbk = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
    let chinese = try #require(String(repeating: "央视频道,#genre#\n中央一台,https://a.example/1.m3u8\n", count: 3).data(using: gbk))
    #expect(String(data: chinese, encoding: .utf8) == nil)
    #expect(try Playlist.parse(Playlist.text(chinese), origin: origin).first?.name == "中央一台")
}
