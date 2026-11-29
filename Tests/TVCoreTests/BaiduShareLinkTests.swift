import Foundation
import Testing
@testable import TVCore

private func share(_ text: String) -> BaiduShareLink? { URL(string: text).flatMap { BaiduShareLink(url: $0) } }

/// #2811: Baidu share links in a Telegram channel's posts. A post is anyone's text, so only codes shaped like Baidu's
/// are opened; anything else is left to the "open it in the drive's app" hint instead of crashing on a bad address.
@Test func baiduShareLinksAreReadOnlyWhenShapedLikeBaidus() throws {
    let link = try #require(share("https://pan.baidu.com/s/1AbC-d_9xYz?pwd=ab12"))
    #expect(link.code == "1AbC-d_9xYz" && link.password == "ab12" && link.surl == "AbC-d_9xYz")
    #expect(share("https://yun.baidu.com/s/1abc")?.password == "")
    #expect(share("https://pan.baidu.com/s/1ab%20cd?pwd=x") == nil)
    #expect(share("https://pan.baidu.com/s/1abc?pwd=a%26b") == nil)
    #expect(share("https://pan.baidu.com/s/%E4%BD%A0%E5%A5%BD") == nil)
    #expect(share("https://pan.baidu.com/disk/home") == nil)
    #expect(share("https://pan.baidu.com.evil.example/s/1abc") == nil)
}
