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

@Test func telegramEmbedPagesGiveTheirDirectVideo() {
    let embed = #"<div class="tgme_widget_message" data-post="RMDJ33/1175"><video src="https://cdn.example.com/ep1.mp4" controls></video></div>"#
    #expect(TelegramSource.video(in: embed) == "https://cdn.example.com/ep1.mp4")
    #expect(TelegramSource.embedAddress("https://t.me/RMDJ33/1175?comment=38825") == "https://t.me/RMDJ33/1175?comment=38825&embed=1")
    #expect(TelegramSource.embedAddress("https://bit.ly/example") == "https://bit.ly/example")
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
