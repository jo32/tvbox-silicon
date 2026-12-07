import Foundation

/// Comic pages that could not be fetched or shown, in the diagnostic log (#5308). A chapter whose pages failed left
/// nothing there after its `comic.loadEp`, so a report of "comics won't open" couldn't tell a refused image from a
/// reader that never asked. Each line names the source, the image's host and the HTTP status or error code: never the
/// address, which can carry a comic's name or a sign-in token. A chapter of failing pages is one line, not one a page:
/// a host and reason is logged once a minute, with how many more failed since.
public final class MangaImageFailures: @unchecked Sendable {
    public static let shared = MangaImageFailures(log: { Diagnostics.shared.record(.error, "manga.image", $0) })

    private let lock = NSLock()
    private var last: [String: (date: Date, skipped: Int)] = [:]
    private let log: @Sendable (String) -> Void
    static let interval: TimeInterval = 60

    init(log: @escaping @Sendable (String) -> Void) { self.log = log }

    /// A page that didn't arrive; a cancellation (the reader moved on) is not a failure.
    public func fetchFailed(source: String, url: String, error: Error, now: Date = Date()) {
        guard let reason = Self.reason(error) else { return }
        note(source: source, host: Self.host(url), stage: "fetch", reason: reason, now: now)
    }

    /// A page that arrived but couldn't be decoded into a picture.
    public func decodeFailed(source: String, url: String, now: Date = Date()) {
        note(source: source, host: Self.host(url), stage: "decode", reason: "undecodable", now: now)
    }

    private func note(source: String, host: String, stage: String, reason: String, now: Date) {
        let key = "\(source)|\(host)|\(stage)|\(reason)"
        let skipped: Int? = lock.withLock {
            if let seen = last[key], now.timeIntervalSince(seen.date) < Self.interval {
                last[key]?.skipped += 1
                return nil
            }
            if last.count > 200 { last = last.filter { now.timeIntervalSince($0.value.date) < Self.interval } }
            let skipped = last[key]?.skipped ?? 0
            last[key] = (now, 0)
            return skipped
        }
        guard let skipped else { return }
        log("source=\(source) page \(stage) failed host=\(host) \(reason)" + (skipped > 0 ? " (+\(skipped) more)" : ""))
    }

    /// The host alone; a local file (a cached or Cloud Files page) says so.
    static func host(_ url: String) -> String {
        guard let parsed = URL(string: url) ?? url.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)) else {
            return "invalid"
        }
        if parsed.isFileURL { return "file" }
        return parsed.host ?? "none"
    }

    /// The status a site answered, or the error's domain and code: what tells a refusal from a network problem from
    /// a page that isn't a picture. Never the error's text, which a script may fill with the address.
    static func reason(_ error: Error) -> String? {
        if error is CancellationError { return nil }
        switch error {
        case TVError.http(let status): return "status=\(status)"
        case let problem as MangaSiteProblem: return "status=\(problem.status)"
        case is MangaNotAnImage: return "not-an-image"
        // The source's script failed (onImageLoad, onResponse, modifyImage) or gave an address that isn't one.
        case TVError.unsupported: return "error=source"
        default:
            let error = error as NSError
            if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return nil }
            return "error=\(error.domain) \(error.code)"
        }
    }
}

/// What a source sent instead of a picture: an error page answered with status 200, say.
struct MangaNotAnImage: LocalizedError {
    var errorDescription: String? { L10n.text("The source sent something that is not an image.") }
}
