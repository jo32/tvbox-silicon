import Foundation
import Testing
@testable import TVCore

@Test func telegramChannelAddressesNameTheirChannel() {
    #expect(TelegramSource.channel(URL(string: "https://t.me/RMDJ33")!) == "RMDJ33")
    #expect(TelegramSource.channel(URL(string: "https://t.me/s/RMDJ33")!) == "RMDJ33")
    #expect(TelegramSource.channel(URL(string: "https://telegram.me/RMDJ33/1175")!) == "RMDJ33")
    #expect(TelegramSource.channel(URL(string: "https://t.me/RMDJ33/1175?comment=38825")!) == "RMDJ33")
    // Invite links and private channels have no public preview.
    #expect(TelegramSource.channel(URL(string: "https://t.me/+AbCdEfGh")!) == nil)
    #expect(TelegramSource.channel(URL(string: "https://t.me/joinchat/AAAAAE")!) == nil)
    #expect(TelegramSource.channel(URL(string: "https://t.me/c/1234567/89")!) == nil)
    #expect(TelegramSource.channel(URL(string: "https://example.com/RMDJ33")!) == nil)
}

@Test func telegramHostAddressesAreRecognized() {
    #expect(TelegramSource.isTelegramHost(URL(string: "https://t.me/RMDJ33")!))
    #expect(TelegramSource.isTelegramHost(URL(string: "https://telegram.me/RMDJ33")!))
    #expect(TelegramSource.isTelegramHost(URL(string: "https://t.me/+AbCdEfGh")!))
    #expect(!TelegramSource.isTelegramHost(URL(string: "https://example.com/RMDJ33")!))
}

// A channel whose preview exposes no posts at all (its page is only its header, and its
// posts' embed pages answer "open Telegram to view this post") reads as an explanation,
// not as an empty list; later pages coming back empty only end the list.
@Test func telegramEmptyPreviewSaysSoInsteadOfListingNothing() throws {
    let posts = TelegramSource.posts(in: telegramPreview, channel: "RMDJ33")
    let first = try TelegramSource.homeResponse(posts, page: 1)
    #expect(first["list"]?.array?.count == 2)
    #expect(first["pagecount"]?.int == 1000)
    let later = try TelegramSource.homeResponse([], page: 2)
    #expect(later["list"]?.array?.isEmpty == true)
    #expect(later["pagecount"]?.int == 2)
    do {
        _ = try TelegramSource.homeResponse([], page: 1)
        Issue.record("an empty first page should explain itself")
    } catch {
        #expect(error.localizedDescription.contains("Only public channels"))
    }
}

@Test func telegramChannelImportsAsOneBuiltInSource() {
    let subscription = TelegramSource.subscription("RMDJ33", origin: URL(string: "https://t.me/RMDJ33")!)
    #expect(subscription.sites.count == 1)
    let site = subscription.sites[0]
    #expect(site.key == "builtin.telegram.rmdj33")
    #expect(site.api == "csp_YingxiaTelegram")
    #expect(site.isTelegram)
    #expect(site.isBuiltIn)
    #expect(TelegramSource.channel(of: site) == "RMDJ33")
}

// The channel's subscription carries no spider, and its `csp_` api reads as a JAR class, so the
// source lists, the home row and search left it out (#2012).
@Test func telegramChannelIsBrowsableWithoutASpider() {
    let origin = URL(string: "https://t.me/RMDJ33")!
    let site = TelegramSource.subscription("RMDJ33", origin: origin).sites[0]
    #expect(site.canBrowse(jarURL: nil))
    // Merged with another subscription that has a JAR: the channel's own subscription still has none.
    var merged = site
    merged.provenance = SourceProvenance(origin: origin, spider: nil)
    #expect(merged.canBrowse(jarURL: URL(string: "https://example.com/spider.jar")))
    #expect(SourceLists.browsable([merged], jarURL: nil, userHidden: { _ in false }).map(\.key) == [site.key])
}

