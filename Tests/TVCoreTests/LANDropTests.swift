import Foundation
import Network
import Testing
@testable import TVCore

// Add from Another Device (#3719): the page a phone's browser pastes a subscription into, and the server behind it.

private func request(_ text: String, body: String = "") -> Data { Data((text + "\r\n\r\n" + body).utf8) }

private func parsed(_ data: Data) -> LANDrop.Request? {
    if case .request(let request) = LANDrop.parse(data) { return request }
    return nil
}

@Test func lanDropParsesARequestWithItsQueryAndBody() throws {
    let body = "address=https%3A%2F%2Fexample.com%2Ftv.json&name=Living+room"
    let data = request("POST /123456?x=1&y=a%20b HTTP/1.1\r\nHost: 192.168.1.5:5000\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: \(body.utf8.count)", body: body)
    let parsed = try #require(parsed(data))
    #expect(parsed.method == "POST" && parsed.path == "/123456")
    #expect(parsed.query == ["x": "1", "y": "a b"])
    #expect(parsed.headers["content-type"] == "application/x-www-form-urlencoded")
    #expect(String(decoding: parsed.body, as: UTF8.self) == body)
    #expect(LANDrop.form(parsed.body) == ["address": "https://example.com/tv.json", "name": "Living room"])
    // A slice of a larger buffer parses the same.
    let padded = Data("xx".utf8) + data
    #expect(LANDrop.parse(padded[2...]) == .request(parsed))
}

@Test func lanDropWaitsForTheWholeRequest() {
    #expect(LANDrop.parse(Data("GET / HTTP/1.1\r\nHost: a".utf8)) == .incomplete)
    #expect(LANDrop.parse(request("POST /1 HTTP/1.1\r\nContent-Length: 10", body: "12345")) == .incomplete)
    #expect(parsed(request("POST /1 HTTP/1.1\r\nContent-Length: 5", body: "12345"))?.body == Data("12345".utf8))
}

@Test func lanDropRefusesLargeOrOddRequests() {
    // A body over 64 KB is refused from its header alone, before any of it is read.
    #expect(LANDrop.parse(request("POST /1 HTTP/1.1\r\nContent-Length: \(LANDrop.bodyLimit + 1)")) == .rejected(413))
    #expect(LANDrop.parse(request("POST /1 HTTP/1.1\r\nContent-Length: \(LANDrop.bodyLimit)")) == .incomplete)
    #expect(LANDrop.parse(request("POST /1 HTTP/1.1\r\nContent-Length: -1")) == .rejected(400))
    #expect(LANDrop.parse(request("POST /1 HTTP/1.1\r\nTransfer-Encoding: chunked")) == .rejected(411))
    #expect(LANDrop.parse(Data(repeating: 65, count: 17 * 1024)) == .rejected(431))
    #expect(LANDrop.parse(request("GET / HTTP/1.1\r\nX: " + String(repeating: "a", count: 17 * 1024))) == .rejected(431))
    #expect(LANDrop.parse(request("GET http://evil/ HTTP/1.1")) == .rejected(400))
    #expect(LANDrop.parse(request("GARBAGE")) == .rejected(400))
    #expect(LANDrop.parse(request("GET / HTTP/1.1\r\nno colon here")) == .rejected(400))
}

@Test func lanDropReadsTheFormFields() {
    #expect(LANDrop.form(Data("a=1&a=2&b&=x&c=%E4%B8%AD+%2B".utf8)) == ["a": "1", "b": "", "c": "中 +"])
    #expect(LANDrop.submission(["address": "  \n "]) == nil)
    #expect(LANDrop.submission([:]) == nil)
    let submission = LANDrop.submission(["address": " https://a.example/tv.json \n", "name": " Mine ", "guide": String(repeating: "g", count: 9000)])
    #expect(submission?.address == "https://a.example/tv.json" && submission?.name == "Mine")
    #expect(submission?.guide.count == 8 * 1024)
}

