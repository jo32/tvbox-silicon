import Foundation
import Network

/// Connect Agents from any network without Yingxia's relay (Docs/agent.md "Other agents"): a Cloudflare Quick Tunnel, as
/// `cloudflared tunnel --url` makes one. The app asks trycloudflare.com for an address, dials Cloudflare and answers the
/// requests that come back down that connection (`AgentTunnelLink`). Free and without an account, but Cloudflare means it
/// for testing and promises nothing, and a new address can take minutes to work: it is kept for as long as it does.
/// Written after cloudflared (github.com/cloudflare/cloudflared, Apache License 2.0).
@MainActor public final class AgentTunnel {
    /// What Cloudflare gave for one tunnel. Whoever has it can take the tunnel over.
    struct Pass: Codable, Sendable {
        var id: String, hostname: String, account_tag: String
        /// Base64 in the answer.
        var secret: Data
        /// Ours: when it was made, and whether its address was ever in the DNS.
        var made: Date?, wasThere: Bool?
    }

    public private(set) var state = AgentRelay.State.off { didSet { if state != oldValue { onChange?() } } }
    /// Where agents find this app.
    public var address: String? { pass.map { "https://\($0.hostname)/mcp" } }
    /// How far it is. Waiting is in minutes since the address was made.
    public enum Step: Equatable, Sendable { case asking, dialing, waiting(Int), checking, failed(String) }
    /// Nil once connected, and when off.
    public private(set) var step: Step? { didSet { if step != oldValue { onChange?() } } }
    public var onChange: (() -> Void)?

    private let save: (Data?) -> Void
    private let answer: @MainActor (AgentHTTPRequest) async -> AgentHTTPReply
    private var pass: Pass? { didSet { save(pass.flatMap { try? JSONEncoder().encode($0) }); onChange?() } }
    private var running: Task<Void, Never>?
    private var watch: NWPathMonitor?
    private var known: NWPath?
    private var link: AgentTunnelLink?
    private var pause: Task<Void, Never>?

    /// `kept` and `save`: the last tunnel, so that its address can outlive the app.
    public init(kept: Data?, save: @escaping (Data?) -> Void, answer: @escaping @MainActor (AgentHTTPRequest) async -> AgentHTTPReply) {
        self.save = save; self.answer = answer
        pass = kept.flatMap { try? JSONDecoder().decode(Pass.self, from: $0) }
    }

