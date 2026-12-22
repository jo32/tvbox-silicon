import Foundation

/// Which sites' Cloudflare check windows the viewer muted (#6118). A site whose check window the viewer closed twice
/// within a few minutes is offered a mute (10 minutes, an hour, or not at all); while muted, its checks fail out of
/// sight instead of coming forward. Per site: every other site's check still comes forward as before. Kept in memory
/// only, so a relaunch shows every check again.
public struct CloudflareCheckMutes: Sendable {
    /// How close together two closed windows for one site must be to offer the mute.
    public static let span: TimeInterval = 5 * 60
    /// Closed windows within `span` that offer the mute.
    public static let closesBeforeOffer = 2
    /// The mutes offered: 10 minutes and an hour.
    public static let durations: [TimeInterval] = [10 * 60, 60 * 60]

    private var closes: [String: [Date]] = [:]
    private var mutedUntil: [String: Date] = [:]

    public init() {}

    /// The site a check's host belongs to: lowercased, without a leading `www.`.
    public static func site(_ host: String) -> String {
        let host = host.lowercased()
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The viewer closed the site's check window. True when that makes `closesBeforeOffer` within `span`: offer the
    /// mute now. The count starts again after an offer, so choosing not to mute asks again only after two more closes.
    public mutating func closed(_ host: String, at now: Date = Date()) -> Bool {
        let site = Self.site(host)
        guard !site.isEmpty, !isMuted(site, at: now) else { return false }
        var recent = (closes[site] ?? []).filter { now.timeIntervalSince($0) < Self.span }
        recent.append(now)
        guard recent.count >= Self.closesBeforeOffer else { closes[site] = recent; return false }
        closes[site] = nil
        return true
    }

    /// Keeps the site's check windows hidden for `duration` from `now`.
    public mutating func mute(_ host: String, for duration: TimeInterval, from now: Date = Date()) {
        let site = Self.site(host)
        guard !site.isEmpty, duration > 0 else { return }
        mutedUntil[site] = now.addingTimeInterval(duration)
    }

    /// Whether the site's check windows stay hidden at `now`.
    public func isMuted(_ host: String, at now: Date = Date()) -> Bool {
        mutedUntil[Self.site(host)].map { now < $0 } ?? false
    }
}

/// Whether Cloudflare check windows may come forward at all: a switch in Settings, on unless the viewer turns it off.
/// Off, every site's check still gets its chance to pass out of sight, and one that wants the viewer fails there.
public enum CloudflareCheckWindows {
    public static let key = "cloudflare.showsChecks"
    public static var shown: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
}