private func get(_ path: String, language: String? = nil) -> LANDrop.Request {
    let target = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
    return LANDrop.Request(method: "GET", path: String(target[0]), query: target.count > 1 ? LANDrop.form(Data(target[1].utf8)) : [:],
                           headers: language.map { ["accept-language": $0] } ?? [:], body: Data())
}

private func post(_ path: String, _ body: String, type: String? = "application/x-www-form-urlencoded") -> LANDrop.Request {
    LANDrop.Request(method: "POST", path: path, query: [:], headers: type.map { ["content-type": $0] } ?? [:], body: Data(body.utf8))
}

private func page(_ response: LANDrop.Response) -> String { String(decoding: response.body, as: UTF8.self) }

@Test func lanDropAsksForTheCodeFirst() {
    let code = "482913"
    var (response, event) = LANDrop.respond(to: get("/"), code: code, status: .idle)
    #expect(response.status == 200 && event == nil && page(response).contains("name=\"code\""))
    #expect(!page(response).contains(code))
    (response, event) = LANDrop.respond(to: get("/?code=482+913"), code: code, status: .idle)
    #expect(response.status == 303 && event == nil && response.headers.contains { $0 == ("Location", "/482913") })
    (response, event) = LANDrop.respond(to: get("/?code=000000"), code: code, status: .idle)
    #expect(response.status == 403 && event == .wrongCode && !page(response).contains(code))
    // A guessed address counts as a wrong code; a browser's own requests don't.
    (response, event) = LANDrop.respond(to: get("/482914"), code: code, status: .idle)
    #expect(response.status == 404 && event == .wrongCode)
    (response, event) = LANDrop.respond(to: get("/favicon.ico"), code: code, status: .idle)
    #expect(response.status == 404 && event == nil)
    (response, event) = LANDrop.respond(to: post("/48291", "address=x"), code: code, status: .idle)
    #expect(response.status == 404 && event == .wrongCode)
    (response, _) = LANDrop.respond(to: LANDrop.Request(method: "PUT", path: "/482913", query: [:], headers: [:], body: Data()), code: code, status: .idle)
    #expect(response.status == 405)
}

@Test func lanDropTakesASubmissionWithTheCode() {
    let code = "482913"
    var (response, event) = LANDrop.respond(to: get("/482913"), code: code, status: .idle)
    #expect(response.status == 200 && event == nil)
    #expect(page(response).contains("action=\"/482913\"") && page(response).contains("name=\"address\"") && page(response).contains("name=\"guide\""))
    (response, event) = LANDrop.respond(to: post("/482913", "address=https%3A%2F%2Fa.example%2Ftv.json&name=&guide=https%3A%2F%2Fe.example%2Fepg.xml"), code: code, status: .idle)
    #expect(response.status == 303 && response.headers.contains { $0 == ("Location", "/482913/status") })
    #expect(event == .submitted(.init(address: "https://a.example/tv.json", guide: "https://e.example/epg.xml")))
    // Only a form: no JSON, no text bodies.
    (response, event) = LANDrop.respond(to: post("/482913", "{\"address\":\"x\"}", type: "application/json"), code: code, status: .idle)
    #expect(response.status == 415 && event == nil)
    (response, event) = LANDrop.respond(to: post("/482913", "address=+&name=a"), code: code, status: .idle)
    #expect(response.status == 400 && event == nil && page(response).contains("Enter a subscription URL."))
}

@Test func lanDropStatusPageFollowsTheScreen() {
    let code = "482913"
    var (response, _) = LANDrop.respond(to: get("/482913/status"), code: code, status: .idle)
    #expect(response.status == 303)
    (response, _) = LANDrop.respond(to: get("/482913/status"), code: code, status: .waiting)
    #expect(response.status == 200 && page(response).contains("http-equiv=\"refresh\"") && page(response).contains("Confirm it on the screen"))
    (response, _) = LANDrop.respond(to: get("/482913/status"), code: code, status: .added("Imported sources: 3 · Live playlists: 1"))
    #expect(page(response).contains("Imported sources: 3") && !page(response).contains("http-equiv"))
    (response, _) = LANDrop.respond(to: get("/482913/status"), code: code, status: .declined)
    #expect(page(response).contains("turned down"))
    (response, _) = LANDrop.respond(to: post("/482913/status", ""), code: code, status: .waiting)
    #expect(response.status == 404)
}

