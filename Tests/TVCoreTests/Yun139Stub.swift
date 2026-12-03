import Foundation
@testable import TVCore

/// China Mobile Cloud's route, list, link, refresh and CDN, answering as its web API does. Checks each request's sign.
final class Yun139Stub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var log: [String] = []
    nonisolated(unsafe) private static var wrongSigns = 0
    static var calls: [String] { lock.withLock { log } }
    static var badSigns: Int { lock.withLock { wrongSigns } }
    static func reset() { lock.withLock { log = []; wrongSigns = 0 } }
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Yun139Stub.self]
        return URLSession(configuration: configuration)
    }()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client else { return }
        Self.lock.withLock { Self.log.append((url.host() ?? "") + url.path()) }
        let body = Self.body(request)
        if let sign = request.value(forHTTPHeaderField: "Mcloud-Sign")?.split(separator: ",").map(String.init), sign.count == 3,
           Yun139Files.sign(String(decoding: body, as: UTF8.self), time: sign[0], random: sign[1]) != sign[2] {
            Self.lock.withLock { Self.wrongSigns += 1 }
        }
        var headers = ["Content-Type": "application/json"]
        var status = 200
        let answer: Data
        switch url.path() {
        case "/tellin/authTokenRefresh.do":
            headers["Content-Type"] = "application/xml"
            answer = Data("<root><return>0</return><token>new|1|RCS|1999999999999|y</token><expiretime>2592000</expiretime></root>".utf8)
        case "/user/route/qryRoutePolicy":
            answer = Self.json(["success": true, "code": "0000", "data": ["routePolicyList": [
                ["modName": "family", "httpsUrl": "https://family.example.com"],
                ["modName": "personal", "httpsUrl": "https://personal.example.com/hcy/"]]]])
        case "/hcy/file/list":
            let asked = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            let cursor = (asked?["pageInfo"] as? [String: Any])?["pageCursor"] as? String ?? ""
            let items: [[String: Any]] = cursor.isEmpty
                ? [["fileId": "D1", "name": "庆余年", "type": "folder", "updatedAt": "2024-05-01T20:15:00.123+08:00"],
                   ["fileId": "F1", "name": "第1集.mkv", "type": "file", "size": 1_234_567, "updatedAt": "2024-05-01T20:15:00.123+08:00"]]
                : [["fileId": "F2", "name": "第2集.mp4", "type": "file", "size": 7]]
            answer = Self.json(["success": true, "code": "0000", "data": ["items": items, "nextPageCursor": cursor.isEmpty ? "p2" : ""]])
        case "/hcy/file/getDownloadUrl":
            answer = Self.json(["success": true, "data": ["url": "https://slow.example.com/f1", "cdnUrl": "https://cdn.example.com/f1.mkv", "cdnSwitch": true]])
        case "/f1.mkv":
            status = 206
            headers = ["Content-Type": "video/x-matroska", "Content-Range": "bytes 0-0/1234567", "Content-Length": "1"]
            answer = Data([0])
        default:
            status = 404
            answer = Self.json(["success": false, "code": "404", "message": "not found"])
        }
        client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: answer)
        client.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    private static func json(_ value: Any) -> Data { try! JSONSerialization.data(withJSONObject: value) }
    /// A URLProtocol sees a POST's body as a stream.
    private static func body(_ request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable { let read = stream.read(&buffer, maxLength: buffer.count); if read <= 0 { break }; data.append(buffer, count: read) }
        return data
    }
}
