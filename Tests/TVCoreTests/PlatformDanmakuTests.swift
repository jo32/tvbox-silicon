import Foundation
import Testing
@testable import TVCore

private func zlib(_ text: String) -> Data { Data([0x78, 0x9c]) + (try! (Data(text.utf8) as NSData).compressed(using: .zlib) as Data) }

/// Answers by address, and counts what was asked.
private actor PlatformTransport {
    let answer: @Sendable (URL) throws -> Data
    var asked: [String] = []
    init(_ answer: @escaping @Sendable (URL) throws -> Data) { self.answer = answer }
    func send(_ request: URLRequest) throws -> Data {
        asked.append(request.url!.absoluteString)
        return try answer(request.url!)
    }
}

@Test func iqiyisFeedIsReadToItsEndWithASecondsCommentsSpreadOverIt() async throws {
    let transport = PlatformTransport { url in
        guard url.path == "/bullet/06/00/2616364184540600_300_1.z" || url.path == "/bullet/06/00/2616364184540600_300_2.z" else { throw TVError.http(404) }
        let start = url.path.hasSuffix("_1.z") ? 4 : 304
        return zlib("""
        <?xml version="1.0" encoding="UTF-8"?><danmu><data><entry><int>4</int><list>
        <bulletInfo><contentId>1</contentId><content>一</content><showTime>\(start)</showTime><color>ff3e3e</color><position>0</position></bulletInfo>
        <bulletInfo><contentId>2</contentId><content>二 &amp; 三</content><showTime>\(start)</showTime><color>FFFFFF</color><position>100</position></bulletInfo>
        </list></entry></data></danmu>
        """)
    }
    let comments = try #require(try await PlatformDanmaku.comments(page: URL(string: "https://www.iqiyi.com/v_pmh8cpkrtg.html")!, http: .init { try await transport.send($0) }))
    #expect(comments.map(\.time) == [4, 4.5, 304, 304.5])
    #expect(comments[0].color == 0xff3e3e && comments[0].mode == .scroll)
    #expect(comments[1].text == "二 & 三" && comments[1].mode == .top)
    #expect(await transport.asked.count == 4)
}

@Test func tencentsFeedKeepsEveryStretchThatAnswers() async throws {
    let transport = PlatformTransport { url in
        if url.path == "/barrage/base/r4103xuuvrs" {
            return Data(#"{"segment_index":{"30000":{"segment_name":"t/v1/30000/60000"},"0":{"segment_name":"t/v1/0/30000"},"60000":{"segment_name":"t/v1/60000/90000"},"9":{"segment_name":"../../evil?x"}}}"#.utf8)
        }
        if url.path.hasSuffix("/30000/60000") { throw URLError(.timedOut) }
        let time = url.path.hasSuffix("/0/30000") ? "1500" : "60000"
        return Data((#"{"barrage_list":[{"time_offset":""# + time + #"","content":"普通","content_style":""},{"time_offset":""# + time + #"","content":"彩色","content_style":"{\"color\":\"ffffff\",\"gradient_colors\":[\"FF1964\",\"FF1964\"],\"position\":2}"}]}"#).utf8)
    }
    let comments = try #require(try await PlatformDanmaku.comments(page: URL(string: "https://v.qq.com/x/cover/mzc002/r4103xuuvrs.html")!, http: .init { try await transport.send($0) }))
    #expect(comments.map(\.time) == [1.5, 1.5, 60, 60])
    #expect(comments.contains { $0.text == "彩色" && $0.mode == .top && $0.color == 0xFF1964 })
    #expect(await transport.asked.allSatisfy { !$0.contains("evil") })
    // Out of reach altogether is a failure, for the comment servers to be asked.
    await #expect(throws: URLError.self) {
        try await PlatformDanmaku.stretches(upTo: 40) { _ in throw URLError(.timedOut) }
    }
}

@Test func mangosFeedIsFoundThroughItsControlFile() async throws {
    let transport = PlatformTransport { url in
        if url.host() == "galaxy.bz.mgtv.com" { return Data(#"{"data":{"cdn_list":"bullet.example,other.example","cdn_version":"bullet/tx/1"}}"#.utf8) }
        guard url.absoluteString == "https://bullet.example/bullet/tx/1/0.json" else { throw TVError.http(404) }
        return Data(#"{"data":{"items":[{"content":"来了","time":691},{"content":"顶","time":900,"v2_position":1,"v2_color":{"color_left":{"r":255,"g":0,"b":16}}}]}}"#.utf8)
    }
    let comments = try #require(try await PlatformDanmaku.comments(page: URL(string: "https://www.mgtv.com/b/914227/24920075.html")!, http: .init { try await transport.send($0) }))
    #expect(comments.map(\.text) == ["来了", "顶"])
    #expect(comments[1].mode == .top && comments[1].color == 0xff0010)
    #expect(try await PlatformDanmaku.comments(page: URL(string: "https://v.youku.com/v_show/id_X.html")!, http: .init { _ in Data() }) == nil)
}