@Test func lanDropEscapesEverythingItEchoes() {
    #expect(LANDrop.escape(#"<script>alert("x")</script> & 'y'"#) == "&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt; &amp; &#39;y&#39;")
    let hostile = "\"><script>alert(1)</script>"
    let (failed, _) = LANDrop.respond(to: get("/482913/status"), code: "482913", status: .failed(hostile))
    #expect(!page(failed).contains("<script>") && page(failed).contains("&lt;script&gt;"))
    // A form sent back with an error keeps what was typed, escaped.
    let (form, _) = LANDrop.respond(to: post("/482913", "address=&name=%22%3E%3Cscript%3Ex%3C%2Fscript%3E"), code: "482913", status: .idle)
    #expect(!page(form).contains("<script>") && page(form).contains("value=\"&quot;&gt;&lt;script&gt;x&lt;/script&gt;\""))
    // No scripts at all: the page runs none, and the headers forbid them, framing and caching.
    let text = String(decoding: failed.data(), as: UTF8.self)
    #expect(text.contains("Content-Security-Policy: default-src 'none'") && text.contains("X-Frame-Options: DENY") && text.contains("Cache-Control: no-store"))
    #expect(text.hasPrefix("HTTP/1.1 200 OK\r\n") && text.contains("Content-Length: \(failed.body.count)\r\n"))
    #expect(!String(decoding: failed.data(head: true), as: UTF8.self).contains("<html"))
}

@Test func lanDropSpeaksTheBrowsersLanguage() {
    #expect(LANDrop.language(nil) == "en")
    #expect(LANDrop.language("") == "en")
    #expect(LANDrop.language("en-US,en;q=0.9") == "en")
    #expect(LANDrop.language("zh-CN,zh;q=0.9") == "zh-Hans")
    #expect(LANDrop.language("zh-TW,zh;q=0.9") == "zh-Hant")
    #expect(LANDrop.language("zh-Hant-HK") == "zh-Hant")
    #expect(LANDrop.language("ja-JP,en;q=0.5") == "ja")
    #expect(LANDrop.language("ko-KR") == "ko")
    #expect(LANDrop.language("fr-FR,de;q=0.8") == "en")
    #expect(LANDrop.language("fr-FR,ko;q=0.5") == "ko")
    #expect(LANDrop.language("en;q=0.4,ja;q=0.8") == "ja")
    let (response, _) = LANDrop.respond(to: get("/", language: "ja"), code: "111111", status: .idle)
    #expect(page(response).contains("lang=\"ja\"") && page(response).contains(L10n.text("Enter the code shown on the screen.", language: "ja")))
    #expect(L10n.text("Enter the code shown on the screen.", language: "ja") != "Enter the code shown on the screen.")
}

@Test func lanDropTakesOnlyLocalPeers() {
    func peer(_ host: String) -> Bool { LANDrop.isLocalPeer(.hostPort(host: NWEndpoint.Host(host), port: 5000)) }
    for host in ["192.168.1.20", "10.0.0.7", "172.16.0.1", "172.31.255.1", "169.254.3.4", "127.0.0.1", "fe80::1", "fd12:3456::1", "::1", "::ffff:192.168.1.2"] {
        #expect(peer(host), "\(host)")
    }
    for host in ["8.8.8.8", "172.32.0.1", "100.64.1.1", "2001:db8::1", "::ffff:8.8.8.8"] {
        #expect(!peer(host), "\(host)")
    }
    #expect(!LANDrop.isLocalPeer(.service(name: "a", type: "_http._tcp", domain: "local", interface: nil)))
}

