import Foundation
import Testing
@testable import TVCore

// Telegram searches a channel's own history with `?q=`. Wrapping that in a page cursor keeps
// `pg` walking the matches instead of the channel's newest posts (#2556).
@Test func telegramSearchHandsTheQueryToTelegram() {
    let first = TelegramSource.previewURL(channel: "RMDJ33", before: nil, query: "仙逆")
    #expect(first.absoluteString == "https://t.me/s/RMDJ33?q=%E4%BB%99%E9%80%86")
    let older = TelegramSource.previewURL(channel: "RMDJ33", before: 1175, query: "仙逆")
    #expect(older.absoluteString == "https://t.me/s/RMDJ33?q=%E4%BB%99%E9%80%86&before=1175")
    // No query: the old preview address, byte for byte.
    #expect(TelegramSource.previewURL(channel: "RMDJ33", before: nil).absoluteString == "https://t.me/s/RMDJ33")
    #expect(TelegramSource.previewURL(channel: "RMDJ33", before: 1175).absoluteString == "https://t.me/s/RMDJ33?before=1175")
}

@Test func telegramSearchKeepsTheReadingEntry() {
    let endpoint = TelegramEndpoint.split(URL(string: "https://proxy.example/https://t.me/RMDJ33")!)!.endpoint
    #expect(TelegramSource.previewURL(channel: "RMDJ33", before: 99, endpoint: endpoint, query: "仙逆").absoluteString
        == "https://proxy.example/https://t.me/s/RMDJ33?q=%E4%BB%99%E9%80%86&before=99")
}

// A share post's first line is often a date header or a bare hashtag, with the resource name
// on an explicit line further down; the list must show the name, not the date (#2556).
@Test func telegramShareTitlePrefersTheNameLine() {
    #expect(TelegramSource.title(in: "2026-12-06\n#短剧\n名称：仙逆 全集\n简介：高清") == "仙逆 全集")
    #expect(TelegramSource.title(in: "12月6日\n标题: 仙逆\n链接：https://pan.baidu.com/s/x") == "仙逆")
    #expect(TelegramSource.title(in: "仙逆 全集 简介：高清完整版") == "仙逆 全集")
    #expect(TelegramSource.title(in: "2026-12-06\n#标签") == "")
}

// Shares are also posted as inline-keyboard buttons, and the code is often beside the link
// rather than in its query. Both must reach the share parser as one usable address (#2556).
@Test func telegramShareLinksReadButtonsNearbyCodesAndDropDuplicates() {
    let html = """
    <div class="tgme_widget_message_wrap js-widget_message_wrap" data-post="RMDJ33/1175">
      <div class="tgme_widget_message_text js-message_text">名称：仙逆<br>提取码：8888<br><a href="https://pan.baidu.com/s/ABCDEFGHIJKLMNOPQRST">百度网盘</a><br><a href="https://pan.baidu.com/s/ABCDEFGHIJKLMNOPQRST">备用</a></div>
      <div class="tgme_widget_message_inline_keyboard"><a href="https://pan.baidu.com/s/ZZZZZZZZZZZZZZZZZZZZ">按钮里的分享</a></div>
    </div>
    """
    let posts = TelegramSource.posts(in: html, channel: "RMDJ33")
    #expect(posts.count == 1)
    #expect(posts[0].title == "仙逆")
    let links = posts[0].links
    #expect(links.count == 2)
    #expect(links[0].url == "https://pan.baidu.com/s/ABCDEFGHIJKLMNOPQRST?pwd=8888")
    #expect(links[1].url == "https://pan.baidu.com/s/ZZZZZZZZZZZZZZZZZZZZ?pwd=8888")
}

// A code already in a link is never overwritten by the one written beside it.
@Test func telegramShareKeepsTheCodeAlreadyInTheLink() {
    let html = """
    <div class="tgme_widget_message_wrap js-widget_message_wrap" data-post="RMDJ33/1176">
      <div class="tgme_widget_message_text js-message_text">提取码：8888<br><a href="https://pan.baidu.com/s/ABCDEFGHIJKLMNOPQRST?pwd=1234">百度网盘</a></div>
    </div>
    """
    let posts = TelegramSource.posts(in: html, channel: "RMDJ33")
    #expect(posts[0].links.first?.url == "https://pan.baidu.com/s/ABCDEFGHIJKLMNOPQRST?pwd=1234")
}

// Quark shares use the same `?pwd=` shape as Baidu's, so a code written beside the link
// belongs to the Quark link too; without it the share never opens or expands.
@Test func telegramQuarkShareReadsCodeWrittenBesideTheLink() {
    let html = """
    <div class="tgme_widget_message_wrap js-widget_message_wrap" data-post="RMDJ33/1177">
      <div class="tgme_widget_message_text js-message_text">名称：仙逆<br>链接：<a href="https://pan.quark.cn/s/abc123">夸克网盘</a> 提取码：wxyz</div>
    </div>
    """
    let posts = TelegramSource.posts(in: html, channel: "RMDJ33")
    #expect(posts[0].links.first?.url == "https://pan.quark.cn/s/abc123?pwd=wxyz")
}
