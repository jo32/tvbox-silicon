import Foundation
import CryptoKit
#if canImport(WebKit) && !os(tvOS)
import WebKit
#endif

/// Which of a sign-in page's cookies belong to the source (#7503). The page is often on
/// `www.` while the account API the source calls lives on `api.` of the same site, and the
/// session cookie is set for that host: keeping only cookies for the page's own host dropped
/// it, so the source's requests went out as a guest and the API answered 401. Cookies are
/// kept for the page's registrable domain, the same grouping the engine's cookie store uses.
public enum NovelSignInCookies {
    public static func applies(cookieDomain: String, pageHost: String) -> Bool {
        let domain = cookieDomain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let host = pageHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !domain.isEmpty, !host.isEmpty else { return false }
        if host == domain || host.hasSuffix("." + domain) { return true }
        return registrable(domain) == registrable(host)
    }

    /// The last two labels, or three under a second-level suffix like `com.cn` — mirroring the
    /// engine's `subDomain`, so a cookie kept here is found where the engine looks for it. An
    /// address or a single label is its own domain.
    static func registrable(_ host: String) -> String {
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count > 2, labels.contains(where: { Int($0) == nil }) else { return host }
        let secondLevel: Set<String> = ["com", "net", "org", "gov", "edu", "ac", "co"]
        let count = secondLevel.contains(labels[labels.count - 2]) && labels[labels.count - 1].count == 2 ? 3 : 2
        return labels.suffix(count).joined(separator: ".")
    }
}

