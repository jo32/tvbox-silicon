import Foundation

/// "I Want One" on what the store doesn't sell yet, so that the developer knows how many to make (Services/error-reports,
/// /v1/wishes; read them with Scripts/store-wishes.py). Counted once per install, by the same random ID as its error
/// reports; the server adds the country. Taking it back removes it.
public enum StoreWishes {
    public static let endpoint = URL(string: "https://yingxia-reports.getmegaportal.com/v1/wishes")!

    struct Wish: Codable, Equatable { let install, platform, item: String, wanted: Bool }

    static func request(_ item: String, wanted: Bool, install: String, to address: URL = endpoint) throws -> URLRequest {
        #if os(macOS)
        let platform = "macos"
        #elseif os(tvOS)
        let platform = "tvos"
        #else
        let platform = "ios"
        #endif
        var request = URLRequest(url: address, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Wish(install: install, platform: platform, item: item, wanted: wanted))
        return request
    }

    /// Whether the server has it now. What couldn't be sent is sent the next time the store opens.
    public static func send(_ item: String, wanted: Bool, to address: URL = endpoint, session: URLSession = .shared) async -> Bool {
        guard let request = try? request(item, wanted: wanted, install: ErrorReports.shared.install, to: address),
              let (_, response) = try? await BoundedHTTPData.load(ServerPass.signed(request), session: session, maximumBytes: 1_000_000) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 204
    }

    /// What the server hasn't heard yet: wished for since, or taken back since. Both are lists of names with commas.
    public static func unsent(wanted: String, sent: String) -> [(item: String, wanted: Bool)] {
        let now = names(wanted), before = names(sent)
        return now.subtracting(before).sorted().map { ($0, true) } + before.subtracting(now).sorted().map { ($0, false) }
    }
    public static func names(_ list: String) -> Set<String> { Set(list.split(separator: ",").map(String.init)) }
    public static func list(_ names: Set<String>) -> String { names.sorted().joined(separator: ",") }
}
