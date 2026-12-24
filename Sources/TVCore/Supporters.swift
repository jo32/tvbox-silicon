import Foundation

/// Someone who paid for Yingxia Pro recently, as Settings › Supporters lists them: a display name, their Telegram
/// picture when they have one (served by the accounts server, so it never names their @username), and the day they paid.
public struct Supporter: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    public var avatar: URL?
    /// yyyy-MM-dd, the payment's day in UTC+8.
    public var paid: String
    public var id: String { "\(name)|\(paid)|\(avatar?.absoluteString ?? "")" }
    public init(name: String, avatar: URL? = nil, paid: String) { self.name = name; self.avatar = avatar; self.paid = paid }

    /// The payment's day, for "Nov 29".
    public var paidDate: Date? {
        // Calendar.date(from:) rolls invalid components into another day; a payment day must be exact.
        guard AirSchedule.isDate(paid) else { return nil }
        let parts = paid.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }
}

/// The last people to buy Pro (Telegram Stars or ifdian), newest first, at most 10 (the private yingxia-accounts repo
/// src/supporters.ts). Only people with a Yingxia account are listed, and each can leave the list in Settings › Account.
public struct Supporters: Decodable, Sendable, Equatable {
    public var supporters: [Supporter]

    public static var address: URL { AccountService.base.appending(path: "v1/supporters") }

    public static func fetch(_ url: URL = address, session: URLSession = .shared) async throws -> Supporters {
        let (data, response) = try await session.data(for: ServerPass.signed(URLRequest(url: url, timeoutInterval: 20)))
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw TVError.http(http.statusCode) }
        return try JSONDecoder().decode(Supporters.self, from: data)
    }
}
