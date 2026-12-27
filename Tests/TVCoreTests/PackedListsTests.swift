import Foundation
import Testing
@testable import TVCore

/// Long lists of keys in the settings, compressed on Apple TV, where settings of 1 MB end the app at every launch.
struct PackedListsTests {
    private static func keys(_ count: Int) -> [String] {
        (0..<count).map { EpisodeSkipSettings.scope(origin: URL(string: "https://example\($0 % 9).com/sources/tv.json")!, source: "csp_\($0)_\($0 * 7919 % 10007)", video: "") }
    }

    @Test func aLongListComesBackWholeAndMuchSmaller() throws {
        let list = Self.keys(9000), packed = try #require(PackedLists.value(list, packs: true) as? Data)
        #expect(PackedLists.list(packed) == list)
        #expect(packed.count * 5 < list.reduce(0) { $0 + $1.utf8.count })
        // Short lists, and every list elsewhere, stay readable by earlier versions.
        #expect(PackedLists.value(Self.keys(20), packs: true) as? [String] == Self.keys(20))
        #expect(PackedLists.value(list, packs: false) as? [String] == list)
        #expect(PackedLists.list(Data("other".utf8)) == nil && PackedLists.list(nil) == nil && PackedLists.list(packed.prefix(200)) == nil)
    }

    @Test @MainActor func listsSavedInFullArePackedAndStillRead() throws {
        let suite = "packed." + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let long = Self.keys(9000)
        defaults.set(long, forKey: "hiddenSources.v1"); defaults.set(long, forKey: "sourceOrder.v1"); defaults.set(["a"], forKey: "tabOrder.v1")
        PackedLists.pack(in: defaults, packs: true)
        #expect(defaults.data(forKey: "hiddenSources.v1") != nil && defaults.data(forKey: "sourceOrder.v1") != nil)
        #expect(defaults.stringArray(forKey: "tabOrder.v1") == ["a"])
        #expect(HiddenSources(defaults: defaults).savedKeys == long && SourceOrder(defaults: defaults).savedKeys == long)
        #expect(HiddenSources.mergeSavedKeys(["new"], into: defaults) == 1)
        #expect(HiddenSources(defaults: defaults).savedKeys == long + ["new"])
    }
}
