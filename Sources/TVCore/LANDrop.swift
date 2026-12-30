import Foundation
import Network

/// Add from Another Device (#3719): while that screen is open, a small web page on the local network where a phone's
/// browser pastes a subscription address, so nobody types one letter by letter with a remote. The address carries a
/// one-time six-digit code (the screen shows it, and its QR code holds it); without the code a visitor gets only the
/// page that asks for it, and a few wrong codes stop the server. Nothing is added until the viewer confirms it on the
/// screen. Plain HTML forms, no scripts: any phone browser works.
public enum LANDrop {
    /// A local file or an address with an optional name and program guide.
    public struct Submission: Sendable, Equatable {
        public struct Upload: Sendable, Equatable {
            public let filename: String
            public let data: Data
        }
        public private(set) var upload: Upload?
        init(upload: Upload) {
            self.init(address: "")
            self.upload = upload
        }
        public var address: String
        public var name: String
        public var guide: String
        public init(address: String, name: String = "", guide: String = "") {
            self.address = address; self.name = name; self.guide = guide
        }
    }

    /// What the page says after a send, as the screen answers it.
    public enum Status: Sendable, Equatable {
        case idle
        case waiting
        case added(String)
        case declined
        /// The screen's own words, such as "Import failed: …".
        case failed(String)
    }

    /// What the page is for: pasting one subscription address, or taking a whole backup from Yingxia on another device
    /// (Copy from iPhone or iPad).
    public enum Purpose: Sendable, Equatable {
        case subscription, backup
        /// A browser picks a songs file on another device, for Import Playlist (#8533).
        case songsFile
    }

    /// A request body larger than this is refused unread: a form with three addresses is a few kilobytes.
    public static let bodyLimit = 64 * 1024
    /// A backup sent to `/<code>/backup` may be this large; no other path takes more than `bodyLimit`, so a wrong code
    /// never gets a large body read.
    public static let backupLimit = 32 * 1024 * 1024
    /// Maximum multipart request size for subscription and songs files.
    public static let fileLimit = 16 * 1024 * 1024
    public static let songsFileLimit = fileLimit
    static let headerLimit = 16 * 1024
    /// One field's text is cut here.
    static let fieldLimit = 8 * 1024
    /// The server stops by itself this long after it starts.
    public static let lifetime: TimeInterval = 10 * 60
    /// Wrong codes before the server stops, so a guesser gets this many tries out of a million.
    public static let wrongCodeLimit = 10

    public static func newCode() -> String { String(format: "%06d", Int.random(in: 0...999_999)) }

    // MARK: Requests

    public struct Request: Sendable, Equatable {
        public var method: String
        public var path: String
        public var query: [String: String]
        /// Names in lowercase.
        public var headers: [String: String]
        public var body: Data
    }

    public enum Parsed: Sendable, Equatable {
        /// More bytes are needed.
        case incomplete
        case request(Request)
        /// Answered with this status and closed.
        case rejected(Int)
    }

    /// The request in the bytes read so far. A body is taken only with a Content-Length within `bodyLimit`, or what
    /// `limit` allows for the request's path; one that says it is larger is refused before it is read.
    public static func parse(_ data: Data, limit: (Substring) -> Int = { _ in bodyLimit }) -> Parsed {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else {
            return data.count > headerLimit ? .rejected(431) : .incomplete
        }
        guard end.lowerBound - data.startIndex <= headerLimit else { return .rejected(431) }
        var lines = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let fields = lines.removeFirst().split(separator: " ")
        guard fields.count == 3, fields[2].hasPrefix("HTTP/1."), fields[1].hasPrefix("/") else { return .rejected(400) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .rejected(400) }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        // A browser's form says how long it is; a chunked body isn't taken.
        if headers["transfer-encoding"] != nil { return .rejected(411) }
        var length = 0
        if let text = headers["content-length"] {
            guard let value = Int(text), value >= 0 else { return .rejected(400) }
            guard value <= limit(fields[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0]) else {
                return .rejected(413)
            }
            length = value
        }
        let start = end.upperBound
        guard data.endIndex - start >= length else { return .incomplete }
        let target = fields[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        return .request(Request(method: String(fields[0]), path: String(target[0]),
                                query: target.count > 1 ? form(Data(target[1].utf8)) : [:],
                                headers: headers, body: Data(data[start..<start + length])))
    }

    /// An `application/x-www-form-urlencoded` body or query: the first value of each name.
    public static func form(_ body: Data) -> [String: String] {
        func decode(_ text: Substring) -> String { text.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "" }
        var result: [String: String] = [:]
        for pair in String(decoding: body, as: UTF8.self).split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = decode(parts[0])
            guard !name.isEmpty, result[name] == nil else { continue }
            result[name] = parts.count > 1 ? decode(parts[1]) : ""
        }
        return result
    }

