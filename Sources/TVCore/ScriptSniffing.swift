import Foundation

extension Site {
    /// A type 3 api that is a web address naming no `.js` or `.py` file, such as a short link or a
    /// script server's `?id=` address. A JAR class name is never an address, so what the address
    /// serves decides how it runs.
    var needsSniffing: Bool {
        guard type == 3, detectedRuntime == nil, runtime == .jar else { return false }
        let scheme = URL(string: api.trimmingCharacters(in: .whitespacesAndNewlines))?.scheme?.lowercased()
        return scheme == "http" || scheme == "https"
    }

    /// What a downloaded spider is, when its content says so, whatever its address is called.
    /// Python spiders build on the shell's `base.spider` module, or declare a `class Spider` of their
    /// own with the CatVod methods (#2156); a JavaScript spider hands the host a spider object
    /// (`isJavaScriptSpider`); a private script names its language.
    static func sniffedRuntime(_ data: Data) -> SourceRuntime? {
        guard !data.starts(with: Data("PK".utf8)) else { return nil }
        if let sealed = PrivateScript.header(of: data) { return sealed.runtime }
        let text = String(decoding: data.prefix(256 * 1024), as: UTF8.self)
        let python = #/(?m)^[ \t]*(from[ \t]+base(\.spider)?[ \t]+import|import[ \t]+base\.spider)\b/#
        if text.contains(python) { return .python }
        let page = text.first(where: { !$0.isWhitespace && $0 != "\u{FEFF}" }) == "<"
        let spiderClass = #/(?m)^class[ \t]+Spider\b/#
        let method = #/(?m)^[ \t]+def[ \t]+(homeContent|categoryContent|detailContent|searchContent|playerContent)[ \t]*\([ \t]*self\b/#
        if !page, text.contains(spiderClass), text.contains(method) { return .python }
        return isJavaScriptSpider(data) ? .javascript : nil
    }
}

extension Subscription {
    /// Downloads each source `Site.needsSniffing` names and records what it turned out to be.
    /// One that fails to download or isn't recognized stays a JAR class, as TVBox reads it.
    func sniffingScripts(http: HTTPClient) async -> Subscription {
        var sites = sites
        let pending = sites.indices.filter { sites[$0].needsSniffing }
        guard !pending.isEmpty else { return self }
        // A few at a time, as the badge pictures are fetched (`BadgePackDownloads`): every pending site
        // at once held each answer whole — up to `HTTPClient.subscriptionLimit` apiece — so a subscription
        // naming many script addresses could hold them all in memory together. A finished one lets the
        // next start, so a slow site holds only its own place.
        let found = await withTaskGroup(of: (Int, SourceRuntime?).self) { group in
            var queue = pending[...]
            func next() {
                guard !Task.isCancelled, let index = queue.popFirst() else { return }
                let site = sites[index], origin = origin
                group.addTask {
                    guard let url = try? site.scriptURL(origin: origin),
                          let (data, _) = try? await http.get(url, limit: HTTPClient.subscriptionLimit) else { return (index, nil) }
                    return (index, Site.sniffedRuntime(data))
                }
            }
            for _ in 0..<6 { next() }
            var found: [(Int, SourceRuntime?)] = []
            while let result = await group.next() {
                found.append(result)
                next()
            }
            return found
        }
        for (index, runtime) in found {
            sites[index].detectedRuntime = runtime
            Diagnostics.shared.record(.info, "subscription", "sniffed source=\(sites[index].key) host=\(URL(string: sites[index].api)?.host() ?? "-") runtime=\(runtime.map { "\($0)" } ?? "unknown")")
        }
        return Subscription(origin: origin, importedAt: importedAt, sites: sites, lives: lives, raw: raw)
    }
}
