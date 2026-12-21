import Foundation
import Testing
@testable import TVCore

/// A file of `size` bytes modified on `day` days after 1970; a size of 0 is one the drive didn't give.
private func file(_ name: String, folder: Bool = false, size: Int64 = 0, day: Double? = nil, id: String? = nil) -> CloudFile {
    CloudFile(id: id ?? name, name: name, isFolder: folder, size: size, modified: day.map { Date(timeIntervalSince1970: $0 * 86_400) })
}

/// Cloud Files' order menu (#1515).
@Suite struct CloudFileSortTests {

    private let folder = [
        file("第10集.mp4", size: 300, day: 3), file("Extras", folder: true, day: 9), file("第2集.mp4", size: 100, day: 1),
        file("notes.txt", size: 0, day: nil), file("Season 2", folder: true, day: 2), file("第1集.mp4", size: 200, day: 2),
        file("cover.jpg", size: 50, day: 5), file("Season 10", folder: true, day: nil),
    ]

    @Test func theStandardOrderIsTheOneTheListAlwaysHad() {
        #expect(CloudFileSort.standard == CloudFileSort(.name, ascending: true, foldersFirst: true))
        #expect(CloudFile.arranged(folder, by: .standard) == CloudFile.arranged(folder))
        // Every way round, with names that tie, as the drive's list can come in any order.
        let twins = folder + [file("第2集.mp4", size: 1, id: "copy"), file("Extras", folder: true, id: "copy2")]
        for seed in 0..<20 {
            var generator = RepeatableShuffle(seed: UInt64(seed))
            let shuffled = twins.shuffled(using: &generator)
            #expect(CloudFile.arranged(shuffled, by: .standard).map(\.id) == CloudFile.arranged(shuffled).map(\.id))
        }
        #expect(CloudFile.arranged([], by: .standard).isEmpty)
    }