    /// The form's fields, trimmed and cut to `fieldLimit`; nil without an address.
    public static func submission(_ form: [String: String]) -> Submission? {
        func field(_ name: String) -> String {
            String((form[name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(fieldLimit))
        }
        let address = field("address")
        return address.isEmpty ? nil : Submission(address: address, name: field("name"), guide: field("guide"))
    }

    /// A multipart/form-data body, as a browser sends a chosen file: the first part with a filename, as its field
    /// name, filename and bytes. Filenames with a semicolon or the RFC 5987 `filename*` form aren't read apart — a
    /// file that unusual simply doesn't arrive, and the picker can rename it.
    public static func multipart(_ body: Data, contentType: String) -> (field: String, filename: String, data: Data)? {
        guard contentType.lowercased().hasPrefix("multipart/form-data"),
              let marker = contentType.range(of: "boundary=", options: .caseInsensitive) else { return nil }
        var boundary = String(contentType[marker.upperBound...])
        if let semicolon = boundary.firstIndex(of: ";") { boundary = String(boundary[..<semicolon]) }
        boundary = boundary.trimmingCharacters(in: .whitespaces)
        if boundary.count > 2, boundary.hasPrefix("\""), boundary.hasSuffix("\"") { boundary = String(boundary.dropFirst().dropLast()) }
        guard !boundary.isEmpty else { return nil }
        let delimiter = Data("--\(boundary)".utf8)
        var cursor = body.startIndex
        while let found = body.range(of: delimiter, in: cursor..<body.endIndex) {
            var position = found.upperBound
            // After the closing delimiter come two hyphens; anything else starts a part.
            guard position < body.endIndex, body[position] != UInt8(ascii: "-") else { return nil }
            guard body[position...].starts(with: Data("\r\n".utf8)) else { return nil }
            position = body.index(position, offsetBy: 2)
            guard let headerEnd = body.range(of: Data("\r\n\r\n".utf8), in: position..<body.endIndex),
                  let next = body.range(of: delimiter, in: headerEnd.upperBound..<body.endIndex) else { return nil }
            // The content ends at the line break before the next delimiter.
            let contentEnd = body.index(next.lowerBound, offsetBy: -2)
            guard contentEnd >= headerEnd.upperBound else { return nil }
            let headers = String(decoding: body[position..<headerEnd.lowerBound], as: UTF8.self)
            let content = Data(body[headerEnd.upperBound..<contentEnd])
            if let part = disposition(headers), let filename = part.filename, !filename.isEmpty {
                return (part.field, filename, content)
            }
            cursor = next.lowerBound
        }
        return nil
    }

    /// The `Content-Disposition` line of one part: its field name, and its filename when it is a file.
    private static func disposition(_ headers: String) -> (field: String, filename: String?)? {
        for line in headers.components(separatedBy: "\r\n") {
            guard line.lowercased().hasPrefix("content-disposition:") else { continue }
            var field = "", filename: String?
            for piece in line.dropFirst("content-disposition:".count).components(separatedBy: ";") {
                let pair = piece.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2 else { continue }
                var value = String(pair[1]).trimmingCharacters(in: .whitespaces)
                if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
                if pair[0] == "name" { field = value }
                if pair[0] == "filename" { filename = value }
            }
            return (field, filename)
        }
        return nil
    }

    /// Compares every digit, so the time taken says nothing about how many were right.
    static func matches(_ given: some StringProtocol, _ code: String) -> Bool {
        let given = Array(given.utf8), code = Array(code.utf8)
        guard given.count == code.count, !code.isEmpty else { return false }
        return zip(given, code).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    // MARK: Who may connect

    /// Whether a connection comes from this network: a private, link-local or loopback address. Anything routed in from
    /// elsewhere, such as a public address forwarded to this device, is turned away before a byte is read.
    public static func isLocalPeer(_ endpoint: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address): return isLocal(address)
        case .ipv6(let address):
            if let mapped = address.asIPv4 { return isLocal(mapped) }
            // fe80::/10, ::1 and fc00::/7 (unique local).
            return address.isLinkLocal || address.isLoopback || (address.rawValue.first.map { $0 & 0xFE == 0xFC } ?? false)
        default: return false
        }
    }

    static func isLocal(_ address: IPv4Address) -> Bool {
        let bytes = [UInt8](address.rawValue)
        guard bytes.count == 4 else { return false }
        return bytes[0] == 10 || bytes[0] == 127 || (bytes[0] == 172 && bytes[1] & 0xF0 == 16)
            || (bytes[0] == 192 && bytes[1] == 168) || (bytes[0] == 169 && bytes[1] == 254)
    }

    /// This device's address on Wi-Fi or Ethernet, which the screen shows; nil off the network.
    public static func networkAddress() -> String? { DLNA.localInterface()?.address }

    // MARK: Answers

    public struct Response: Sendable {
        public var status: Int
        public var headers: [(String, String)] = []
        public var body = Data()

        static func html(_ status: Int, _ page: String) -> Response {
            Response(status: status, headers: [("Content-Type", "text/html; charset=utf-8")], body: Data(page.utf8))
        }
        static func redirect(_ location: String) -> Response { Response(status: 303, headers: [("Location", location)]) }
        static func plain(_ status: Int) -> Response {
            Response(status: status, headers: [("Content-Type", "text/plain; charset=utf-8")], body: Data(reason(status).utf8))
        }

        /// The whole answer, with the headers that keep the page from running scripts, being framed or cached.
        public func data(head: Bool = false) -> Data {
            var text = "HTTP/1.1 \(status) \(LANDrop.reason(status))\r\n"
            for (name, value) in headers { text += "\(name): \(value)\r\n" }
            text += "Content-Length: \(body.count)\r\n"
            text += "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'\r\n"
            text += "X-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\nReferrer-Policy: no-referrer\r\nCache-Control: no-store\r\n"
            text += "Connection: close\r\n\r\n"
            var data = Data(text.utf8)
            if !head { data.append(body) }
            return data
        }
    }

    static func reason(_ status: Int) -> String {
        [200: "OK", 303: "See Other", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 409: "Conflict",
         411: "Length Required", 413: "Content Too Large", 415: "Unsupported Media Type", 431: "Request Header Fields Too Large"][status] ?? "Error"
    }

    /// What a request asks of the device.
    public enum Event: Sendable, Equatable {
        case submitted(Submission)
        /// A backup sent from Yingxia on another device, to restore once the viewer chooses how, with its sign-ins sealed
        /// for this screen when it sent any (`SignInTransfer`).
        case backup(BackupDocument, sealed: String?)
        /// A songs file a browser uploaded for Import Playlist (#8533): its filename and bytes.
        case file(name: String, data: Data)
        case wrongCode
    }

    /// The answer to a request, for a server with `code` whose last send stands at `status`.
    public static func respond(to request: Request, code: String, status: Status, purpose: Purpose = .subscription) -> (Response, Event?) {
        let language = language(request.headers["accept-language"])
        guard ["GET", "HEAD", "POST"].contains(request.method) else { return (.plain(405), nil) }
        let parts = request.path.split(separator: "/", omittingEmptySubsequences: true)
        if parts.isEmpty {
            // The address without its code, typed by hand: ask for the code.
            guard let given = request.query["code"] else { return (Response.html(200, Page.code(wrong: false, language: language)), nil) }
            if matches(given.filter { !$0.isWhitespace }, code) { return (Response.redirect("/" + code), nil) }
            return (Response.html(403, Page.code(wrong: true, language: language)), Event.wrongCode)
        }
        guard matches(parts[0], code) else {
            // A browser's own requests aren't guesses; anything that could be a code is.
            let guess = parts[0].allSatisfy(\.isNumber)
            return (.html(404, Page.code(wrong: guess, language: language)), guess ? .wrongCode : nil)
        }
        if purpose == .backup { return respondBackup(to: request, parts: parts, code: code, status: status, language: language) }
        if purpose == .songsFile { return respondSongsFile(to: request, parts: parts, code: code, status: status, language: language) }
        switch (parts.count, request.method) {
        case (2, "POST") where parts[1] == "file":
            guard status != .waiting else { return (.redirect("/\(code)/status"), nil) }
            guard let part = multipart(request.body, contentType: request.headers["content-type"] ?? ""),
                  part.field == "file", !part.data.isEmpty, part.filename.utf8.count <= 255,
                  !part.filename.contains("/"), !part.filename.contains("\\"),
                  part.filename.rangeOfCharacter(from: .controlCharacters) == nil,
                  let filename = ImportedFiles.storedName(for: part.filename) else {
                let error = L10n.text("Choose a file first.", language: language)
                return (.html(400, Page.form(code: code, error: error, fields: [:], language: language)), nil)
            }
            let upload = Submission.Upload(filename: filename, data: part.data)
            return (.redirect("/\(code)/status"), .submitted(Submission(upload: upload)))
        case (1, "POST"):
            guard status != .waiting else { return (.redirect("/\(code)/status"), nil) }
            let type = request.headers["content-type"]?.lowercased() ?? ""
            guard type.hasPrefix("application/x-www-form-urlencoded") else { return (.plain(415), nil) }
            let fields = form(request.body)
            guard let submission = submission(fields) else {
                return (.html(400, Page.form(code: code, error: L10n.text("Enter a subscription URL.", language: language), fields: fields, language: language)), nil)
            }
            return (.redirect("/\(code)/status"), .submitted(submission))
        case (1, _): return (.html(200, Page.form(code: code, error: nil, fields: [:], language: language)), nil)
        case (2, _) where parts[1] == "status" && request.method != "POST":
            if status == .idle { return (.redirect("/" + code), nil) }
            return (.html(200, Page.status(code: code, status: status, language: language)), nil)
        default: return (.plain(404), nil)
        }
    }

    /// Copy from iPhone or iPad: the page has a button that opens Yingxia, which posts its backup as JSON to
    /// `/<code>/backup` (the QR code opens Yingxia directly). One backup is taken; the screen then asks Merge or Replace.
    static func respondBackup(to request: Request, parts: [Substring], code: String, status: Status, language: String) -> (Response, Event?) {
        switch (parts.count, request.method) {
        case (1, "GET"), (1, "HEAD"):
            let link = request.headers["host"].flatMap { BackupTransferLink(host: $0, code: code) }
            return (.html(200, Page.backup(link: link, sent: status != .idle, language: language)), nil)
        case (2, "POST") where parts[1] == "backup":
            guard status == .idle else { return (.plain(409), nil) }
            let type = request.headers["content-type"]?.lowercased() ?? ""
            guard type.hasPrefix("application/json") else { return (.plain(415), nil) }
            guard let document = try? BackupDocument.decode(request.body) else { return (.plain(400), nil) }
            return (.plain(200), .backup(document, sealed: SignInTransfer.sealed(in: request.body)))
        default: return (.plain(404), nil)
        }
    }

    /// Import Playlist's file drop (#8533): the page is one file picker. What comes is read as a songs file on the
    /// screen, which confirms it before anything is imported; the browser sees the same status page as a pasted address.
    static func respondSongsFile(to request: Request, parts: [Substring], code: String, status: Status, language: String) -> (Response, Event?) {
        switch (parts.count, request.method) {
        case (1, "GET"), (1, "HEAD"):
            return (.html(200, Page.songsForm(code: code, language: language)), nil)
        case (1, "POST"):
            let type = request.headers["content-type"] ?? ""
            guard let part = multipart(request.body, contentType: type) else {
                return (.html(400, Page.songsForm(code: code, error: L10n.text("Choose a file first.", language: language), language: language)), nil)
            }
            return (.redirect("/\(code)/status"), .file(name: part.filename, data: part.data))
        case (2, _) where parts[1] == "status" && request.method != "POST":
            if status == .idle { return (.redirect("/" + code), nil) }
            return (.html(200, Page.status(code: code, status: status, language: language)), nil)
        default: return (.plain(404), nil)
        }
    }

    // MARK: The page

    /// The best of the app's languages for an `Accept-Language` header; English when none fits.
    public static func language(_ header: String?) -> String {
        let ranked = (header ?? "").split(separator: ",").enumerated().compactMap { index, item -> (tag: String, weight: Double, index: Int)? in
            let parts = item.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let tag = parts.first, !tag.isEmpty, tag != "*" else { return nil }
            let weight = parts.dropFirst().first { $0.hasPrefix("q=") }.flatMap { Double($0.dropFirst(2)) } ?? 1
            return weight > 0 ? (tag, weight, index) : nil
        }
        .sorted { $0.weight != $1.weight ? $0.weight > $1.weight : $0.index < $1.index }
        // Only the languages there are pages in; with none of them, the match would be whichever came first.
        let known = ranked.map(\.tag).filter { tag in
            Bundle.preferredLocalizations(from: L10n.supportedLanguages, forPreferences: [tag]).first.map { match in
                match != "en" || tag.lowercased().hasPrefix("en")
            } ?? false
        }
        guard !known.isEmpty else { return "en" }
        return L10n.resolvedLanguage(Bundle.preferredLocalizations(from: L10n.supportedLanguages, forPreferences: known).first)
    }

    /// Text safe inside an element or a quoted attribute.
    public static func escape(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for character in text.unicodeScalars {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&#39;"
            default: result.unicodeScalars.append(character)
            }
        }
        return result
    }

