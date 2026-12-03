import Foundation
import Testing
@testable import TVCore

private func post(text: String, video: String? = "https://cdn4.telesco.pe/file/1.mp4", links: [TelegramSource.Link] = []) -> TelegramSource.Post {
    TelegramSource.Post(id: 1, title: String(text.prefix(40)), text: text, poster: nil, date: "", video: video, links: links)
}

private let link = TelegramSource.Link(name: "", url: "")

@Test func telegramPromoFilterPassesNormalPosts() {
    let clean = post(text: "第三季完结！全12集已更新，戳链接观看。")
    #expect(!TelegramPromoFilter.blocked(clean, channel: "series"))
    let ownLink = post(text: "今日更新两集", links: [TelegramSource.Link(name: "清单", url: "https://t.me/series/120")])
    #expect(!TelegramPromoFilter.blocked(ownLink, channel: "series"))
}

@Test func telegramPromoFilterBlocksExplicitAdsAndSpamPairs() {
    #expect(TelegramPromoFilter.blocked(post(text: "#广告 新用户注册送彩金"), channel: "series"))
    #expect(TelegramPromoFilter.blocked(post(text: "澳门娱乐城百家乐首充优惠"), channel: "series"))
    #expect(!TelegramPromoFilter.blocked(post(text: "这部老剧值得一看"), channel: "series"))
}

@Test func telegramPromoFilterWeightsOutboundLinksAndInvites() {
    let out = post(text: "看看这个", links: [TelegramSource.Link(name: "买", url: "https://shop.example.com/x")])
    // One outbound link without sales talk is a point, not a block.
    #expect(!TelegramPromoFilter.blocked(out, channel: "series"))
    let sold = post(text: "点击立即下载", links: [TelegramSource.Link(name: "买", url: "https://shop.example.com/x")])
    #expect(TelegramPromoFilter.blocked(sold, channel: "series"))
    // An invite-only short post with nothing to play is pure promo.
    let invite = post(text: "进群看更多", video: nil, links: [TelegramSource.Link(name: "群", url: "https://t.me/+AbCdEf123456")])
    #expect(TelegramPromoFilter.blocked(invite, channel: "series"))
    // The same invite beside a playable video is a point, not a block.
    let withVideo = post(text: "进群看更多", links: [TelegramSource.Link(name: "群", url: "https://t.me/+AbCdEf123456")])
    #expect(!TelegramPromoFilter.blocked(withVideo, channel: "series"))
}

@Test func telegramPromoFilterOwnLinksCount() {
    let bare = TelegramPromoFilter.isOwn("https://t.me/series", channel: "series")
    let preview = TelegramPromoFilter.isOwn("https://t.me/s/series", channel: "series")
    let foreign = TelegramPromoFilter.isOwn("https://t.me/other", channel: "series")
    #expect(bare && preview && !foreign)
}

@Test func telegramPromoFilterKeepsTheSettingPerSource() {
    let site = TelegramSource.site("series")
    defer { TelegramPromoFilter.setHidesPromos(site, false) }
    #expect(!TelegramPromoFilter.hidesPromos(site))
    TelegramPromoFilter.setHidesPromos(site, true)
    #expect(TelegramPromoFilter.hidesPromos(site))

    let ads = post(text: "#广告 加群领取福利", video: nil)
    let clean = post(text: "全集更新完毕")
    let kept = TelegramPromoFilter.filtered([ads, clean], channel: "series", site: site)
    #expect(kept.map(\.id) == [clean.id])
    TelegramPromoFilter.setHidesPromos(site, false)
    #expect(TelegramPromoFilter.filtered([ads, clean], channel: "series", site: site).count == 2)
}
