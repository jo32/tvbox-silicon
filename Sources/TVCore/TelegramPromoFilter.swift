import Foundation

/// Keeps promo and scam posts out of a Telegram source's pages. Channel feeds mix series with
/// advertising, and the promo ones bury the series: an explicit ad tag or a pair of gambling words,
/// outbound links beside sales talk, or a short post that is little but links and an invite. Scored
/// like a light spam filter — three points or more blocks. Per source, off unless asked for; the
/// choice lives with the site key in the app's defaults. Heuristics ported from iDuanJu (GPL-3.0).
public enum TelegramPromoFilter {
    static let key = "telegram.promoFilteredSources"

    /// Tags and phrases posts are advertised with.
    static let tags = ["#广告", "#推广", "#赞助", "#ad", "#ads", "#promo", "#sponsored", "【广告】", "[广告]", "（广告）", "(广告)",
                       "广告合作", "商务合作", "投放广告", "广告投放", "sponsored", "advertisement"]
    /// Gambling and payment-scam words that almost never appear in a series channel's post.
    static let spam = ["博彩", "娱乐城", "百家乐", "真人荷官", "体育投注", "首充", "彩金", "返水", "棋牌", "赌场", "老虎机", "电子游艺",
                       "担保交易", "日赚", "躺赚", "跑分", "代收代付", "网赚", "引流", "接单", "开户", "提款秒到",
                       "注册送", "注册即送", "返利", "佣金"]
    /// Sales calls that accompany an outbound link.
    static let callsToAction = ["点击", "立即", "下载", "注册", "入口", "官网", "进群", "加群", "联系", "咨询", "福利", "优惠", "领取", "免费领", "扫码",
                                "join", "click", "download", "register", "sign up", "bonus"]

    /// Whether the source's pages fold promo posts.
    public static func hidesPromos(_ site: Site) -> Bool {
        hidesPromos(siteKey: site.key)
    }

    public static func setHidesPromos(_ site: Site, _ on: Bool) {
        setHidesPromos(siteKey: site.key, on: on)
    }

    /// The posts that survive the source's setting; the list unchanged when the setting is off.
    static func filtered(_ posts: [TelegramSource.Post], channel: String, site: Site) -> [TelegramSource.Post] {
        guard hidesPromos(site) else { return posts }
        return posts.filter { !blocked($0, channel: channel) }
    }

    /// Whether the heuristic blocks the post: three points or more.
    static func blocked(_ post: TelegramSource.Post, channel: String) -> Bool {
        let lower = post.text.lowercased()
        var score = 0

        if tags.contains(where: { lower.contains($0.lowercased()) }) { score += 3 }
        let spammy = spam.filter { lower.contains($0) }
        if spammy.count >= 2 { score += 3 } else if spammy.count == 1 { score += 1 }

        let sales = callsToAction.contains { lower.contains($0) }
        let outbound = post.links.filter { !isOwn($0.url, channel: channel) && !isInvite($0.url) }
        if !outbound.isEmpty { score += sales || !spammy.isEmpty ? 3 : 1 }

        // A short post that is little but links elsewhere and an invite, with nothing to play: pure promo.
        let invites = post.links.map(\.url).filter(isInvite)
        let stripped = replacing("https?://\\S+|t\\.me/\\S+|@[A-Za-z0-9_]{4,}", post.text).trimmingCharacters(in: .whitespacesAndNewlines)
        if post.video == nil, !invites.isEmpty, stripped.count < 60 { score += sales ? 3 : 2 }
        else if !invites.isEmpty, sales { score += 1 }

        if (lower.contains("置顶") || lower.contains("pinned")), !outbound.isEmpty { score += 2 }
        return score >= 3
    }

    /// A link that invites into a group or a folder of channels.
    static func isInvite(_ link: String) -> Bool {
        link.contains("t.me/+") || link.contains("joinchat") || link.contains("t.me/addlist")
    }

    /// Whether a link stays inside the followed channel (its own posts, its preview, a bare t.me page).
    static func isOwn(_ link: String, channel: String) -> Bool {
        guard let parts = URLComponents(string: link), let host = parts.host?.lowercased() else { return true }
        guard host == "t.me" || host == "telegram.me" || host == "telegram.dog" else { return false }
        let first = parts.path.split(separator: "/").first.map { $0.lowercased() } ?? ""
        return first == channel.lowercased() || first == "s" || first.isEmpty
    }

    /// Replaces every match of the pattern with nothing.
    static func replacing(_ pattern: String, _ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }

    private static func hidesPromos(siteKey: String) -> Bool {
        Set(UserDefaults.standard.stringArray(forKey: Self.key) ?? []).contains(siteKey)
    }

    private static func setHidesPromos(siteKey: String, on: Bool) {
        var keys = Set(UserDefaults.standard.stringArray(forKey: Self.key) ?? [])
        if on { keys.insert(siteKey) } else { keys.remove(siteKey) }
        UserDefaults.standard.set(keys.sorted(), forKey: Self.key)
    }
}