    enum Page {
        static func code(wrong: Bool, language l: String) -> String {
            let error = wrong ? "<p class=\"error\">\(escape(L10n.text("That code isn't right.", language: l)))</p>" : ""
            return document(language: l, refresh: false, """
            <p>\(escape(L10n.text("Enter the code shown on the screen.", language: l)))</p>\(error)
            <form method="get" action="/"><label>\(escape(L10n.text("Code", language: l)))<input name="code" inputmode="numeric" autocomplete="one-time-code" maxlength="7" required autofocus></label>
            <button type="submit">\(escape(L10n.text("Continue", language: l)))</button></form>
            """)
        }

        static func form(code: String, error: String?, fields: [String: String], language l: String) -> String {
            let value = { (name: String) in escape(String((fields[name] ?? "").prefix(fieldLimit))) }
            let address = "autocapitalize=\"off\" autocorrect=\"off\" spellcheck=\"false\" inputmode=\"url\""
            return document(language: l, refresh: false, """
            <p>\(escape(L10n.text("Choose a local file or paste a subscription or live playlist address. Nothing is added until you confirm it on the screen.", language: l)))</p>
            \(error.map { "<p class=\"error\">\(escape($0))</p>" } ?? "")
            <form method="post" action="/\(code)/file" enctype="multipart/form-data">
            <label>\(escape(L10n.text("File", language: l)))<input type="file" name="file" required></label>
            <button type="submit">\(escape(L10n.text("Send", language: l)))</button></form>
            <form method="post" action="/\(code)" autocomplete="off">
            <label>\(escape(L10n.text("Subscription or live playlist URL", language: l)))<textarea name="address" rows="3" required \(address)>\(value("address"))</textarea></label>
            <label>\(escape(L10n.text("Name (optional)", language: l)))<input name="name" value="\(value("name"))"></label>
            <label>\(escape(L10n.text("Program guide (EPG) URL (optional)", language: l)))<input name="guide" value="\(value("guide"))" \(address)></label>
            <button type="submit">\(escape(L10n.text("Send", language: l)))</button></form>
            """)
        }