    public func start() {
        guard running == nil else { return }
        state = .connecting
        let watch = NWPathMonitor()
        known = nil
        watch.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self, self.watch === watch else { return }
                let last = self.known
                self.known = path
                guard let before = last, before != path, path.status == .satisfied else { return }
                self.pause?.cancel()
                if before.availableInterfaces.first != path.availableInterfaces.first { self.link?.close() }
            }
        }
        watch.start(queue: .global(qos: .utility))
        self.watch = watch
        running = Task { [weak self] in
            var tries = 0
            while !Task.isCancelled {
                guard let talked = await self?.connect(), !Task.isCancelled else { return }
                tries = talked ? 0 : min(tries + 1, 6)
                guard let self else { return }
                self.state = .connecting
                let seconds = Double(1 << tries) * .random(in: 0.8...1.2)
                let wait = Task { _ = try? await Task.sleep(for: .seconds(seconds)) }
                self.pause = wait
                await wait.value
            }
        }
    }

    public func stop() {
        running?.cancel(); running = nil
        watch?.cancel(); watch = nil
        pause?.cancel(); pause = nil
        link?.close(); link = nil
        state = .off
        step = nil
    }

    /// One connection, until it ends; whether it was ever up.
    private func connect() async -> Bool {
        do {
            if pass == nil {
                step = .asking
                var made = try await Self.ask()
                guard !Task.isCancelled else { return false }
                made.made = Date()
                pass = made
            }
            guard let pass else { return false }
            step = .dialing
            let link = AgentTunnelLink(pass: pass) { [weak self] in await self?.answer($0) ?? AgentHTTPReply(status: 503) }
            self.link = link
            var talked = false, look: Task<Void, Never>?
            defer { look?.cancel(); link.close() }
            for try await _ in link.run() {
                guard self.link === link, !Task.isCancelled else { return talked }
                talked = true
                look = Task { [weak self] in await self?.waitForName(link) }
            }
            return talked
        } catch let refusal as AgentTunnelLink.Refusal {
            fail(refusal.why)
            // Another tunnel then.
            if !refusal.mayRetry { pass = nil }
            return false
        } catch {
            fail(error.localizedDescription)
            return false
        }
    }

    private func fail(_ why: String) {
        guard !Task.isCancelled, running != nil else { return }
        step = .failed(why)
        Diagnostics.shared.record(.warning, "assistant", "tunnel \(why)")
    }

    private struct Made: Decodable {
        struct Trouble: Decodable { let message: String }
        let success: Bool, result: Pass?, errors: [Trouble]?
    }

    static func ask() async throws -> Pass {
        var request = URLRequest(url: URL(string: "https://api.trycloudflare.com/tunnel")!, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard let made = try? JSONDecoder().decode(Made.self, from: data), made.success, let pass = made.result, UUID(uuidString: pass.id) != nil else {
            let words = (try? JSONDecoder().decode(Made.self, from: data))?.errors?.first?.message
            throw AgentTunnelLink.Refusal(why: words ?? "Cloudflare gave no tunnel (\(status))", mayRetry: true)
        }
        return pass
    }

    /// Connected once a request to the address arrives here. Cloudflare can take from seconds to 20 minutes to put a new
    /// address in the DNS (cloudflared issue 1835); another tunnel would only wait again.
    private func waitForName(_ link: AgentTunnelLink) async {
        let start = Date()
        var asked = 0, misses = 0
        while !Task.isCancelled, self.link === link, let hostname = pass?.hostname {
            var isThere = await Self.isNamed(hostname, asksGoogle: asked % 2 == 1)
            let isNamed = isThere == true
            // Only once it has a name: the system would remember that it had none.
            if isNamed { step = .checking; isThere = await Self.isReached(hostname) }
            guard !Task.isCancelled, self.link === link else { return }
            if isThere == true {
                if pass?.wasThere != true { pass?.wasThere = true }
                step = nil
                state = .connected
                Diagnostics.shared.record(.info, "assistant", "tunnel connected after \(Int(-start.timeIntervalSinceNow)) s")
                return
            }
            asked += 1
            if isThere == false { misses += 1 }
            // It worked once and doesn't any more, or never will.
            let isGone = pass?.wasThere == true ? start.timeIntervalSinceNow < -120 : (pass?.made ?? .distantPast).timeIntervalSinceNow < -2400
            if misses >= 9, isGone {
                fail("the address is gone")
                pass = nil
                return link.close()
            }
            if !isNamed { step = pass?.wasThere == true ? .checking : .waiting(Int(-(pass?.made ?? start).timeIntervalSinceNow / 60)) }
            try? await Task.sleep(for: .seconds(isNamed ? 3 : 10))
        }
    }

    /// Whether the address leads here: `AgentServer` turns away a request without a key. Nil when nobody answered.
    private static func isReached(_ hostname: String) async -> Bool? {
        guard let url = URL(string: "https://\(hostname)/mcp") else { return false }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        guard let (_, response) = try? await URLSession.shared.data(for: request), let answer = response as? HTTPURLResponse else { return nil }
        return answer.statusCode == 401 && answer.value(forHTTPHeaderField: "WWW-Authenticate") == "Bearer"
    }

    /// Asked over HTTPS: the system would remember a no.
    private static func isNamed(_ hostname: String, asksGoogle: Bool) async -> Bool? {
        struct Told: Decodable { let Status: Int }
        var request = URLRequest(url: URL(string: (asksGoogle ? "https://dns.google/resolve" : "https://1.1.1.1/dns-query") + "?type=A&name=" + hostname)!,
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("application/dns-json", forHTTPHeaderField: "Accept")
        guard let (data, _) = try? await URLSession.shared.data(for: request), let told = try? JSONDecoder().decode(Told.self, from: data) else { return nil }
        return told.Status == 0 ? true : told.Status == 3 ? false : nil
    }
}
