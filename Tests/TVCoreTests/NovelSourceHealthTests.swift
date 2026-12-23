import Foundation
import Testing
@testable import TVCore

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func scratch() throws -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("novel-source-health-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite("Book source health and single-source removal")
struct NovelSourceHealthTests {
    @Test func checkResultsCarryStateTimeAndReason() {
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        let good = NovelSourceHealth.valid(key: "https://a.example", at: when)
        #expect(good.state == .valid && good.checkedAt == when && good.reason == nil)
        let bad = NovelSourceHealth.invalid(key: "https://b.example", reason: "HTTP 403", at: when)
        #expect(bad.state == .invalid && bad.checkedAt == when && bad.reason == "HTTP 403")
        #expect(good.id == good.key)
    }

    @Test func reasonsAreOneShortLine() {
        struct Failure: Error, CustomStringConvertible { let text: String; var description: String { text } }
        let noisy = NovelSourceHealth.reason(from: Failure(text: "  line one\n\tline two\r\nline three  "))
        #expect(noisy == "line one \tline two  line three")
        let long = NovelSourceHealth.reason(from: Failure(text: String(repeating: "x", count: 500)), maxLength: 40)
        #expect(long.count == 40)
        #expect(NovelSourceHealth.reason(from: Failure(text: " \n ")) == L10n.text("No reason given."))
    }

    @Test func healthStorePersistsAcrossLaunchesAndForgetsDeletedSources() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = NovelSourceHealthStore(root: folder)
        let good = NovelSourceHealth.valid(key: "https://a.example")
        let bad = NovelSourceHealth.invalid(key: "https://b.example", reason: "timed out")
        store.record(good)
        store.record(bad)
        store.save()
        #expect(store.summary(for: ["https://a.example", "https://b.example", "https://c.example"])
                == (valid: 1, invalid: 1, unchecked: 1))

        let reopened = NovelSourceHealthStore(root: folder)
        #expect(reopened.result(for: "https://a.example") == good)
        #expect(reopened.result(for: "https://b.example") == bad)
        reopened.forget(keys: ["https://b.example"])
        #expect(NovelSourceHealthStore(root: folder).result(for: "https://b.example") == nil)
        reopened.clear()
        #expect(NovelSourceHealthStore(root: folder).snapshot().isEmpty)
    }

    /// Deleting dead sources one by one leaves the subscribed list intact, updates its count and saved file, and
    /// keeps deleted keys off even when the list is refreshed again (#8840).
    @Test func removingSingleSourcesKeepsTheListAndDoesNotReviveThemOnRefresh() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let address = URL(string: "https://example.com/sources.json")!
        let data = Data("""
        [{"bookSourceUrl":"https://a.example","bookSourceName":"A","searchUrl":"/s?q={{key}}","ruleSearch":{}},
         {"bookSourceUrl":"https://b.example","bookSourceName":"B","searchUrl":"/s?q={{key}}","ruleSearch":{}},
         {"bookSourceUrl":"https://c.example","bookSourceName":"C","searchUrl":"/s?q={{key}}","ruleSearch":{}}]
        """.utf8)
        let sources = NovelSources(root: folder)
        try sources.add(address, data: data)
        await sources.loaded()
        #expect(sources.all.count == 3)
        #expect(sources.isEnabled(sources.source("https://b.example")!))

        let removed = sources.remove(keys: ["https://b.example", "https://gone.example"])
        #expect(removed == 1)
        #expect(sources.all.map(\.key) == ["https://a.example", "https://c.example"])
        #expect(sources.lists.first?.count == 2)
        #expect(sources.isEnabled(sources.source("https://b.example")!) == false)
        let saved = try #require(NovelSource.list(from: Data(contentsOf: sources.file(address))))
        #expect(saved.map(\.key) == ["https://a.example", "https://c.example"])

        // A refresh restores the list's file, but the deleted source stays off so Search doesn't ask it again.
        try sources.add(address, data: data)
        await sources.loaded()
        #expect(sources.all.count == 3)
        #expect(sources.isEnabled(sources.source("https://b.example")!) == false)
    }

    /// Static guard on the manager view: it reuses the shared search lanes, saves reasons, deletes with confirmation,
    /// and is reachable from Book Sources.
    @Test func managerViewUsesSharedSearchAndHasConfirmation() throws {
        let manager = try String(contentsOf: root.appending(path: "App/NovelSourceManagerView.swift"), encoding: .utf8)
        #expect(manager.contains("NovelBooks.search(Self.probe, in: targets)"))
        #expect(manager.contains("NovelSourceHealth.reason(from: error)"))
        #expect(manager.contains("NovelSourceHealthStore.shared"))
        #expect(manager.contains("store.removeSources(keys: keys)"))
        #expect(manager.contains("confirmingDeleteInvalid = true"))
        #expect(manager.contains(".alert("))
        #expect(manager.contains("checkTask?.cancel()"))
        let sourcesView = try String(contentsOf: root.appending(path: "App/NovelSourcesView.swift"), encoding: .utf8)
        #expect(sourcesView.contains("NovelSourceManagerView()"))
        #expect(sourcesView.contains("TVSettingsLink(title: L10n.text(\"Source Manager\")"))
    }
}
