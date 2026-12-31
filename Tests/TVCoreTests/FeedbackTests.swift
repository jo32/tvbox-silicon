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

@Test func feedbackSentSyncsWithoutTheIssueKey() throws {
    let suite = "feedback." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let older = Feedback.Sent(number: 10, url: URL(string: "https://github.com/jo32/tvbox-silicon/issues/10")!,
                              title: "Older", kind: .bug, date: Date(timeIntervalSince1970: 100), key: "secret")
    let newer = Feedback.Sent(number: 11, url: URL(string: "https://github.com/jo32/tvbox-silicon/issues/11")!,
                              title: "Newer", kind: .idea, date: Date(timeIntervalSince1970: 200))
    Feedback.save([older], defaults: defaults)
    // The record travels, its key does not (#8895).
    #expect(Feedback.sentSyncValues(defaults: defaults)["10"]?.key == nil)
    #expect(Feedback.sentSyncValues(defaults: defaults)["10"]?.title == "Older")
    // Adopting the other device's list keeps this device's key and lists newest first.
    var syncedOlder = older
    syncedOlder.key = nil
    syncedOlder.seen = 2
    Feedback.adoptSent([CloudSyncItem(id: "10", value: syncedOlder, stamp: Date()),
                        CloudSyncItem(id: "11", value: newer, stamp: Date())], defaults: defaults)
    let sent = Feedback.sent(defaults: defaults)
    #expect(sent.map(\.number) == [11, 10])
    #expect(sent.last?.key == "secret")
    #expect(sent.last?.seen == 2)
}
