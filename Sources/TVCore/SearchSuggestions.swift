import Foundation

/// Titles to offer while someone types a search, as FongMi's TV search does. iQiyi's suggestion service matches pinyin
/// initials ("xyj"), full pinyin ("qingyunian") or a few characters to real titles ("西游记", "庆余年"), so a remote needs only
/// a few letters; choosing a title then searches the sources for exactly that, which they match far better than a
/// fragment. 360kan's chart fills the list before anything is typed. Both are unofficial endpoints: any failure is an
/// empty list, and what was typed is never logged.
public enum SearchSuggestions {
    public static let limit = 8

    /// Titles for what was typed; empty when there is nothing to ask or the service doesn't answer.
    public static func titles(for query: String, session: URLSession = .shared) async -> [String] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, var components = URLComponents(string: "https://suggest.video.iqiyi.com/") else { return [] }
        components.queryItems = [URLQueryItem(name: "if", value: "mobile"), URLQueryItem(name: "key", value: query)]
        guard let url = components.url, let data = await fetch(url, session: session) else { return [] }
        return titles(in: data, key: "name")
    }

    /// What is popular now, for an empty search field.
    public static func trending(session: URLSession = .shared, now: Date = Date()) async -> [String] {
        guard let url = URL(string: "https://api.web.360kan.com/v1/rank?cat=1&size=50"),
              let data = await fetch(url, headers: ["Referer": "https://www.360kan.com/rank/general"], session: session) else { return [] }
        return recentTitles(in: data, now: now)
    }

    /// How far back a title on the chart may have come out and still count as new.
    static let recentDays = 365

    /// The chart's titles that came out in the last year. Its top places are held all year by the same cartoons for
    /// small children, an evening news programme and a few old films, so the list never seemed to change (#3946); the
    /// new films, series and shows come after them. A chart without enough dated titles is shown as it is.
    static func recentTitles(in data: Data, now: Date) -> [String] {
        let all = titles(in: data, key: "title")
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = object["data"] as? [[String: Any]] else { return all }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX"); format.timeZone = TimeZone(identifier: "Asia/Shanghai")
        format.dateFormat = "yyyy-MM-dd"
        let earliest = now.addingTimeInterval(-Double(recentDays) * 86_400)
        let recent = Set(items.compactMap { item -> String? in
            guard let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let text = item["pubdate"] as? String, let date = format.date(from: String(text.prefix(10))),
                  date >= earliest, date <= now.addingTimeInterval(30 * 86_400) else { return nil }
            return title
        })
        // `all` is cut at `limit`: filter the whole chart, in its order.
        var seen = Set<String>()
        let ordered = items.compactMap { ($0["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { recent.contains($0) && seen.insert($0).inserted }
        return ordered.count >= 3 ? Array(ordered.prefix(limit)) : all
    }

    /// The titles in a `{"data": [{key: …}]}` answer, trimmed, without blanks or repeats, at most `limit`.
    static func titles(in data: Data, key: String) -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = object["data"] as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        let titles = items.compactMap { ($0[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        return Array(titles.prefix(limit))
    }

    /// A short wait: a suggestion that arrives after the next keystroke is no use.
    private static func fetch(_ url: URL, headers: [String: String] = [:], session: URLSession) async -> Data? {
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.setValue(HTTPClient.userAgent, forHTTPHeaderField: "User-Agent")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        guard let (data, response) = try? await BoundedHTTPData.load(request, session: session, maximumBytes: 2_000_000),
              let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else { return nil }
        return data
    }
}
