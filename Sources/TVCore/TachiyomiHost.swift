import Foundation

/// Runs a Tachiyomi/Mihon extension source in the embedded JVM, beside the TVBox JAR spiders:
/// the same worker, archive store and envelope (`EmbeddedJarHost.request(input:)`), with
/// `api` "tachiyomi" and the installed source's key (`<packageName>#<sourceId>`) as `ext`, so
/// the host picks that source out of the extension. An empty `ext` asks which sources the
/// extension holds, which is how installing probes it. Every call is an `op` in `params`
/// (all values strings) and answers a JSON object as the envelope's result string; the mapping
/// onto the comic models is `TachiyomiSource`'s.
enum TachiyomiHost {
    /// A search over every comic source asks each one for its `info` first. Those calls run beside the searches: on the
    /// lane of what the viewer is waiting for, two at a time, all but a few sources were turned away as "busy".
    @TaskLocal static var forSearch = false

    /// One call to an installed source. Its archive is read from the sources folder, downloaded
    /// again first when this device has none (`MangaSources.fetchedData`).
    static func request(key: String, params: [String: String]) async throws -> [String: Any] {
        let data = try await MangaSources.shared.fetchedData(key)
        return try await request(data: data, key: key, ext: key, params: params)
    }

    /// The sources an archive holds, for installing it before any of them is an entry.
    static func probe(data: Data) async throws -> [TachiyomiSource.Info] {
        let value = try await request(data: data, key: "", ext: "", params: ["op": "info"])
        return TachiyomiSource.infos(value)
    }

    private static func request(data: Data, key: String, ext: String, params: [String: String]) async throws -> [String: Any] {
        guard EmbeddedJarHost.available else {
            throw TVError.unsupported("The on-device plugin runtime is missing from this build.")
        }
        try EmbeddedJarHost.refuseNonArchive(data)
        let (digest, jar) = try EmbeddedJarHost.store(data)
        let root = EmbeddedJarHost.storageRoot
        // Sources from one archive share a runtime, as TVBox spiders do; each source keeps its
        // own session, and the extension's preferences live under its package's profile, so an
        // update (a new digest, a new session) keeps them.
        let packageName = ext.split(separator: "#", maxSplits: 1).first.map(String.init) ?? ""
        let profileKey = PluginChecksum.sha256(Data(("tachiyomi:" + packageName).utf8))
        let sessionKey = PluginChecksum.sha256(Data(("tachiyomi:" + ext).utf8))
        let session = ext.isEmpty ? "tachiyomi-probe-" + digest : sessionKey + "-" + digest
        let job = root.appendingPathComponent(session, isDirectory: true)
        let runtime = root.appendingPathComponent("Runtimes", isDirectory: true).appendingPathComponent(digest, isDirectory: true)
        try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
        let input: [String: JSONValue] = [
            "session": .string(session), "runtime": .string(digest),
            "runtimeCache": .string(runtime.path), "jar": .string(jar.path),
            "cache": .string(job.path),
            "conversionCache": .string(root.appendingPathComponent("Converted").path),
            "profile": .string(root.appendingPathComponent(profileKey).appendingPathComponent("profile").path),
            "api": .string("tachiyomi"), "key": .string(key), "ext": .string(ext),
            "params": .object(params.mapValues(JSONValue.string)),
            "deadline": .number(deadline(params["op"] ?? "")),
        ]
        let started = ContinuousClock.now
        do {
            let op = params["op"] ?? "", search = op == "search" || forSearch
            let result = if search || op == "info" || op == "headers" || op == "image" {
                try await PluginQueue.retrying { try await EmbeddedJarHost.shared.request(input: input, search: search) }
            } else { try await EmbeddedJarHost.shared.request(input: input, search: false) }
            guard let value = (try? JSONSerialization.jsonObject(with: Data(result.utf8))) as? [String: Any] else {
                throw TVError.unsupported(L10n.text("The comic source returned nothing."))
            }
            Diagnostics.shared.record(.info, "tachiyomi.call",
                                      "source=\(key) \(params["op"] ?? "") ok \(started.duration(to: .now))")
            return value
        } catch is CancellationError {
            // A page the viewer left or a search they replaced: not the source's failure.
            throw CancellationError()
        } catch {
            Diagnostics.shared.record(.error, "tachiyomi.call",
                                      "source=\(key) \(params["op"] ?? "") failed: \(error.localizedDescription.prefix(300))")
            throw error
        }
    }

    /// Seconds the host may work on a call before it stops it, as a spider's deadline is set:
    /// a list or a chapter list is one site request, a chapter's pages may be several.
    private static func deadline(_ op: String) -> Double {
        switch op {
        case "headers", "image", "preferences": 30
        case "info": 60
        case "explore", "search": 90
        default: 120
        }
    }
}