        /// Import Playlist's file drop (#8533): one file picker, no scripts, as every page here.
        static func songsForm(code: String, error: String? = nil, language l: String) -> String {
            document(language: l, refresh: false, title: L10n.text("Send a Songs File", language: l), """
            <p>\(escape(L10n.text("Choose an Excel workbook (.xlsx), a CSV or TSV table, or a text list of songs. Nothing is imported until you confirm it on the screen.", language: l)))</p>
            \(error.map { "<p class=\"error\">\(escape($0))</p>" } ?? "")
            <form method="post" action="/\(code)" enctype="multipart/form-data" autocomplete="off">
            <label>\(escape(L10n.text("Songs file", language: l)))<input type="file" name="file" accept=".xlsx,.csv,.tsv,.txt" required></label>
            <button type="submit">\(escape(L10n.text("Send", language: l)))</button></form>
            """)
        }

        static func status(code: String, status: Status, language l: String) -> String {
            let again = "<p><a class=\"button\" href=\"/\(code)\">\(escape(L10n.text("Send Another", language: l)))</a></p>"
            switch status {
            case .idle, .waiting:
                return document(language: l, refresh: true,
                                "<p class=\"waiting\">\(escape(L10n.text("Sent. Confirm it on the screen to add it.", language: l)))</p>")
            case .added(let message):
                return document(language: l, refresh: false,
                                "<p class=\"done\">\(escape(L10n.text("Added.", language: l)))</p><p>\(escape(message))</p>\(again)")
            case .declined:
                return document(language: l, refresh: false,
                                "<p class=\"error\">\(escape(L10n.text("Not added: it was turned down on the screen.", language: l)))</p>\(again)")
            case .failed(let message):
                return document(language: l, refresh: false,
                                "<p class=\"error\">\(escape(message))</p>\(again)")
            }
        }