@Test func lanDropCodesAreSixDigits() {
    for _ in 0..<50 {
        let code = LANDrop.newCode()
        #expect(code.count == 6 && code.allSatisfy(\.isASCII) && code.allSatisfy(\.isNumber))
    }
    #expect(LANDrop.matches("012345", "012345"))
    #expect(!LANDrop.matches("012346", "012345") && !LANDrop.matches("01234", "012345") && !LANDrop.matches("", ""))
}

private final class Received: @unchecked Sendable {
    private let lock = NSLock()
    private var submissions: [LANDrop.Submission] = []
    private var stops: [LANDropServer.Stop] = []
    func add(_ submission: LANDrop.Submission) { lock.withLock { submissions.append(submission) } }
    func stop(_ reason: LANDropServer.Stop) { lock.withLock { stops.append(reason) } }
    var all: [LANDrop.Submission] { lock.withLock { submissions } }
    var stopped: [LANDropServer.Stop] { lock.withLock { stops } }
}

/// A raw exchange, so redirects and refusals are seen as they are sent.
private func exchange(_ port: UInt16, _ bytes: Data) async throws -> String {
    let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    let answer = OneShot<String>()
    return try await withCheckedThrowingContinuation { continuation in
        answer.set(continuation)
        connection.stateUpdateHandler = { state in
            switch state {
            // A server that has stopped can leave the connection waiting for good, and the whole test run with it.
            case .failed(let error), .waiting(let error): connection.cancel(); answer.resume(.failure(error))
            default: break
            }
        }
        connection.start(queue: .global())
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) {
            connection.cancel(); answer.resume(.failure(URLError(.timedOut)))
        }
        connection.send(content: bytes, completion: .contentProcessed { _ in })
        @Sendable func read(_ buffer: Data) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, complete, error in
                var buffer = buffer
                if let data { buffer.append(data) }
                if complete || error != nil { connection.cancel(); answer.resume(.success(String(decoding: buffer, as: UTF8.self))) }
                else { read(buffer) }
            }
        }
        read(Data())
    }
}

@Test func lanDropServerTakesASendAndStopsAfterWrongCodes() async throws {
    let received = Received()
    let server = LANDropServer(code: "246810", onSubmit: { received.add($0) }, onStop: { received.stop($0) })
    let port = try await server.start()
    #expect(port > 0)
    let body = "address=https%3A%2F%2Fa.example%2Ftv.json&name=TV"
    let sent = try await exchange(port, request("POST /246810 HTTP/1.1\r\nHost: x\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: \(body.utf8.count)", body: body))
    #expect(sent.hasPrefix("HTTP/1.1 303") && sent.contains("Location: /246810/status"))
    #expect(received.all == [.init(address: "https://a.example/tv.json", name: "TV")])
    let waiting = try await exchange(port, request("GET /246810/status HTTP/1.1\r\nHost: x"))
    #expect(waiting.hasPrefix("HTTP/1.1 200") && waiting.contains("http-equiv=\"refresh\""))
    server.update(.added("Imported sources: 2 · Live playlists: 0"))
    let added = try await exchange(port, request("GET /246810/status HTTP/1.1\r\nHost: x"))
    #expect(added.contains("Imported sources: 2"))
    // Over 64 KB: refused without reading the body.
    let large = try await exchange(port, request("POST /246810 HTTP/1.1\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: 70000"))
    #expect(large.hasPrefix("HTTP/1.1 413"))
    #expect(received.all.count == 1 && received.stopped.isEmpty)
    for guess in 0..<LANDrop.wrongCodeLimit {
        _ = try? await exchange(port, request("GET /\(String(format: "%06d", guess)) HTTP/1.1\r\nHost: x"))
    }
    try await Task.sleep(for: .milliseconds(200))
    #expect(received.stopped == [.wrongCodes])
    // Stopped: the right code no longer gets in.
    let after = try? await exchange(port, request("GET /246810 HTTP/1.1\r\nHost: x"))
    #expect(after?.hasPrefix("HTTP/1.1 200") != true)
    server.stop()
    try await Task.sleep(for: .milliseconds(100))
    #expect(received.stopped == [.wrongCodes])
}

