import Foundation
#if os(macOS)
import os
#endif

/// Music extensions bring their own script and have no subscription or drive sign-ins.
actor MusicPythonHost {
    static let shared = MusicPythonHost()

    /// A script update opens a new interpreter session but keeps the extension's profile.
    struct Source: Sendable {
        let profile: String
        let session: String
        let script: String

        static func profileKey(_ id: String) -> String { "music-" + PluginChecksum.sha256(Data(id.utf8)) }

        init(id: String, script: String) {
            profile = Self.profileKey(id)
            session = profile + "-" + PluginChecksum.sha256(Data(script.utf8))
            self.script = script
        }

        func input(root: URL, job: URL) -> [String: JSONValue] {
            ["kind": .string("musicdl"), "session": .string(session), "cache": .string(job.path),
             "profile": .string(root.appendingPathComponent("Profiles/" + profile).path),
             "script": .string(job.appendingPathComponent("plugin.py").path), "source": .string(script)]
        }
    }

    /// Where sessions and profiles (the helpers a source fetched, what its client keeps) live: Caches on every platform,
    /// since a music source keeps no sign-ins and everything in it can be fetched again.
    static var storageRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.tvbox.yingxia/MusicPython", isDirectory: true)
    }

    func request(id: String, script: String, function: String, argument: String, seconds: Double) async throws -> String {
        try Task.checkCancellation()
        let source = Source(id: id, script: script)
        let params = ["function": function, "argument": argument]
        let envelope = try await MusicHTTP.withTimeout(seconds) {
            #if os(macOS)
            return try await self.localRequest(source, params: params)
            #else
            let root = Self.storageRoot
            let job = root.appendingPathComponent("Sessions/" + source.session, isDirectory: true)
            try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: root.appendingPathComponent("Profiles/" + source.profile, isDirectory: true),
                                                    withIntermediateDirectories: true)
            var input = source.input(root: root, job: job)
            input["params"] = .object(params.mapValues(JSONValue.string))
            input["timeoutSeconds"] = .number(seconds)
            return try await EmbeddedPythonHost.shared.requestMusic(input, search: function == "search")
            #endif
        }
        try Task.checkCancellation()
        return try Self.result(envelope)
    }

    static func result(_ envelope: [String: JSONValue]) throws -> String {
        if envelope["errorCode"]?.string == "source_timeout" { throw MusicProviderError.timeout }
        if envelope["errorCode"]?.string == "request_cancelled" { throw CancellationError() }
        if let error = PluginFailure.message(envelope) { throw TVError.unsupported(error) }
        guard case .string(let text) = envelope["result"], !text.isEmpty else {
            throw TVError.unsupported(L10n.text("The plugin returned no content. Try another source."))
        }
        return text
    }

    func close(id: String) async {
        let profile = Source.profileKey(id)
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

        init(source: Source) throws {
            guard LocalJarHost.pythonAvailable, let resources = Bundle.main.resourceURL else {
                throw TVError.unsupported(L10n.text("This source requires a Python runtime, which is not available on this platform."))
            }
            key = source.session
            let root = MusicPythonHost.storageRoot
            let job = root.appendingPathComponent("Sessions/" + UUID().uuidString, isDirectory: true)
            let profile = root.appendingPathComponent("Profiles/" + source.profile, isDirectory: true)
            try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
            do {
                try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
                let request = job.appendingPathComponent("request.json")
                try JSONEncoder().encode(source.input(root: root, job: job)).write(to: request)
                process = try LocalJarProcess(host: resources.appendingPathComponent("PythonHost"), job: job,
                                              request: request, cacheRoot: job, profile: profile,
                                              context: "music session=\(job.lastPathComponent)", runtime: .python, accounts: false)
            } catch {
                try? FileManager.default.removeItem(at: job)
                throw error
            }
        }
    }

    private var sessions: [String: Session] = [:]

    private func localRequest(_ source: Source, params: [String: String]) async throws -> [String: JSONValue] {
        try Task.checkCancellation()
        let session: Session
        if let current = sessions[source.profile], current.key == source.session, current.process.isRunning {
            session = current
        } else {
            sessions.removeValue(forKey: source.profile)?.process.stop()
            session = try Session(source: source)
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
            while sessions.count > MusicExtensionRuntime.maximumSessions,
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