/// Runs Legado book sources (github.com/LegadoTeam/legado) in-process on QuickJS, with Legado's rule engine
/// ported to ScriptAssets/legado/engine.js. Requests are synchronous inside a runtime, as in Legado's Rhino
/// scripts, so a runtime answers one call at a time.
///
/// Two kinds of runtime: a pool of up to `poolSize` shared ones that switch source with `__legado.load` for
/// searching and exploring (a search fans out over hundreds of sources), and one kept runtime per source for
/// reading a book (details, table of contents, chapters). Sources keep their variables and cookies in
/// NovelStore and NovelHTTP, whichever runtime runs them.
public actor NovelRuntime {
    public static let shared = NovelRuntime()
    /// What the engine's requests say they are (engine.js `UA`): a phone's browser.
    public static let userAgent = "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36"
    /// Shared runtimes for searching: as many as the JavaScript search lane allows (the width set for Global
    /// Search, default 20 and up to 30). Runtimes are booted lazily, so a narrow search still opens only the
    /// lanes it needs. A source spends its search waiting on its site, so the extra lanes overlap network time.
    static let poolSize = SearchWidths.maximum
    /// Runtimes kept for reading, one per source.
    static let keptSessions = 6
    /// How long one source may take to search; many sources in public lists are dead.
    static let searchBudget = 15.0

    final class Session: @unchecked Sendable {
        let script: ScriptSession
        /// The loaded source's key and revision.
        var key = "", revision = ""
        var used = Date()
        /// Reading calls under way in it (read and written on the actor), and whether it closes once they are done.
        var calls = 0, retired = false
        init(script: ScriptSession) { self.script = script }
    }
    private var reading: [String: Session] = [:]
    private var readingBusy: [String: Task<Session, Error>] = [:]
    /// The source whose sign-in waits for its page.
    private var signingIn: String?
    private var idle: [Session] = []
    private var pooled = 0
    private var waiting: [(id: UUID, continuation: CheckedContinuation<Session?, Error>)] = []
    private var trimming: Task<Void, Never>?

    // MARK: The API

    public func search(_ source: NovelSource, keyword: String, page: Int) async throws -> [NovelBook] {
        try decode([NovelBook].self, try await pooledCall(source, "search", [keyword, page], budget: Self.searchBudget))
    }

    public func exploreKinds(_ source: NovelSource) async throws -> [NovelExploreKind] {
        try decode([NovelExploreKind].self, try await pooledCall(source, "exploreKinds", [], budget: 20))
    }

    public func explore(_ source: NovelSource, url: String, page: Int) async throws -> [NovelBook] {
        try decode([NovelBook].self, try await pooledCall(source, "explore", [url, page], budget: 25))
    }

    /// The book's page read: intro, cover, kind, the table of contents' address, and so on.
    public func details(_ source: NovelSource, book: NovelBook) async throws -> NovelBook {
        var filled = try decode(NovelBook.self, try await readingCall(source, "info", [Self.object(book)], budget: 30))
        filled.sourceKey = source.key
        return filled
    }

    /// The table of contents (reads the book's page first when its `tocURL` isn't known yet).
    public func chapters(_ source: NovelSource, book: NovelBook, fresh: Bool = false) async throws -> [NovelChapter] {
        let value = try await readingCall(source, "toc", [Self.object(book), fresh], budget: 90) as? [String: Any]
        return try decode([NovelChapter].self, value?["chapters"])
    }

    /// A chapter's text. `next` is the following chapter (not a volume heading), which tells a source whose
    /// chapters run over several pages where this one ends.
    public func content(_ source: NovelSource, book: NovelBook, chapter: NovelChapter, next: NovelChapter?) async throws -> NovelContent {
        try await content(source, book: book, chapter: chapter, next: next, pooled: false)
    }

    /// A chapter's text for a whole-book download, run in a pooled runtime instead of the source's one
    /// reading runtime: that one answers a single call at a time, so chapters fetched through it queue
    /// however many the download asks for at once. The pooled runtimes are the search lanes; a source's
    /// variables and cookies live in NovelStore and NovelHTTP, not in a runtime, so the same source
    /// loaded into a lane reads the same chapter. Reading itself stays on the reading runtime, which
    /// keeps whatever state a sign-in left there.
    public func downloadContent(_ source: NovelSource, book: NovelBook, chapter: NovelChapter, next: NovelChapter?) async throws -> NovelContent {
        try await content(source, book: book, chapter: chapter, next: next, pooled: true)
    }

    private func content(_ source: NovelSource, book: NovelBook, chapter: NovelChapter, next: NovelChapter?, pooled: Bool) async throws -> NovelContent {
        let arguments: [Any] = [Self.object(book), Self.object(chapter), next.map(Self.object) ?? NSNull()]
        let value = try await (pooled ? pooledCall(source, "content", arguments, budget: 45)
                                      : readingCall(source, "content", arguments, budget: 45)) as? [String: Any]
        let content = try decode(NovelContent.self, value)
        // Illustrations (#3584): only web addresses are fetched, and a marker without its picture is dropped
        // rather than shown as a stray private-use character.
        let listed = content.images ?? []
        var images: [NovelContentImage] = [], seen = 0
        let paragraphs = content.paragraphs.filter { paragraph in
            guard NovelContent.isImageMarker(paragraph) else { return true }
            defer { seen += 1 }
            guard listed.indices.contains(seen), let address = NovelLibrary.pictureURL(listed[seen]) else { return false }
            var image = listed[seen]
            // Named by its address: the same picture is kept once, and no two pictures share a file.
            image.file = "web-" + PluginChecksum.sha256(Data(address.absoluteString.utf8)).prefix(32)
            images.append(image)
            return true
        }
        return NovelContent(title: content.title.isEmpty ? chapter.title : content.title,
                            paragraphs: paragraphs, images: images.isEmpty ? nil : images)
    }

    /// Where an audio source's chapter plays from (#1130): the sound's address and the headers it wants.
    public func audio(_ source: NovelSource, book: NovelBook, chapter: NovelChapter) async throws -> NovelAudio {
        try decode(NovelAudio.self, try await readingCall(source, "audio", [Self.object(book), Self.object(chapter)], budget: 45))
    }

    // MARK: Signing in (Legado's SourceLoginDialog), in the source's reading runtime

    public func signInForm(_ source: NovelSource) async throws -> NovelSignInForm {
        try decode(NovelSignInForm.self, try await readingCall(source, "loginForm", [], budget: 30))
    }

    /// Keeps the form's values as the source's login info and runs its login script.
    public func signIn(_ source: NovelSource, values: [String: String]) async throws -> NovelSignInOutcome {
        try await signInStep(source, "login", [values])
    }

    /// A form button's script, with the form's values.
    public func signInAction(_ source: NovelSource, values: [String: String], action: String) async throws -> NovelSignInOutcome {
        try await signInStep(source, "loginAction", [values, action])
    }

    /// The cookies a sign-in on the source's website left (`name=value; …`), for its requests from now on. A script that
    /// opened the page and waits for it then goes on: what that came to.
    @discardableResult
    public func keepSignInCookies(_ source: NovelSource, page: String, cookies: String) async throws -> NovelSignInOutcome {
        try await signInStep(source, "keepCookies", [page, cookies])
    }

    /// The verification code the viewer typed for a script waiting in `java.getVerificationCode` (#5384):
    /// the rest of that script.
    public func verificationCode(_ source: NovelSource, code: String) async throws -> NovelSignInOutcome {
        try await signInStep(source, "verificationCode", [code])
    }

    /// A script that opened a page waits for it in its runtime: that one stays while the viewer signs in there.
    private func signInStep(_ source: NovelSource, _ function: String, _ arguments: [Any]) async throws -> NovelSignInOutcome {
        let outcome = try decode(NovelSignInOutcome.self, try await readingCall(source, function, arguments, budget: 60))
        if outcome.browser != nil || outcome.captcha != nil { signingIn = source.key } else if signingIn == source.key { signingIn = nil }
        return outcome
    }

    public func signOut(_ source: NovelSource) async throws {
        _ = try await readingCall(source, "logout", [], budget: 10)
        NovelHTTP.shared.clear(source.key)
    }

    /// Drops a source's reading runtime and what it keeps in memory, e.g. after its list was updated or removed.
    public func reset(_ key: String) {
        reading.removeValue(forKey: key)?.script.close()
        readingBusy.removeValue(forKey: key)?.cancel()
        for session in idle where session.key == key { session.key = ""; session.revision = "" }
    }

    // MARK: Pooled runtimes

    private func lease(_ source: NovelSource) async throws -> Session {
        if let index = idle.lastIndex(where: { $0.key == source.key && $0.revision == source.revision }) ?? idle.indices.last {
            return idle.remove(at: index)
        }
        if pooled < Self.poolSize {
            pooled += 1
            do { return try await Self.boot(label: "novel pool") } catch { pooled -= 1; throw error }
        }
        // Queue for a runtime, but leave the queue when cancelled: a cancelled search used to keep
        // its place and run in full when its turn came, blocking the search that replaced it.
        let ticket = UUID()
        let handed = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Session?, Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                else { waiting.append((ticket, continuation)) }
            }
        } onCancel: {
            Task { await self.cancelWaiting(ticket) }
        }
        if let session = handed { return session }
        // A runtime was closed: its place is this caller's (`pooled` already counts it).
        do { return try await Self.boot(label: "novel pool") } catch { pooled -= 1; throw error }
    }

    private func cancelWaiting(_ ticket: UUID) {
        guard let at = waiting.firstIndex(where: { $0.id == ticket }) else { return }
        waiting.remove(at: at).continuation.resume(throwing: CancellationError())
    }

    private func giveBack(_ session: Session, broken: Bool) {
        session.used = Date()
        if broken {
            session.script.close()
            if waiting.isEmpty { pooled -= 1 } else { waiting.removeFirst().continuation.resume(returning: nil) }
            return
        }
        if !waiting.isEmpty { waiting.removeFirst().continuation.resume(returning: session); return }
        idle.append(session)
        scheduleTrim()
    }

    /// Idle runtimes past the first two close a while after a search.
    private func scheduleTrim() {
        trimming?.cancel()
        trimming = Task { [weak self] in
            try? await Task.sleep(for: .seconds(90))
            guard !Task.isCancelled else { return }
            await self?.trim()
        }
    }

    private func trim() {
        while idle.count > 2 {
            idle.removeFirst().script.close()
            pooled -= 1
        }
    }

    private func pooledCall(_ source: NovelSource, _ function: String, _ arguments: [Any], budget: Double) async throws -> Any? {
        let encoded = arguments.map { Self.json($0) }
        let session = try await lease(source)
        var broken = false
        defer { giveBack(session, broken: broken) }
        do {
            try Task.checkCancellation()
            try await Self.load(source, into: session)
            return try await Self.call(session, source: source, function, encoded, budget: budget)
        } catch {
            broken = Self.isStuck(error)
            throw error
        }
    }

    // MARK: Reading runtimes

    private func readingSession(_ source: NovelSource) async throws -> Session {
        if let session = reading[source.key], session.revision == source.revision { session.used = Date(); session.calls += 1; return session }
        if let task = readingBusy[source.key] { let session = try await task.value; session.calls += 1; return session }
        retire(reading.removeValue(forKey: source.key))
        let task = Task { () throws -> Session in
            let session = try await Self.boot(label: "novel \(source.name)")
            do { try await Self.load(source, into: session) } catch { session.script.close(); throw error }
            return session
        }
        readingBusy[source.key] = task
        defer { readingBusy[source.key] = nil }
        let session = try await task.value
        session.calls += 1
        reading[source.key] = session
        trimReading()
        return session
    }

    /// Closes a runtime no longer kept, once the calls in it are done.
    private func retire(_ session: Session?) {
        guard let session else { return }
        session.retired = true
        if session.calls == 0 { session.script.close() }
    }

    /// Keeps `keptSessions` runtimes, never closing one that is working: with more sources than that asked at once (the
    /// Bookshelf's check for new chapters), the oldest answered "The script operation stopped" in the middle of its call.
    private func trimReading() {
        while reading.count > Self.keptSessions,
              let oldest = reading.filter({ $0.value.calls == 0 && $0.key != signingIn }).min(by: { $0.value.used < $1.value.used })?.key {
            reading.removeValue(forKey: oldest)?.script.close()
        }
    }

    private func finishedReading(_ session: Session) {
        session.calls -= 1
        session.used = Date()
        if session.retired, session.calls == 0 { session.script.close() }
        trimReading()
    }

    private func readingCall(_ source: NovelSource, _ function: String, _ arguments: [Any], budget: Double) async throws -> Any? {
        let encoded = arguments.map { Self.json($0) }
        let session = try await readingSession(source)
        defer { finishedReading(session) }
        do { return try await Self.call(session, source: source, function, encoded, budget: budget) } catch {
            if Self.isStuck(error), reading[source.key] === session { reading.removeValue(forKey: source.key)?.script.close() }
            throw error
        }
    }

    // MARK: Running the engine

    /// A runtime with the engine loaded and no source yet.
    static func boot(label: String) async throws -> Session {
        let began = ContinuousClock.now
        let script = try await ScriptSession.start(module: "assets://legado/engine.js", supplied: [:], profile: NovelLibrary.root.appendingPathComponent("Runtime", isDirectory: true),
                                                   label: label, extension: NovelHost())
        Diagnostics.shared.record(.info, "novel.boot", "\(label) \(began.duration(to: .now))")
        return Session(script: script)
    }

    static func load(_ source: NovelSource, into session: Session) async throws {
        if session.key == source.key, session.revision == source.revision { return }
        session.key = ""; session.revision = ""
        _ = try await evaluate(session.script, "__legado.load(\(json(source.json)))", seconds: 20)
        session.key = source.key; session.revision = source.revision
    }

    private static func call(_ session: Session, source: NovelSource, _ function: String, _ arguments: [String], budget: Double) async throws -> Any? {
        let started = ContinuousClock.now
        // The engine stops making requests once `budget` is spent; the runtime's own deadline is a backstop.
        let list = (arguments + [String(Int(budget * 1000))]).joined(separator: ", ")
        do {
            let value = try await evaluate(session.script, "__legado.\(function)(\(list))", seconds: budget + 10)
            Diagnostics.shared.record(.info, "novel.call", "source=\(source.name) \(function) ok \(started.duration(to: .now))")
            return value
        } catch is CancellationError {
            // A search the viewer replaced or left: not the source's failure.
            throw CancellationError()
        } catch {
            Diagnostics.shared.record(.error, "novel.call", "source=\(source.name) \(function) failed: \(error.localizedDescription.prefix(300))")
            throw error
        }
    }

    static func isStuck(_ error: Error) -> Bool {
        let text = "\(error)"
        return text.contains("took too long") || text.contains("runtime stopped")
    }

    /// Evaluates a `__legado` call and unwraps its {value} or {error}.
    static func evaluate(_ script: ScriptSession, _ expression: String, seconds: Double) async throws -> Any? {
        let envelope = await script.evaluate("Promise.resolve(\(expression)).then(value => JSON.stringify(value))", within: seconds)
        // A cancelled call answers "The script operation stopped", which is no failure of the source's.
        try Task.checkCancellation()
        if let error = envelope["error"]?.string { throw TVError.unsupported(readable(error)) }
        guard let text = envelope["value"]?.string,
              let answer = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]) as? [String: Any] else {
            throw TVError.unsupported(L10n.text("The book source returned nothing."))
        }
        if let error = answer["error"] as? String { throw TVError.unsupported(readable(error)) }
        return answer["value"]
    }

    static func readable(_ error: String) -> String {
        let first = error.split(separator: "\n").first.map(String.init) ?? error
        if first.contains("did not finish in time") || first.contains("interrupted") { return L10n.text("The book source took too long to answer.") }
        // The engine's own messages are English keys; anything else (a script error) comes back as is.
        return L10n.text(String(first.prefix(400)))
    }

    static func json(_ value: Any?) -> String {
        guard let value, !(value is NSNull) else { return "null" }
        return (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    static func object<T: Encodable>(_ value: T) -> Any {
        (try? JSONEncoder().encode(value)).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? NSNull()
    }

    private func decode<T: Decodable>(_ type: T.Type, _ value: Any?) throws -> T {
        guard let value, !(value is NSNull), JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value),
              let decoded = try? JSONDecoder().decode(T.self, from: data) else {
            if let empty = [] as? T { return empty }
            throw TVError.unsupported(L10n.text("The book source returned nothing."))
        }
        return decoded
    }

    /// Where sources keep their variables, logins and caches; the probe points it elsewhere.
    nonisolated(unsafe) public static var profilesRoot: URL?
    static var profiles: URL { profilesRoot ?? NovelLibrary.root.appendingPathComponent("Profiles", isDirectory: true) }
}