        static func backup(link: BackupTransferLink?, sent: Bool, language l: String) -> String {
            let title = L10n.text("Send Your Setup", language: l)
            if sent {
                return document(language: l, refresh: false, title: title,
                                "<p class=\"done\">\(escape(L10n.text("Sent. Choose Merge or Replace on the screen to finish.", language: l)))</p>")
            }
            let button = link.map {
                "<p><a class=\"button\" href=\"\(escape($0.url.absoluteString))\">\(escape(L10n.text("Send from Yingxia", language: l)))</a></p>"
            } ?? ""
            return document(language: l, refresh: false, title: title, """
            <p>\(escape(L10n.text("Open this page on an iPhone, iPad or Mac that has Yingxia, then tap the button. It sends its subscriptions, favorites, Continue Watching, sources and settings; accounts, passwords and cookies stay on it.", language: l)))</p>
            \(button)
            <p>\(escape(L10n.text("Nothing changes on the screen until you choose Merge or Replace there.", language: l)))</p>
            """)
        }

        static func document(language: String, refresh: Bool, title: String? = nil, _ content: String) -> String {
            let title = escape(title ?? L10n.text("Add to Yingxia", language: language))
            let lang = escape(language)
            return """
            <!doctype html>
            <html lang="\(lang)"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
            <meta name="color-scheme" content="light dark"><meta name="referrer" content="no-referrer">\(refresh ? "<meta http-equiv=\"refresh\" content=\"2\">" : "")
            <title>\(title)</title><style>\(style)</style></head>
            <body><main><h1>\(title)</h1>
            \(content)
            </main></body></html>
            """
        }

