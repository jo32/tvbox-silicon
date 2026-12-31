import Foundation

/// One subscription Global Search keeps to for a while (#10843), started from that subscription's page. Sources to
/// Search is left as it is.
public struct SubscriptionSearchScope: Equatable, Sendable {
    public let origin: URL
    public let title: String

    public init(origin: URL, title: String) { self.origin = origin; self.title = title }

    /// The same sources the subscription's group on the Sources page gathers (`SourceGroups.make`).
    public func contains(_ site: Site) -> Bool { !site.isBuiltIn && site.provenance?.origin == origin }
}