extension NovelRuntime {
    /// What the pool costs, for tuning: `sessions` runtimes booted (the first alone, the rest at once, as a search
    /// boots them), then each of `sources` loaded into one of them in turn.
    public static func benchmark(_ sources: [NovelSource], sessions: Int) async throws -> [String] {
        var lines: [String] = []
        let before = residentBytes()
        var began = ContinuousClock.now
        var booted = [try await boot(label: "novel.bench.0")]
        lines.append("first boot: \(began.duration(to: .now))")
        began = ContinuousClock.now
        try await withThrowingTaskGroup(of: Session.self) { group in
            for index in 1..<max(sessions, 1) { group.addTask { try await boot(label: "novel.bench.\(index)") } }
            for try await session in group { booted.append(session) }
        }
        lines.append("\(booted.count - 1) more booted at once: \(began.duration(to: .now))")
        let afterBoot = residentBytes()
        lines.append("memory: \(before >> 20) MB → \(afterBoot >> 20) MB with \(booted.count) runtimes (≈\(((afterBoot - min(before, afterBoot)) / UInt64(booted.count)) >> 20) MB each)")
        var times: [Double] = [], failed = 0
        for (index, source) in sources.enumerated() {
            let session = booted[index % booted.count]
            began = ContinuousClock.now
            do { try await load(source, into: session) } catch { failed += 1; continue }
            let d = began.duration(to: .now).components
            times.append(Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15)
        }
        times.sort()
        if !times.isEmpty {
            func at(_ q: Double) -> String { String(format: "%.1f ms", times[min(times.count - 1, Int(Double(times.count) * q))]) }
            lines.append("load() of \(times.count) sources (\(failed) failed): median \(at(0.5)), p90 \(at(0.9)), max \(at(1))")
        }
        let afterLoad = residentBytes()
        lines.append("memory after the loads: \(afterLoad >> 20) MB")
        for session in booted { session.script.close() }
        return lines
    }

