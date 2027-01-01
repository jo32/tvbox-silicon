import Foundation
import CoreGraphics

/// Runs Venera comic sources (github.com/venera-app/venera-configs) in-process on QuickJS: one runtime per
/// source, with Venera's script API (ScriptAssets/venera) answered by MangaHost.
public actor MangaRuntime {
    public static let shared = MangaRuntime()
    /// Posted on the main queue when a source shows a message (userInfo "source", "text").
    public static let noticeNotification = Notification.Name("MangaRuntime.notice")
    /// Posted when a site makes requests wait (拷贝漫画's 210); userInfo "host", "seconds".
    public static let throttleNotification = Notification.Name("MangaRuntime.throttle")
    /// Chapters' page lists for a while: reopening one (Continue, the chapter list) doesn't ask the site again.
    private var pageLists: [String: (date: Date, revision: String, pages: [String])] = [:]
    /// Comics' details for a while too, as the open-source copymanga clients keep them (30 min): reading on from a
    /// comic's page and coming back doesn't ask the site again. Try Again asks afresh.
    private var detailsKept: [String: (date: Date, revision: String, details: MangaDetails)] = [:]
    /// Explore pages' first screens for ten minutes: going back to a source doesn't ask the site again.
    private var exploreKept: [String: (date: Date, revision: String, value: (shelves: [MangaShelf], page: MangaPage))] = [:]
    /// Bumped whenever a source's kept answers are forgotten (sign-in/out, a setting, reset):
    /// a fetch already in flight from before must not put its answer back.
    private var keptGeneration: [String: Int] = [:]
    /// Fetches already asking a source, shared by everyone who asks the same thing meanwhile:
    /// the reader, the update check and a shelf can all want one comic's details at once, and
    /// the site should be asked once, not once per caller. A fetch is keyed by what it asks,
    /// the revision it started under and the kept-answer generation then standing, so a caller
    /// after a sign-in/out, a setting, a reset or a revision change never joins a fetch from
    /// before it, and that fetch's answer is never put back (see `mayPublish`).
    private let exploreFlights = MangaFlights<(shelves: [MangaShelf], page: MangaPage)>()
    private let detailsFlights = MangaFlights<MangaDetails>()
    private let pagesFlights = MangaFlights<[String]>()
    private let pythonHomeFlights = MangaFlights<ComicPythonSource.Home>()
    private let tachiyomiInfoFlights = MangaFlights<(info: TachiyomiSource.Info, sourceInfo: MangaSourceInfo)>()

    private func revision(of key: String) -> String {
        sources.root.path + "|" + (sources.installed(key)?.revision ?? "")
    }

    /// The key a fetch of `request` starting now is filed under: captured before spawning, so
    /// a change while it is suspended cannot be mistaken for the state it fetched under.
    private func flightKey(_ key: String, _ request: String) -> MangaFlightKey {
        MangaFlightKey(request: request, revision: revision(of: key), generation: keptGeneration[key, default: 0])
    }

    /// Whether a fetch that started under `flight` may still publish its answer (or reapply
    /// preferences): the generation and revision it started under must still stand.
    private func mayPublish(_ key: String, _ flight: MangaFlightKey) -> Bool {
        flight.matches(revision: revision(of: key), generation: keptGeneration[key, default: 0])
    }

    /// Keep the registration until the last waiter resumes. A retry or invalidation can
    /// happen even between the worker finishing and a caller getting its answer.
    private func answer<Value>(_ key: String, _ flight: MangaFlightKey, in flights: MangaFlights<Value>) async throws -> Value {
        guard let (id, task) = flights.join(flight) else { throw CancellationError() }
        defer { flights.remove(flight, if: id) }
        let result = await task.result
        guard mayPublish(key, flight), flights.isCurrent(flight, id) else { throw CancellationError() }
        try Task.checkCancellation()
        return try result.get()
    }

    /// Forgets a source's kept explore/details/page answers. They were fetched as whoever was
    /// signed in, under whatever settings and script revision then stood; after any of those
    /// change they can be the wrong answer (an anonymous shelf after signing in, a signed-in
    /// chapter list after signing out).
    private func forgetKept(_ key: String) async {
        keptGeneration[key, default: 0] += 1
        tachiyomiInfos[key] = nil
        pythonHomes[key] = nil
        pageLists = pageLists.filter { !$0.key.hasPrefix(key + "|") }
        detailsKept = detailsKept.filter { !$0.key.hasPrefix(key + "|") }
        exploreKept = exploreKept.filter { !$0.key.hasPrefix(key + "|") }
        if self === Self.shared { await MangaGridKept.shared.invalidate(key) }
    }

    /// A Python spider's loopback proxy address (`host.py` binds an ephemeral port per session): kept in a
    /// 10/30-minute cache it outlives the session that served it — retired past eight sources, trimmed in the
    /// background — and then points at a dead port with no recovery, unlike a plugin proxy's `recoverProxy`.
    /// Results carrying one are not kept; asking again reopens the spider and hands out its current port.
    private static func carriesPythonProxy(_ urls: [String]) -> Bool { urls.contains { $0.contains("/py-proxy") } }

    final class Session: @unchecked Sendable {
        let script: ScriptSession
        let host: MangaHost
        let info: MangaSourceInfo
        let revision: String
        /// The page being unscrambled (MangaRuntime.modify), which the next one waits for.
        var modifying: Task<Void, Never>?
        init(script: ScriptSession, host: MangaHost, info: MangaSourceInfo, revision: String) { self.script = script; self.host = host; self.info = info; self.revision = revision }
    }
    private var sessions: [String: Session] = [:]
    private var starting: [String: Task<Session, Error>] = [:]
    /// Which sources' runtimes are in use, and which idle ones close first. Each runtime is a QuickJS heap holding its
    /// source's script, on a thread with a 16 MB stack, and they used to stay open for the life of the app: one search
    /// over ~150 comic sources kept ~150 of them, and an iPad ran out of address space (#8116).
    private var shelf: MangaRuntimeShelf

    /// How many sources' runtimes stay open when idle: one per GB of memory, 4 to 12. One in use is never closed to
    /// make room (its call would stop); a search asking more sources at once holds more for a while, and they close
    /// as their calls end. A closed source starts again on its next call.
    static let maximumSessions = maximumSessions(physicalMemory: ProcessInfo.processInfo.physicalMemory)
    static func maximumSessions(physicalMemory: UInt64) -> Int { min(max(Int(physicalMemory >> 30), 4), 12) }

    typealias PluginRequest = @Sendable ([String: String]) async throws -> sending [String: Any]
    private let sources: MangaSources
    private let sourceData: MangaSourceData
    private let pluginRequest: PluginRequest?

    init(maximumSessions: Int = MangaRuntime.maximumSessions, sources: MangaSources = .shared,
         sourceData: MangaSourceData = .shared, pluginRequest: PluginRequest? = nil) {
        self.sources = sources
        self.sourceData = sourceData
        self.pluginRequest = pluginRequest
        shelf = MangaRuntimeShelf(limit: maximumSessions)
    }

    /// A Python spider's `homeContent`, mapped (`ComicPythonSource.Home`), kept while its
    /// script is unchanged: it names the categories and filters every other call needs, and
    /// asking again would make the spider fetch its home page for every screen.
    private var pythonHomes: [String: (date: Date, revision: String, metadataOnly: Bool, home: ComicPythonSource.Home)] = [:]

    private func isPython(_ key: String) -> Bool { sources.installed(key)?.isPython == true }

    /// A Tachiyomi source's mapped `info`, kept while its archive is unchanged: it names the
    /// filters and preferences every other call needs, and asking again would open the
    /// extension in the JVM for every screen.
    private var tachiyomiInfos: [String: (revision: String, info: TachiyomiSource.Info, sourceInfo: MangaSourceInfo)] = [:]

    private func isTachiyomi(_ key: String) -> Bool { sources.installed(key)?.isTachiyomi == true }

    nonisolated private func isKomga(_ key: String) -> Bool { MangaSources.shared.installed(key)?.isKomga == true }

    /// A Komga source's description, with its libraries as categories when the server
    /// answers; a server that doesn't still describes itself, and its explore page
    /// carries the failure instead of the settings page failing to load.
    private func komgaInfo(_ key: String) async throws -> MangaSourceInfo {
        guard let installed = MangaSources.shared.installed(key) else {
            throw TVError.unsupported(L10n.text("This comic source is no longer installed."))
        }
        let libraries = (try? await KomgaSource.libraries(try KomgaSource.server(for: key))) ?? []
        return KomgaSource.sourceInfo(installed, libraries: libraries)
    }

    /// A Tachiyomi source's mapped `info`, asking the extension once per archive revision.
    /// Settings the viewer saved are written back, in case the extension's own preferences
    /// (kept in its profile) were lost with a cache purge.
    private func tachiyomiInfo(_ key: String) async throws -> (info: TachiyomiSource.Info, sourceInfo: MangaSourceInfo) {
        guard let installed = sources.installed(key) else {
            throw TVError.unsupported(L10n.text("This comic source is no longer installed."))
        }
        if let kept = tachiyomiInfos[key], kept.revision == revision(of: key) { return (kept.info, kept.sourceInfo) }
        let flight = flightKey(key, key)
        if tachiyomiInfoFlights.task(for: flight) != nil { return try await answer(key, flight, in: tachiyomiInfoFlights) }
        let id = UUID()
        let task = Task { try await self.tachiyomiInfoAfresh(key, installed: installed, flight: flight, id: id) }
        tachiyomiInfoFlights.register(id, task, for: flight)
        return try await answer(key, flight, in: tachiyomiInfoFlights)
    }

    private func tachiyomiInfoAfresh(_ key: String, installed: MangaInstalledSource, flight: MangaFlightKey, id: UUID) async throws -> (info: TachiyomiSource.Info, sourceInfo: MangaSourceInfo) {
        let value = try await extensionRequest(key, params: ["op": "info"])
        guard let info = TachiyomiSource.info(value) else {
            throw TVError.unsupported(L10n.text("This Tachiyomi/Mihon extension has no sources Yingxia can run."))
        }
        let sourceInfo = TachiyomiSource.sourceInfo(info, key: key, version: installed.version)
        guard mayPublish(key, flight), tachiyomiInfoFlights.isCurrent(flight, id) else { throw CancellationError() }
        let saved = savedPreferences(key, settings: info.settings)
        if !saved.isEmpty {
            do { _ = try await extensionRequest(key, params: ["op": "preferences", "values": Self.json(saved)]) }
            catch { Diagnostics.shared.record(.warning, "tachiyomi.preferences", "source=\(key) reapply failed: \(error.localizedDescription.prefix(200))") }
        }
        guard mayPublish(key, flight), tachiyomiInfoFlights.isCurrent(flight, id) else { throw CancellationError() }
        tachiyomiInfos[key] = (flight.revision, info, sourceInfo)
        return (info, sourceInfo)
    }

    /// The viewer's saved settings for a Tachiyomi source, as the `preferences` call takes
    /// them: every value a string, a switch "true"/"false".
    private func savedPreferences(_ key: String, settings: [TachiyomiSource.Setting]) -> [String: String] {
        var values: [String: String] = [:]
        for setting in settings {
            guard let saved = sourceData.setting(key, setting.key) else { continue }
            if let flag = saved as? Bool { values[setting.key] = flag ? "true" : "false" }
            else if let text = saved as? String { values[setting.key] = text }
            else { values[setting.key] = "\(saved)" }
        }
        return values
    }

    /// Writes changed settings to a Tachiyomi source's preferences. Only the named values
    /// move; the rest keep what the extension has.
    public func applyTachiyomiPreferences(_ key: String, values: [String: String]) async throws {
        guard isTachiyomi(key), !values.isEmpty else { return }
        _ = try await extensionRequest(key, params: ["op": "preferences", "values": Self.json(values)])
        await forgetKept(key)
    }

    /// Loads a source's script on its own and describes it, without keeping it (for installing).
    public func inspect(code: String) async throws -> MangaSourceInfo {
        let session = try await Self.start(key: "inspect-" + UUID().uuidString.prefix(8), code: code, revision: "")
        session.script.close()
        return session.info
    }

    private func isFile(_ key: String) -> Bool { sources.installed(key)?.isFile == true }

    public func info(_ key: String) async throws -> MangaSourceInfo {
        if isPython(key) { return try await pythonHome(key).info }
        if isTachiyomi(key) { return try await tachiyomiInfo(key).sourceInfo }
        if isKomga(key) { return try await komgaInfo(key) }
        if isFile(key) {
            guard let installed = sources.installed(key) else {
                throw TVError.unsupported(L10n.text("This comic source is no longer installed."))
            }
            // One comic file: one explore page holding the comic itself.
            return MangaSourceInfo(name: installed.name, key: key, version: "",
                                   explore: [.init(title: installed.name, type: "", paged: false)])
        }
        return try await session(key).info
    }

    /// Browse asks for info immediately before showing the first grid. Hand a fresh
    /// proxy page directly to that grid so it needn't ask twice or cache a session port.
    public func browseInfo(_ key: String) async throws -> (info: MangaSourceInfo, firstPage: MangaPage?) {
        guard isPython(key) else { return (try await info(key), nil) }
        let home = try await pythonHome(key)
        let first = home.comics.contains(where: \.carriesPythonProxy) ? MangaPage(comics: home.comics, next: nil) : nil
        return (home.info, first)
    }

    /// A Python spider's mapped `homeContent`, kept ten minutes per script revision, as an
    /// explore page is: it names the categories and filters every other call needs, and asking
    /// again would make the spider fetch its home page for every screen — but kept for the
    /// script's whole life, its home list was the one from whenever the app first asked.
    private func pythonHome(_ key: String, forExplore: Bool = false) async throws -> ComicPythonSource.Home {
        guard let installed = sources.installed(key) else {
            throw TVError.unsupported(L10n.text("This comic source is no longer installed."))
        }
        if let kept = pythonHomes[key], kept.revision == revision(of: key), !(forExplore && kept.metadataOnly),
           Date().timeIntervalSince(kept.date) < 10 * 60 { return kept.home }
        let flight = flightKey(key, key)
        if pythonHomeFlights.task(for: flight) != nil { return try await answer(key, flight, in: pythonHomeFlights) }
        let id = UUID()
        let task = Task { try await self.pythonHomeAfresh(key, installed: installed, flight: flight, id: id, forExplore: forExplore) }
        pythonHomeFlights.register(id, task, for: flight)
        return try await answer(key, flight, in: pythonHomeFlights)
    }

    private func pythonHomeAfresh(_ key: String, installed: MangaInstalledSource, flight: MangaFlightKey, id: UUID, forExplore: Bool) async throws -> ComicPythonSource.Home {
        do {
            let value = try await pythonRequest(key, params: [:])
            let home = ComicPythonSource.home(value, key: key, name: installed.name)
            guard mayPublish(key, flight), pythonHomeFlights.isCurrent(flight, id) else { throw CancellationError() }
            // Keep the categories and filters without keeping a session's loopback port.
            var reusable = home
            let metadataOnly = home.comics.contains(where: \.carriesPythonProxy)
            if metadataOnly { reusable.comics = [] }
            pythonHomes[key] = (Date(), flight.revision, metadataOnly, reusable)
            return home
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // A refresh that fails keeps the home already known, rather than taking the
            // source's categories away with it; the next refresh is a TTL later, not per screen.
            // A metadata-only home (its comics carried a session proxy port, so only the
            // categories and filters were kept) counts here too: info and category calls are
            // answered from it exactly as from a fresh one. Explore asked for the comics
            // themselves, which were never kept, so it still gets the failure rather than an
            // empty grid — but the kept home is renewed either way, so the next info call
            // serves the known categories instead of asking the failing spider again.
            if let kept = pythonHomes[key], kept.revision == revision(of: key) {
                guard mayPublish(key, flight), pythonHomeFlights.isCurrent(flight, id) else { throw CancellationError() }
                pythonHomes[key] = (Date(), kept.revision, kept.metadataOnly, kept.home)
                if !kept.metadataOnly || !forExplore { return kept.home }
            }
            throw error
        }
    }

    private func extensionRequest(_ key: String, params: [String: String]) async throws -> [String: Any] {
        if let pluginRequest { return try await pluginRequest(params) }
        return try await TachiyomiHost.request(key: key, params: params)
    }

    /// One TVBox call to a Python spider, with its installed script.
    private func pythonRequest(_ key: String, params: [String: String]) async throws -> [String: Any] {
        guard let installed = sources.installed(key) else {
            throw TVError.unsupported(L10n.text("This comic source is no longer installed."))
        }
        if let pluginRequest { return try await pluginRequest(params) }
        let code = try await sources.fetchedCode(key)
        let envelope = try await ComicPythonHost.shared.request(key: key, script: code, origin: installed.origin, params: params)
        return try ComicPythonHost.result(envelope)
    }

    /// Forgets only a source's kept explore answers, for a pull to refresh on the Manga page:
    /// the shelves and first grid are asked again, while its session, sign-in, chapter lists and
    /// details stay as they were. A Python spider's kept home is its explore page, so it goes
    /// too; the grid cache is invalidated with it, which is what makes the page reload.
    public func forgetExplore(_ key: String) async {
        exploreKept = exploreKept.filter { !$0.key.hasPrefix(key + "|") }
        pythonHomes[key] = nil
        if self === Self.shared { await MangaGridKept.shared.invalidate(key) }
    }

    /// Drops a running source, e.g. after it was updated or removed.
    public func reset(_ key: String) async {
        tachiyomiInfos.removeValue(forKey: key)
        sessions.removeValue(forKey: key)?.script.close()
        shelf.remove(key)
        starting.removeValue(forKey: key)?.cancel()
        if pythonHomes.removeValue(forKey: key) != nil || isPython(key) {
            Task { await ComicPythonHost.shared.close(key: key) }
        }
        await forgetKept(key)
    }

    /// Drops what Komga servers answered, when another profile opens: its account is
    /// its own, so the last profile's series and pages are not this one's to read.
    public func forgetKomga() {
        pageLists = pageLists.filter { !$0.key.hasPrefix("komga-") }
        detailsKept = detailsKept.filter { !$0.key.hasPrefix("komga-") }
        exploreKept = exploreKept.filter { !$0.key.hasPrefix("komga-") }
    }

    func session(_ key: String) async throws -> Session {
        guard let installed = sources.installed(key) else { throw TVError.unsupported(L10n.text("This comic source is no longer installed.")) }
        // A Python spider has no QuickJS session; the typed calls above answer for it, and
        // anything only a Venera script can do (sign-in, settings, image callbacks) is not
        // offered for it, as its info says.
        guard !installed.isPython else {
            throw TVError.unsupported(L10n.text("This comic source does not offer that."))
        }
        // A Tachiyomi source runs in the JVM, never as a script: its archive read as code
        // would only fail as gibberish.
        guard !installed.isTachiyomi else { throw TVError.unsupported("A Tachiyomi source does not run as a script.") }
        // A Komga source is a server, not a script: the typed calls answer for it.
        guard !installed.isKomga else {
            throw TVError.unsupported(L10n.text("This comic source does not offer that."))
        }
        guard !installed.isFile else { throw TVError.unsupported(L10n.text("This comic source does not offer that.")) }
        if let session = sessions[key], session.revision == installed.revision { shelf.touch(key); return session }
        if let task = starting[key] { return try await task.value }
        sessions.removeValue(forKey: key)?.script.close()
        let task = Task { () throws -> Session in
            let code = try await sources.fetchedCode(key)
            // Fetching a synced source's script records its revision.
            return try await Self.start(key: key, code: code, revision: sources.installed(key)?.revision ?? installed.revision)
        }
        starting[key] = task
        defer { starting[key] = nil }
        let session = try await task.value
        sessions[key] = session
        shelf.touch(key)
        closeIdleOverflow()
        return session
    }

    /// Keeps a source's runtime open while `body` runs: a search asks `info` and then `search`, and a runtime closed
    /// in between to make room would have to start again.
    public func holding<T: Sendable>(_ key: String, _ body: @Sendable () async throws -> T) async rethrows -> T {
        shelf.hold(key)
        defer { letGo(key) }
        return try await body()
    }

    private func letGo(_ key: String) {
        shelf.letGo(key)
        closeIdleOverflow()
    }

    /// Closes the least recently used idle runtimes past `maximumSessions`.
    private func closeIdleOverflow() {
        for key in shelf.overflow() { sessions.removeValue(forKey: key)?.script.close() }
    }

    /// Closes every runtime no call is using, for an app gone to the background (BackgroundMemory). Their sources
    /// start again on their next call.
    public func releaseIdle() {
        for key in shelf.idle() { sessions.removeValue(forKey: key)?.script.close() }
    }

    static func start(key: String, code: String, revision: String, profile: URL? = nil) async throws -> Session {
        let host = MangaHost(sourceKey: key)
        let profile = profile ?? MangaLibrary.root.appendingPathComponent("Profiles/\(key)", isDirectory: true)
        let script = try await ScriptSession.start(module: "assets://venera/prelude.js", supplied: [:], profile: profile, label: "manga \(key)", extension: host)
        guard let api = ScriptAssets.bundled("assets://venera/init.js") else { script.close(); throw TVError.unsupported(L10n.text("The comic source runtime is missing from this build.")) }
        // A global script, so its classes and `let`s (ComicSource, Network, ...) are globals the source can see.
        let booted = await script.evaluate(api + "\n;true", within: 30)
        if let error = booted["error"]?.string { script.close(); throw TVError.unsupported(L10n.text("Comic source error: %@", String(error.prefix(300)))) }
        do {
            let value = try await call(script, "__venera.load(\(json(code)))", seconds: 60)
            return Session(script: script, host: host, info: try MangaSourceInfo(value), revision: revision)
        } catch {
            script.close()
            throw error
        }
    }

    /// Evaluates a `__venera` call and unwraps its {value} or {error}.
    static func call(_ script: ScriptSession, _ expression: String, seconds: Double) async throws -> Any? {
        let envelope = await script.evaluate("Promise.resolve(\(expression)).then(value => JSON.stringify(value))", within: seconds)
        // A cancelled call answers "The script operation stopped", which is no failure of the source's.
        try Task.checkCancellation()
        if let error = envelope["error"]?.string { throw TVError.unsupported(MangaRuntime.readable(error)) }
        guard let text = envelope["value"]?.string,
              let answer = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]) as? [String: Any] else {
            throw TVError.unsupported(L10n.text("The comic source returned nothing."))
        }
        if let error = answer["error"] as? String { throw TVError.unsupported(MangaRuntime.readable(error)) }
        return answer["value"]
    }

    static func readable(_ error: String) -> String {
        let first = error.split(separator: "\n").first.map(String.init) ?? error
        if first.contains("did not finish in time") { return L10n.text("The comic source took too long to answer.") }
        return String(first.prefix(400))
    }

    static func json(_ value: Any?) -> String {
        guard let value, !(value is NSNull) else { return "null" }
        return (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    /// Calls the source's function at `path` with JSON-able arguments.
    public func call(_ key: String, _ path: String, _ arguments: [Any?], seconds: Double = 60) async throws -> Any? {
        guard !isTachiyomi(key), !isKomga(key), !isFile(key) else { throw TVError.unsupported(L10n.text("This comic source does not offer that.")) }
        shelf.hold(key)
        defer { letGo(key) }
        let session = try await session(key)
        let started = ContinuousClock.now, since = Date()
        do {
            let value = try await Self.call(session.script, "__venera.call(\(Self.json(path)), \(Self.json(arguments.map { $0 ?? NSNull() })))", seconds: seconds)
            Diagnostics.shared.record(.info, "manga.call", "source=\(key) \(path) ok \(started.duration(to: .now))")
            return value
        } catch is CancellationError {
            // A page the viewer left or a search they replaced: not the source's failure.
            throw CancellationError()
        } catch {
            Diagnostics.shared.record(.error, "manga.call", "source=\(key) \(path) failed: \(error.localizedDescription.prefix(300))")
            // The script's message ("Invalid status code: 403") hides why; the site's answer says.
            if var problem = MangaSiteProblem.latest(since: since) {
                problem.detail = error.localizedDescription
                throw problem
            }
            throw error
        }
    }

    func raw(_ key: String, _ expression: String, seconds: Double = 30) async throws -> Any? {
        shelf.hold(key)
        defer { letGo(key) }
        return try await Self.call(try await session(key).script, expression, seconds: seconds)
    }

    func host(_ key: String) async throws -> MangaHost { try await session(key).host }
}

// MARK: - The Venera API, typed

extension MangaRuntime {
    public func explore(_ key: String, page index: Int, cursor: MangaCursor?) async throws -> (shelves: [MangaShelf], page: MangaPage) {
        let kept = "\(key)|explore|\(index)"
        if cursor == nil, let entry = exploreKept[kept], entry.revision == revision(of: key),
           Date().timeIntervalSince(entry.date) < 10 * 60 { return entry.value }
        guard cursor == nil else { return try await exploreAfresh(key, page: index, cursor: cursor) }
        let flight = flightKey(key, kept)
        if exploreFlights.task(for: flight) != nil { return try await answer(key, flight, in: exploreFlights) }
        let id = UUID()
        let task = Task { () throws -> (shelves: [MangaShelf], page: MangaPage) in
            let value = try await self.exploreAfresh(key, page: index, cursor: nil)
            if self.mayPublish(key, flight), self.exploreFlights.isCurrent(flight, id),
               !value.shelves.contains(where: { $0.comics.contains(where: \.carriesPythonProxy) }),
               !value.page.comics.contains(where: \.carriesPythonProxy) {
                self.exploreKept[kept] = (Date(), flight.revision, value)
            }
            return value
        }
        exploreFlights.register(id, task, for: flight)
        return try await answer(key, flight, in: exploreFlights)
    }

    private func exploreAfresh(_ key: String, page index: Int, cursor: MangaCursor?) async throws -> (shelves: [MangaShelf], page: MangaPage) {
        if isPython(key) {
            // The home list `homeContent` answered with; it does not page.
            guard index == 0, cursor == nil else { return ([], MangaPage(comics: [], next: nil)) }
            let home = try await pythonHome(key, forExplore: true)
            if home.comics.isEmpty, !home.message.isEmpty {
                // Consume info's failed home once. Retry should ask the spider again.
                pythonHomes.removeValue(forKey: key)
                throw TVError.unsupported(home.message)
            }
            return ([], MangaPage(comics: home.comics, next: nil))
        }
        if isFile(key) {
            guard index == 0, cursor == nil, let installed = sources.installed(key) else {
                return ([], MangaPage(comics: [], next: nil))
            }
            return ([], MangaPage(comics: [try await ComicFiles.fileComic(installed)], next: nil))
        }
        if isTachiyomi(key) {
            let (info, _) = try await tachiyomiInfo(key)
            let kinds = info.supportsLatest ? ["popular", "latest"] : ["popular"]
            guard kinds.indices.contains(index) else { return ([], MangaPage(comics: [], next: nil)) }
            var number = 1
            if case .page(let value) = cursor { number = value }
            let value = try await TachiyomiHost.request(key: key, params: ["op": "explore", "kind": kinds[index], "page": "\(number)"])
            return ([], TachiyomiSource.page(value, source: key, requested: number))
        }
        if isKomga(key) {
            guard index == 0 else { return ([], MangaPage(comics: [], next: nil)) }
            var number = 1
            if case .page(let value) = cursor { number = value }
            return ([], try await KomgaSource.series(try KomgaSource.server(for: key), source: key, page: number))
        }
        let info = try await info(key)
        guard info.explore.indices.contains(index) else { return ([], MangaPage(comics: [], next: nil)) }
        let page = info.explore[index]
        switch page.type {
        case "multiPartPage", "singlePageWithMultiPart":
            let value = try await call(key, "explore.\(index).load", [NSNull()])
            if let parts = value as? [Any] {
                return (parts.compactMap { Self.shelf($0, source: key) }, MangaPage(comics: [], next: nil))
            }
            // singlePageWithMultiPart: {title: [comics]}
            let shelves = MangaValue.pairs(value).map { MangaShelf(title: $0.0, comics: MangaComic.list($0.1, source: key), viewMore: nil) }
            return (shelves.filter { !$0.comics.isEmpty }, MangaPage(comics: [], next: nil))
        case "mixed":
            let number: Int
            if case .page(let value) = cursor { number = value } else { number = 1 }
            let value = try await call(key, "explore.\(index).load", [number]) as? [String: Any]
            var shelves: [MangaShelf] = [], comics: [MangaComic] = []
            for part in value?["data"] as? [Any] ?? [] {
                if part is [Any] { comics += MangaComic.list(part, source: key) } else if let shelf = Self.shelf(part, source: key) { shelves.append(shelf) }
            }
            let maxPage = MangaValue.int(value?["maxPage"])
            return (shelves, MangaPage(comics: comics, next: maxPage.map { number < $0 ? .page(number + 1) : nil } ?? nil))
        default:
            return ([], try await list(key, page.paged ? "explore.\(index).load" : "explore.\(index).loadNext", cursor: cursor, paged: page.paged) { $0 })
        }
    }

    private static func shelf(_ value: Any?, source: String) -> MangaShelf? {
        guard let item = value as? [String: Any] else { return nil }
        let comics = MangaComic.list(item["comics"], source: source)
        guard !comics.isEmpty else { return nil }
        return MangaShelf(title: MangaValue.string(item["title"]) ?? "", comics: comics, viewMore: MangaJump(item["viewMore"]))
    }

    /// A paged list: `load(..., page)` answering {comics, maxPage}, or `loadNext(..., next)` answering {comics, next}.
    private func list(_ key: String, _ path: String, cursor: MangaCursor?, paged: Bool, arguments: ([Any?]) -> [Any?]) async throws -> MangaPage {
        if paged {
            var number = 1
            if case .page(let value) = cursor { number = value }
            let value = try await call(key, path, arguments([number])) as? [String: Any]
            let comics = MangaComic.list(value?["comics"], source: key)
            let maxPage = MangaValue.int(value?["maxPage"])
            let more = maxPage.map { number < $0 } ?? !comics.isEmpty
            return MangaPage(comics: comics, next: more && !comics.isEmpty ? .page(number + 1) : nil)
        }
        var token: Any? = nil
        if case .token(let value) = cursor { token = value }
        let value = try await call(key, path, arguments([token])) as? [String: Any]
        let comics = MangaComic.list(value?["comics"], source: key)
        return MangaPage(comics: comics, next: MangaValue.string(value?["next"]).map { .token($0) })
    }

    public func search(_ key: String, keyword: String, options: [String?], cursor: MangaCursor?) async throws -> MangaPage {
        if isFile(key) { return MangaPage(comics: [], next: nil) }
        if isPython(key) {
            var number = 1
            if case .page(let value) = cursor { number = value }
            let value = try await pythonRequest(key, params: ["wd": keyword, "pg": String(number)])
            return ComicPythonSource.page(value, source: key, requested: number)
        }
        if isTachiyomi(key) {
            let (info, _) = try await TachiyomiHost.$forSearch.withValue(true) { try await tachiyomiInfo(key) }
            var number = 1
            if case .page(let value) = cursor { number = value }
            let value = try await TachiyomiHost.request(key: key, params: [
                "op": "search", "query": keyword, "page": "\(number)",
                "filters": TachiyomiSource.filterStates(info, picks: options)])
            return TachiyomiSource.page(value, source: key, requested: number)
        }
        if isKomga(key) {
            var number = 1
            if case .page(let value) = cursor { number = value }
            return try await KomgaSource.series(try KomgaSource.server(for: key), source: key,
                                                search: keyword, page: number)
        }
        let info = try await info(key)
        guard info.canSearch else { return MangaPage(comics: [], next: nil) }
        return try await list(key, info.searchPaged ? "search.load" : "search.loadNext", cursor: cursor, paged: info.searchPaged) { [keyword, options.map { value -> Any in value ?? NSNull() }] + $0 }
    }

    public func category(_ key: String, name: String, param: String?, options: [String], cursor: MangaCursor?) async throws -> MangaPage {
        if isFile(key) { return MangaPage(comics: [], next: nil) }
        if isPython(key) {
            let home = try await pythonHome(key)
            // The category's id rides as its param; a jump that only named it is matched by name.
            let tid = param ?? home.categories.first { $0.name == name }?.id ?? name
            var number = 1
            if case .page(let value) = cursor { number = value }
            // Only this category's filter keys, position for position with the options its
            // page showed (`showWhen`): another category's keys never ride in `extend`. A
            // param naming no known id falls back to the category the page was opened as.
            let filterKeys = home.filterKeys[tid]
                ?? home.categories.first { $0.name == name }.flatMap { home.filterKeys[$0.id] } ?? []
            let extend = ComicPythonSource.extend(options: options, filterKeys: filterKeys)
            let filters = String(decoding: try JSONSerialization.data(withJSONObject: extend), as: UTF8.self)
            let value = try await pythonRequest(key, params: ["t": tid, "pg": String(number), "filters": filters])
            return ComicPythonSource.page(value, source: key, requested: number)
        }
        if isTachiyomi(key) {
            // A category is the Popular or Latest list; picks the viewer changed turn it into
            // the filtered search a Tachiyomi source browses by.
            let (info, _) = try await tachiyomiInfo(key)
            var number = 1
            if case .page(let value) = cursor { number = value }
            if TachiyomiSource.isDefault(info, picks: options) {
                let kind = param == "latest" && info.supportsLatest ? "latest" : "popular"
                let value = try await TachiyomiHost.request(key: key, params: ["op": "explore", "kind": kind, "page": "\(number)"])
                return TachiyomiSource.page(value, source: key, requested: number)
            }
            let value = try await TachiyomiHost.request(key: key, params: [
                "op": "search", "query": "", "page": "\(number)",
                "filters": TachiyomiSource.filterStates(info, picks: options.map(Optional.some))])
            return TachiyomiSource.page(value, source: key, requested: number)
        }
        if isKomga(key) {
            // A category is one of the server's libraries, named by its id.
            var number = 1
            if case .page(let value) = cursor { number = value }
            return try await KomgaSource.series(try KomgaSource.server(for: key), source: key,
                                                library: param, page: number)
        }
        return try await list(key, "categoryComics.load", cursor: cursor, paged: true) { [name, param ?? NSNull(), options] + $0 }
    }

    /// Where a detail-page tag leads, as the source's `comic.onClickTag` decides; nil when the
    /// source has no handler (or it answers nothing usable), and the caller searches the tag text.
    public func clickTag(_ key: String, namespace: String, tag: String) async -> MangaJump? {
        guard (try? await info(key))?.hasClickTag == true else { return nil }
        let value = try? await call(key, "comic.onClickTag", [namespace, tag], seconds: 30)
        return MangaJump(value ?? nil)
    }

    public func ranking(_ key: String, option: String, cursor: MangaCursor?) async throws -> MangaPage {
        // A Python spider has no ranking; its info offers none, so this is not reached for one.
        if isPython(key) { return MangaPage(comics: [], next: nil) }
        if isTachiyomi(key) { return MangaPage(comics: [], next: nil) }
        if isKomga(key) { return MangaPage(comics: [], next: nil) }
        if isFile(key) { return MangaPage(comics: [], next: nil) }
        return try await list(key, "categoryComics.ranking.load", cursor: cursor, paged: true) { [option] + $0 }
    }

    public func details(_ key: String, id: String, fresh: Bool = false) async throws -> MangaDetails {
        #if DEBUG
        // `-qaMangaFail <seconds>`: no comic loads, and it takes that long to say so.
        if let wait = UserDefaults.standard.string(forKey: "qaMangaFail").flatMap(Double.init) { try await Task.sleep(for: .seconds(wait)); throw URLError(.secureConnectionFailed) }
        #endif
        do {
            return try await onlineDetails(key, id: id, fresh: fresh)
        } catch {
            // A comic with cached chapters (#3700) opens offline from what was kept with them.
            if !(error is CancellationError), let kept = ComicDownloadIndex.shared.details(comic: MangaComic.identity(source: key, id: id)) { return kept }
            throw error
        }
    }

    public func onlineDetails(_ key: String, id: String, fresh: Bool) async throws -> MangaDetails {
        // A comic read from Cloud Files: its volumes are its chapters. Refresh asks the drive
        // again (#11626); without `fresh` the remembered volumes would answer for ten minutes.
        if ComicFiles.handles(key) { return try await ComicFiles.details(id, fresh: fresh) }
        // An installed comic file reads the same way, under its own source.
        if isFile(key) { return try await ComicFiles.details(id, sourceKey: key, fresh: fresh) }
        let kept = "\(key)|\(id)"
        let flight = flightKey(key, kept)
        // Anyone else shares the fetch already asking; Try Again asks afresh itself and
        // supersedes it, so later callers join the retry and the older fetch, whenever it
        // lands, neither replaces it in the map nor publishes over its answer.
        if !fresh, detailsFlights.task(for: flight) != nil { return try await answer(key, flight, in: detailsFlights) }
        if !fresh, let entry = detailsKept[kept], entry.revision == revision(of: key),
           Date().timeIntervalSince(entry.date) < 30 * 60 { return entry.details }
        let flightID = UUID()
        let task = Task { try await self.detailsAfresh(key, id: id, kept: kept, flight: flight, flightID: flightID) }
        detailsFlights.register(flightID, task, for: flight)
        return try await answer(key, flight, in: detailsFlights)
    }

    private func detailsAfresh(_ key: String, id: String, kept: String, flight: MangaFlightKey, flightID: UUID) async throws -> MangaDetails {
        let details: MangaDetails
        if isPython(key) {
            details = try ComicPythonSource.details(try await pythonRequest(key, params: ["ids": id]), id: id, source: key)
        } else if isKomga(key) {
            details = try await KomgaSource.details(try KomgaSource.server(for: key), id: id, source: key)
        } else if isTachiyomi(key) {
            let parts = TachiyomiSource.identityParts(id)
            var params = ["op": "details", "id": id, "url": parts.url]
            if !parts.memo.isEmpty { params["memo"] = parts.memo }
            details = try TachiyomiSource.details(try await TachiyomiHost.request(key: key, params: params), id: id, source: key)
        } else {
            details = try MangaDetails(try await call(key, "comic.loadInfo", [id], seconds: 120), id: id, source: key)
        }
        if mayPublish(key, flight), detailsFlights.isCurrent(flight, flightID),
           !details.comic.carriesPythonProxy, !details.recommend.contains(where: \.carriesPythonProxy),
           !Self.carriesPythonProxy([id, details.url] + details.thumbnails + details.chapters.map(\.id)) {
            if detailsKept.count > 60 { detailsKept = detailsKept.filter { Date().timeIntervalSince($0.value.date) < 30 * 60 } }
            detailsKept[kept] = (Date(), flight.revision, details)
        }
        return details
    }

    /// Page image addresses of a chapter (`nil` for a one-shot comic). `fresh` asks the source
    /// (or the drive) again even for a chapter cached for reading offline, whose kept page list
    /// would otherwise hide pictures added since it was cached (#11629); if asking fails, the
    /// cached list still answers, so a refresh without a connection loses nothing.
    public func pages(_ key: String, comic: String, chapter: String?, fresh: Bool = false) async throws -> [String] {
        let saved = ComicDownloadIndex.shared.pages(comic: MangaComic.identity(source: key, id: comic), chapter: chapter)
        if !fresh, let saved { return saved }
        do {
            return try await listedPages(key, comic: comic, chapter: chapter, fresh: fresh)
        } catch {
            if let saved, !(error is CancellationError) { return saved }
            throw error
        }
    }

    private func listedPages(_ key: String, comic: String, chapter: String?, fresh: Bool) async throws -> [String] {
        if ComicFiles.handles(key) { return try await ComicFiles.pages(comic: comic, chapter: chapter, fresh: fresh) }
        if isFile(key) { return try await ComicFiles.pages(comic: comic, chapter: chapter, fresh: fresh) }
        let id = "\(key)|\(comic)|\(chapter ?? "")"
        if !fresh, let kept = pageLists[id], kept.revision == revision(of: key),
           Date().timeIntervalSince(kept.date) < 30 * 60 { return kept.pages }
        let flight = flightKey(key, id)
        if pagesFlights.task(for: flight) != nil { return try await answer(key, flight, in: pagesFlights) }
        let flightID = UUID()
        let task = Task { try await self.pagesAfresh(key, comic: comic, chapter: chapter, id: id, flight: flight, flightID: flightID) }
        pagesFlights.register(flightID, task, for: flight)
        return try await answer(key, flight, in: pagesFlights)
    }

    private func pagesAfresh(_ key: String, comic: String, chapter: String?, id: String, flight: MangaFlightKey, flightID: UUID) async throws -> [String] {
        let images: [String]
        var complete = true
        if isPython(key) {
            // The chapter carries its play line; a one-shot comic plays by its own id.
            let parts = chapter.map(ComicPythonSource.chapterParts) ?? (flag: "", value: comic)
            let value = try await pythonRequest(key, params: ["flag": parts.flag, "play": parts.value])
            images = ComicPythonSource.pics(value)
        } else if isKomga(key) {
            // A chapter is a book; a one-shot series' only book is its chapter too.
            guard let chapter else { throw TVError.unsupported(L10n.text("This chapter has no pages.")) }
            images = try await KomgaSource.pages(try KomgaSource.server(for: key), book: chapter)
        } else if isTachiyomi(key) {
            // A one-shot comic reads its own address as the chapter.
            let parts = TachiyomiSource.identityParts(chapter ?? comic)
            var params = ["op": "pages", "chapterUrl": parts.url]
            if !parts.memo.isEmpty { params["chapterMemo"] = parts.memo }
            var answer = TachiyomiSource.pages(try await TachiyomiHost.request(key: key, params: params))
            // Asked once more for the pages it left out. Whatever is still missing doesn't keep the rest from being
            // read, but the short list isn't kept: opening the chapter again asks for all of it.
            if answer.unresolved > 0 {
                if let again = try? await TachiyomiHost.request(key: key, params: params) {
                    let second = TachiyomiSource.pages(again)
                    if second.images.count > answer.images.count { answer = second }
                }
                try Task.checkCancellation()
            }
            if answer.unresolved > 0 {
                complete = false
                Diagnostics.shared.record(.warning, "manga", "tachiyomi pages unresolved=\(answer.unresolved) of=\(answer.unresolved + answer.images.count)")
            }
            images = answer.images
        } else {
            // Long enough for a site's waits: 拷贝漫画's script sleeps 40 s per "too many requests".
            let value = try await call(key, "comic.loadEp", [comic, chapter ?? NSNull()], seconds: 180) as? [String: Any]
            images = MangaValue.strings(value?["images"])
        }
        guard !images.isEmpty else { throw TVError.unsupported(L10n.text("This chapter has no pages.")) }
        if complete, mayPublish(key, flight), pagesFlights.isCurrent(flight, flightID), !Self.carriesPythonProxy([comic, chapter ?? ""] + images) {
            if pageLists.count > 40 { pageLists = pageLists.filter { Date().timeIntervalSince($0.value.date) < 30 * 60 } }
            pageLists[id] = (Date(), flight.revision, images)
        }
        return images
    }

    /// Forgets a chapter's kept page list, so the next `pages` asks the source again. Page addresses
    /// can be signed and expire inside the 30 minutes the list is kept; retrying the same dead
    /// addresses could never succeed.
    public func forgetPages(_ key: String, comic: String, chapter: String?) {
        let id = "\(key)|\(comic)|\(chapter ?? "")"
        pageLists[id] = nil
        // A fetch already asking for these pages is asking for the same dead addresses:
        // nobody joins it now, and its answer is not put back when it lands.
        pagesFlights.invalidate(request: id)
    }

    /// Where reading stopped, for a source that keeps it on its server (Komga): the
    /// reader's page is reported back, once per page. Other sources keep nothing here.
    nonisolated public func reportProgress(_ key: String, chapter: String?, page: Int, pageCount: Int) {
        guard isKomga(key), let chapter, !chapter.isEmpty else { return }
        Task { await KomgaProgress.shared.report(source: key, book: chapter, page: page, pageCount: pageCount) }
    }

    public func signIn(_ key: String, account: String, password: String) async throws {
        guard !isTachiyomi(key), !isKomga(key), !isFile(key) else { throw TVError.unsupported(L10n.text("This comic source does not offer that.")) }
        _ = try await call(key, "account.login", [account, password])
        sourceData.set(key, "account", [account, password])
        await forgetKept(key)
    }

    public func signIn(_ key: String, cookies: [String]) async throws {
        guard !isTachiyomi(key), !isKomga(key), !isFile(key) else { throw TVError.unsupported(L10n.text("This comic source does not offer that.")) }
        let valid = try await call(key, "account.loginWithCookies.validate", [cookies]) as? Bool ?? false
        guard valid else { throw TVError.unsupported(L10n.text("The source did not accept these cookies.")) }
        sourceData.set(key, "account", "ok")
        await forgetKept(key)
    }

    /// Signed in on the source's own website (#10508): the cookies the page set for its
    /// site go in the jar its requests read. A source declaring `loginWithCookies` fields
    /// is asked to validate them first, as pasted cookies are; a refusal keeps nothing
    /// and marks nothing, so the reader is not shown signed in on cookies it rejected.
    /// A Cloudflare ticket passed on the page only works with the page's `userAgent`, so it goes to the relay with it
    /// rather than in the jar, where the source's own User-Agent would spoil it. Venera's `onLoginSuccess` then runs.
    public func signInOnWebsite(_ key: String, cookies all: [HTTPCookie], cookieFields: [String], userAgent: String? = nil) async throws {
        guard !isTachiyomi(key), !isKomga(key), !isFile(key) else { throw TVError.unsupported(L10n.text("This comic source does not offer that.")) }
        let tickets = all.filter { $0.name == "cf_clearance" }, cookies = all.filter { $0.name != "cf_clearance" }
        guard !cookies.isEmpty else { throw TVError.unsupported(L10n.text("Not signed in yet.")) }
        if let userAgent {
            for ticket in tickets {
                let domain = ticket.domain.hasPrefix(".") ? String(ticket.domain.dropFirst()) : ticket.domain
                await CloudflareRelay.shared.remember(CloudflareClearance(domain: domain, cookies: [ticket.name: ticket.value], userAgent: userAgent,
                                                                          expires: ticket.expiresDate ?? Date().addingTimeInterval(1800)))
            }
        }
        if !cookieFields.isEmpty {
            let values = cookieFields.map { field in cookies.first { $0.name == field }?.value ?? "" }
            let valid = try await call(key, "account.loginWithCookies.validate", [values]) as? Bool ?? false
            guard valid else { throw TVError.unsupported(L10n.text("The source did not accept these cookies.")) }
        }
        MangaCookieJar.shared.add(cookies)
        // Optional in Venera: a source with nothing to do after signing in has none, and the cookies are enough.
        _ = try? await call(key, "account.loginWithWebview.onLoginSuccess", [])
        sourceData.set(key, "account", "ok")
        await forgetKept(key)
    }

    public func signOut(_ key: String) async {
        guard !isTachiyomi(key), !isKomga(key), !isFile(key) else { return }
        _ = try? await call(key, "account.logout", [])
        sourceData.set(key, "account", nil)
        await forgetKept(key)
    }

    public func runSettingCallback(_ key: String, setting: String) async throws {
        guard !isTachiyomi(key), !isKomga(key), !isFile(key) else { return }
        _ = try await call(key, "settings.\(setting).callback", [])
        await forgetKept(key)
    }

    /// Headers (and a possibly different address) for covers, from the source's onThumbnailLoad. An entry
    /// for every cover the source answered for, "no headers needed" as an empty set; a cover missing
    /// from the answer was not answered for — the ask failed or was cancelled — and must not be
    /// remembered as an empty success. `needsConfig` marks a cover whose config asks for more than an
    /// address and headers (onResponse, modifyImage, onLoadFailed, a method or a body): it loads
    /// through `imageConfig` whole, or its callbacks would be silently dropped.
    public func thumbnailRequests(_ key: String, urls: [String]) async -> [String: (url: String, headers: [String: String], needsConfig: Bool)] {
        var seen = Set<String>()
        let urls = urls.filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !urls.isEmpty else { return [:] }
        if isKomga(key) {
            // Covers sit behind the server's account, as its pages do — but the account
            // goes only to the server's own origin, so a cover address anywhere else
            // is answered with no headers and loads (or not) on its own. Every cover
            // is answered for, so an empty set is a kept answer, not a failed ask.
            guard let server = try? KomgaSource.server(for: key) else { return [:] }
            var out: [String: (url: String, headers: [String: String], needsConfig: Bool)] = [:]
            for url in urls {
                out[url] = (url, URL(string: url).map { server.headers(for: $0) } ?? [:], false)
            }
            return out
        }
        // A Python spider's covers load as they come, through its proxy when it made them so.
        if isPython(key) {
            var out: [String: (url: String, headers: [String: String], needsConfig: Bool)] = [:]
            for url in urls { out[url] = (url, [:], false) }
            return out
        }
        if isTachiyomi(key) {
            // One at a time: the plugin worker queues only a couple of interactive calls, and
            // a cover grid asking at once would be turned away as busy.
            var out: [String: (url: String, headers: [String: String], needsConfig: Bool)] = [:]
            for url in urls {
                if Task.isCancelled { break }
                guard let value = try? await TachiyomiHost.request(key: key, params: ["op": "headers", "url": url]) else { continue }
                out[url] = (url, TachiyomiSource.headers(value), false)
            }
            return out
        }
        let info: MangaSourceInfo
        do { info = try await self.info(key) } catch { return [:] }
        guard info.hasThumbnailConfig else {
            var out: [String: (url: String, headers: [String: String], needsConfig: Bool)] = [:]
            for url in urls { out[url] = (url, [:], false) }
            return out
        }
        guard let value = try? await raw(key, "__venera.thumbnailHeaders(\(Self.json(urls)))") as? [String: Any] else { return [:] }
        var out: [String: (url: String, headers: [String: String], needsConfig: Bool)] = [:]
        for (url, item) in value {
            guard let item = item as? [String: Any] else { continue }
            out[url] = (MangaValue.string(item["url"]) ?? url,
                        (item["headers"] as? [String: Any] ?? [:]).compactMapValues { MangaValue.string($0) },
                        item["needsConfig"] as? Bool ?? false)
        }
        return out
    }

    struct ImageConfig {
        var id: Int
        var request: MangaHTTP.Request
        var onResponse: Bool
        var modifyImage: Bool
        var onLoadFailed: Bool
        /// A page whose Mihon extension handles the loaded picture itself (`TachiyomiPage`), by its address.
        var extensionPage: String?
    }

    /// The source's runtime stays open until `release(_:config:)`: the config lives there, and the page's onResponse,
    /// modifyImage and onLoadFailed scripts run there later.
    func imageConfig(_ key: String, kind: String, url: String, comic: String?, chapter: String?) async throws -> ImageConfig {
        if isPython(key) {
            // No image callback: the page address loads as it came, through the spider's
            // proxy when it made it so. Its `playerContent` header is not wired up yet.
            guard let target = URL(string: url) else {
                throw TVError.unsupported(L10n.text("The page address is invalid."))
            }
            return ImageConfig(id: 0, request: MangaHTTP.Request(url: target), onResponse: false,
                               modifyImage: false, onLoadFailed: false)
        }
        if isKomga(key) {
            guard let target = URL(string: url) else {
                throw TVError.unsupported(L10n.text("The page address is invalid."))
            }
            var request = MangaHTTP.Request(url: target)
            // The account only on the server's own origin; a page address anywhere
            // else loads without it. Cookies stay out of it either way.
            request.headers = try KomgaSource.server(for: key).headers(for: target)
            request.isolatedCookies = true
            return ImageConfig(id: 0, request: request, onResponse: false, modifyImage: false, onLoadFailed: false)
        }
        if isTachiyomi(key) {
            guard let target = URL(string: url) ?? url.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)) else {
                throw TVError.unsupported(L10n.text("The page address is invalid."))
            }
            var request = MangaHTTP.Request(url: target)
            let value = try await TachiyomiHost.request(key: key, params: ["op": "headers", "url": url])
            request.headers = TachiyomiSource.headers(value)
            return ImageConfig(id: 0, request: request, onResponse: false, modifyImage: false, onLoadFailed: false,
                               extensionPage: value["handlesImages"] as? Bool == true ? url : nil)
        }
        shelf.hold(key)
        var kept = false
        defer { if !kept { letGo(key) } }
        let value = try await raw(key, "__venera.imageConfig(\(Self.json(kind)), \(Self.json(url)), \(Self.json(comic)), \(Self.json(chapter)))") as? [String: Any] ?? [:]
        guard let config = Self.imageConfig(value, fallbackAddress: url) else {
            throw TVError.unsupported(L10n.text("The page address is invalid."))
        }
        kept = true
        return config
    }

    /// One image config as the prelude describes it — the first ask and an `onLoadFailed`
    /// retry answer in the same shape, and both are read whole here.
    private static func imageConfig(_ value: [String: Any], fallbackAddress: String? = nil) -> ImageConfig? {
        guard let address = MangaValue.string(value["url"]) ?? fallbackAddress,
              let target = URL(string: address) ?? address.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)) else {
            return nil
        }
        var request = MangaHTTP.Request(url: target, method: MangaValue.string(value["method"]) ?? "GET")
        request.headers = (value["headers"] as? [String: Any] ?? [:]).compactMapValues { MangaValue.string($0) }
        if let body = value["body"] as? String { request.body = Data(base64Encoded: body) }
        return ImageConfig(id: MangaValue.int(value["id"]) ?? 0, request: request, onResponse: value["onResponse"] as? Bool ?? false,
                           modifyImage: value["modifyImage"] as? Bool ?? false, onLoadFailed: value["onLoadFailed"] as? Bool ?? false)
    }

    func transformResponse(_ key: String, config: Int, data: Data) async throws -> Data {
        guard !isTachiyomi(key), !isKomga(key), !isFile(key) else { return data }
        let value = try await raw(key, "__venera.onResponse(\(config), \(Self.json(data.base64EncodedString())))", seconds: 60)
        return Data(base64Encoded: MangaValue.string(value) ?? "") ?? data
    }

    /// The config `onLoadFailed` answers with, whole: its method and body load the retry,
    /// and its onResponse/modifyImage flags — not the failed config's — decide what runs on
    /// the bytes. Taking only its address and headers fetched encrypted covers raw.
    func retryConfig(_ key: String, config: Int) async -> ImageConfig? {
        guard !isTachiyomi(key), !isKomga(key), !isFile(key) else { return nil }
        guard let value = try? await raw(key, "__venera.onLoadFailed(\(config))") as? [String: Any] else { return nil }
        return Self.imageConfig(value)
    }

    /// Runs the config's modifyImage script on the decoded page.
    func modify(_ key: String, config: Int, image: CGImage) async throws -> CGImage {
        guard !isTachiyomi(key), !isKomga(key), !isFile(key) else { return image }
        shelf.hold(key)
        defer { letGo(key) }
        return try await modify(in: session(key), config: config, image: image)
    }

    /// One page at a time per source: the scripts' images share the source's store, which is emptied after each
    /// page. The reader loads several pages at once, and one page's cleanup used to drop the next page's image
    /// before its script ran, so that page stayed scrambled (#836). The scripts run one at a time anyway.
    func modify(in session: Session, config: Int, image: CGImage) async throws -> CGImage {
        let previous = session.modifying
        let work = Task {
            await previous?.value
            return try await Self.unscramble(session, config: config, image: image)
        }
        session.modifying = Task { _ = try? await work.value }
        return try await work.value
    }

    private static func unscramble(_ session: Session, config: Int, image: CGImage) async throws -> CGImage {
        let bitmaps = session.host.bitmaps
        guard let input = bitmaps.add(image) else { return image }
        defer { bitmaps.clear() }
        let output = MangaValue.int(try await Self.call(session.script, "__venera.modify(\(config), \(input))", seconds: 30)) ?? input
        return bitmaps.image(output) ?? image
    }

    /// Lets go of what `imageConfig` held. A runtime that closed since (reset) took its configs with it: none starts
    /// just to release one.
    func release(_ key: String, config: Int) async {
        guard !isTachiyomi(key), !isKomga(key), !isFile(key) else { return }
        defer { letGo(key) }
        guard let session = sessions[key] else { return }
        _ = try? await Self.call(session.script, "__venera.release(\(config))", seconds: 5)
    }
}