        static let style = """
        :root{--accent:#0a84ff}*{box-sizing:border-box}body{margin:0;font:17px/1.45 -apple-system,system-ui,"Segoe UI",Roboto,sans-serif;\
        background:Canvas;color:CanvasText}main{max-width:34rem;margin:0 auto;padding:28px 20px 48px}h1{font-size:1.6rem;margin:0 0 12px}\
        p{margin:0 0 16px}label{display:block;font-weight:600;font-size:.95rem;margin:0 0 16px}\
        input,textarea{display:block;width:100%;margin-top:6px;font:inherit;font-weight:400;font-size:16px;padding:12px;border-radius:12px;\
        border:1px solid color-mix(in srgb,CanvasText 22%,transparent);background:color-mix(in srgb,CanvasText 4%,Canvas);color:inherit}\
        textarea{resize:vertical;word-break:break-all}button,.button{display:block;width:100%;padding:14px;border:0;border-radius:14px;\
        background:var(--accent);color:#fff;font:inherit;font-weight:600;text-align:center;text-decoration:none}\
        .error{color:#ff453a;font-weight:600}.done{color:#30d158;font-weight:600}.waiting{font-weight:600}
        """
    }
}

/// The web page's server: listens on a random port while Add from Another Device is open, and stops when the screen
/// closes, after `LANDrop.lifetime`, or after `LANDrop.wrongCodeLimit` wrong codes.
public final class LANDropServer: @unchecked Sendable {
    public enum Stop: Sendable, Equatable {
        case closed, expired, wrongCodes
        case failed(String)
    }

    public let code: String
    public let lifetime: TimeInterval
    public let purpose: LANDrop.Purpose
    private let queue = DispatchQueue(label: "tvbox.lan-drop")
    private let onSubmit: @Sendable (LANDrop.Submission) -> Void
    private let onBackup: (@Sendable (BackupDocument, String?) -> Void)?
    private let onFile: (@Sendable (String, Data) -> Void)?
    private let onStop: @Sendable (Stop) -> Void
    private var listener: NWListener?
    private var status = LANDrop.Status.idle
    private var wrongCodes = 0
    private var stopped = false

    /// `onSubmit` and `onStop` are called on the server's own queue.
    public init(code: String = LANDrop.newCode(), lifetime: TimeInterval = LANDrop.lifetime,
                onSubmit: @escaping @Sendable (LANDrop.Submission) -> Void, onStop: @escaping @Sendable (Stop) -> Void) {
        self.code = code; self.lifetime = lifetime; self.onSubmit = onSubmit; self.onStop = onStop
        purpose = .subscription; onBackup = nil; onFile = nil
    }