    static func residentBytes() -> UInt64 {
        #if canImport(Darwin)
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) } }
        return result == KERN_SUCCESS ? info.resident_size : 0
        #else
        return 0
        #endif
    }
}

/// What engine.js asks of the app beyond the TVBox host.
final class NovelHost: ScriptHostExtension, @unchecked Sendable {
    var allowsRemoteModules: Bool { false }
    /// LEGADO_LOG=1 prints the engine's log (the probe).
    static let echo = ProcessInfo.processInfo.environment["LEGADO_LOG"] != nil

    func answer(_ operation: String, _ argument: String) throws -> String?? {
        guard operation.hasPrefix("novel.") else { return nil }
        switch operation.dropFirst("novel.".count) {
        case "http": return .some(NovelHTTP.shared.perform(argument))
        case "webview":
            #if canImport(WebKit) && !os(tvOS)
            // The script thread waits while the main thread drives WebKit.
            let semaphore = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var reply = ""
            Task { @MainActor in
                let options = (try? JSONSerialization.jsonObject(with: Data(argument.utf8))) as? [String: Any] ?? [:]
                let answer = await NovelWebView.run(options)
                reply = (try? JSONSerialization.data(withJSONObject: answer)).map { String(decoding: $0, as: UTF8.self) } ?? #"{"failed":"The web view failed."}"#
                semaphore.signal()
            }
            semaphore.wait()
            return .some(reply)
            #else
            return .some(#"{"failed":"This source checks for a web browser, which Apple TV doesn't have. Read it on iPhone, iPad or Mac."}"#)
            #endif
        case "store": return .some(NovelStore.shared.handle(argument))
        case "flag": return .some(argument == "trace" && ProcessInfo.processInfo.environment["LEGADO_TRACE"] != nil ? "1" : "")
        case "log":
            Diagnostics.shared.record(.info, "novel.log", String(argument.prefix(800)))
            if Self.echo { FileHandle.standardError.write(Data(("[legado] " + argument.prefix(1500) + "\n").utf8)) }
            return .some(nil)
        default: break
        }
        let request = (try? JSONSerialization.jsonObject(with: Data(argument.utf8))) as? [String: Any] ?? [:]
        let text = request["text"] as? String ?? ""
        switch operation.dropFirst("novel.".count) {
        case "encode":
            let data = text.data(using: Self.encoding(request["encoding"] as? String), allowLossyConversion: true) ?? Data(text.utf8)
            return .some(data.base64EncodedString())
        case "decode":
            let data = Data(base64Encoded: request["base64"] as? String ?? "") ?? Data()
            let encoding = Self.encoding(request["encoding"] as? String)
            return .some(encoding == .utf8 ? String(decoding: data, as: UTF8.self) : String(data: data, encoding: encoding) ?? String(decoding: data, as: UTF8.self))
        case "convert":
            let toTraditional = (request["to"] as? String) == "hant"
            return .some(text.applyingTransform(StringTransform("Hans-Hant"), reverse: !toTraditional) ?? text)
        default:
            return nil
        }
    }

    static func encoding(_ name: String?) -> String.Encoding {
        let label = (name ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if label.isEmpty || label == "utf-8" || label == "utf8" { return .utf8 }
        // Sites say gbk or gb2312 and mean GB 18030's superset.
        if ["gbk", "gb2312", "gb18030", "x-gbk", "gb_2312-80"].contains(label) {
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        }
        let cf = CFStringConvertIANACharSetNameToEncoding(label as CFString)
        return cf == kCFStringEncodingInvalidId ? .utf8 : String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }
}

/// What the relay answered, handed to the script thread; it may come after that thread stopped waiting.
private final class RelayAnswer<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T?
    var value: T? { lock.withLock { stored } }
    func set(_ value: T?) { lock.withLock { stored = value } }
}

/// Book sources' requests: one URLSession per source with its own cookies (in memory, as Legado's OkHttp
/// cookie jar), trusting servers' certificates as Legado does (many novel sites have broken TLS setups).
final class NovelHTTP: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = NovelHTTP()
    private let lock = NSLock()
    private var sessions: [String: URLSession] = [:]
    private var order: [String] = []