@Test func telegramPreviewPostsCarryTitlesPostersAndEpisodeLinks() {
    let posts = TelegramSource.posts(in: telegramPreview, channel: "RMDJ33")
    #expect(posts.count == 2)
    let drama = posts[0]
    #expect(drama.id == 1175)
    #expect(drama.title == "测试短剧")
    #expect(drama.poster == "https://cdn.example.com/poster.jpg")
    #expect(drama.date == "2026-11-20")
    #expect(drama.video == nil)
    #expect(drama.links.map(\.name) == ["第1集-第10集", "第11集-第20集", "https://bit.ly/example"])
    #expect(drama.links[0].url == "https://t.me/RMDJ33/1175?comment=38825")
    let clip = posts[1]
    #expect(clip.id == 1176)
    #expect(clip.video == "https://cdn.example.com/movie.mp4")
}

@Test func telegramPostDetailsListCommentRangesAsEpisodes() throws {
    let drama = TelegramSource.posts(in: telegramPreview, channel: "RMDJ33")[0]
    let fields = try TelegramSource.details(drama, channel: "RMDJ33")
    #expect(fields["vod_play_from"]?.string == "Telegram")
    let episodes = fields["vod_play_url"]?.string ?? ""
    #expect(episodes.contains("第1集-第10集$https://t.me/RMDJ33/1175?comment=38825&embed=1"))
    #expect(episodes.contains("第11集-第20集$https://t.me/RMDJ33/1175?comment=38826&embed=1"))
    #expect(episodes.contains("https://bit.ly/example"))
}