@Test func lanDropServerStopsWhenItsTimeIsUp() async throws {
    let received = Received()
    let server = LANDropServer(code: "135790", lifetime: 0.3, onSubmit: { received.add($0) }, onStop: { received.stop($0) })
    _ = try await server.start()
    try await Task.sleep(for: .milliseconds(800))
    #expect(received.stopped == [.expired])
}

// Copy from iPhone or iPad: the same server takes one backup that Yingxia on another device posts.

private func backupBody(servers: Int = 1) throws -> Data {
    var document = BackupDocument(device: "Jo's iPhone", appVersion: "1.9.0")
    document.danmakuServers = (0..<servers).map { "https://danmaku\($0).example/api" }
    return try document.encoded()
}

@Test func backupTransferLinksStayOnTheLocalNetwork() throws {
    let link = try #require(BackupTransferLink(host: "192.168.1.5:51234", code: "012345"))
    #expect(link.url.absoluteString == "yingxia://transfer?to=http://192.168.1.5:51234/012345")
    #expect(BackupTransferLink(link.url) == link)
    #expect(link.upload.absoluteString == "http://192.168.1.5:51234/012345/backup" && link.host == "192.168.1.5")
    #expect(BackupTransferLink(URL(string: "yingxia://transfer?to=http%3A%2F%2F10.0.0.2%3A80%2F999999")!)?.host == "10.0.0.2")
    #expect(BackupTransferLink(host: "[fe80::1]:8080", code: "123456") != nil)
    for page in ["http://8.8.8.8:80/123456", "http://evil.example:80/123456", "https://192.168.1.5:80/123456", "http://192.168.1.5/123456",
                 "http://192.168.1.5:80/12345", "http://192.168.1.5:80/123456/backup", "http://192.168.1.5:80/123456?x=1",
                 "http://u@192.168.1.5:80/123456", "http://192.168.1:80/123456", "http://[2001:db8::1]:80/123456"] {
        #expect(BackupTransferLink(page: URL(string: page)!) == nil, "\(page)")
    }
    #expect(BackupTransferLink(URL(string: "yingxia://import?to=http://192.168.1.5:80/123456")!) == nil)
    #expect(BackupTransferLink(URL(string: "other://transfer?to=http://192.168.1.5:80/123456")!) == nil)
    #expect(BackupTransferLink(host: "192.168.1.5:80/x?", code: "123456") == nil)
}