    private final class Stop: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else { completionHandler(.performDefaultHandling, nil) }
    }

    private func session(_ jar: String) -> URLSession {
        lock.withLock {
            if let session = sessions[jar] { order.removeAll { $0 == jar }; order.append(jar); return session }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieAcceptPolicy = .always
            configuration.tlsMinimumSupportedProtocolVersion = .TLSv10
            configuration.httpMaximumConnectionsPerHost = 4
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            sessions[jar] = session; order.append(jar)
            while order.count > 64 { sessions.removeValue(forKey: order.removeFirst())?.finishTasksAndInvalidate() }
            return session
        }
    }

    func cookies(_ jar: String, for url: URL) -> [HTTPCookie] { session(jar).configuration.httpCookieStorage?.cookies(for: url) ?? [] }
    func keep(_ cookie: HTTPCookie, jar: String) { session(jar).configuration.httpCookieStorage?.setCookie(cookie) }
    func clear(_ jar: String) {
        let removed = lock.withLock {
            order.removeAll { $0 == jar }
            return sessions.removeValue(forKey: jar)
        }
        removed?.finishTasksAndInvalidate()
    }

    /// {url, method, headers, body | bodyBase64, timeout (ms), jar, redirect: false} → {url, code, headers, base64, cookies} or {failed}.
    func perform(_ json: String) -> String {
        let options = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
        guard let address = options["url"] as? String, let url = URL(string: address) ?? address.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return Self.reply(["code": 0, "failed": "Not a web address: \(String((options["url"] as? String ?? "").prefix(200)))"])
        }
        let timeout = min(30, max(1, (options["timeout"] as? Double ?? 15000) / 1000))
        // Ximalaya's retired track list goes to the one still answering; pages past an album's end need no request.
        if let answer = XimalayaAudio.localAnswer(requested: url) {
            return Self.reply(["url": url.absoluteString, "code": 200, "headers": ["content-type": "application/json"], "base64": answer.base64EncodedString(), "cookies": [:]])
        }
        let target = XimalayaAudio.request(for: url) ?? url
        var request = URLRequest(url: target, timeoutInterval: timeout)
        let method = (options["method"] as? String ?? "GET").uppercased()
        request.httpMethod = method
        for (field, value) in options["headers"] as? [String: Any] ?? [:] {
            let text = "\(value)"
            if !(field + text).contains(where: \.isNewline) { request.setValue(text, forHTTPHeaderField: field) }
        }
        if method != "GET", method != "HEAD" {
            if let encoded = options["bodyBase64"] as? String { request.httpBody = Data(base64Encoded: encoded) } else if let body = options["body"] as? String { request.httpBody = Data(body.utf8) }
        }
        let jar = options["jar"] as? String ?? ""
        let session = session(jar)
        // engine.js's own requests pass a check in the source's web view (`fetchResponse`): their cookies and
        // User-Agent are that page's, which a clearance from here would only undo.
        let host = options["passesChecks"] as? Bool == true ? "" : target.host?.lowercased() ?? ""
        // The script's own time left: a search's lane must not sit out a check for a minute.
        let began = Date(), left = (options["left"] as? Double ?? 60000) / 1000
        // A clearance earned earlier (for a Python or comic source, or a book source before) only works
        // with its own User-Agent, so a request to that site carries both from the start, as comic
        // requests do (#7926). Book sources with their own request layer never reach engine.js's bot
        // check handling, so the check is answered here instead.
        if !host.isEmpty, let clearance = Self.storedClearance(host: host) {
            Self.applyClearance(clearance, to: &request, session: session)
        }
        var (bodyData, httpResponse, failure) = send(request, session: session, timeout: timeout,
                                                     redirect: options["redirect"] as? Bool != false)
        if failure == nil, let challenged = httpResponse, Self.isChallenge(challenged, bodyData ?? Data()), !host.isEmpty,
           let clearance = Self.solveClearance(host: host, page: method == "GET" ? target
                                                : URL(string: scheme + "://" + host + "/") ?? target,
                                                within: left - Date().timeIntervalSince(began) - 3) {
            // Still the check: earn a clearance the way Python and comic sources do — out of sight first,
            // brought forward when the viewer must tap, never during a global search (#8126, see
            // CloudflareRelay.searchBegan) — and ask once more with it. No solver (Apple TV) or a
            // refused check keeps the answer as it was; the relay itself holds off re-asking a site
            // that refused. A second check page is returned as-is: one retry, no loop.
            Self.applyClearance(clearance, to: &request, session: session)
            (bodyData, httpResponse, failure) = send(request, session: session, timeout: timeout,
                                                    redirect: options["redirect"] as? Bool != false)
        }
        if let failure {
            return Self.reply(["code": 0, "failed": failure == .timedOut ? "The site did not answer in time."
                               : "Network request to \(url.host ?? "") failed: \(failure.message)"])
        }
        guard let response = httpResponse else { return Self.reply(["code": 0, "failed": "Network request to \(url.host ?? "") failed"]) }
        var headers: [String: String] = [:]
        for (name, value) in response.allHeaderFields { headers["\(name)".lowercased()] = "\(value)" }
        // A rewritten request answers as the address the source asked for, which its rules may read (`baseUrl`).
        let final = target == url ? response.url ?? url : url
        var cookies: [String: String] = [:]
        for cookie in session.configuration.httpCookieStorage?.cookies(for: final) ?? [] { cookies[cookie.name] = cookie.value }
        var body = bodyData ?? Data()
        if response.statusCode == 200, let adapted = XimalayaAudio.adapt(body, requested: url) { body = adapted }
        return Self.reply(["url": final.absoluteString, "code": response.statusCode, "headers": headers, "base64": body.base64EncodedString(), "cookies": cookies])
    }

    private enum SendFailure: Equatable {
        case timedOut
        case network(String)
        var message: String { if case .network(let text) = self { return text }; return "" }
    }

    /// One request, waited on as `perform` always has: the script thread waits, URLSession answers.
    private func send(_ request: URLRequest, session: URLSession, timeout: TimeInterval, redirect: Bool)
        -> (Data?, HTTPURLResponse?, SendFailure?) {
        let semaphore = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: (Data?, URLResponse?, Error?) = (nil, nil, nil)
        let task = session.dataTask(with: request) { data, response, error in result = (data, response, error); semaphore.signal() }
        if !redirect { task.delegate = Stop() }
        task.resume()
        if semaphore.wait(timeout: .now() + timeout + 5) == .timedOut { task.cancel(); return (nil, nil, .timedOut) }
        if let error = result.2 { return (nil, nil, .network(error.localizedDescription)) }
        return (result.0, result.1 as? HTTPURLResponse, nil)
    }

    /// A Cloudflare check page, as the relay recognises it for Python sources, or a redirect onto one.
    /// engine.js's bot check also counts 202, which Cloudflare answers while the check runs; the same
    /// body signs gate it here, so a page that merely mentions a challenge is not one — solving would
    /// forget the clearance already earned for the site first.
    static func isChallenge(_ http: HTTPURLResponse, _ data: Data) -> Bool {
        if http.url?.path.contains("/cdn-cgi/challenge") == true { return true }
        guard [202, 403, 429, 503].contains(http.statusCode) else { return false }
        if http.value(forHTTPHeaderField: "cf-mitigated") == "challenge" { return true }
        guard http.value(forHTTPHeaderField: "server")?.lowercased().contains("cloudflare") == true else { return false }
        let head = data.prefix(64 << 10)
        return head.range(of: Data("challenge-platform".utf8)) != nil || head.range(of: Data("_cf_chl_opt".utf8)) != nil
            || head.range(of: Data("Just a moment...".utf8)) != nil
    }

    /// Puts a clearance on a request: its cookies go in the source's jar (so `java.getCookie` and later
    /// requests find them), and the request names the User-Agent they were issued to, since Cloudflare
    /// honours `cf_clearance` only with that agent. A ticket the source named itself in its Cookie
    /// header gives way to the earned one; its other cookies stay.
    static func applyClearance(_ clearance: CloudflareClearance, to request: inout URLRequest, session: URLSession) {
        request.setValue(clearance.userAgent, forHTTPHeaderField: "User-Agent")
        if let header = request.value(forHTTPHeaderField: "Cookie") {
            let kept = header.split(separator: ";")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { part in
                    guard let name = part.split(separator: "=", maxSplits: 1).first else { return false }
                    return clearance.cookies[String(name)] == nil
                }
            request.setValue(kept.isEmpty ? nil : kept.joined(separator: "; "), forHTTPHeaderField: "Cookie")
        }
        // The leading dot is what lets URLSession send it to `www.` and the other hosts under the site too.
        let site = clearance.domain, domain = site.hasPrefix(".") || !site.contains(".") || Int(site.split(separator: ".").last ?? "") != nil ? site : "." + site
        for (name, value) in clearance.cookies {
            var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain,
                                                            .path: "/", .expires: clearance.expires]
            if request.url?.scheme == "https" { properties[.secure] = "TRUE" }
            if let cookie = HTTPCookie(properties: properties) {
                session.configuration.httpCookieStorage?.setCookie(cookie)
            }
        }
    }

    /// The relay's stored clearance for `host`, waited on from the script thread. The relay is an
    /// actor; this only reads its cache, so the wait is short.
    private static func storedClearance(host: String) -> CloudflareClearance? {
        awaitRelay { await CloudflareRelay.shared.clearance(for: host) }
    }

    /// Earns a clearance through the relay, waited on from the script thread while the main thread
    /// drives the solver's web view — the same split as `novel.webview`. Never on the main thread
    /// itself, which would deadlock the solver; Apple TV installs no solver, so this answers nil
    /// there and the check page is returned as it was.
    private static func solveClearance(host: String, page: URL, within seconds: Double) -> CloudflareClearance? {
        #if os(tvOS)
        return nil
        #else
        guard !Thread.isMainThread, seconds > 3 else { return nil }
        // The solver gives up at 55 seconds. Out of time before that, a search's check stops with it, while one the
        // viewer may be answering goes on: its clearance is kept for the next try.
        return awaitRelay(timeout: seconds, stops: { await CloudflareRelay.shared.searching }) {
            await CloudflareRelay.shared.solve(host: host, url: page)
        }
        #endif
    }

    private static func awaitRelay<T: Sendable>(timeout: TimeInterval = 5, stops: (@Sendable () async -> Bool)? = nil,
                                                _ work: @escaping @Sendable () async -> T?) -> T? {
        let semaphore = DispatchSemaphore(value: 0)
        let box = RelayAnswer<T>()
        let task = Task { box.set(await work()); semaphore.signal() }
        if semaphore.wait(timeout: .now() + timeout) == .success { return box.value }
        if let stops { Task { if await stops() { task.cancel() } } } else { task.cancel() }
        return nil
    }

    private static func reply(_ value: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: value)).map { String(decoding: $0, as: UTF8.self) } ?? #"{"code":0,"failed":"unreadable answer"}"#
    }
}