/// A post of share links (#18495 in the group): a Quark share whose videos were read is a line group of its own, one
/// episode per video, ahead of the other lines; an Aliyun share is still a line, which says to open it in the drive's app.
@Test func telegramQuarkSharesListTheirVideosAsEpisodes() throws {
    let html = #"""
    <div class="tgme_widget_message" data-post="Aliyun_4K_Movies/9"><div class="tgme_widget_message_text">名称：某剧<br/>阿里：<a href="https://www.alipan.com/s/abcDEF">https://www.alipan.com/s/abcDEF</a><br/>夸克：<a href="https://pan.quark.cn/s/520498521b86">https://pan.quark.cn/s/520498521b86</a></div></div>
    """#
    let post = try #require(TelegramSource.posts(in: html, channel: "Aliyun_4K_Movies").first)
    let videos = [QuarkFiles.SharedVideo(fid: "v1", token: "t1", name: "S01E01.mkv"), QuarkFiles.SharedVideo(fid: "v2", token: "t2", name: "S01E02 $#.mkv")]
    let fields = try TelegramSource.details(post, channel: "Aliyun_4K_Movies", shares: ["https://pan.quark.cn/s/520498521b86": videos])
    #expect(fields["vod_play_from"]?.string == "\(L10n.text("Quark"))$$$Telegram")
    #expect(fields["vod_play_url"]?.string == "S01E01$https://pan.quark.cn/s/520498521b86?fid=v1#S01E02 ＄＃$https://pan.quark.cn/s/520498521b86?fid=v2"
            + "$$$https://www.alipan.com/s/abcDEF$https://www.alipan.com/s/abcDEF")
    // Unread, the share stays one line, which plays its first video.
    #expect(try TelegramSource.details(post, channel: "Aliyun_4K_Movies")["vod_play_from"]?.string == "Telegram")
    // Only Quark's own share addresses, with values shaped like Quark's, are opened.
    let link = try #require(QuarkShareLink(url: URL(string: "https://pan.quark.cn/s/abc123?pwd=x9Y&fid=f1")!))
    #expect(link.id == "abc123" && link.passcode == "x9Y" && link.file == "f1")
    #expect(link.address(file: "f2") == "https://pan.quark.cn/s/abc123?pwd=x9Y&fid=f2")
    #expect(QuarkShareLink(url: URL(string: "https://pan.quark.cn/s/abc?pwd=a%26b")!) == nil)
    #expect(QuarkShareLink(url: URL(string: "https://pan.quark.cn.evil.test/s/abc")!) == nil)
    #expect(QuarkShareLink(url: URL(string: "https://pan.quark.cn/list")!) == nil)
}

/// A share with a folder per season is a line per season: their files often have the same names.
@Test func telegramQuarkShareSeasonsAreLinesOfTheirOwn() throws {
    let html = #"<div class="tgme_widget_message" data-post="C/9"><div class="tgme_widget_message_text">某剧<br/><a href="https://pan.quark.cn/s/520498521b86">https://pan.quark.cn/s/520498521b86</a></div></div>"#
    let post = try #require(TelegramSource.posts(in: html, channel: "C").first)
    let videos = [QuarkFiles.SharedVideo(fid: "a", token: "t", name: "E1.mkv", folder: ["某剧", "S1"]), QuarkFiles.SharedVideo(fid: "b", token: "t", name: "E1.mkv", folder: ["某剧", "S2"])]
    let fields = try TelegramSource.details(post, channel: "C", shares: ["https://pan.quark.cn/s/520498521b86": videos])
    let quark = L10n.text("Quark")
    #expect(fields["vod_play_from"]?.string == "\(quark) · S1$$$\(quark) · S2")
    #expect(fields["vod_play_url"]?.string == "E1$https://pan.quark.cn/s/520498521b86?fid=a$$$E1$https://pan.quark.cn/s/520498521b86?fid=b")
}

@Test func telegramEmbedPagesGiveTheirDirectVideo() {
    let embed = #"<div class="tgme_widget_message" data-post="RMDJ33/1175"><video src="https://cdn.example.com/ep1.mp4" controls></video></div>"#
    #expect(TelegramSource.video(in: embed) == "https://cdn.example.com/ep1.mp4")
    #expect(TelegramSource.embedAddress("https://t.me/RMDJ33/1175?comment=38825") == "https://t.me/RMDJ33/1175?comment=38825&embed=1")
    #expect(TelegramSource.embedAddress("https://bit.ly/example") == "https://bit.ly/example")
}

@Test func telegramPreviewPageLoadsOlderPostsBeforeAnId() {
    #expect(TelegramSource.previewURL(channel: "RMDJ33", before: nil).absoluteString == "https://t.me/s/RMDJ33")
    #expect(TelegramSource.previewURL(channel: "RMDJ33", before: 1175).absoluteString == "https://t.me/s/RMDJ33?before=1175")
}

private let telegramPreview = """
<div class="tgme_widget_message_wrap js-widget_message_wrap"><div class="tgme_widget_message text_not_supported_wrap js-widget_message" data-post="RMDJ33/1175">
<div class="tgme_widget_message_user"><a href="https://t.me/RMDJ33"><i class="tgme_widget_message_user_photo"><img src="https://cdn.example.com/avatar.jpg"></i></a></div>
<div class="tgme_widget_message_bubble">
<a class="tgme_widget_message_photo_wrap" href="https://t.me/RMDJ33/1175" style="background-image:url('https://cdn.example.com/poster.jpg')"></a>
<div class="tgme_widget_message_text js-message_text" dir="auto">测试短剧<br>简介内容<br>剧集选择：<a href="https://t.me/RMDJ33/1175?comment=38825">第1集-第10集</a> <a href="https://t.me/RMDJ33/1175?comment=38826">第11集-第20集</a><br>主线路： <a href="https://bit.ly/example" target="_blank">https://bit.ly/example</a></div>
<div class="tgme_widget_message_footer"><a class="tgme_widget_message_date" href="https://t.me/RMDJ33/1175"><time datetime="2026-11-20T12:00:00+00:00" class="time">12:00</time></a></div>
</div></div></div>
<div class="tgme_widget_message_wrap js-widget_message_wrap"><div class="tgme_widget_message js-widget_message" data-post="RMDJ33/1176">
<div class="tgme_widget_message_video_player"><video src="https://cdn.example.com/movie.mp4" poster="https://cdn.example.com/p.jpg"></video></div>
<div class="tgme_widget_message_text js-message_text" dir="auto">直发视频</div>
<time datetime="2026-11-21T08:30:00+00:00" class="time">08:30</time>
</div></div>
"""

/// A post whose video the public preview withholds ("Media is too big") has no address to play; opening it says why
/// instead of "no playable video" (#3669).
@Test func telegramWithheldVideoSaysItIsTooBig() throws {
    let page = """
    <div class="tgme_widget_message" data-post="aishowcn/95"><i class="tgme_widget_message_user_photo"><img src="https://cdn1.telesco.pe/file/avatar.jpg"></i>
    <a class="tgme_widget_message_video_player not_supported js-message_video_player" href="https://t.me/aishowcn/95">
    <div class="message_media_not_supported_label">Media is too big</div></a>
    <div class="tgme_widget_message_text js-message_text" dir="auto">Episode 56</div>
    <time datetime="2026-11-24T05:25:26+00:00" class="time">05:25</time></div>
    <div class="tgme_widget_message" data-post="aishowcn/96"><video src="https://cdn4.telesco.pe/file/v.mp4"></video>
    <div class="tgme_widget_message_text js-message_text" dir="auto">Episode 57</div></div>
    """
    let posts = TelegramSource.posts(in: page, channel: "aishowcn")
    #expect(posts.map(\.videoWithheld) == [true, false])
    #expect(try TelegramSource.details(posts[1], channel: "aishowcn")["vod_play_url"]?.string?.contains("v.mp4") == true)
    do {
        _ = try TelegramSource.details(posts[0], channel: "aishowcn")
        Issue.record("a withheld video should explain itself")
    } catch {
        #expect(error.localizedDescription.contains("too large"))
    }
}

/// A withheld video with nothing else to play is marked in the list, so it doesn't read as
/// playable until opened; one with episode links may still play and stays unmarked (#3669).
@Test func telegramWithheldVideoIsMarkedInTheList() {
    let page = """
    <div class="tgme_widget_message" data-post="aishowcn/95">
    <a class="tgme_widget_message_video_player not_supported js-message_video_player" href="https://t.me/aishowcn/95">
    <div class="message_media_not_supported_label">Media is too big</div></a>
    <div class="tgme_widget_message_text js-message_text" dir="auto">Episode 56</div>
    <time datetime="2026-11-24T05:25:26+00:00" class="time">05:25</time></div>
    <div class="tgme_widget_message" data-post="aishowcn/97">
    <a class="tgme_widget_message_video_player not_supported js-message_video_player" href="https://t.me/aishowcn/97">
    <div class="message_media_not_supported_label">Media is too big</div></a>
    <div class="tgme_widget_message_text js-message_text" dir="auto">Episode 58<br>剧集选择：<a href="https://t.me/aishowcn/97?comment=38825">第1集-第10集</a></div>
    <time datetime="2026-11-25T05:25:26+00:00" class="time">05:25</time></div>
    """
    let posts = TelegramSource.posts(in: page, channel: "aishowcn")
    let marked = TelegramSource.videoFields(posts[0])["vod_remarks"]?.string
    #expect(marked?.hasPrefix("2026-11-24 · ") == true)
    #expect(marked == "2026-11-24 · Too large to play")
    #expect(TelegramSource.videoFields(posts[1])["vod_remarks"]?.string == "2026-11-25")
}

/// Every drive Cloud Files supports has its share pages recognized, so a share line says
/// what to do instead of timing out in web detection; other pages on those hosts stay lines.
@Test func telegramNetdiskShareLinksAreRecognized() {
    let shares = [("pan.baidu.com", "/s/1abc?pwd=1234"), ("pan.quark.cn", "/s/abc123"),
                  ("drive.uc.cn", "/s/abc123"), ("www.alipan.com", "/s/abc123"),
                  ("www.123pan.com", "/s/abc123"), ("115.com", "/s/abc123"),
                  ("pan.xunlei.com", "/s/abc123?pwd=1234"),
                  ("www.guangyapan.com", "/s/123456_abc?code=1234"),
                  ("cloud.189.cn", "/t/abc123"), ("cloud.189.cn", "/web/share?code=abc123"),
                  ("yun.139.com", "/shareweb/#/w/i/abc123")]
    for (host, path) in shares {
        #expect(TelegramSource.isNetdiskShareLink("https://" + host + path), "\(host)\(path)")
    }
    let pages = [("cloud.189.cn", "/"), ("yun.139.com", "/w/"), ("pan.xunlei.com", "/"),
                 ("example.com", "/s/abc123"), ("t.me", "/RMDJ33/1175")]
    for (host, path) in pages {
        #expect(!TelegramSource.isNetdiskShareLink("https://" + host + path), "\(host)\(path)")
    }
}
