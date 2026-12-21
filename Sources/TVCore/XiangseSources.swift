import Foundation

/// Xiangse （香色闺阁 / StandarReader) text book sources, converted to the Legado shape the novel engine
/// already runs. A Xiangse source is an alias wrapper (`{"alias": {sourceName, sourceUrl, searchBook,
/// bookDetail, chapterList, chapterContent, bookWorld}}`), as JSON or as an `.xbs` file (the same JSON
/// under XXTEA with the format's fixed key). Its field rules are XPath (or JSONPath) with an optional
/// `||@js:` tail, which the Legado engine reads as-is once the tail is wrapped; its `requestInfo` scripts
/// run with `config`/`params`/`result` provided by a small shim in the converted source's `jsLib`, and
/// answer a URL string or `{url, POST, httpParams, httpHeaders}`, which the shim turns into a Legado
/// rule URL. What cannot be converted — a `JS` parser, an encrypted or binary response, a non-text
/// source — is refused with the reason instead of being imported broken.
enum XiangseSources {
    /// The converted sources a Xiangse file holds, or nil when the data isn't one (or none converts).
    static func list(from data: Data) -> [NovelSource]? {
        let converted = convert(data)
        return converted.sources.isEmpty ? nil : converted.sources
    }

    /// Every entry of a Xiangse file that couldn't convert, as "alias: reason" — also when the rest
    /// converted, so a partial import can name what it left out. Empty when it isn't a Xiangse file.
    static func failures(from data: Data) -> [String] { convert(data).failures }

    private struct Failure: Error { var reason: String }

    private static func convert(_ data: Data) -> (sources: [NovelSource], failures: [String]) {
        guard let entries = entries(from: data), !entries.isEmpty else { return ([], []) }
        var sources: [NovelSource] = []
        var seen = Set<String>()
        var failures: [String] = []
        for entry in entries {
            switch entry {
            case .malformed(let label, let reason):
                failures.append("\(label): \(reason)")
            case .source(let alias, let object):
                do {
                    var legado = try convert(object, alias: alias)
                    // Two sources on one site keep both: the alias tells their keys (and cookie jars) apart.
                    if let key = legado["bookSourceUrl"] as? String, seen.contains(key) {
                        legado["bookSourceUrl"] = key + "#" + alias
                    }
                    if let source = NovelSource(object: legado) {
                        if seen.insert(source.key).inserted { sources.append(source) }
                        else { failures.append("\(alias): it duplicates another source in the file") }
                    } else { failures.append("\(alias): it converts to no usable source") }
                } catch let error as Failure {
                    failures.append("\(alias): \(error.reason)")
                } catch {
                    failures.append("\(alias): \(error.localizedDescription)")
                }
            }
        }
        return (sources, failures)
    }

    /// One entry of a Xiangse file, named by its alias (or its array index when it has none): a source
    /// object to convert, or a malformed entry that is named as a failure instead of dropped.
    private enum Entry {
        case source(String, [String: Any])
        case malformed(String, String)
    }