/// Sources' variables, logins, caches and saved cookies, per source, on disk (Profiles/<hash>.json).
final class NovelStore: @unchecked Sendable {
    static let shared = NovelStore()
    /// A source's login info (its sign-in form: account, password…) is kept in the Keychain, not in its profile file.
    static let loginKey = "login:info"
    nonisolated(unsafe) static var logins: any SubtitleCredentialStore = KeychainSubtitleCredentials(service: "com.jo32.yingxia.novel-logins")
    private let lock = NSLock()
    private var values: [String: [String: String]] = [:]
    /// Sources whose login info was read from the Keychain: only when asked for, not on every source's first call.
    private var loginsRead: Set<String> = []
    private let writer = DispatchQueue(label: "novel.store")

    private static func file(_ source: String) -> URL {
        let digest = SHA256.hash(data: Data(source.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
        return NovelRuntime.profiles.appendingPathComponent(digest + ".json")
    }

    /// {op: get|set|remove, source, key, value}
    func handle(_ json: String) -> String? {
        let request = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
        let source = request["source"] as? String ?? "", key = request["key"] as? String ?? ""
        return lock.withLock { () -> String? in
            if values[source] == nil {
                values[source] = (try? Data(contentsOf: Self.file(source))).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
            }
            if key == Self.loginKey, loginsRead.insert(source).inserted, let info = Self.logins.values(for: source)["info"] {
                values[source]?[key] = info
            }
            switch request["op"] as? String {
            case "get": return values[source]?[key] ?? ""
            case "set": values[source]?[key] = request["value"] as? String ?? ""
            default: values[source]?.removeValue(forKey: key)
            }
            if key == Self.loginKey {
                let info = values[source]?[key] ?? ""
                Self.logins.set(info.isEmpty ? [:] : ["info": info], for: source)
                return nil
            }
            var snapshot = values[source] ?? [:], file = Self.file(source)
            snapshot.removeValue(forKey: Self.loginKey)
            writer.async {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: file, options: .atomic) }
            }
            return nil
        }
    }
}