@Test func lanDropTakesOneBackupWithTheCode() throws {
    let code = "482913", body = try backupBody()
    func backup(_ data: Data, type: String = "application/json", path: String = "/482913/backup") -> LANDrop.Request {
        LANDrop.Request(method: "POST", path: path, query: [:], headers: ["content-type": type], body: data)
    }
    // The page links to Yingxia with this device's address, from the Host header the browser used.
    var request = get("/482913")
    request.headers["host"] = "192.168.1.5:51234"
    var (response, event) = LANDrop.respond(to: request, code: code, status: .idle, purpose: .backup)
    #expect(response.status == 200 && event == nil)
    #expect(page(response).contains("href=\"yingxia://transfer?to=http://192.168.1.5:51234/482913\""))
    #expect(!page(response).contains("name=\"address\""))
    // A Host header that isn't a local address gets no link.
    request.headers["host"] = "evil.example"
    (response, _) = LANDrop.respond(to: request, code: code, status: .idle, purpose: .backup)
    #expect(response.status == 200 && !page(response).contains("yingxia://"))
    (response, event) = LANDrop.respond(to: backup(body), code: code, status: .idle, purpose: .backup)
    #expect(response.status == 200)
    guard case .backup(let document, nil) = event else { Issue.record("no backup: \(String(describing: event))"); return }
    #expect(document.device == "Jo's iPhone" && document.danmakuServers == ["https://danmaku0.example/api"])
    // Anything else is refused, and so is a second backup once one came.
    (response, event) = LANDrop.respond(to: backup(body), code: code, status: .waiting, purpose: .backup)
    #expect(response.status == 409 && event == nil)
    (response, event) = LANDrop.respond(to: backup(Data("{\"sites\":[]}".utf8)), code: code, status: .idle, purpose: .backup)
    #expect(response.status == 400 && event == nil)
    (response, event) = LANDrop.respond(to: backup(body, type: "application/x-www-form-urlencoded"), code: code, status: .idle, purpose: .backup)
    #expect(response.status == 415 && event == nil)
    (response, event) = LANDrop.respond(to: backup(body, path: "/482914/backup"), code: code, status: .idle, purpose: .backup)
    #expect(response.status == 404 && event == .wrongCode)
    // A subscription form isn't taken by this page, nor a backup by Add from Another Device.
    (response, event) = LANDrop.respond(to: post("/482913", "address=https%3A%2F%2Fa.example%2Ftv.json"), code: code, status: .idle, purpose: .backup)
    #expect(response.status == 404 && event == nil)
    (response, event) = LANDrop.respond(to: backup(body), code: code, status: .idle)
    #expect(response.status == 404 && event == nil)
    // After a send, the page says to finish on the screen.
    request.headers["host"] = "192.168.1.5:51234"
    (response, _) = LANDrop.respond(to: request, code: code, status: .waiting, purpose: .backup)
    #expect(page(response).contains("Choose Merge or Replace") && !page(response).contains("yingxia://"))
}

@Test func lanDropTakesALargeBodyOnlyForTheBackup() {
    func limit(_ path: Substring) -> Int { path == "/482913/backup" ? LANDrop.backupLimit : LANDrop.bodyLimit }
    #expect(LANDrop.parse(request("POST /482913/backup HTTP/1.1\r\nContent-Length: 5000000"), limit: limit) == .incomplete)
    #expect(LANDrop.parse(request("POST /482913/backup?x=1 HTTP/1.1\r\nContent-Length: 5000000"), limit: limit) == .incomplete)
    #expect(LANDrop.parse(request("POST /482913/backup HTTP/1.1\r\nContent-Length: \(LANDrop.backupLimit + 1)"), limit: limit) == .rejected(413))
    #expect(LANDrop.parse(request("POST /482914/backup HTTP/1.1\r\nContent-Length: 5000000"), limit: limit) == .rejected(413))
    #expect(LANDrop.parse(request("POST /482913 HTTP/1.1\r\nContent-Length: 70000"), limit: limit) == .rejected(413))
}

@Test func lanDropServerTakesABackupLargerThanAForm() async throws {
    let received = ReceivedBackups()
    let server = LANDropServer(code: "975310", onBackup: { document, _ in received.add(document) }, onStop: { _ in })
    let port = try await server.start()
    let body = try backupBody(servers: 5000)
    #expect(body.count > LANDrop.bodyLimit)
    let sent = try await exchange(port, request("POST /975310/backup HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: \(body.count)", body: "") + body)
    #expect(sent.hasPrefix("HTTP/1.1 200"))
    #expect(received.all.map(\.danmakuServers.count) == [5000])
    let again = try await exchange(port, request("POST /975310/backup HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: \(body.count)", body: "") + body)
    #expect(again.hasPrefix("HTTP/1.1 409") && received.all.count == 1)
    server.stop()
}

private final class ReceivedBackups: @unchecked Sendable {
    private let lock = NSLock()
    private var backups: [BackupDocument] = []
    func add(_ backup: BackupDocument) { lock.withLock { backups.append(backup) } }
    var all: [BackupDocument] { lock.withLock { backups } }
}

