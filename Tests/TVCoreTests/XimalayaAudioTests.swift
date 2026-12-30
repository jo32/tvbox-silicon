import Foundation
import Testing
@testable import TVCore

/// Ximalaya for Legado audio sources (#1130): the retired app track list is asked of the one still answering, blank
/// play addresses become track pages, and a track page plays from the web player's address. No network.

/// "https://audio.example/storages/a/b.m4a?sign=abc&buy_key=k", encrypted as the web player receives addresses.
private let encrypted = "s5hBDAWDgj82X65-VZ-SLlIx-9c7RqeHMSm7FGis8LrJPSTe9rBvclZjkiAkuRLTMxo5XPo3JWSFnwQ3u9xEGg"

@Test func ximalayaWebPlayerAddressesAreDecrypted() throws {
    #expect(XimalayaAudio.decrypt(encrypted) == "https://audio.example/storages/a/b.m4a?sign=abc&buy_key=k")
    #expect(XimalayaAudio.decrypt("not base64!") == nil)
    #expect(XimalayaAudio.decrypt("") == nil)
}

@Test func ximalayaTrackInfoGivesTheSoundOrSaysWhy() async throws {
    let free = Data(#"{"ret":0,"trackInfo":{"trackId":1,"isAuthorized":true,"playUrlList":[{"qualityLevel":0,"url":"\#(encrypted)"}]}}"#.utf8)
    #expect(try XimalayaAudio.sound(from: free).absoluteString == "https://audio.example/storages/a/b.m4a?sign=abc&buy_key=k")
    // The request goes to the web player's track info for that track.
    let asked = Locked<URLRequest?>(nil)
    let url = try await XimalayaAudio.sound(track: 877427893) { request in asked.set(request); return free }
    #expect(url.host == "audio.example")
    let request = try #require(asked.get())
    #expect(request.url?.host == "www.ximalaya.com")
    #expect(request.url?.query?.contains("trackId=877427893") == true)
    // A paid track, or none of its addresses readable: a reason, not a broken address.
    let paid = Data(#"{"ret":0,"trackInfo":{"trackId":1,"isAuthorized":false,"playUrlList":[]}}"#.utf8)
    #expect(throws: TVError.self) { try XimalayaAudio.sound(from: paid) }
    #expect(throws: TVError.self) { try XimalayaAudio.sound(from: Data(#"{"ret":1001,"msg":"系统繁忙"}"#.utf8)) }
}

private final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.withLock { value } }
    func set(_ value: Value) { lock.withLock { self.value = value } }
}