// MARK: - Web views (java.webView, java.startBrowserAwait, `webView: true` URLs)

#if canImport(WebKit) && !os(tvOS)
/// Loads a page in an off-screen WKWebView, as Legado's BackstageWebView does: for sites that build their pages in
/// script, and for bot checks (Cloudflare, a probe.js page) that a browser passes by itself. Cookies go both ways
/// with the source's NovelHTTP session.
@MainActor final class NovelWebView: NSObject, WKNavigationDelegate {
    private var view: WKWebView?
    private var finished: CheckedContinuation<Void, Never>?
    private var loaded = false
    /// The HTTP status of the page the view shows (the last one the main frame loaded); none for HTML handed in.
    private var status: Int?

    /// {url, html, js, ua, headers, jar, timeout (s), challenge} → {content, url, code} or {failed}
    static func run(_ options: [String: Any]) async -> [String: Any] {
        await NovelWebView().load(options)
    }

    private func load(_ options: [String: Any]) async -> [String: Any] {
        let timeout = min(40, max(5, options["timeout"] as? Double ?? 20))
        let deadline = Date().addingTimeInterval(timeout)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        self.view = view
        defer { view.stopLoading(); view.navigationDelegate = nil; self.view = nil }
        view.navigationDelegate = self
        if let agent = options["ua"] as? String, !agent.isEmpty { view.customUserAgent = agent }
        let address = (options["url"] as? String).flatMap { URL(string: $0) }
        let jar = options["jar"] as? String ?? ""
        let store = configuration.websiteDataStore.httpCookieStore
        if let address { for cookie in NovelHTTP.shared.cookies(jar, for: address) { await store.setCookie(cookie) } }
        if let html = options["html"] as? String, !html.isEmpty {
            view.loadHTMLString(html, baseURL: address)
        } else if let address {
            var request = URLRequest(url: address, timeoutInterval: timeout)
            for (name, value) in options["headers"] as? [String: String] ?? [:] where name.lowercased() != "user-agent" { request.setValue(value, forHTTPHeaderField: name) }
            view.load(request)
        } else { return ["failed": "Nothing to load in the web view."] }
        await withCheckedContinuation { continuation in
            if loaded { continuation.resume() } else { finished = continuation }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                self?.finish()
            }
        }
        let script = (options["js"] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let challenge = options["challenge"] as? Bool ?? false
        var content = ""
        // Pages that fill in by script, or that pass a bot check and reload, get a few more looks.
        repeat {
            if let script {
                let value = try? await view.evaluateJavaScript(script)
                content = Self.text(value)
                if !content.isEmpty, content != "null", content != "undefined" { break }
            } else {
                content = Self.text(try? await view.evaluateJavaScript("document.documentElement.outerHTML"))
                if !challenge || !Self.isChallenge(content) { break }
            }
            try? await Task.sleep(for: .milliseconds(700))
        } while Date() < deadline
        // A check's own scripts may still be setting cookies once the page is there.
        if challenge { try? await Task.sleep(for: .milliseconds(1500)) }
        for cookie in await store.allCookies() { NovelHTTP.shared.keep(cookie, jar: jar) }
        var answer: [String: Any] = ["content": content, "url": view.url?.absoluteString ?? address?.absoluteString ?? ""]
        if let status { answer["code"] = status }
        return answer
    }