    /// A server that takes one backup from Yingxia on another device (Copy from iPhone or iPad); `onBackup` is called on
    /// the server's own queue.
    public init(code: String = LANDrop.newCode(), lifetime: TimeInterval = LANDrop.lifetime,
                onBackup: @escaping @Sendable (BackupDocument, String?) -> Void, onStop: @escaping @Sendable (Stop) -> Void) {
        self.code = code; self.lifetime = lifetime; self.onBackup = onBackup; self.onStop = onStop
        purpose = .backup; onSubmit = { _ in }; onFile = nil
    }

    /// A server that takes songs files for Import Playlist (#8533); `onFile` is called on the server's own queue with
    /// each upload's filename and bytes.
    public init(code: String = LANDrop.newCode(), lifetime: TimeInterval = LANDrop.lifetime,
                onFile: @escaping @Sendable (String, Data) -> Void, onStop: @escaping @Sendable (Stop) -> Void) {
        self.code = code; self.lifetime = lifetime; self.onFile = onFile; self.onStop = onStop
        purpose = .songsFile; onSubmit = { _ in }; onBackup = nil
    }

    /// Starts listening and returns the port.
    public func start() async throws -> UInt16 {
        // Every connection's address is checked instead of `acceptLocalOnly`, whose policy turned away even loopback
        // connections on the simulator.
        let parameters = NWParameters.tcp
        parameters.prohibitedInterfaceTypes = [.cellular]
        let listener = try NWListener(using: parameters)
        let ready = OneShot<UInt16>()
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        return try await withCheckedThrowingContinuation { continuation in
            ready.set(continuation)
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                switch state {
                case .ready: ready.resume(.success(listener?.port?.rawValue ?? 0))
                case .failed(let error):
                    ready.resume(.failure(error))
                    self?.finish(.failed(error.localizedDescription))
                case .cancelled: ready.resume(.failure(CancellationError()))
                default: break
                }
            }
            queue.async {
                guard !self.stopped else { ready.resume(.failure(CancellationError())); return }
                self.listener = listener
                listener.start(queue: self.queue)
                self.queue.asyncAfter(deadline: .now() + self.lifetime) { self.finish(.expired) }
            }
        }
    }

    /// What the page shows after a send.
    public func update(_ status: LANDrop.Status) { queue.async { self.status = status } }

    public func stop() { queue.async { self.finish(.closed) } }

    private func finish(_ reason: Stop) {
        guard !stopped else { return }
        stopped = true
        listener?.cancel(); listener = nil
        Diagnostics.shared.record(.info, "lan-drop", "stopped: \(reason)")
        onStop(reason)
    }

    private func accept(_ connection: NWConnection) {
        guard !stopped, LANDrop.isLocalPeer(connection.endpoint) else {
            Diagnostics.shared.record(.warning, "lan-drop", "turned away a connection from outside the local network")
            connection.cancel(); return
        }
        connection.start(queue: queue)
        // A connection that never finishes its request is dropped; a backup of several megabytes gets longer.
        queue.asyncAfter(deadline: .now() + (purpose == .subscription ? 15 : 120)) { connection.cancel() }
        receive(connection, buffer: Buffer())
    }

    /// The bytes of one request so far, appended in place: copying a growing backup on every read would take seconds.
    private final class Buffer: @unchecked Sendable { var data = Data() }

    /// The largest body a path may send: only matching upload paths allow larger bodies.
    private func limit(_ path: Substring) -> Int {
        if purpose == .backup && path == "/\(code)/backup" { return LANDrop.backupLimit }
        if purpose == .subscription && path == "/\(code)/file" { return LANDrop.fileLimit }
        if purpose == .songsFile && path == "/\(code)" { return LANDrop.songsFileLimit }
        return LANDrop.bodyLimit
    }

    private func receive(_ connection: NWConnection, buffer: Buffer) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            guard let self else { connection.cancel(); return }
            if let data { buffer.data.append(data) }
            switch LANDrop.parse(buffer.data, limit: self.limit) {
            case .incomplete:
                if error != nil || complete { connection.cancel() } else { self.receive(connection, buffer: buffer) }
            case .rejected(let status): self.send(LANDrop.Response.plain(status), on: connection, head: false)
            case .request(let request): self.handle(request, on: connection)
            }
        }
    }

    private func handle(_ request: LANDrop.Request, on connection: NWConnection) {
        guard !stopped else { connection.cancel(); return }
        let (response, event) = LANDrop.respond(to: request, code: code, status: status, purpose: purpose)
        var tooMany = false
        switch event {
        case .submitted(let submission):
            status = .waiting
            Diagnostics.shared.record(.info, "lan-drop", "received submission bytes=\(request.body.count)")
            onSubmit(submission)
        case .backup(let document, let sealed):
            status = .waiting
            Diagnostics.shared.record(.info, "lan-drop", "received a backup bytes=\(request.body.count) version=\(document.version) signIns=\(sealed != nil)")
            onBackup?(document, sealed)
        case .file(let name, let data):
            status = .waiting
            Diagnostics.shared.record(.info, "lan-drop", "received a songs file bytes=\(data.count)")
            onFile?(name, data)
        case .wrongCode:
            wrongCodes += 1
            tooMany = wrongCodes >= LANDrop.wrongCodeLimit
        case nil: break
        }
        send(response, on: connection, head: request.method == "HEAD")
        if tooMany { finish(.wrongCodes) }
    }

    private func send(_ response: LANDrop.Response, on connection: NWConnection, head: Bool) {
        connection.send(content: response.data(head: head), contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
    }
}

