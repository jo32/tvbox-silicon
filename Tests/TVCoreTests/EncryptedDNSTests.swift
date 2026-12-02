import Foundation
import Testing
@testable import TVCore

private let ali = DohProvider(name: "Ali", url: "https://dns.alidns.com/dns-query", ips: ["223.5.5.5"])
private let pub = DohProvider(name: "Pub", url: "https://doh.pub/dns-query")

/// An `EncryptedDNS` whose probe answers as told and whose process-wide switch is only recorded.
@MainActor private final class Rig {
    final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: Set<String> = []
        func set(_ new: Set<String>) { lock.withLock { urls = new } }
        func contains(_ url: String) -> Bool { lock.withLock { urls.contains(url) } }
    }
    let defaults = UserDefaults(suiteName: "EncryptedDNSTests." + UUID().uuidString)!
    private let answers = Answers()
    var answering: Set<String> = [] { didSet { answers.set(answering) } }
    var applied: [String?] = []
    lazy var dns: EncryptedDNS = {
        let answers = answers
        return EncryptedDNS(defaults: defaults, probe: { answers.contains($0.url) },
                            apply: { [unowned self] in self.applied.append($0?.url) })
    }()
}

@Test @MainActor func dohIsOffUntilTheViewerChoosesAProvider() async {
    let rig = Rig()
    rig.answering = [ali.url]
    rig.dns.update([ali, pub])
    await rig.dns.settled()
    // As in TVBox players, the configuration's list is only what may be chosen (#3661).
    #expect(rig.dns.state == .off)
    #expect(rig.applied.isEmpty)
    rig.dns.choose(ali.url)
    #expect(rig.dns.state == .checking(ali))
    await rig.dns.settled()
    #expect(rig.dns.state == .on(ali))
    #expect(rig.applied == [ali.url])
    // The same list again changes nothing.
    rig.dns.update([ali, pub])
    #expect(rig.applied == [ali.url])
    rig.dns.choose(nil)
    #expect(rig.dns.state == .off)
    #expect(rig.applied == [ali.url, nil])
}

@Test @MainActor func aProviderThatDoesNotAnswerLeavesTheSystemsDNS() async {
    let rig = Rig()
    rig.answering = [ali.url]
    rig.dns.update([ali, pub])
    rig.dns.choose(ali.url)
    await rig.dns.settled()
    // Required encryption with a dead server would resolve nothing: the system's DNS comes back instead.
    rig.dns.choose(pub.url)
    await rig.dns.settled()
    #expect(rig.dns.state == .unreachable(pub))
    #expect(rig.applied == [ali.url, nil])
    rig.answering.insert(pub.url)
    rig.dns.retry()
    await rig.dns.settled()
    #expect(rig.dns.state == .on(pub))
    #expect(rig.applied == [ali.url, nil, pub.url])
}

@Test @MainActor func theChoiceIsKeptAndOnlyAppliesWhileTheSubscriptionListsIt() async {
    let rig = Rig()
    rig.answering = [ali.url, pub.url]
    rig.dns.update([ali])
    rig.dns.choose(ali.url)
    await rig.dns.settled()
    // Another subscription without it: system DNS, but the choice stays for when it lists it again.
    rig.dns.update([pub])
    #expect(rig.dns.state == .off)
    #expect(rig.applied == [ali.url, nil])
    let relaunched = EncryptedDNS(defaults: rig.defaults, probe: { _ in true }, apply: { _ in })
    #expect(relaunched.choice == ali.url)
    relaunched.update([ali])
    await relaunched.settled()
    #expect(relaunched.state == .on(ali))
}

@Test @MainActor func plainHTTPProvidersAreNotOffered() {
    let rig = Rig()
    rig.dns.update([DohProvider(name: "Plain", url: "http://dns.example/dns-query"), pub])
    #expect(rig.dns.providers == [pub])
}

@Test func theProbeAsksAnRFC8484Question() throws {
    let message = DohQuery.message(for: "www.apple.com")
    // Header: ID 0, recursion desired, one question; then 3www5apple3com0, type A, class IN.
    #expect(Array(message.prefix(12)) == [0, 0, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0])
    #expect(Array(message.dropFirst(12)) == [3] + Array("www".utf8) + [5] + Array("apple".utf8) + [3] + Array("com".utf8) + [0, 0, 1, 0, 1])
    let request = try #require(DohQuery.request(ali, name: "www.apple.com"))
    let url = try #require(request.url)
    let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "dns" }?.value)
    #expect(!query.contains("=") && !query.contains("+") && !query.contains("/"))
    #expect(request.value(forHTTPHeaderField: "Accept") == "application/dns-message")
    #expect(request.url?.host() == "dns.alidns.com")
}

@Test func onlyADNSResponseCountsAsAnAnswer() {
    var answer = Data([0, 0, 0x81, 0x80, 0, 1, 0, 1, 0, 0, 0, 0])
    #expect(DohQuery.isAnswer(answer))
    answer[3] = 0x83 // NXDOMAIN: the server still answers.
    #expect(DohQuery.isAnswer(answer))
    answer[3] = 0x82 // SERVFAIL
    #expect(!DohQuery.isAnswer(answer))
    #expect(!DohQuery.isAnswer(Data([0, 0, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0]))) // the query itself
    #expect(!DohQuery.isAnswer(Data("<html>".utf8)))
}