    @Test func namesGoEitherWayInFinderOrder() {
        let names = CloudFile.arranged(folder, by: CloudFileSort(.name, ascending: false)).map(\.name)
        let folders = folder.filter(\.isFolder).map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedDescending }
        let files = folder.filter { !$0.isFolder }.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedDescending }
        #expect(names == folders + files)
    }

    @Test func datesGoEitherWayAndUndatedFilesLast() {
        let newest = CloudFile.arranged(folder, by: CloudFileSort(.date, ascending: false)).map(\.name)
        #expect(newest == ["Extras", "Season 2", "Season 10", "cover.jpg", "第10集.mp4", "第1集.mp4", "第2集.mp4", "notes.txt"])
        let oldest = CloudFile.arranged(folder, by: CloudFileSort(.date, ascending: true)).map(\.name)
        #expect(oldest == ["Season 2", "Extras", "Season 10", "第2集.mp4", "第1集.mp4", "第10集.mp4", "cover.jpg", "notes.txt"])
    }

    @Test func sizesGoEitherWayAndUnmeasuredFilesLast() {
        let largest = CloudFile.arranged(folder, by: CloudFileSort(.size, ascending: false)).map(\.name)
        // Folders have no size here, so they keep name order among themselves.
        #expect(largest == ["Extras", "Season 2", "Season 10", "第10集.mp4", "第1集.mp4", "第2集.mp4", "cover.jpg", "notes.txt"])
        let smallest = CloudFile.arranged(folder, by: CloudFileSort(.size, ascending: true)).map(\.name)
        #expect(smallest == ["Extras", "Season 2", "Season 10", "cover.jpg", "第2集.mp4", "第1集.mp4", "第10集.mp4", "notes.txt"])
    }

    @Test func foldersCanGoAmongTheFiles() {
        let names = CloudFile.arranged(folder, by: CloudFileSort(.name, foldersFirst: false)).map(\.name)
        let expected = folder.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        #expect(names == expected)
        let newest = CloudFile.arranged(folder, by: CloudFileSort(.date, ascending: false, foldersFirst: false)).map(\.name)
        let tied = ["Season 2", "第1集.mp4"].sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        #expect(newest == ["Extras", "cover.jpg", "第10集.mp4"] + tied + ["第2集.mp4", "notes.txt", "Season 10"])
        // A folder without a size sorts as any file without one: after those that have it.
        let largest = CloudFile.arranged(folder, by: CloudFileSort(.size, ascending: false, foldersFirst: false)).map(\.name)
        #expect(largest == ["第10集.mp4", "第1集.mp4", "第2集.mp4", "cover.jpg", "Extras", "notes.txt", "Season 2", "Season 10"])
    }

    /// Ties go by name, then by the drive's own order, so the same folder always lists the same way.
    @Test func tiesKeepAFixedOrder() {
        let same = [file("b.mkv", size: 10, day: 1, id: "1"), file("a.mkv", size: 10, day: 1, id: "2"),
                    file("a.mkv", size: 10, day: 1, id: "3"), file("c.mkv", day: nil, id: "4"), file("c.mkv", day: nil, id: "5")]
        for sort in [CloudFileSort(.date), CloudFileSort(.date, ascending: false), CloudFileSort(.size), CloudFileSort(.size, ascending: false)] {
            #expect(CloudFile.arranged(same, by: sort).map(\.id) == ["2", "3", "1", "4", "5"])
        }
        #expect(CloudFile.arranged(same, by: CloudFileSort(.name, ascending: false)).map(\.id) == ["4", "5", "1", "2", "3"])
        // Sorting a sorted list again changes nothing.
        let once = CloudFile.arranged(folder, by: CloudFileSort(.date, ascending: false))
        #expect(CloudFile.arranged(once, by: CloudFileSort(.date, ascending: false)) == once)
    }

    @Test func theOrderIsKeptAsText() {
        for key in CloudFileSort.Key.allCases {
            for ascending in [true, false] {
                for foldersFirst in [true, false] {
                    let sort = CloudFileSort(key, ascending: ascending, foldersFirst: foldersFirst)
                    #expect(CloudFileSort(rawValue: sort.rawValue) == sort)
                }
            }
        }
        #expect(CloudFileSort.standard.rawValue == "name.ascending.folders")
        for broken in ["", "name", "name.ascending", "kind.ascending.folders", "name.up.folders", "name.ascending.folders.extra", "size.descending.Folders"] {
            #expect(CloudFileSort(rawValue: broken) == nil)
        }
    }

    @Test @MainActor func eachProfileKeepsItsOwnOrder() throws {
        let name = "cloud-file-sort-test-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let root = FileManager.default.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
        let profiles = Profiles(defaults: defaults, root: root, suitePrefix: name + ".")
        let kid = profiles.add(named: "Kid")
        defer {
            profiles.defaults(for: kid).removePersistentDomain(forName: name + "." + kid.id)
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        #expect(CloudFileSort.saved(in: profiles.defaults(for: .main)) == .standard)
        // The page stores the order's text under its key, in the open profile's defaults.
        let newest = CloudFileSort(.date, ascending: false, foldersFirst: false)
        profiles.defaults(for: kid).set(newest.rawValue, forKey: CloudFileSort.storageKey)
        #expect(CloudFileSort.saved(in: profiles.defaults(for: kid)) == newest)
        #expect(CloudFileSort.saved(in: profiles.defaults(for: .main)) == .standard)
        profiles.defaults(for: .main).set(CloudFileSort(.size).rawValue, forKey: CloudFileSort.storageKey)
        #expect(CloudFileSort.saved(in: profiles.defaults(for: kid)) == newest)
        // Something it can't read is the standard order, not an error.
        profiles.defaults(for: kid).set("bigger.first", forKey: CloudFileSort.storageKey)
        #expect(CloudFileSort.saved(in: profiles.defaults(for: kid)) == .standard)
    }

    @Test @MainActor func theCacheSortsAgainOnlyWhenSomethingChanged() {
        let sorting = CloudFileSorting()
        let newest = CloudFileSort(.date, ascending: false)
        #expect(sorting.arranged(folder, by: newest) == CloudFile.arranged(folder, by: newest))
        #expect(sorting.arranged(folder, by: newest) == CloudFile.arranged(folder, by: newest))
        #expect(sorting.arranged(folder, by: .standard) == CloudFile.arranged(folder))
        let fewer = Array(folder.dropFirst())
        #expect(sorting.arranged(fewer, by: .standard) == CloudFile.arranged(fewer))
    }
}

/// A repeatable shuffle.
private struct RepeatableShuffle: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