/// What an in-flight fetch is filed under (MangaRuntime): the request it asks, and the
/// source revision and kept-answer generation standing when it started. Sign-in/out, a
/// setting and reset bump the generation (`forgetKept`); an update moves the revision.
/// Either way a later caller files under a different key and never joins the older fetch.
struct MangaFlightKey: Hashable {
    let request: String
    let revision: String
    let generation: Int

    /// Whether the revision and generation this fetch started under still stand.
    func matches(revision: String, generation: Int) -> Bool {
        self.revision == revision && self.generation == generation
    }
}

/// The fetches already asking for one kind of answer, by `MangaFlightKey`. Registering
/// under a key a fetch already holds supersedes it (a details Try Again): the older fetch
/// loses its waiters when `isCurrent` goes false for it, so it
/// cannot publish, and its removal cannot take the newer fetch out of the map.
final class MangaFlights<Value: Sendable> {
    private var flights: [MangaFlightKey: (id: UUID, task: Task<Value, Error>, waiters: Int)] = [:]

    func task(for key: MangaFlightKey) -> Task<Value, Error>? { flights[key]?.task }

    func register(_ id: UUID, _ task: Task<Value, Error>, for key: MangaFlightKey) {
        flights[key] = (id, task, 0)
    }

    func join(_ key: MangaFlightKey) -> (UUID, Task<Value, Error>)? {
        guard let flight = flights[key] else { return nil }
        flights[key]?.waiters += 1
        return (flight.id, flight.task)
    }