    static func isChallenge(_ html: String) -> Bool {
        (html.count < 400 && html.contains("<script")) || (html.count < 2000 && html.contains("location.replace(")) || html.contains("Just a moment...") || html.contains("/probe.js") || html.contains("challenge-platform") || html.contains("cf-browser-verification")
    }

    private static func text(_ value: Any?) -> String {
        switch value {
        case let text as String: text
        case let number as NSNumber: number.stringValue
        case nil, is NSNull: ""
        default: (try? JSONSerialization.data(withJSONObject: value!, options: [.fragmentsAllowed])).map { String(decoding: $0, as: UTF8.self) } ?? "\(value!)"
        }
    }

    private func finish() {
        loaded = true
        finished?.resume(); finished = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        // Off-screen, but a page that tries to open its own app (bilibili://, kwai://) still escapes:
        // without this, macOS pops its choose-an-application dialog over whatever the user is doing
        // while book sources are checked in the background (#9169). Loading stays in the web view.
        if let scheme = navigationAction.request.url?.scheme?.lowercased(), !["http", "https", "about", "blob", "data", "javascript"].contains(scheme) {
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame, let response = navigationResponse.response as? HTTPURLResponse { status = response.statusCode }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish() }
    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if let trust = challenge.protectionSpace.serverTrust { completionHandler(.useCredential, URLCredential(trust: trust)) } else { completionHandler(.performDefaultHandling, nil) }
    }
}
#endif
