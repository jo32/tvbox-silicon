import Foundation
import Testing
@testable import TVCore

// Copy from iPhone or iPad sends the phone's own copies of its subscriptions and book source lists, so the other device
// doesn't wait on their addresses; and a restore says how far it is and never waits without an end (owner 12-23).

private let key = Data((0..<32).map { UInt8($0) })
private let link = BackupTransferLink(page: URL(string: "http://192.168.1.5:51234/482913")!, key: key)!
private let list = #"[{"bookSourceUrl":"https://book.example","bookSourceName":"书","searchUrl":"/s?q={{key}}","ruleSearch":{}}]"#

private func temporary() -> URL { FileManager.default.temporaryDirectory.appending(path: "copies-\(UUID().uuidString)") }

private func subscription(_ address: String, note: String = "TOKEN-IN-COPY") throws -> Subscription {
    let json = #"{"sites":[{"key":"a","name":"A","type":1,"api":"https://a.example/api","header":{"Cookie":"\#(note)"}}]}"#
    return try Subscription.parse(Data(json.utf8), origin: URL(string: address)!)
}

private func document(_ addresses: [String], books: [URL] = []) -> BackupDocument {
    var document = BackupDocument(device: "Phone", appVersion: "1")
    var profile = ProfileBackup(id: Profile.mainID, name: "")
    profile.subscriptions = addresses.map { SubscriptionEntry(address: $0) }
    document.profiles = [profile]
    document.bookLists = books.map { BackupBookList(address: $0, name: nil) }
    return document
}

@Test func copiesTravelSealedAndOpenWhole() throws {
    let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let address = "https://s.example/a.json", bookAddress = URL(string: "https://books.example/list.json")!
    let books = NovelSources(root: root)
    try books.add(bookAddress, data: Data(list.utf8))
    let sent = document([address, "https://s.example/never-loaded.json"], books: [bookAddress])
    let copies = TransferCopies.collect(for: sent, subscriptions: [address: try subscription(address)], books: books, budget: 1 << 20)
    #expect(copies.count == 2)
    // Without any sign-in too, and never readable in the body.
    let body = try SignInTransfer.body(sent, signIns: [], copies: copies, link: link)
    #expect(!String(decoding: body, as: UTF8.self).contains("TOKEN-IN-COPY"))
    let opened = try SignInTransfer.openAll(try #require(SignInTransfer.sealed(in: body)), key: key, link: link)
    #expect(opened.signIns.isEmpty && opened.copies == copies)
    #expect(opened.copies.subscription(address)?.sites.map(\.key) == ["a"])
    #expect(opened.copies.subscription("https://s.example/never-loaded.json") == nil)
    #expect(opened.copies.bookList(bookAddress) == Data(list.utf8))
    // A screen with no key gets the backup alone.
    let old = BackupTransferLink(page: URL(string: "http://192.168.1.5:51234/482913")!, key: nil)!
    #expect(SignInTransfer.sealed(in: try SignInTransfer.body(sent, signIns: [], copies: copies, link: old)) == nil)
}

@Test func copiesStayBehindWhenTheyDontFit() throws {
    let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let small = "https://s.example/small.json", large = "https://s.example/large.json"
    let noise = (0..<4000).map { _ in String(UInt64.random(in: 0 ... .max), radix: 36) }.joined()
    let documents = [small: try subscription(small), large: try subscription(large, note: noise)]
    let sent = document([large, small])
    let copies = TransferCopies.collect(for: sent, subscriptions: documents, books: NovelSources(root: root), budget: 8_000)
    #expect(copies.subscription(small) != nil && copies.subscription(large) == nil)
    // Past what the screen takes, the sign-ins still go.
    let signIn = TransferSignIn(id: "drive.quark", name: "Quark", value: .object(["quarkCookie": .string("x")]))
    let all = TransferCopies.collect(for: sent, subscriptions: documents, books: NovelSources(root: root), budget: 1 << 20)
    let body = try SignInTransfer.body(sent, signIns: [signIn], copies: all, link: link, limit: 8_000)
    let opened = try SignInTransfer.openAll(try #require(SignInTransfer.sealed(in: body)), key: key, link: link)
    #expect(opened.signIns == [signIn] && opened.copies.isEmpty)
}

@Test func signInsFromAnOlderPhoneStillOpen() throws {
    let signIn = TransferSignIn(id: "drive.quark", name: "Quark", value: .object(["quarkCookie": .string("x")]))
    // No copies: the payload is what older versions send.
    let opened = try SignInTransfer.openAll(try SignInTransfer.seal([signIn], key: key, link: link), key: key, link: link)
    #expect(opened.signIns == [signIn] && opened.copies.isEmpty)
}

@Test func aBookListComesFromTheCopyOrWaitsInTheList() async throws {
    let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
    // Nothing listens on port 1, so a download fails at once.
    let copied = URL(string: "http://127.0.0.1:1/copied.json")!, down = URL(string: "http://127.0.0.1:1/down.json")!
    let phone = NovelSources(root: root.appending(path: "phone"))
    try phone.add(copied, data: Data(list.utf8))
    let sent = document([], books: [copied, down])
    let copies = TransferCopies.collect(for: sent, subscriptions: [:], books: phone, budget: 1 << 20)
    let pad = NovelSources(root: root.appending(path: "pad"))
    var report = BackupReport()
    let progress = await RestoreProgress(sent)
    await BackupSources.restoreBooks(sent, mode: .replace, report: &report, books: pad, copies: copies, progress: progress)
    #expect(pad.sources(in: copied).count == 1 && report.sources == 1)
    #expect(pad.lists.map(\.address) == [copied, down] && report.waiting.count == 1 && report.failed.isEmpty)
    #expect(await progress.count == (2, 2))
    #expect(await progress.fraction == 1)
}

@MainActor @Test func progressCountsEachPartAndTheWhole() {
    var sent = document(["https://s.example/a", "https://s.example/b"], books: [URL(string: "https://b.example/1")!, URL(string: "https://b.example/2")!])
    let progress = RestoreProgress(sent)
    #expect(progress.part == nil && progress.fraction == 0)
    progress.reach(.subscriptions, 1)
    #expect(progress.part == .subscriptions && progress.count == (1, 2) && progress.fraction == 0.25)
    progress.expect(.subscriptions, 6)
    progress.reach(.subscriptions, 9)
    #expect(progress.count == (6, 6) && progress.fraction == 0.75)
    progress.reach(.bookSources, 2)
    progress.reach(.bookSources, 1)
    #expect(progress.count == (2, 2) && progress.fraction == 1)
    // A part with nothing to do isn't shown.
    progress.reach(.liveSources, 0)
    #expect(progress.part == .bookSources)
    sent.parts = ["favorites"]
    #expect(RestoreProgress(sent).fraction == 0)
}
