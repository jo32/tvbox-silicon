import Foundation
import AVFoundation

/// Live HLS whose source asks for repair (`repair: "discontinuity"` in the play result; Yingxia's Douyu
/// script does), read through a resource loader. When a room is new to Douyu's edge server, the
/// edge starts it at MEDIA-SEQUENCE 0 and marks that first segment as a discontinuity in some reloads
/// of the playlist but not in others. AVPlayer stops on the contradiction a few seconds in (CoreMedia
/// -12312, "Media Entry discontinuity value does not match previous playlist"); a second try plays
/// because the edge has moved past segment 0 by then. Nothing comes before a stream's first segment,
/// so a discontinuity there means nothing and the loader drops it. Only the playlists pass through
/// here: their segment addresses are made absolute and load from the CDN directly.
public enum LiveRepair {
    public static let scheme = "tvbox-live-repair"
    /// The same loader for a video's playlist whose ad segments are cut (`AdSkip`).
    public static let adScheme = "tvbox-ad-skip"
    /// Headers by playlist identity (`identity`), oldest first in `headerOrder` for eviction.
    /// Keyed by the whole playlist address, not its host: rooms sharing one CDN host each carry
    /// their own Referer/Cookie, and a host-wide entry let the room opened last overwrite the
    /// headers of every other room on that host — breaking their reloads and sending one room's
    /// credentials to another room's server.
    nonisolated(unsafe) private static var playlistHeaders: [String: [String: String]] = [:]
    nonisolated(unsafe) private static var headerOrder: [String] = []
    /// Added to either scheme for a playlist given over plain HTTP: the loader asks it the same way. The address
    /// carries it, so one plain playlist doesn't make its host's other playlists plain.
    static let plainSuffix = "-http"
    private static let lock = NSLock()

    /// The address AVPlayer opens for one of these playlists; the server's playlists are asked for with `headers`.
    static func address(_ url: URL, headers: [String: String]? = nil, skipsAds: Bool = false) -> URL {
        if let headers {
            lock.withLock {
                let key = identity(url)
                if playlistHeaders[key] == nil {
                    headerOrder.append(key)
                    // Playlists are opened for hours; keep the recent ones, drop the oldest.
                    while headerOrder.count > 64 {
                        playlistHeaders[headerOrder.removeFirst()] = nil
                    }
                }
                playlistHeaders[key] = headers
            }
        }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.scheme = (skipsAds ? adScheme : scheme) + (url.scheme?.lowercased() == "http" ? plainSuffix : "")
        return components?.url ?? url
    }

    /// The headers this playlist was opened with.
    static func headers(for url: URL) -> [String: String] {
        lock.withLock { playlistHeaders[identity(url)] ?? [:] }
    }

    /// One playlist across its spellings: the server's address and the loader address `address`
    /// made from it name the same playlist, so both map to the server's scheme, host, port, path
    /// and query. The query is part of the identity — signed playlist addresses differ only there.
    static func identity(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        if loads(url) { components.scheme = url.scheme?.hasSuffix(plainSuffix) == true ? "http" : "https" }
        else { components.scheme = url.scheme?.lowercased() }
        components.host = url.host()?.lowercased()
        components.fragment = nil
        return components.string ?? url.absoluteString
    }

    /// The playlist on the server behind an address from `address`.
    public static func upstream(_ url: URL) -> URL? {
        guard loads(url), var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = url.scheme?.hasSuffix(plainSuffix) == true ? "http" : "https"
        // A master trimmed to one variant (`LiveVariantSound`) is the server's whole master there.
        return components.url.map(LiveVariantSound.unmarked)
    }