/// Copy from iPhone or iPad: the link the receiving screen shows as its QR code,
/// `yingxia://transfer?to=http://192.168.1.5:51234/123456`. Yingxia on the phone opens it and, once the viewer taps
/// Send, posts its backup to that page. Only a page on this network (an IP address, not a name) with a six-digit code is
/// taken, so a link on a web page can't send someone's backup anywhere else.
///
/// The screen's code also carries a one-time key for the sign-ins (`#key=<base64url>`, 32 bytes): the phone reads it from
/// the scanned link and never sends it, so only that screen can open them (`SignInTransfer`). A link without one (an older
/// screen, or the web page's button) still sends the backup, without sign-ins.
public struct BackupTransferLink: Sendable, Equatable, Identifiable {
    public static let action = "transfer"
    /// The receiving page: `http://<local address>:<port>/<code>`.
    public let page: URL
    /// The screen's one-time key for sealing sign-ins; nil without one.
    public let key: Data?
    public var id: String { page.absoluteString }

    public init?(_ url: URL) {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        guard url.scheme?.lowercased() == SubscriptionImportLink.scheme, url.host()?.lowercased() == Self.action,
              let to = components?.queryItems?.first(where: { $0.name == "to" })?.value,
              let page = URL(string: to) else { return nil }
        let key = components?.fragment.flatMap { fragment in
            fragment.split(separator: "&").first { $0.hasPrefix("key=") }.flatMap { Self.decodeKey(String($0.dropFirst(4))) }
        }
        self.init(page: page, key: key)
    }

    public init?(page: URL, key: Data? = nil) {
        guard page.scheme == "http", page.user == nil, page.password == nil, page.query == nil, page.fragment == nil,
              let host = page.host(percentEncoded: false), Self.isLocal(host),
              let port = page.port, (1...65535).contains(port) else { return nil }
        let parts = page.path(percentEncoded: true).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].isEmpty, parts[1].count == 6, parts[1].allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        self.page = page
        self.key = key?.count == 32 ? key : nil
    }

    /// The page on the device at `host` (an address, with the port), as the screen or a request's Host header gives it.
    public init?(host: String, code: String) {
        guard let page = URL(string: "http://\(host)/\(code)") else { return nil }
        self.init(page: page)
    }

    /// The link a QR code holds.
    public var url: URL {
        var components = URLComponents()
        components.scheme = SubscriptionImportLink.scheme
        components.host = Self.action
        components.queryItems = [URLQueryItem(name: "to", value: page.absoluteString)]
        components.fragment = key.map { "key=" + Self.encodeKey($0) }
        return components.url!
    }

    /// What a sealed box of sign-ins is bound to: the screen's code and address, so one made for another screen or an
    /// earlier code doesn't open.
    public var associatedData: Data {
        Data("yingxia-transfer/1 \(page.lastPathComponent) \(host) \(page.port ?? 0)".utf8)
    }

    static func encodeKey(_ key: Data) -> String {
        key.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decodeKey(_ text: String) -> Data? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64).flatMap { $0.count == 32 ? $0 : nil }
    }

    /// Where the backup is posted.
    public var upload: URL { page.appending(path: "backup") }

    /// The receiving device's address, as the sending one shows it.
    public var host: String { page.host(percentEncoded: false) ?? "" }

    static func isLocal(_ host: String) -> Bool {
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if let address = IPv4Address(bare), bare.split(separator: ".").count == 4 { return LANDrop.isLocal(address) }
        if let address = IPv6Address(bare) { return LANDrop.isLocalPeer(.hostPort(host: .ipv6(address), port: 80)) }
        return false
    }
}
