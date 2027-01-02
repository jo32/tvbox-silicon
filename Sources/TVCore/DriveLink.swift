import Foundation

/// The drive file behind a source's address, for the app to stream itself on several connections (`CloudStreams`)
/// instead of through the plugin's own proxy.
public struct DriveLink: Sendable {
    public let source: CloudStreams.Source
    /// The connections it is read on, when fewer than usual.
    public let parallel: Int?
    /// What it was found by, for the log.
    public let note: String
    public let refresh: @Sendable () async -> CloudStreams.Source?

    /// Nil for an address that is not a plugin's proxy, or whose proxy doesn't reveal the drive's link.
    public static func find(_ address: URL, headers: [String: String]) async -> DriveLink? {
        // A source that wraps its CDN link in its own Go proxy says it is read on several connections (`thread`), and
        // through one the drive sent 0.1 MB/s (#10081). That link streams like any other drive file; every other link
        // keeps `Remux.httpSource`'s one connection.
        if let thread = await EmbeddedJarHost.shared.revealedDirect(address) {
            guard let direct = await EmbeddedJarHost.probeDirect(address, headers: headers) else { return nil }
            return DriveLink(source: direct, parallel: thread < CloudStreams.usualConnections ? thread : nil, note: "cloud revealed direct thread=\(thread)") {
                await EmbeddedJarHost.probeDirect(address, headers: headers)
            }
        }
        if let media = await EmbeddedJarHost.shared.directMedia(address) {
            return DriveLink(source: media, parallel: nil, note: "cloud direct") { await EmbeddedJarHost.shared.directMedia(address) }
        }
        guard let media = await CatPawOpen.proxiedMedia(address, headers: headers) else { return nil }
        // A drive file whose link the bundle's proxy reveals streams straight from the drive, like the plugins'
        // (above): through the bundle, a 4K file filled the heap of the phone's Node until it stopped (#530).
        if let direct = await CatPawOpen.directMedia(media) {
            return DriveLink(source: direct, parallel: nil, note: "catpaw direct") { await CatPawOpen.renewedDirectMedia(media) }
        }
        // Otherwise the bundle's proxy plays as the source returned it: it downloads with the threads and pieces its
        // config set for the drive. Read again in the app's own chunks on top, it fell to 2.6 MB/s (#7455).
        Diagnostics.shared.record(.info, "player", "catpaw stream as returned length=\(media.length)")
        return nil
    }
}