    /// An asset for an address from `address`, or nil for any other address. The segments and keys its playlists
    /// name load from their CDN with the source's headers too: without its Referer or User-Agent, a CDN that wants
    /// them refuses every segment (HTTP 403).
    public static func asset(for url: URL) -> AVURLAsset? {
        guard loads(url) else { return nil }
        let headers = headers(for: url)
        var options: [String: Any] = [:]
        if !headers.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = headers
            if let agent = headers.first(where: { $0.key.lowercased() == "user-agent" })?.value, !agent.isEmpty { options[AVURLAssetHTTPUserAgentKey] = agent }
        }
        let asset = AVURLAsset(url: url, options: options)
        asset.resourceLoader.setDelegate(RepairedPlaylistLoader.shared, queue: RepairedPlaylistLoader.shared.queue)
        return asset
    }

    /// Whether `url` is an address from `address`.
    static func loads(_ url: URL) -> Bool { repairs(url) || skipsAds(url) }
    /// Whether `url` is an address from `address` for a live playlist to repair.
    static func repairs(_ url: URL) -> Bool { [scheme, scheme + plainSuffix].contains(url.scheme ?? "") }
    /// Whether `url` is an address from `address` for a playlist whose ads are cut.
    public static func skipsAds(_ url: URL) -> Bool { [adScheme, adScheme + plainSuffix].contains(url.scheme ?? "") }

    nonisolated(unsafe) private static var segmentNames: [String: [Int: String]] = [:]
    private static let hostsKey = "liveRepairHosts"

    /// Remembers that the playlists of `url`'s server contradicted themselves between reloads, so that its
    /// streams open through the loader from now on (`contradicts`).
    public static func noteContradiction(_ url: URL?) {
        guard let url, url.scheme == "https", let host = url.host()?.lowercased() else { return }
        var hosts = UserDefaults.standard.stringArray(forKey: hostsKey) ?? []
        guard !hosts.contains(host) else { return }
        hosts.append(host)
        UserDefaults.standard.set(Array(hosts.suffix(32)), forKey: hostsKey)
    }

    /// Whether a playlist of `url`'s server has contradicted itself before.
    static func contradicts(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host()?.lowercased() else { return false }
        return UserDefaults.standard.stringArray(forKey: hostsKey)?.contains(host) ?? false
    }

    /// A live media playlist whose segments keep the address they first had. Some relays sign every segment
    /// address anew in each reload of the playlist; AVPlayer takes a changed address for the same
    /// MEDIA-SEQUENCE as a contradiction and stops (-12312, "Media Entry URL not match previous playlist").
    /// `playlist` names the playlist across its reloads.
    static func steady(_ text: String, playlist: String) -> String {
        guard !text.contains("#EXT-X-STREAM-INF"), !text.contains("#EXT-X-ENDLIST") else { return text }
        var lines = text.components(separatedBy: "\n")
        let sequenceTag = "#EXT-X-MEDIA-SEQUENCE:"
        // Without a readable sequence there is nothing to keep steady against: every reload would
        // count from 0 again, so each new window's segments would be forced back to the first
        // window's addresses and playback would freeze once that window had played. Hand the
        // playlist over as the server wrote it, and forget any addresses remembered for it.
        guard let first = lines.first(where: { $0.hasPrefix(sequenceTag) })
            .flatMap({ Int($0.dropFirst(sequenceTag.count).trimmingCharacters(in: .whitespaces)) }),
              first >= 0 else {
            lock.withLock { segmentNames[playlist] = nil }
            return text
        }
        return lock.withLock {
            if segmentNames[playlist] == nil, segmentNames.count >= 16 { segmentNames.removeAll() }
            var names = segmentNames[playlist] ?? [:]
            // A stream that started over counts from a low number again: its old addresses are another stream's.
            if let lowest = names.keys.min(), first < lowest { names.removeAll() }
            names = names.filter { $0.key >= first }
            var number = first
            for index in lines.indices {
                let value = lines[index].trimmingCharacters(in: .whitespaces)
                guard !value.isEmpty, !value.hasPrefix("#") else { continue }
                if let known = names[number] { lines[index] = known } else { names[number] = value }
                number += 1
            }
            segmentNames[playlist] = names
            return lines.joined(separator: "\n")
        }
    }

    /// A playlist with absolute addresses (other playlists back through this scheme, segments and keys
    /// to the CDN) and without a discontinuity before the stream's first segment. `headers` are the
    /// ones this playlist was opened with; a master's variant playlists inherit them, since headers
    /// are remembered per playlist and a variant is a different address from its master.
    static func rewrite(_ text: String, origin: URL, skipsAds: Bool = false, headers: [String: String]? = nil) -> String {
        let master = text.contains("#EXT-X-STREAM-INF")
        var text = text
        if skipsAds, !master, let cleaned = AdSkip.clean(text, origin: origin) {
            Diagnostics.shared.record(.info, "player", "ads removed runs=\(cleaned.runs) seconds=\(Int(cleaned.seconds)) host=\(cleaned.host)")
            text = cleaned.text
        }
        func resolve(_ value: String) -> String {
            guard let url = URL(string: value, relativeTo: origin)?.absoluteURL else { return value }
            guard master else { return url.absoluteString }
            // No headers to inherit leaves a variant's own remembered headers alone.
            let inherited = headers ?? self.headers(for: origin)
            return address(url, headers: inherited.isEmpty ? nil : inherited, skipsAds: skipsAds).absoluteString
        }
        let lines = text.components(separatedBy: .newlines)
        let firstSegment = lines.firstIndex { $0.hasPrefix("#EXTINF") } ?? lines.endIndex
        let sequenceTag = "#EXT-X-MEDIA-SEQUENCE:"
        let sequence = lines.first { $0.hasPrefix(sequenceTag) }.flatMap { Int($0.dropFirst(sequenceTag.count).trimmingCharacters(in: .whitespaces)) } ?? 0
        return lines.indices.compactMap { index -> String? in
            let line = lines[index]
            let value = line.trimmingCharacters(in: .whitespaces)
            if value.isEmpty { return line }
            if value == "#EXT-X-DISCONTINUITY", sequence == 0, index < firstSegment { return nil }
            if !value.hasPrefix("#") { return resolve(value) }
            guard let match = line.firstMatch(of: /URI="([^"]+)"/) else { return line }
            return line.replacingCharacters(in: match.1.startIndex..<match.1.endIndex, with: resolve(String(match.1)))
        }.joined(separator: "\n")
    }
}

