import Foundation
#if os(macOS)
import os
#endif

/// A Python comic source's spider (`ComicPythonSource`), run by the same Python host as the
/// video spiders: `kind: "comic"` keeps the loopback media proxy a spider serves its cover
/// and page images through, and the calls are the TVBox params the host already answers.
/// Like a music extension it brings its own script and has no subscription, so it names its
/// own profile and session instead of a `Site`; a script update opens a new session and
/// keeps the profile (what the spider cached).
actor ComicPythonHost {
    static let shared = ComicPythonHost()
    private static let homeTimeout: Double = 60

    struct Source: Sendable {
        let profile: String
        let session: String
        let script: String

        static func profileKey(_ key: String) -> String { "comic-" + PluginChecksum.sha256(Data(key.utf8)) }

        init(key: String, script: String) {
            profile = Self.profileKey(key)
            session = profile + "-" + PluginChecksum.sha256(Data(script.utf8))
            self.script = script
        }

        func input(key: String, origin: URL?, root: URL, job: URL, params: [String: String]) -> [String: JSONValue] {
            ["kind": .string("comic"), "session": .string(session), "cache": .string(job.path),
             "profile": .string(root.appendingPathComponent("Profiles/" + profile).path),
             "script": .string(job.appendingPathComponent("plugin.py").path), "source": .string(script),
             // The host reads `?extend=` off the api address when no ext is given; a comic
             // spider's ext is the address it was installed from, when it has one.
             "api": .string(origin?.absoluteString ?? ""), "key": .string(key), "ext": .string(""),
             "params": .object(params.mapValues(JSONValue.string)),
             // The home call is the browse page's first load (init, homeContent and the home
             // list in one): a site that cannot be reached should say so in about a minute,
             // not spin through the long deadline a chapter's pages may need.
             "timeoutSeconds": .number(params.isEmpty ? ComicPythonHost.homeTimeout : 170)]
        }
    }

    /// Where sessions and profiles live: Caches on every platform, as a music extension's do.
    /// A comic spider keeps no sign-ins of the app's; what it caches it can fetch again.
    static var storageRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.tvbox.yingxia/ComicPython", isDirectory: true)
    }

    /// One TVBox call (`params` as the video host takes them), answering the host's envelope; `result(_:)` reads the
    /// spider's result object out of it on the caller's side (a `[String: Any]` can't cross actors). The script is the
    /// installed one, read by the caller from the sources folder.
    func request(key: String, script: String, origin: URL?, params: [String: String]) async throws -> [String: JSONValue] {
        // Bound startup and queuing too, including the Mac process whose chapter timeout is longer.
        if params.isEmpty {
            return try await RaceGate.run(seconds: Self.homeTimeout, timeout: URLError(.timedOut)) {
                try await self.call(key: key, script: script, origin: origin, params: params)
            }
        }
        return try await call(key: key, script: script, origin: origin, params: params)
    }

    private func call(key: String, script: String, origin: URL?, params: [String: String]) async throws -> [String: JSONValue] {
        try Task.checkCancellation()
        let source = Source(key: key, script: script)
        #if os(macOS)
        let envelope = try await localRequest(source, key: key, origin: origin, params: params)
        #else
        let root = Self.storageRoot
        let job = root.appendingPathComponent("Sessions/" + source.session, isDirectory: true)
        try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Profiles/" + source.profile, isDirectory: true),
                                                withIntermediateDirectories: true)
        let envelope = try await EmbeddedPythonHost.shared.requestManga(
            source.input(key: key, origin: origin, root: root, job: job, params: params),
            search: params["wd"] != nil)
        #endif
        try Task.checkCancellation()
        return envelope
    }

    static func result(_ envelope: [String: JSONValue]) throws -> [String: Any] {
        if envelope["errorCode"]?.string == "request_cancelled" { throw CancellationError() }
        if let error = PluginFailure.message(envelope) { throw TVError.unsupported(error) }
        guard let text = envelope["result"]?.string, !text.isEmpty,
              let value = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw TVError.unsupported(L10n.text("The plugin returned no content. Try another source."))
        }
        // A spider that could not answer says why in `msg` beside an empty list or address.
        if let message = MangaValue.string(value["msg"]), !message.isEmpty,
           (value["list"] as? [Any])?.isEmpty != false, MangaValue.strings(value["pics"]).isEmpty,
           MangaValue.string(value["url"])?.isEmpty != false, value["class"] == nil {
            throw TVError.unsupported(message)
        }
        return value
    }

    /// Closes the source's spider, so its next call opens it afresh: after it was updated or
    /// removed, its loopback proxy must not go on serving the old script's images.
    func close(key: String) async {
        let profile = Source.profileKey(key)
        #if os(macOS)
        sessions.removeValue(forKey: profile)?.process.stop()
        #else
        _ = await EmbeddedPythonHost.shared.restart(profile: profile)
        #endif
    }

    #if os(macOS)
    private final class Session {
        let key: String
        let process: LocalJarProcess
        var active = 0
        var used = ContinuousClock.now

        init(source: Source, key: String, origin: URL?, home: Bool) throws {
            guard LocalJarHost.pythonAvailable, let resources = Bundle.main.resourceURL else {
                throw TVError.unsupported(L10n.text("This source requires a Python runtime, which is not available on this platform."))
            }
            self.key = source.session
            let root = ComicPythonHost.storageRoot
            let job = root.appendingPathComponent("Sessions/" + UUID().uuidString, isDirectory: true)
            let profile = root.appendingPathComponent("Profiles/" + source.profile, isDirectory: true)
            try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
            do {
                try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
                let request = job.appendingPathComponent("request.json")
                // The params travel with each call; the file names the session and its script.
                var input = source.input(key: key, origin: origin, root: root, job: job, params: [:])
                input["home"] = .bool(home)
                try JSONEncoder().encode(input).write(to: request)
                process = try LocalJarProcess(host: resources.appendingPathComponent("PythonHost"), job: job,
                                              request: request, cacheRoot: job, profile: profile,
                                              context: "comic session=\(job.lastPathComponent)", timeout: 180,
                                              runtime: .python, accounts: false)
            } catch {
                try? FileManager.default.removeItem(at: job)
                throw error
            }
        }
    }

    private var sessions: [String: Session] = [:]

    private func localRequest(_ source: Source, key: String, origin: URL?, params: [String: String]) async throws -> [String: JSONValue] {
        try Task.checkCancellation()
        let session: Session
        if let current = sessions[source.profile], current.key == source.session, current.process.isRunning {
            session = current
        } else {
            sessions.removeValue(forKey: source.profile)?.process.stop()
            session = try Session(source: source, key: key, origin: origin, home: params.isEmpty)
            sessions[source.profile] = session
        }
        session.active += 1
        defer {
            session.active -= 1
            session.used = .now
            // The process queue may still be winding down after cancellation. Never hand it to the next call.
            if session.active == 0, Task.isCancelled, sessions[source.profile] === session {
                sessions.removeValue(forKey: source.profile)?.process.stop()
            }
            while sessions.count > 4,
                  let oldest = sessions.filter({ $0.value.active == 0 }).min(by: { $0.value.used < $1.value.used }) {
                sessions.removeValue(forKey: oldest.key)?.process.stop()
            }
        }
        return try await Self.send(params, to: session.process)
    }

    /// The deadline covers queueing too. Release the caller immediately and let the serial
    /// process queue stop an interrupted command or skip a call that had not yet started.
    private static func send(_ params: [String: String], to process: LocalJarProcess) async throws -> [String: JSONValue] {
        let reply = OneShot<[String: JSONValue]>()
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                reply.set(continuation)
                if Task.isCancelled { reply.resume(.failure(CancellationError())); return }
                Task {
                    do {
                        let result = try await process.request(params, trace: UUID().uuidString, cancelled: { cancelled.withLock { $0 } })
                        reply.resume(.success(result))
                    } catch { reply.resume(.failure(error)) }
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
            reply.resume(.failure(CancellationError()))
        }
    }
    #endif
}
