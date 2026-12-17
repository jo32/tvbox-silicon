import Foundation
import Testing
@testable import TVCore

/// A source's own name and note (#7202): shown in place of the subscription's, found by the source search, kept in
/// backups.
@MainActor struct SourceAliasesTests {
    private let origin = URL(string: "https://example.com/sub.json")!
    private let site = Site(key: "csp_A", name: "玩偶|4K", type: 3, api: "csp_A", raw: [:])

    private func aliases() -> SourceAliases {
        let suite = "SourceAliasesTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return SourceAliases(defaults: defaults)
    }

    @Test func renamesAndKeepsTheSubscriptionsName() {
        let store = aliases()
        store.set(site, origin: origin, to: SourceAlias(name: "  主力源  ", note: "晚上快"))
        let shown = store.applied(to: [site], origin: origin)[0]
        #expect(shown.name == "主力源")
        #expect(shown.ownName == "玩偶|4K")
        #expect(shown.subscriptionName == "玩偶|4K")
        #expect(shown.note == "晚上快")
        #expect(shown.key == site.key)
        // Found by its own name, the subscription's (in pinyin too) and the note.
        for typed in ["zly", "主力", "wo", "玩偶", "晚上"] {
            #expect(shown.matches(SourceNameMatch.Query(typed)), "\(typed)")
        }
        // A note alone keeps the name.
        store.set(site, origin: origin, to: SourceAlias(note: "备用"))
        let noted = store.applied(to: [site], origin: origin)[0]
        #expect(noted.name == site.name && noted.ownName == nil && noted.note == "备用")
        // Both empty takes them away.
        store.set(site, origin: origin, to: SourceAlias())
        #expect(store.isEmpty)
        #expect(store.applied(to: [site], origin: origin)[0] == site)
    }

    @Test func survivesARestart() {
        let suite = "SourceAliasesTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        SourceAliases(defaults: defaults).set(site, origin: origin, to: SourceAlias(name: "主力"))
        #expect(SourceAliases(defaults: defaults).alias(for: site, origin: origin)?.name == "主力")
    }

    @Test func mergesWithABackup() {
        let key = SourceAliases.key(site, origin: origin)
        let local = [key: SourceAlias(name: "本机")]
        let backup = [key: SourceAlias(name: "备份"), "other": SourceAlias(note: "n")]
        let merged = SourceAliases.merged(local, backup)
        #expect(merged[key]?.name == "本机")
        #expect(merged["other"]?.note == "n")
    }

    @Test func roundTripsThroughABackupFile() throws {
        let json = #"{"format":"yingxia-backup","version":2,"profiles":[{"id":"main","sourceAliases":{"o|a":{"name":"主力","note":"快"}}}]}"#
        let read = try BackupDocument.decode(Data(json.utf8))
        #expect(read.profiles[0].sourceAliases?["o|a"] == SourceAlias(name: "主力", note: "快"))
        let again = try BackupDocument.decode(read.encoded())
        #expect(again.profiles[0].sourceAliases == read.profiles[0].sourceAliases)
        // An older file has none.
        let old = try BackupDocument.decode(Data(#"{"format":"yingxia-backup","version":1,"profiles":[{"id":"main"}]}"#.utf8))
        #expect(old.profiles[0].sourceAliases == nil)
    }
}
