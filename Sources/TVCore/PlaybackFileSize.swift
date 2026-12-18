import Foundation
import os

/// The size of the file a video plays from, for the player's tags and info (#3636): of two copies of a 4K film, the
/// bigger one is usually the sharper. Known at once for the app's own addresses: a file on this device, a drive's file
/// (`CloudStreams`) and a file the repackager reads (`Remux`). A file on a web server is asked about once, with a
/// one-byte range request, and the answer is kept for the run. A stream (HLS, DASH) has no single file, so none.
public enum PlaybackFileSize {
    /// The size without asking anyone; nil when only the server knows, or there is no single file.
    public static func known(_ url: URL) -> Int64? {
        if url.isFileURL {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values?.isRegularFile == true, let size = values?.fileSize, size > 0 else { return nil }
            return Int64(size)
        }
        if url.scheme == CloudStreams.scheme, let length = CloudStreams.length(for: url) { return Int64(length) }
        if let length = Remux.session(url)?.source.length, length > 0 { return length }
        return nil
    }

    /// The whole disc image's size when the repackager plays a disc's title at `url` (#7570): `known` gives the
    /// title's, which is all that plays, and the image holds more (menus, extras, other episodes).
    public static func discImage(_ url: URL) -> Int64? { Remux.session(url)?.source.discImageLength }

    /// Whether `url` is worth one request for its size: a web address, not this device's own servers (a plugin's
    /// proxy downloads with threads of its own for every request), and not a playlist.
    public static func asks(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host()?.lowercased(), !["127.0.0.1", "localhost", "::1", "[::1]"].contains(host) else { return false }
        return !["m3u8", "m3u", "mpd", "txt", "json", "html", "htm"].contains(url.pathExtension.lowercased())
    }

    /// The size the server gives for `url`: one request for its first byte, so a server signing its links for GET (as
    /// drives' CDNs do) answers it as it answers the player. Nil for a playlist, a page, a file under a megabyte (no
    /// video), or a server that doesn't say. Each address is asked once per run.
    public static func ask(_ url: URL, headers: [String: String], session: URLSession = .shared) async -> Int64? {
        guard asks(url) else { return nil }
        if let kept = answers.withLock({ $0[url] }) { return kept }
        var request = URLRequest(url: url, timeoutInterval: 8)
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        // Only the response's head: a server that ignores the range starts sending the whole file, which is cancelled.
        let answer = try? await session.bytes(for: request)
        answer?.0.task.cancel()
        let size = (answer?.1 as? HTTPURLResponse).flatMap(Self.size(of:))
        answers.withLock { answers in
            if answers.count >= 64 { answers.removeAll() }
            // No answer is kept too, so a server that doesn't say isn't asked again.
            answers[url] = .some(size)
        }
        return size
    }

    private static let answers = OSAllocatedUnfairLock<[URL: Int64?]>(initialState: [:])

    /// The whole file's size from a response to a one-byte range: Content-Range's total on a 206, the length of a 200.
    static func size(of response: HTTPURLResponse) -> Int64? {
        guard (200..<300).contains(response.statusCode) else { return nil }
        let type = response.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if ["mpegurl", "dash+xml", "json", "html"].contains(where: type.contains) { return nil }
        let size: Int64?
        if response.statusCode == 206 {
            size = response.value(forHTTPHeaderField: "Content-Range").flatMap { $0.split(separator: "/").last }
                .flatMap { Int64($0.trimmingCharacters(in: .whitespaces)) }
        } else {
            size = response.expectedContentLength > 0 ? response.expectedContentLength : nil
        }
        // Under a megabyte is a playlist or an error page, not a video file.
        guard let size, size >= 1_000_000 else { return nil }
        return size
    }
}
