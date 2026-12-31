import Foundation
import Testing
@testable import TVCore

/// A source's own name and note (#7202): shown in place of the subscription's, found by the source search, kept in
/// backups.
@MainActor struct SourceAliasesTests {
    private let origin = URL(string: "https://example.com/sub.json")!
    private let site = Site(key: "csp_A", name: "玩偶|4K", type: 3, api: "csp_A", raw: [:])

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

}