    func isCurrent(_ key: MangaFlightKey, _ id: UUID) -> Bool { flights[key]?.id == id }

    /// Removes the fetch under `key`, but only the one that registered as `id`.
    func remove(_ key: MangaFlightKey, if id: UUID) {
        guard let flight = flights[key], flight.id == id else { return }
        if flight.waiters <= 1 { flights[key] = nil }
        else { flights[key]?.waiters -= 1 }
    }

    /// Drops every fetch asking `request`, whatever revision or generation it started
    /// under (`forgetPages`): nobody joins one, and none of them can publish.
    func invalidate(request: String) {
        flights = flights.filter { $0.key.request != request }
    }
}

/// The comic runtimes' bookkeeping (MangaRuntime): which sources are in use, and which idle runtimes close first.
struct MangaRuntimeShelf {
    let limit: Int
    /// Sources with an open runtime, least recently used first.
    private(set) var recent: [String] = []
    /// Calls using each source, by key.
    private var busy: [String: Int] = [:]

    init(limit: Int) { self.limit = max(1, limit) }

    mutating func touch(_ key: String) {
        recent.removeAll { $0 == key }
        recent.append(key)
    }

    mutating func remove(_ key: String) { recent.removeAll { $0 == key } }
    mutating func hold(_ key: String) { busy[key, default: 0] += 1 }
    mutating func letGo(_ key: String) {
        let left = busy[key, default: 1] - 1
        busy[key] = left > 0 ? left : nil
    }
    func inUse(_ key: String) -> Bool { busy[key] != nil }

    /// The idle runtimes to close so that no more than `limit` stay open, least recently used first. Ones in use stay
    /// open however many there are.
    mutating func overflow() -> [String] {
        var closing: [String] = [], index = 0
        while recent.count > limit, index < recent.count {
            if busy[recent[index]] != nil { index += 1; continue }
            closing.append(recent.remove(at: index))
        }
        return closing
    }

    /// Every idle runtime, to close.
    mutating func idle() -> [String] {
        let closing = recent.filter { busy[$0] == nil }
        recent.removeAll { busy[$0] == nil }
        return closing
    }
}
