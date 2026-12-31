import Foundation
import Network
import Observation

/// The subscription's `doh` provider the viewer picked (#3661), in force for the requests the app makes itself.
///
/// iOS gives an app no per-request DNS hook, and resolving a name by hand to send the request to its address breaks
/// TLS (the certificate and SNI are for the name). Network.framework instead lets a process require encrypted name
/// resolution on its default privacy context, naming a DNS-over-HTTPS server to use for it. URLSession resolves through
/// that context, so every request of the app's own — source APIs, scripts' and plugins' fetches through the app, the
/// subscription's refreshes, the HLS proxy's upstream — asks the chosen provider, and TLS is still checked against the
/// real name. AVPlayer loads media in a system process and WebKit in its own, so they keep the system's DNS; so do the
/// Java, Node and Python hosts, which open their own sockets.
///
/// Required encryption is strict: with the provider unreachable, names don't resolve at all. So a provider is only put
/// in force once it has answered a query, and it is off by default, as in TVBox players, where the configuration's
/// list is only what the viewer may choose from. A VPN's or a DNS profile's own resolver still wins over it.
@MainActor @Observable public final class EncryptedDNS {
    public static let shared = EncryptedDNS()
    public static let choiceKey = "dohProvider"

    public enum State: Equatable, Sendable {
        /// System DNS: nothing chosen, or the choice isn't in the current subscription's list.
        case off
        /// Asking the chosen provider a first question before relying on it.
        case checking(DohProvider)
        case on(DohProvider)
        /// The chosen provider didn't answer; system DNS stays in use.
        case unreachable(DohProvider)
    }

    public private(set) var state: State = .off
    /// The chosen provider's address, kept across launches. Nil for system DNS.
    public private(set) var choice: String?
    /// The providers of the current subscription that can be used: DNS-over-HTTPS needs an https address.
    public private(set) var providers: [DohProvider] = []

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let probe: @Sendable (DohProvider) async -> Bool
    @ObservationIgnored private let apply: @MainActor (DohProvider?) -> Void
    @ObservationIgnored private var applied: DohProvider?
    @ObservationIgnored private var task: Task<Void, Never>?

    public init(defaults: UserDefaults = .standard,
                probe: @escaping @Sendable (DohProvider) async -> Bool = { await DohQuery.answers($0) },
                apply: @escaping @MainActor (DohProvider?) -> Void = EncryptedDNS.applyToProcess) {
        self.defaults = defaults; self.probe = probe; self.apply = apply
        choice = defaults.string(forKey: Self.choiceKey)
    }

    /// The merged subscription changed: its list is what may be chosen from now on.
    public func update(_ providers: [DohProvider]) {
        let usable = providers.filter { URL(string: $0.url)?.scheme == "https" }
        // The subscription is rebuilt often; the same list changes nothing.
        guard usable != self.providers else { return }
        self.providers = usable
        reconcile()
    }

    /// The viewer picked a provider by its address, or nil for system DNS.
    public func choose(_ address: String?) {
        choice = address
        if let address { defaults.set(address, forKey: Self.choiceKey) } else { defaults.removeObject(forKey: Self.choiceKey) }
        reconcile()
    }

    /// Asks the chosen provider again, after it didn't answer.
    public func retry() { applied = nil; reconcile() }

    /// Lets a caller wait for the current check, for tests.
    func settled() async { await task?.value }

    private func wanted(in providers: [DohProvider]) -> DohProvider? {
        guard let choice else { return nil }
        return providers.first { $0.url == choice }
    }

    private func reconcile() {
        task?.cancel(); task = nil
        guard let wanted = wanted(in: providers) else {
            if applied != nil { apply(nil); applied = nil }
            state = .off
            return
        }
        if applied == wanted { state = .on(wanted); return }
        state = .checking(wanted)
        task = Task { [probe] in
            let answered = await probe(wanted)
            guard !Task.isCancelled else { return }
            if answered {
                self.apply(wanted); self.applied = wanted; self.state = .on(wanted)
            } else {
                // A provider that doesn't answer would leave no name resolving: system DNS stays.
                if self.applied != nil { self.apply(nil); self.applied = nil }
                self.state = .unreachable(wanted)
            }
            self.task = nil
        }
    }

    /// Puts `provider` in force for the whole process, or gives resolution back to the system.
    public static func applyToProcess(_ provider: DohProvider?) {
        let context = NWParameters.PrivacyContext.default
        if let provider, let url = URL(string: provider.url) {
            let port = NWEndpoint.Port(rawValue: UInt16(url.port ?? 443)) ?? .https
            // The provider's own addresses, when the configuration gives them, reach it without resolving its name first.
            let addresses = provider.ips.map { NWEndpoint.hostPort(host: NWEndpoint.Host($0), port: port) }
            context.requireEncryptedNameResolution(true, fallbackResolver: .https(url, serverAddresses: addresses))
        } else {
            context.requireEncryptedNameResolution(false, fallbackResolver: nil)
        }
        // Answers cached under the previous resolver would outlive the switch.
        context.flushCache()
    }
}

/// The one question asked of a DNS-over-HTTPS provider before relying on it (RFC 8484).
public enum DohQuery {
    /// A DNS query, in wire format, for the A records of `name`. ID 0, as RFC 8484 asks, so caches can share answers.
    public static func message(for name: String) -> Data {
        var data = Data([0, 0, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0])
        for label in name.split(separator: ".") {
            let bytes = Array(label.utf8.prefix(63))
            data.append(UInt8(bytes.count)); data.append(contentsOf: bytes)
        }
        data.append(contentsOf: [0, 0, 1, 0, 1])
        return data
    }

    /// The provider's GET request for `name`: the query base64url-encoded, without padding, in `dns`.
    public static func request(_ provider: DohProvider, name: String = "www.apple.com", timeout: TimeInterval = 6) -> URLRequest? {
        guard var components = URLComponents(string: provider.url) else { return nil }
        let encoded = message(for: name).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "dns", value: encoded)]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("application/dns-message", forHTTPHeaderField: "Accept")
        return request
    }

    /// Whether `data` is a DNS response to that query: the response bit set and no server failure. A name that doesn't
    /// exist still means the provider answers.
    public static func isAnswer(_ data: Data) -> Bool {
        guard data.count >= 12, data[data.startIndex] == 0, data[data.startIndex + 1] == 0 else { return false }
        let flags = data[data.startIndex + 2], code = data[data.startIndex + 3] & 0x0F
        return flags & 0x80 != 0 && (code == 0 || code == 3)
    }

    /// Asks `provider` the question; true once it answers as a DNS server.
    public static func answers(_ provider: DohProvider) async -> Bool {
        guard let request = request(provider) else { return false }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await BoundedHTTPData.load(request, session: session, maximumBytes: 1_000_000),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return false }
        return isAnswer(data)
    }
}
