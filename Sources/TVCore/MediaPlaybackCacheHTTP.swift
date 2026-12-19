import Foundation

extension MediaPlaybackCache {
    /// A new playback always validates at the origin before reusing a persisted version.
    static func validator(for response: HTTPURLResponse) -> String? {
        if let value = response.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: .whitespacesAndNewlines),
           value.hasPrefix("\""), value.hasSuffix("\"") { return "etag:" + value }
        if let value = response.value(forHTTPHeaderField: "Last-Modified")?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            return "modified:" + value
        }
        return nil
    }
    static func accepts(response: HTTPURLResponse) -> Bool {
        guard [200, 206].contains(response.statusCode) else { return false }
        let directives = (response.value(forHTTPHeaderField: "Cache-Control") ?? "").lowercased().split(separator: ",")
        guard !directives.contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("no-store") }),
              !(response.value(forHTTPHeaderField: "Vary") ?? "").split(separator: ",").contains(where: { $0.trimmingCharacters(in: .whitespaces) == "*" }) else { return false }
        let encoding = (response.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased()
        return encoding.isEmpty || encoding == "identity"
    }
    func open(url: URL, headers: [String: String], response: HTTPURLResponse, length: Int64) -> Handle? {
        guard Self.accepts(response: response) else { return nil }
        return open(url: url, headers: headers, length: length, validator: Self.validator(for: response))
    }
}
