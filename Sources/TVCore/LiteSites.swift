import Foundation

/// JavaScript ports of TVBox `csp_` JAR spiders. The app bundles none: Yingxia's own subscription lists them
/// (`yingxiaPorts`, see `CloudSources.ports`), and they run on the in-process QuickJS runtime on every platform,
/// with no JVM, DEX conversion or native guard.
///
/// A ported source is still a JAR source (`runtime == .jar`): its port is tried first, and when the
/// port fails or answers with nothing usable, the request goes to the source's JAR spider instead.
enum LiteSites {
    /// The port for a `csp_` class in `ports` (class name without the prefix -> script), or nil when there is none.
    static func script(for api: String, in ports: [String: URL]) -> URL? {
        guard api.hasPrefix("csp_") else { return nil }
        return ports[String(api.dropFirst(4))]
    }

    /// Why a port's answer counts as unsupported, so the JAR should answer instead; nil when it is usable.
    /// Search may legitimately find nothing, and later pages or a filtered category may be empty, so none of these falls back.
    static func unusable(_ json: [String: JSONValue], params: [String: String]) -> String? {
        func empty(_ key: String) -> Bool { json[key]?.array?.isEmpty ?? true }
        if params["play"] != nil {
            if let message = CatalogClient.providerError(json) { return message }
            let url = json["url"]
            return url == nil || url?.string?.isEmpty == true || url?.array?.isEmpty == true ? "no playback URL" : nil
        }
        if params["ids"] != nil { return empty("list") ? "no details" : nil }
        if params["wd"] != nil || params["filters"] != nil { return nil }
        if let category = params["t"] { return !category.isEmpty && (params["pg"] ?? "1") == "1" && empty("list") ? "no videos" : nil }
        return empty("class") && empty("list") ? "no categories" : nil
    }
}

/// Sources whose port recently fell back. They go straight to the JAR for a while, so one source does
/// not pay for a failing port on every request or mix the port's ids with the JAR's mid-session.
actor LiteFallback {
    static let shared = LiteFallback()
    static let cooldown: TimeInterval = 30 * 60
    private var fellBack: [String: Date] = [:]

    func prefersPort(_ key: String) -> Bool {
        guard let since = fellBack[key] else { return true }
        if Date().timeIntervalSince(since) < Self.cooldown { return false }
        fellBack[key] = nil
        return true
    }
    func record(_ key: String) { fellBack[key] = Date() }
}

extension Site {
    /// The port tried before this source's JAR spider, if Yingxia's subscription lists one. A source whose
    /// ext is itself a script (drpy-style `csp_` loaders) keeps the JAR: the port cannot run that script.
    public var liteScript: URL? { liteScript(in: CloudSources.ports) }

    func liteScript(in ports: [String: URL]) -> URL? {
        guard type == 3, !extIsScript else { return nil }
        return LiteSites.script(for: api, in: ports)
    }
    /// Whether the source can run its lite port here.
    public var runsLitePort: Bool { liteScript != nil && ScriptRuntime.available }
    /// The runtime a request starts on: QuickJS for a runnable port, otherwise `runtime`.
    public var preferredRuntime: SourceRuntime { runsLitePort ? .javascript : runtime }

    private var extIsScript: Bool {
        guard let ext = raw["ext"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !ext.hasPrefix("{") else { return false }
        let path = ext.split(separator: "?", maxSplits: 1).first.map(String.init) ?? ext
        return path.hasSuffix(".js") || path.hasSuffix(".py")
    }
}