    /// The entries of a Xiangse file — an alias wrapper, one source on its own, or an array of either —
    /// or nil when the data isn't one. The format is identified first (an action object under
    /// `searchBook`/`bookDetail`/`chapterList`/`chapterContent`/`bookWorld`, which a Legado source's
    /// string rules and a subscription source's `ruleArticles` never are); once it is, every entry is
    /// accounted for, so a sibling missing its `sourceUrl` is a named failure, not silently dropped.
    private static func entries(from data: Data) -> [Entry]? {
        let json = (try? JSONSerialization.jsonObject(with: data)) ?? xbsJSON(data)
        guard let json else { return nil }
        let actionKeys = ["searchBook", "bookDetail", "chapterList", "chapterContent", "bookWorld"]
        func looksLikeSource(_ object: [String: Any]) -> Bool {
            actionKeys.contains { object[$0] is [String: Any] }
                || (text(object["sourceUrl"]) != nil && actionKeys.contains { object[$0] != nil })
        }
        func label(_ object: [String: Any], _ fallback: String) -> String {
            let name = text(object["sourceName"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return name.isEmpty ? fallback : name
        }
        /// The entries one value holds when it is Xiangse-shaped (a source, or a wrapper of sources);
        /// nil when it isn't, so other formats are left to their own readers.
        func shaped(_ value: Any, fallback: String) -> [Entry]? {
            guard let object = value as? [String: Any] else { return nil }
            if looksLikeSource(object) { return [.source(label(object, fallback), object)] }
            let wrapper = object.values.contains { ($0 as? [String: Any]).map(looksLikeSource) ?? false }
            guard wrapper else { return nil }
            return object.keys.sorted().map { alias in
                guard let entry = object[alias] as? [String: Any] else {
                    return .malformed(alias, "it is not a source object")
                }
                return .source(alias, entry)
            }
        }
        if let array = json as? [Any] {
            let found = array.enumerated().map { shaped($0.element, fallback: "[\($0.offset)]") }
            guard found.contains(where: { $0 != nil }) else { return nil }
            return array.enumerated().flatMap { index, element -> [Entry] in
                if let entries = found[index] { return entries }
                // A malformed sibling of a Xiangse entry is still an entry: name it by index (or by
                // its own name) and let conversion say what is wrong with it.
                if let object = element as? [String: Any] { return [.source(label(object, "[\(index)]"), object)] }
                return [.malformed("[\(index)]", "it is not a source object")]
            }
        }
        return shaped(json, fallback: "[0]")
    }

    // MARK: One source

    private static func convert(_ source: [String: Any], alias: String) throws -> [String: Any] {
        guard let host = text(source["sourceUrl"])?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty else {
            throw Failure(reason: "it has no sourceUrl")
        }
        let type = text(source["sourceType"]) ?? ""
        guard type.isEmpty || type == "text" else { throw Failure(reason: "sourceType \"\(type)\" is not a text source") }
        var actions: [String: [String: Any]] = [:]
        for name in ["searchBook", "bookDetail", "chapterList", "chapterContent"] {
            guard let raw = source[name] else { continue }
            guard let action = raw as? [String: Any] else {
                throw Failure(reason: "\(name) is not an action object")
            }
            if !action.isEmpty { actions[name] = action }
        }
        var world: [(String, [String: Any])] = []
        if let raw = source["bookWorld"] {
            guard let bookWorld = raw as? [String: Any] else { throw Failure(reason: "bookWorld is not an object") }
            for title in bookWorld.keys.sorted() {
                guard let action = bookWorld[title] as? [String: Any], rule(action["list"], "bookWorld") != nil else {
                    throw Failure(reason: "bookWorld \"\(title)\" has no list rule")
                }
                world.append((title, action))
            }
            func order(_ action: [String: Any]) -> Double {
                let value = text(action["_sIndex"]).flatMap { Double($0) } ?? 0
                return value.isFinite ? value : 0
            }
            world.sort { (order($0.1), $0.0) < (order($1.1), $1.0) }
        }
        for (name, action) in actions.map({ ($0.key, $0.value) }) + world.map({ ("bookWorld", $0.1) }) {
            let parser = text(action["parserID"]) ?? "DOM"
            guard parser.uppercased() == "DOM" else { throw Failure(reason: "\(name) uses the \(parser) parser") }
            let format = text(action["responseFormatType"]) ?? ""
            guard ["", "html", "json", "xml"].contains(format) else {
                throw Failure(reason: "\(name) answers \(format), which cannot be converted")
            }
            if let decrypt = text(action["responseDecryptType"]), !decrypt.isEmpty {
                throw Failure(reason: "\(name) decrypts its response (\(decrypt))")
            }
        }
        // The chapter list and the chapter text are what reading a book needs: an action that is
        // present but carries no usable rule would import as a source that can never open a chapter.
        guard let chapterList = actions["chapterList"] else { throw Failure(reason: "it has no chapterList") }
        guard rule(chapterList["list"], "chapterList") != nil else {
            throw Failure(reason: "chapterList has no list rule")
        }
        guard rule(chapterList["title"], "chapterList") != nil else {
            throw Failure(reason: "chapterList has no title rule")
        }
        guard rule(chapterList["url"] ?? chapterList["detailUrl"], "chapterList") != nil else {
            throw Failure(reason: "chapterList has no url rule")
        }
        guard let chapterContent = actions["chapterContent"] else { throw Failure(reason: "it has no chapterContent") }
        guard rule(chapterContent["content"], "chapterContent") != nil else {
            throw Failure(reason: "chapterContent has no content rule")
        }
        let sourceHeaders = headers(source["httpHeaders"])

        // Every action by the name the shim knows it: the four core ones, then each category.
        var named = actions
        for (index, entry) in world.enumerated() { named["bookWorld_\(index)"] = entry.1 }
        var functions: [String] = []
        var configs: [String: Any] = [:]
        var hasRequest: Set<String> = []
        for (name, action) in named {
            var actionHeaders = sourceHeaders
            for (key, value) in headers(action["httpHeaders"]) { actionHeaders[key] = value }
            configs[name] = ["host": text(action["host"]) ?? host, "httpHeaders": actionHeaders]
            if let function = requestFunction(name, action) { functions.append(function); hasRequest.insert(name) }
        }
        let shim = shimJS
            .replacingOccurrences(of: "__ACTIONS__", with: jsonText(configs))
            .replacingOccurrences(of: "__SOURCE__", with: jsonText(["host": host, "httpHeaders": sourceHeaders]))
        func suffix(_ name: String, next: Bool = false) -> String? {
            guard hasRequest.contains(name) else { return nil }
            let params = next ? "__xsParams({lastResponse:{nextPageUrl:result}})"
                              : "__xsParams({queryInfo:{url:result,detailUrl:result}})"
            let js = "__xsRequestUrl(__xsReq_\(name),\(jsLiteral(name)),\(params),result)"
            return ",{\"js\":\(jsLiteral(js))}"
        }
        func bookFields(_ action: [String: Any], _ name: String) -> [String: Any] {
            var fields: [String: Any] = [:]
            func put(_ key: String, _ value: String?) { if let value { fields[key] = value } }
            put("bookList", rule(action["list"], name))
            put("name", rule(action["bookName"] ?? action["title"], name))
            put("author", rule(action["author"], name))
            put("coverUrl", rule(action["cover"], name))
            put("intro", rule(action["desc"], name))
            put("kind", rule(action["cat"], name))
            put("lastChapter", rule(action["lastChapterTitle"], name))
            put("wordCount", rule(action["wordCount"], name))
            put("bookUrl", rule(action["detailUrl"] ?? action["url"], name, suffix: suffix("bookDetail")))
            return fields
        }

        var header = sourceHeaders
        for action in actions.values { for (key, value) in headers(action["httpHeaders"]) { header[key] = value } }
        var legado: [String: Any] = [
            "bookSourceUrl": host,
            "bookSourceName": text(source["sourceName"]) ?? (alias.hasPrefix("[") ? host : alias),
            "bookSourceGroup": "香色闺阁",
            "bookSourceComment": text(source["desc"]) ?? "",
            "bookSourceType": 0,
            "enabled": enabled(source["enable"]),
            "enabledExplore": !world.isEmpty,
            "header": jsonText(header),
            "jsLib": shim + "\n" + functions.joined(separator: "\n"),
        ]
        if let weight = text(source["weight"]).flatMap({ Int($0) }) { legado["customOrder"] = weight }
        // A `lastModifyTime` that isn't a usable time (non-finite, negative, or so large that
        // milliseconds overflow) is left out rather than trapping the conversion or the import.
        if let modified = text(source["lastModifyTime"])?.trimmingCharacters(in: .whitespacesAndNewlines),
           let seconds = Double(modified), seconds.isFinite, seconds >= 0, seconds <= Double(Int64.max) / 1000 {
            legado["lastUpdateTime"] = Int64(seconds * 1000)
        }

        if let search = actions["searchBook"] {
            legado["ruleSearch"] = bookFields(search, "searchBook")
            if hasRequest.contains("searchBook") {
                legado["searchUrl"] = "<js>__xsRequest(__xsReq_searchBook,'searchBook',__xsParams({keyWord:key,pageIndex:page}),null)</js>"
            }
        }
        if let first = world.first {
            legado["ruleExplore"] = bookFields(first.1, "bookWorld_0")
            var kinds: [[String: Any]] = []
            for (index, entry) in world.enumerated() {
                let name = "bookWorld_\(index)"
                // A category's own filters are the kinds: each carries its value into `params.filters`.
                var entries: [(String, String?)] = [(entry.0, nil)]
                if let moreKeys = entry.1["moreKeys"] as? [String: Any],
                   let filters = text(moreKeys["requestFilters"]), filters.contains("::") {
                    let lines = filters.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    if let key = lines.first {
                        let parsed = lines.dropFirst().compactMap { line -> (String, String?)? in
                            let parts = line.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
                            guard parts.count == 3, parts[1].isEmpty else { return nil }
                            let value = String(parts[2])
                            return (String(parts[0]), ",filter:\(jsLiteral(value)),filters:{\(jsLiteral(key)):\(jsLiteral(value))}")
                        }
                        if !parsed.isEmpty { entries = parsed }
                    }
                }
                for (title, extra) in entries {
                    let url = hasRequest.contains(name)
                        ? "<js>__xsRequest(__xsReq_\(name),'\(name)',__xsParams({pageIndex:page\(extra ?? "")}),null)</js>"
                        : host
                    kinds.append(["title": title, "url": url])
                }
            }
            legado["exploreUrl"] = jsonText(kinds)
        }
        if let detail = actions["bookDetail"] {
            var info: [String: Any] = [:]
            func put(_ key: String, _ value: String?) { if let value { info[key] = value } }
            put("name", rule(detail["bookName"] ?? detail["title"], "bookDetail"))
            put("author", rule(detail["author"], "bookDetail"))
            put("intro", rule(detail["desc"], "bookDetail"))
            put("kind", rule(detail["cat"], "bookDetail"))
            put("coverUrl", rule(detail["cover"], "bookDetail"))
            put("lastChapter", rule(detail["lastChapterTitle"], "bookDetail"))
            put("wordCount", rule(detail["wordCount"], "bookDetail"))
            var toc = rule(detail["detailUrl"] ?? detail["url"], "bookDetail", suffix: suffix("chapterList"))
            if toc == nil, let chapterSuffix = suffix("chapterList") {
                toc = "@js:(function(){return String(book.bookUrl||'').replace(/,\\{\"js\":\"__xsRequestUrl[\\s\\S]*\\}$/,'')+\(jsLiteral(chapterSuffix));})()"
            }
            put("tocUrl", toc)
            legado["ruleBookInfo"] = info
        }
        if let list = actions["chapterList"] {
            var toc: [String: Any] = [:]
            func put(_ key: String, _ value: String?) { if let value { toc[key] = value } }
            put("chapterList", rule(list["list"], "chapterList"))
            put("chapterName", rule(list["title"], "chapterList"))
            put("chapterUrl", rule(list["url"] ?? list["detailUrl"], "chapterList", suffix: suffix("chapterContent")))
            put("nextTocUrl", rule(list["nextPageUrl"], "chapterList", suffix: suffix("chapterList", next: true)))
            legado["ruleToc"] = toc
        }
        if let content = actions["chapterContent"] {
            var rules: [String: Any] = [:]
            func put(_ key: String, _ value: String?) { if let value { rules[key] = value } }
            put("content", rule(content["content"], "chapterContent"))
            put("title", rule(content["title"], "chapterContent"))
            put("nextContentUrl", rule(content["nextPageUrl"], "chapterContent", suffix: suffix("chapterContent", next: true)))
            legado["ruleContent"] = rules
        }
        return legado
    }

    /// An action's `requestInfo` as a shim function, or nil when it just passes the previous address on.
    private static func requestFunction(_ name: String, _ action: [String: Any]) -> String? {
        let request = (text(action["requestInfo"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if request.isEmpty || request == "%@result" { return nil }
        if request.lowercased().hasPrefix("@js:") {
            return "function __xsReq_\(name)(config,params,result){\(request.dropFirst(4))}"
        }
        return "function __xsReq_\(name)(config,params,result){return \(jsLiteral(request));}"
    }

    // MARK: Field rules

    /// A Xiangse field rule as a Legado one: XPath/JSONPath segments keep their `||` fallback, an
    /// `@replace:` segment becomes Legado's `##pattern##replacement`, and an `@js:` tail runs inside a
    /// function (Legado scripts are evaluated, so a bare `return` is illegal there) with `config` and
    /// `params` provided. `suffix` is appended to a URL rule's answer: the next action's request script.
    private static func rule(_ value: Any?, _ action: String, suffix: String? = nil) -> String? {
        guard var text = text(value)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        text = text.replacingOccurrences(of: "%@js", with: "@js:").replacingOccurrences(of: "%@replace", with: "@replace:")
        var head = text
        var tail: String?
        if let range = text.range(of: "@js:", options: .caseInsensitive) {
            head = String(text[..<range.lowerBound])
            tail = String(text[range.upperBound...])
        }
        head = head.trimmingCharacters(in: .whitespacesAndNewlines)
        while head.hasSuffix("|") { head.removeLast(); head = head.trimmingCharacters(in: .whitespaces) }
        if head.contains("@replace:") {
            var segments = head.components(separatedBy: "||").flatMap { $0.components(separatedBy: "|") }
            if let last = segments.last, last.contains("@replace:") {
                segments.removeLast()
                let parts = last.components(separatedBy: "@replace:")
                let replacement = parts[0], pattern = parts.dropFirst().joined(separator: "@replace:")
                let base = segments.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "||")
                if replacement.contains("%@result") {
                    let pieces = replacement.components(separatedBy: "%@result")
                    var expression = pieces[0].isEmpty ? "''" : jsLiteral(pieces[0])
                    for piece in pieces.dropFirst() {
                        expression += "+String(result||'')" + (piece.isEmpty ? "" : "+\(jsLiteral(piece))")
                    }
                    tail = "return \(expression);" + (tail ?? "")
                    head = base
                } else {
                    head = base + "##" + pattern.trimmingCharacters(in: .whitespaces) + "##" + replacement
                }
            }
        }
        if !head.isEmpty, !head.contains("##") {
            head = head.components(separatedBy: "||")
                .map { segment -> String in
                    var segment = segment.trimmingCharacters(in: .whitespaces)
                    if segment.hasPrefix("@path:") { segment = String(segment.dropFirst(6)) }
                    return slashJSONPath(segment)
                }
                .filter { !$0.isEmpty }
                .joined(separator: "||")
        }
        let strip = ".replace(/,\\{\"js\":\"__xsRequestUrl[\\s\\S]*\\}$/,'')"
        if let tail {
            var body = "(function(){var config=__xsConfig(\(jsLiteral(action)));var params=__xsParams({});\(tail)})()"
            if let suffix { body = "(function(){var __v=\(body);return String(__v||'')\(strip)+\(jsLiteral(suffix));})()" }
            return head.isEmpty ? "@js:\(body)" : head + "@js:" + body
        }
        if let suffix {
            guard !head.isEmpty else { return nil }
            return head + "@js:(function(){return String(result||'')\(strip)+\(jsLiteral(suffix));})()"
        }
        return head.isEmpty ? nil : head
    }

    /// Xiangse's slash JSONPath (`data/list[1]/title`, indices 1-based) as the `$.` form (0-based).
    private static func slashJSONPath(_ segment: String) -> String {
        guard !segment.hasPrefix("/"), !segment.hasPrefix("$"), !segment.hasPrefix("@") else { return segment }
        let parts = segment.split(separator: "/")
        guard parts.count > 1 else { return segment }
        var out = "$"
        for part in parts {
            var name = part
            var indices: [Int] = []
            while name.hasSuffix("]"), let open = name.lastIndex(of: "[") {
                guard let index = Int(name[name.index(after: open)..<name.index(before: name.endIndex)]) else { return segment }
                indices.insert(index, at: 0)
                name = name[..<open]
            }
            guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }),
                  name.first?.isNumber != true else { return segment }
            out += "." + name
            for index in indices { out += "[\(index > 0 ? index - 1 : index)]" }
        }
        return out
    }

    // MARK: Small helpers

    private static func text(_ value: Any?) -> String? {
        switch value {
        case let string as String: string
        case let number as NSNumber: number.stringValue
        default: nil
        }
    }

    private static func enabled(_ value: Any?) -> Bool {
        switch value {
        case let bool as Bool: bool
        case let number as NSNumber: number.intValue != 0
        case let string as String: !["0", "false", ""].contains(string.lowercased())
        default: true
        }
    }

    /// `httpHeaders` as a map, or as the lenient single-quoted text older sources write.
    private static func headers(_ value: Any?) -> [String: String] {
        if let map = value as? [String: Any] {
            return map.reduce(into: [:]) { if let value = text($1.value) { $0[$1.key] = value } }
        }
        if let string = value as? String, !string.isEmpty,
           let object = try? JSONSerialization.jsonObject(with: Data(string.replacingOccurrences(of: "'", with: "\"").utf8)),
           let map = object as? [String: Any] {
            return headers(map)
        }
        return [:]
    }

    private static func jsonText(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func jsLiteral(_ string: String) -> String {
        guard let data = try? JSONEncoder().encode(string) else { return "\"\"" }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: .xbs

    /// An `.xbs` file's JSON: XXTEA over the JSON bytes padded to a word, the plain length in the last
    /// word, under the format's fixed key (the first 16 bytes of its key string).
    private static func xbsJSON(_ data: Data) -> Any? {
        guard data.count >= 8, data.count % 4 == 0 else { return nil }
        let key: [UInt8] = [0xE5, 0x87, 0xBC, 0xE8, 0xA4, 0x86, 0xE6, 0xBB, 0xBF, 0xE9, 0x87, 0x91, 0xE6, 0xBA, 0xA1, 0xE5]
        func words(_ bytes: [UInt8]) -> [UInt32] {
            stride(from: 0, to: bytes.count, by: 4).map { offset in
                (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[offset + $1]) << UInt32($1 * 8) }
            }
        }
        var values = words([UInt8](data))
        let keyWords = words(key)
        let count = values.count
        let rounds = 6 + 52 / count
        var sum = UInt32(rounds) &* 0x9E3779B9
        var y = values[0]
        func mx(_ y: UInt32, _ z: UInt32, _ p: Int, _ e: UInt32) -> UInt32 {
            (((z >> 5) ^ (y << 2)) &+ ((y >> 3) ^ (z << 4))) ^ ((sum ^ y) &+ (keyWords[(p & 3) ^ Int(e)] ^ z))
        }
        for _ in 0..<rounds {
            let e = (sum >> 2) & 3
            for p in stride(from: count - 1, through: 1, by: -1) {
                let z = values[p - 1]
                values[p] &-= mx(y, z, p, e)
                y = values[p]
            }
            let z = values[count - 1]
            values[0] &-= mx(y, z, 0, e)
            y = values[0]
            sum &-= 0x9E3779B9
        }
        var bytes: [UInt8] = []
        for word in values { for shift in [0, 8, 16, 24] { bytes.append(UInt8(word >> UInt32(shift) & 0xFF)) } }
        let length = Int(values[count - 1])
        guard length <= bytes.count - 4, length > bytes.count - 8 else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(bytes.prefix(length)))
    }

    /// The `config`/`params` a Xiangse script expects, and its answer as a Legado rule URL.
    private static let shimJS = #"""
    var __xsActions = __ACTIONS__;
    var __xsSource = __SOURCE__;
    function __xsConfig(a){ var x=__xsActions[a]||{}; return {host:x.host||__xsSource.host, httpHeaders:x.httpHeaders||__xsSource.httpHeaders}; }
    function __xsParams(x){ var p={keyWord:'',pageIndex:1,offset:0,filter:'',filters:{},queryInfo:{},responseUrl:'',lastResponse:{}};
     try{ if(typeof baseUrl!=='undefined'&&baseUrl) p.responseUrl=baseUrl; }catch(e){}
     try{ if(typeof key!=='undefined'&&key!=null) p.keyWord=key; }catch(e){}
     try{ if(typeof page!=='undefined'&&page) p.pageIndex=page; }catch(e){}
     try{ if(typeof book!=='undefined'&&book){ p.queryInfo={url:book.bookUrl,detailUrl:book.bookUrl,title:book.name}; } }catch(e){}
     try{ if(typeof chapter!=='undefined'&&chapter&&chapter.url){ p.queryInfo={url:chapter.url,detailUrl:chapter.url,title:chapter.title}; } }catch(e){}
     if(x) for(var k in x) p[k]=x[k]; return p; }
    function __xsTemplate(u,params,host){ u=String(u==null?'':u);
     u=u.replace(/%@keyWord/g,encodeURIComponent(params.keyWord||'')).replace(/%@pageIndex/g,String(params.pageIndex||1))
        .replace(/%@offset/g,String(params.offset||0)).replace(/%@filter/g,encodeURIComponent(params.filter||''))
        .replace(/%@result/g,String((params.queryInfo&&(params.queryInfo.detailUrl||params.queryInfo.url))||''));
     if(u&&!/^https?:\/\//i.test(u)){ if(u.indexOf('//')===0) u='https:'+u; else u=String(host||'').replace(/\/+$/,'')+(u.charAt(0)==='/'?u:'/'+u); }
     return u; }
    function __xsCharset(v){ v=String(v||''); if(v==='2147485234')return 'gbk'; if(v==='2147485232')return 'gb2312'; return v; }
    function __xsLegado(r,action,params){ var cfg=__xsConfig(action);
     if(r==null) return '';
     if(typeof r==='string') return __xsTemplate(r,params,cfg.host);
     var url=__xsTemplate(r.url||'',params,cfg.host); var opt={};
     var post=r.POST===true||String(r.POST).toLowerCase()==='true'||String(r.POST).toUpperCase()==='POST';
     var hp=r.httpParams;
     if(hp&&typeof hp==='object'){ var pairs=[]; for(var k in hp) pairs.push(encodeURIComponent(k)+'='+encodeURIComponent(hp[k]==null?'':hp[k]));
       if(post) opt.body=pairs.join('&'); else if(pairs.length) url+=(url.indexOf('?')<0?'?':'&')+pairs.join('&'); }
     else if(typeof hp==='string'&&hp){ if(post) opt.body=hp; else url+=(url.indexOf('?')<0?'?':'&')+hp; }
     if(post) opt.method='POST';
     if(r.httpHeaders&&typeof r.httpHeaders==='object') opt.headers=r.httpHeaders;
     if(r.webView===true||String(r.webView)==='true'){ opt.webView=true; if(r.webViewJs) opt.webJs=String(r.webViewJs); }
     var cs=__xsCharset(r.responseEncode||r.charset); if(cs) opt.charset=cs;
     return Object.keys(opt).length?url+','+JSON.stringify(opt):url; }
    function __xsRequest(fn,action,params,result){ return __xsLegado(fn(__xsConfig(action),params,result),action,params); }
    function __xsRequestUrl(fn,action,params,result){ var out=__xsRequest(fn,action,params,result);
     var i=out.indexOf(',{'); if(i<0) return out;
     var opt={}; try{ opt=JSON.parse(out.slice(i+1)); }catch(e){}
     if(opt.method||opt.body) throw new Error('This Xiangse source needs a POST request here, which Yingxia cannot convert yet.');
     return out.slice(0,i); }
    """#
}
