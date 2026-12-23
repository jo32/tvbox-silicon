import Foundation

/// Stops a certificate rescue that cannot succeed instead of reopening the same origin over and over.
///
/// `PlaybackRescue` trusts only the certificate of the origin host; the hosts named by its playlist are still
/// checked by the system. When a rescued stream fails with a certificate error
/// (`NSURLErrorDomain -1200...-1204`, `kCFErrorDomainCFNetwork`, or HLS proxy HTTP 495), the media behind the
/// origin is untrustworthy. Reopening the origin asks AVPlayer to refuse that host again and then starts the
/// same rescue again, producing a log storm of `rescue trouble=tls`, `rescue failed rung=...` and
/// `media host=... -1202`. The TLS check is never bypassed: the failure is reported to the viewer instead.
public enum RescueTLSFailure {
    public enum Decision: Equatable, Sendable {
        /// Continue the normal retry rungs (loopback, HLG, format, origin reopening).
        case continueRungs
        /// Stop the rescue, close its relay, and report the certificate failure to the viewer.
        case stopAndReport
    }

    public static func decide(rung: String?, trouble: PlaybackRescue.Trouble?) -> Decision {
        guard rung != nil, trouble == .insecure else { return .continueRungs }
        return .stopAndReport
    }
}

/// Remembers origin hosts whose certificate was refused during a rescue, for the lifetime of the app process.
/// Automatic line switches that come back to the same host must not trust its certificate again; other hosts,
/// and non-TLS rescues (ignored byte ranges), are unaffected.
public final class RescueTLSFailureMemory: @unchecked Sendable {
    public static let shared = RescueTLSFailureMemory()

    private let lock = NSLock()
    private var refusedHosts: Set<String> = []

    public init() {}

    public func shouldRescue(host: String) -> Bool {
        let key = host.lowercased()
        guard !key.isEmpty else { return true }
        return lock.withLock { !refusedHosts.contains(key) }
    }

    public func noteCertificateFailure(host: String) {
        let key = host.lowercased()
        guard !key.isEmpty else { return }
        lock.withLock { refusedHosts.insert(key) }
    }

    public func reset() {
        lock.withLock { refusedHosts.removeAll() }
    }
}
