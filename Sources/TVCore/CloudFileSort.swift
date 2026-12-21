import Foundation

/// How a Cloud Files folder is listed (#1515): by name, date modified or size, either way, with folders on top or
/// among the files. `standard` is the order the list always had (`CloudFile.arranged(_:)`): folders first, then names
/// in Finder order. Only what shows changes: the drive, its files and their playback order stay as they are.
public struct CloudFileSort: RawRepresentable, Hashable, Sendable {
    public enum Key: String, CaseIterable, Sendable {
        case name, date, size

        public var title: String {
            switch self {
            case .name: L10n.text("Name")
            case .date: L10n.text("Date")
            case .size: L10n.text("Size")
            }
        }

        public var symbol: String {
            switch self {
            case .name: "textformat"
            case .date: "calendar"
            case .size: "internaldrive"
            }
        }
    }

    public var key: Key
    public var ascending: Bool
    public var foldersFirst: Bool

    public init(_ key: Key = .name, ascending: Bool = true, foldersFirst: Bool = true) {
        self.key = key; self.ascending = ascending; self.foldersFirst = foldersFirst
    }

    /// Folders first, then names A to Z in Finder order.
    public static let standard = CloudFileSort()

    /// Kept with the open profile's other choices (`Profiles.currentDefaults`), so each profile has its own.
    public static let storageKey = "cloudFiles.sort"

    /// "name.ascending.folders": the key, the direction and where folders go.
    public var rawValue: String {
        [key.rawValue, ascending ? "ascending" : "descending", foldersFirst ? "folders" : "mixed"].joined(separator: ".")
    }

    public init?(rawValue: String) {
        let parts = rawValue.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let key = Key(rawValue: parts[0]),
              ["ascending", "descending"].contains(parts[1]), ["folders", "mixed"].contains(parts[2]) else { return nil }
        self.init(key, ascending: parts[1] == "ascending", foldersFirst: parts[2] == "folders")
    }

    /// The order saved in a profile's defaults; the standard one when none is, or what is saved can't be read.
    public static func saved(in defaults: UserDefaults) -> CloudFileSort {
        defaults.string(forKey: storageKey).flatMap(CloudFileSort.init(rawValue:)) ?? .standard
    }

    /// Whether `a` (at `i` in the folder) comes before `b` (at `j`). A file without a date, or without a size (0, as
    /// drives report for folders and for files they don't measure), goes after every one that has it, in either
    /// direction; ties then go by name A to Z, then by the drive's own order, so the list never jumps between redraws.
    func precedes(_ a: CloudFile, _ i: Int, _ b: CloudFile, _ j: Int) -> Bool {
        if foldersFirst, a.isFolder != b.isFolder { return a.isFolder }
        switch key {
        case .name:
            let order = a.name.localizedStandardCompare(b.name)
            if order != .orderedSame { return order == (ascending ? .orderedAscending : .orderedDescending) }
            return i < j
        case .date:
            if let decided = Self.compare(a.modified, b.modified, ascending: ascending) { return decided }
        case .size:
            if let decided = Self.compare(a.size > 0 ? a.size : nil, b.size > 0 ? b.size : nil, ascending: ascending) { return decided }
        }
        let order = a.name.localizedStandardCompare(b.name)
        return order != .orderedSame ? order == .orderedAscending : i < j
    }

    /// Known values in the direction asked, before missing ones; nil when the two tie.
    private static func compare<Value: Comparable>(_ a: Value?, _ b: Value?, ascending: Bool) -> Bool? {
        switch (a, b) {
        case (nil, nil): return nil
        case (nil, _): return false
        case (_, nil): return true
        case let (a?, b?): return a == b ? nil : ascending == (a < b)
        }
    }
}

extension CloudFile {
    /// The folder's files in the order picked (#1515). `.standard` lists them as `arranged(_:)` does.
    public static func arranged(_ files: [CloudFile], by sort: CloudFileSort) -> [CloudFile] {
        files.enumerated().sorted { sort.precedes($0.element, $0.offset, $1.element, $1.offset) }.map(\.element)
    }
}

/// The last folder sorted and its order, so a page sorts again only when its files or the order change, not on each
/// redraw (a keystroke in its search field).
@MainActor public final class CloudFileSorting {
    private var last: (files: [CloudFile], sort: CloudFileSort, arranged: [CloudFile])?
    public init() {}

    /// `files` as `CloudFile.arranged(_:by:)` orders them.
    public func arranged(_ files: [CloudFile], by sort: CloudFileSort) -> [CloudFile] {
        if let last, last.sort == sort, last.files == files { return last.arranged }
        let arranged = CloudFile.arranged(files, by: sort)
        last = (files, sort, arranged)
        return arranged
    }
}
