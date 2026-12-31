import Foundation
import Testing
@testable import TVCore

@Test func feedbackSendsTheTrimmedMessageWithTheAppsDetails() throws {
    let payload = Feedback.payload("  \n Freezes halfway \n", kind: .bug, install: "0F1E2D3C-4B5A-6978-8796-A5B4C3D2E1F0")
    let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: String])
    #expect(json["message"] == "Freezes halfway")
    #expect(json["kind"] == "bug")
    #expect(json["install"] == "0F1E2D3C-4B5A-6978-8796-A5B4C3D2E1F0")
    // The fields the server checks before it posts anything (Services/error-reports, /v1/feedback).
    #expect(["macos", "ios", "tvos"].contains(json["platform"] ?? ""))
    #expect(Set(json.keys) == ["install", "platform", "os", "model", "lang", "app", "build", "kind", "message"])
    #expect(Feedback.payload(String(repeating: "x", count: 9000), kind: .idea, install: "").message.count == Feedback.limit)
}

@Test func feedbackKeepsOnlyTheDomainInAddresses() {
    #expect(Feedback.shareable("http://me:secret@host.example/a.json") == "http://host.example")
    #expect(Feedback.shareable("http://me:secret@host.example:8080/u/secret-token/a.json?k=1#frag") == "http://host.example:8080")
    #expect(Feedback.shareable("http://[::1]:8080/secret/tv.json") == "http://[::1]:8080")
    #expect(Feedback.shareable("https://h.example/u/9f8e7d6c/s?t=1&name=x#sec") == "https://h.example")
    #expect(Feedback.shareable("https://example.com/猫源/tv.json?t=secret") == "https://example.com")
    #expect(Feedback.shareable("example.com/u/secret/tv.json?t=123") == "http://example.com")
    #expect(Feedback.shareable("file:///Users/someone/Documents/tv.json") == "file: tv.json")
    #expect(Feedback.shareable("https://files.yingxia.invalid/%E7%8C%AB%E6%BA%90.json") == "file: 猫源.json")
    #expect(Feedback.shareable("not a url") == "not a url")
}

@Test func feedbackSaysWhichLimitRefusedIt() {
    let now = Date(timeIntervalSince1970: 1_792_870_000)
    func refusal(_ body: String) -> Feedback.Failure { Feedback.refusal(Data(body.utf8), now: now) }
    #expect(refusal(#"{"limit":"install","max":5,"retryAfter":3600}"#) == .installLimit(max: 5, until: now.addingTimeInterval(3600)))
    #expect(refusal(#"{"limit":"minute","max":2,"retryAfter":60}"#) == .tooFast)
    #expect(refusal(#"{"limit":"everyone","max":50,"retryAfter":7200}"#) == .everyoneLimit(until: now.addingTimeInterval(7200)))
    #expect(refusal(#"{"limit":"everyone","max":50}"#) == .everyoneLimit(until: nil))
    // A server from before it named the cap answers an empty 429.
    #expect(refusal("") == .tooMany)
    #expect(refusal(#"{"limit":"other"}"#) == .tooMany)
    #expect(Feedback.Failure.installLimit(max: 5, until: nil).errorDescription?.contains("5") == true)
    #expect(Feedback.Failure.installLimit(max: 5, until: now).errorDescription?.contains(Feedback.moment(now)) == true)
}