/// Answers AVPlayer's requests for `tvbox-live-repair://` playlists from the server. Requests stay on
/// one serial queue; the download re-enters it to respond, so a cancelled request gets nothing late.
private final class RepairedPlaylistLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    static let shared = RepairedPlaylistLoader()
    let queue = DispatchQueue(label: "tvbox.live.playlists")
    private var pending: [ObjectIdentifier: (request: AVAssetResourceLoadingRequest, task: Task<Void, Never>)] = [:]

    func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard let url = request.request.url, let upstream = LiveRepair.upstream(url) else { return false }
        // A master trimmed to one variant, made in memory (`LiveVariantSound`).
        if let made = LiveVariantSound.text(for: url) {
            request.dataRequest?.respond(with: Data(made.utf8))
            request.finishLoading()
            return true
        }
        let id = ObjectIdentifier(request)
        let task = Task { [weak self] in
            let result: Result<Data, Error>
            do {
                var fetch = URLRequest(url: upstream, timeoutInterval: 15)
                let headers = LiveRepair.headers(for: upstream)
                headers.forEach { fetch.setValue($1, forHTTPHeaderField: $0) }
                // A playlist, bounded as the proxy bounds one (`HLSProxy.playlistLimit`): a live address
                // answering with a stream or a file instead would otherwise be read whole.
                let (data, response) = try await BoundedHTTPData.load(fetch, session: .shared,
                                                                      maximumBytes: HLSProxy.playlistLimit)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(status) else { throw TVError.http(status) }
                // The headers travel with the playlist, not with wherever it redirected to:
                // a master's variants are fetched with the headers the master was opened with.
                let playlist = LiveRepair.rewrite(String(decoding: data, as: UTF8.self), origin: response.url ?? upstream,
                                                  skipsAds: LiveRepair.skipsAds(url), headers: headers)
                result = .success(Data((LiveRepair.repairs(url) ? LiveRepair.steady(playlist, playlist: url.absoluteString) : playlist).utf8))
            } catch {
                if !(error is CancellationError) { Diagnostics.shared.record(.warning, "live", "repaired playlist host=\(upstream.host() ?? "-") \(error.localizedDescription)") }
                result = .failure(error)
            }
            self?.queue.async { [weak self] in
                guard let self, let request = self.pending.removeValue(forKey: id)?.request, !request.isCancelled else { return }
                switch result {
                case .success(let data): request.dataRequest?.respond(with: data); request.finishLoading()
                case .failure(let error): request.finishLoading(with: error)
                }
            }
        }
        pending[id] = (request, task)
        return true
    }
    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        pending.removeValue(forKey: ObjectIdentifier(request))?.task.cancel()
    }
}
