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
        /// An agent came in through it; and it took the place of one that agents may still have.
        var wasUsed: Bool?, isReplacement: Bool?
        /// Cloudflare has dropped it: another one is due.
        var isGone: Bool?
    }

    public private(set) var state = AgentRelay.State.off { didSet { if state != oldValue { onChange?() } } }
    /// Where agents find this app.
    public var address: String? { needsPass ? nil : pass.map { "https://\($0.hostname)/mcp" } }
    /// How far it is. Waiting is in minutes since the address was made.
    public enum Step: Equatable, Sendable { case asking, dialing, waiting(Int), checking, failed(String), resting(until: Date) }
    /// Nil once connected, and when off.
    public private(set) var step: Step? { didSet { if step != oldValue { onChange?() } } }
    public var onChange: (() -> Void)?
    /// Whether an agent has come in at this address.
    public var isUsed: Bool { pass?.wasUsed == true }
    /// Whether the address is another one than before, and no agent has used it yet.
    public var isNew: Bool { pass?.isReplacement == true && !isUsed }

    private let save: (Data?) -> Void
    private let answer: @MainActor (AgentHTTPRequest) async -> AgentHTTPReply
    private var pass: Pass? { didSet { save(pass.flatMap { try? JSONEncoder().encode($0) }); onChange?() } }
    private var running: Task<Void, Never>?
    private var watch: NWPathMonitor?
    private var known: NWPath?
    private var link: AgentTunnelLink?
    private var pause: Task<Void, Never>?
    /// How often in a row Cloudflare refused this tunnel.
    private var refusals = 0
    /// Cloudflare gives a network that asked too often no tunnels until then.
    private var restsUntil: Date?
    private let ask: () async throws -> Pass

    /// `kept` and `save`: the last tunnel, so that its address can outlive the app.
    public convenience init(kept: Data?, save: @escaping (Data?) -> Void, answer: @escaping @MainActor (AgentHTTPRequest) async -> AgentHTTPReply) {
        self.init(kept: kept, save: save, ask: Self.ask, answer: answer)
    }

    init(kept: Data?, save: @escaping (Data?) -> Void, ask: @escaping () async throws -> Pass,
         answer: @escaping @MainActor (AgentHTTPRequest) async -> AgentHTTPReply) {
        self.save = save; self.ask = ask; self.answer = answer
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
                if before.availableInterfaces.first != path.availableInterfaces.first {
                    self.restsUntil = nil
                    self.link?.close()
                }
                self.pause?.cancel()
            }
        }
        watch.start(queue: .global(qos: .utility))
        self.watch = watch
        running = Task { [weak self] in
            var tries = 0
            while !Task.isCancelled {
                guard let talked = await self?.connect(), !Task.isCancelled else { return }
                guard let self else { return }
                tries = talked ? 0 : min(tries + 1, 6)
                self.state = .connecting
                let seconds = max(Double(1 << tries) * .random(in: 0.8...1.2), self.needsPass ? self.restsUntil?.timeIntervalSinceNow ?? 0 : 0)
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
            if needsPass {
                if let restsUntil, restsUntil > Date() { step = .resting(until: restsUntil); return false }
                step = .asking
                var made = try await ask()
                guard !Task.isCancelled else { return false }
                made.made = Date()
                made.isReplacement = pass?.wasThere == true || pass?.isReplacement == true
                restsUntil = nil
                pass = made
            }
            guard let pass else { return false }
            step = .dialing
            let link = AgentTunnelLink(pass: pass) { [weak self] request in
                let reply = await self?.answer(request) ?? AgentHTTPReply(status: 503)
                if reply.status == 200 { await self?.used() }
                return reply
            }
            self.link = link
            var talked = false, look: Task<Void, Never>?
            defer { look?.cancel(); link.close() }
            for try await _ in link.run() {
                guard self.link === link, !Task.isCancelled else { return talked }
                talked = true
                refusals = 0
                look = Task { [weak self] in await self?.lookAfter(link) }
            }
            return talked
        } catch let refusal as AgentTunnelLink.Refusal {
            fail(refusal.why)
            if needsPass {
                if let seconds = refusal.after, !Task.isCancelled {
                    let until = Date().addingTimeInterval(seconds)
                    restsUntil = until
                    if running != nil { step = .resting(until: until) }
                }
            } else {
                // Another tunnel then.
                refusals += 1
                // Cloudflare forgets a tunnel soon after its app has left, and says so as if another try could help.
                if !refusal.mayRetry || refusal.why.contains("not found") || refusals >= 5 { replace() }
            }
            return false
        } catch {
            fail(error.localizedDescription)
            return false
        }
    }

    private func used() { if pass?.wasUsed != true { pass?.wasUsed = true } }

    /// The next connection gets another tunnel.
    private func replace() {
        refusals = 0
        pass?.isGone = true
    }
    private var needsPass: Bool { pass == nil || pass?.isGone == true }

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
        let (data, response) = try await BoundedHTTPData.load(request, session: URLSession.shared, maximumBytes: 2_000_000)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 429 {
            let seconds = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 600
            throw AgentTunnelLink.Refusal(why: "Cloudflare gives this network no more tunnels for now (429)", mayRetry: true, after: min(max(seconds, 60), 7200))
        }
        guard let made = try? JSONDecoder().decode(Made.self, from: data), made.success, let pass = made.result, UUID(uuidString: pass.id) != nil else {
            let words = (try? JSONDecoder().decode(Made.self, from: data))?.errors?.first?.message
            throw AgentTunnelLink.Refusal(why: words ?? "Cloudflare gave no tunnel (\(status))", mayRetry: true)
        }
        return pass
    }

    /// Connected once a request to the address arrives here, and only as long as one does: Cloudflare can drop an address
    /// while the connection stays. It can also take from seconds to 20 minutes to put a new one in the DNS (cloudflared
    /// issue 1835); another tunnel would only wait again.
    private func lookAfter(_ link: AgentTunnelLink) async {
        var health = AgentTunnelHealth(), asked = 0
        while !Task.isCancelled, self.link === link, let pass {
            let isNamed = await Self.isNamed(pass.hostname, asksGoogle: asked % 2 == 1)
            // Not before it has a name: the system would remember that it had none. Where neither can be asked, it is tried.
            let isThere = isNamed == false ? false : await Self.isReached(pass.hostname)
            guard !Task.isCancelled, self.link === link else { return }
            asked += 1
            switch health.take(isThere, wasThere: pass.wasThere == true, made: pass.made ?? .distantPast) {
            case .fine:
                if pass.wasThere != true { self.pass?.wasThere = true }
                step = nil
                if state != .connected {
                    state = .connected
                    Diagnostics.shared.record(.info, "assistant", "tunnel connected")
                }
                try? await Task.sleep(for: .seconds(300))
                continue
            case .gone:
                fail("the address is gone")
                state = .connecting
                replace()
                return link.close()
            case .lost: state = .connecting
            case .unsure: break
            }
            if state != .connected { step = isNamed != false || pass.wasThere == true ? .checking : .waiting(Int(-(pass.made ?? Date()).timeIntervalSinceNow / 60)) }
            try? await Task.sleep(for: .seconds(isNamed == true ? 3 : 10))
        }
    }

    /// Whether the address leads here: `AgentServer` turns away a request without a key. Nil when nobody answered.
    private static func isReached(_ hostname: String) async -> Bool? {
        guard let url = URL(string: "https://\(hostname)/mcp") else { return false }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        guard let (_, response) = try? await BoundedHTTPData.load(request, session: URLSession.shared, maximumBytes: 2_000_000), let answer = response as? HTTPURLResponse else { return nil }
        return answer.statusCode == 401 && answer.value(forHTTPHeaderField: "WWW-Authenticate") == "Bearer"
    }

    /// Asked over HTTPS: the system would remember a no.
    private static func isNamed(_ hostname: String, asksGoogle: Bool) async -> Bool? {
        struct Told: Decodable { let Status: Int }
        var request = URLRequest(url: URL(string: (asksGoogle ? "https://dns.google/resolve" : "https://1.1.1.1/dns-query") + "?type=A&name=" + hostname)!,
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("application/dns-json", forHTTPHeaderField: "Accept")
        guard let (data, _) = try? await BoundedHTTPData.load(request, session: URLSession.shared, maximumBytes: 2_000_000), let told = try? JSONDecoder().decode(Told.self, from: data) else { return nil }
        return told.Status == 0 ? true : told.Status == 3 ? false : nil
    }
}

/// What the checks of a tunnel's address say, one after another.
struct AgentTunnelHealth {
    enum Verdict { case fine, unsure, lost, gone }
    private var misses = 0
    private var since: Date?

    /// `isThere`: whether a request arrived; nil when that couldn't be found out, as without a network.
    mutating func take(_ isThere: Bool?, wasThere: Bool, made: Date, now: Date = Date()) -> Verdict {
        if isThere == true { self = AgentTunnelHealth(); return .fine }
        guard isThere == false else { return .unsure }
        let start = since ?? now
        since = start
        misses += 1
        // One that worked is given up after two minutes without it; one that never did, 40 after it was made.
        if misses >= 9, now.timeIntervalSince(wasThere ? start : made) >= (wasThere ? 120 : 2400) { return .gone }
        return misses >= 2 ? .lost : .unsure
    }
}