// Import Playlist's file drop (#8533): the multipart upload a browser sends when a file is chosen.

/// A multipart body with the given parts, as a browser builds it.
private func multipartBody(_ boundary: String, _ parts: [(field: String, filename: String?, content: Data)]) -> Data {
    var body = Data()
    for part in parts {
        body.append(Data("--\(boundary)\r\n".utf8))
        var disposition = "Content-Disposition: form-data; name=\"\(part.field)\""
        if let filename = part.filename { disposition += "; filename=\"\(filename)\"" }
        body.append(Data("\(disposition)\r\n\r\n".utf8))
        body.append(part.content)
        body.append(Data("\r\n".utf8))
    }
    body.append(Data("--\(boundary)--\r\n".utf8))
    return body
}

@Test func lanDropReadsAMultipartFile() {
    let content = Data([0x50, 0x4B, 0x03, 0x04, 0x0D, 0x0A, 0xFF, 0x00, 0x0D, 0x0A])
    let body = multipartBody("AaB03x", [
        ("note", nil, Data("hello".utf8)),
        ("file", "songs.xlsx", content),
    ])
    let part = LANDrop.multipart(body, contentType: "multipart/form-data; boundary=AaB03x")
    #expect(part?.field == "file" && part?.filename == "songs.xlsx" && part?.data == content)
    // A quoted boundary reads the same, and a text field first doesn't end the search.
    let quoted = LANDrop.multipart(body, contentType: #"multipart/form-data; boundary="AaB03x""#)
    #expect(quoted?.data == content)
    // One file is enough: the first one wins.
    let two = multipartBody("bb", [("a", "one.txt", Data("1".utf8)), ("b", "two.txt", Data("2".utf8))])
    #expect(LANDrop.multipart(two, contentType: "multipart/form-data; boundary=bb")?.filename == "one.txt")
    // A Chinese filename comes through as the browser sends it, plain UTF-8 bytes.
    let chinese = multipartBody("cc", [("file", "歌单 2024.csv", Data("x".utf8))])
    #expect(LANDrop.multipart(chinese, contentType: "multipart/form-data; boundary=cc")?.filename == "歌单 2024.csv")
}

@Test func multipartBoundaryLikeBytesInsideAFileAreNotDelimiters() {
    let boundary = "SyntheticBoundary"
    let bytes = Data([0xff, 0, 1]) + Data("inline--SyntheticBoundary-value\r\n--SyntheticBoundary-other\r\n--SyntheticBoundary--not-closing".utf8) + Data([0, 0x81, 13, 10])
    let contentType = "multipart/form-data; boundary=\(boundary)"
    // Both an ordinary byte sequence and a line with an extra suffix are file data.
    let body = multipartBody(boundary, [("file", "synthetic.bin", bytes)])
    #expect(LANDrop.multipart(body, contentType: contentType)?.data == bytes)
    // A matching substring before the file cannot cut off a preceding text field either.
    let withNote = multipartBody(boundary, [("note", nil, bytes), ("file", "synthetic.bin", bytes)])
    #expect(LANDrop.multipart(withNote, contentType: contentType)?.data == bytes)
    let missingClosingLine = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"synthetic.bin\"\r\n\r\n".utf8) + bytes
    #expect(LANDrop.multipart(missingClosingLine, contentType: contentType) == nil)
}

@Test func lanDropMultipartRefusesTheMalformed() {
    let body = multipartBody("AaB03x", [("file", "a.txt", Data("x".utf8))])
    #expect(LANDrop.multipart(body, contentType: "application/x-www-form-urlencoded") == nil)
    #expect(LANDrop.multipart(body, contentType: "multipart/form-data") == nil)
    #expect(LANDrop.multipart(body, contentType: "multipart/form-data; boundary=WrongBoundary") == nil)
    #expect(LANDrop.multipart(Data(), contentType: "multipart/form-data; boundary=AaB03x") == nil)
    // A part cut short, and a form without any file in it.
    #expect(LANDrop.multipart(body.dropLast(10), contentType: "multipart/form-data; boundary=AaB03x") == nil)
    let noFile = multipartBody("dd", [("note", nil, Data("hello".utf8))])
    #expect(LANDrop.multipart(noFile, contentType: "multipart/form-data; boundary=dd") == nil)
}

@Test func lanDropSongsFilePageAndUpload() {
    let code = "482913"
    var (response, event) = LANDrop.respond(to: get("/482913"), code: code, status: .idle, purpose: .songsFile)
    #expect(response.status == 200 && event == nil)
    #expect(page(response).contains("type=\"file\"") && page(response).contains("enctype=\"multipart/form-data\"") && page(response).contains("action=\"/482913\""))
    // The upload redirects to the status page and hands the file over.
    let body = multipartBody("AaB03x", [("file", "songs.csv", Data("晴天,周杰伦".utf8))])
    let upload = LANDrop.Request(method: "POST", path: "/482913", query: [:],
                                 headers: ["content-type": "multipart/form-data; boundary=AaB03x"], body: body)
    (response, event) = LANDrop.respond(to: upload, code: code, status: .idle, purpose: .songsFile)
    #expect(response.status == 303 && response.headers.contains { $0 == ("Location", "/482913/status") })
    #expect(event == .file(name: "songs.csv", data: Data("晴天,周杰伦".utf8)))
    // A form without a file is answered with the picker again, not an event.
    let empty = LANDrop.Request(method: "POST", path: "/482913", query: [:], headers: ["content-type": "multipart/form-data; boundary=zz"], body: Data())
    (response, event) = LANDrop.respond(to: empty, code: code, status: .idle, purpose: .songsFile)
    #expect(response.status == 400 && event == nil && page(response).contains("type=\"file\""))
    // The status page is the one a pasted address uses.
    (response, _) = LANDrop.respond(to: get("/482913/status"), code: code, status: .waiting, purpose: .songsFile)
    #expect(response.status == 200 && page(response).contains("http-equiv=\"refresh\""))
    (response, _) = LANDrop.respond(to: get("/482913"), code: code, status: .idle, purpose: .subscription)
    #expect(!page(response).contains("type=\"file\""))
}

private final class ReceivedFiles: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [(String, Data)] = []
    func add(_ name: String, _ data: Data) { lock.withLock { files.append((name, data)) } }
    var all: [(String, Data)] { lock.withLock { files } }
}

@Test func lanDropSongsFileServerTakesLargeBodiesOnlyOnItsPath() async throws {
    let received = ReceivedFiles()
    let server = LANDropServer(code: "135790", onFile: { received.add($0, $1) }, onStop: { _ in })
    let port = try await server.start()
    defer { server.stop() }
    // A few kilobytes over the form limit are fine on the upload path, which allows `songsFileLimit`.
    let content = Data(repeating: 7, count: LANDrop.bodyLimit + 1000)
    let body = multipartBody("AaB03x", [("file", "big.xlsx", content)])
    let sent = try await exchange(port, request("POST /135790 HTTP/1.1\r\nHost: x\r\nContent-Type: multipart/form-data; boundary=AaB03x\r\nContent-Length: \(body.count)", body: String(decoding: body, as: UTF8.self)))
    #expect(sent.hasPrefix("HTTP/1.1 303"))
    #expect(received.all.first?.0 == "big.xlsx" && received.all.first?.1 == content)
    // Past the file limit the body is refused from its header alone.
    let large = try await exchange(port, request("POST /135790 HTTP/1.1\r\nContent-Type: multipart/form-data; boundary=a\r\nContent-Length: \(LANDrop.songsFileLimit + 1)"))
    #expect(large.hasPrefix("HTTP/1.1 413"))
    #expect(received.all.count == 1)
}
