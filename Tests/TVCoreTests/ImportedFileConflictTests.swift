import Foundation
import Testing
@testable import TVCore

@Test func importedFileStoredNamesAreCleanedAndValidated() {
    #expect(ImportedFiles.storedName(for: "tvbox.json") == "tvbox.json")
    #expect(ImportedFiles.storedName(for: " .tvbox.json. ") == "tvbox.json")
    #expect(ImportedFiles.storedName(for: "a/b.json") == "a_b.json")
    #expect(ImportedFiles.storedName(for: "...") == nil)
    #expect(ImportedFiles.storedName(for: "   ") == nil)
    #expect(ImportedFiles.storedName(for: "") == nil)
    // A leading dot is trimmed like any other: ".hidden" is stored as "hidden", never as a hidden file.
    #expect(ImportedFiles.storedName(for: ".hidden") == "hidden")
}

@Test func importPlanMarksConflictsAgainstStoredAndEarlierPickedFiles() {
    let plan = ImportedFiles.plan(forNames: ["tvbox.json", "other.json", "TVBox.json", "TVBox.json"],
                                  existing: ["tvbox.json", "tvbox 2.json"])
    #expect(plan.hasConflicts)
    #expect(plan.items.map(\.name) == ["tvbox.json", "other.json", "tvbox.json", "tvbox.json"])
    #expect(plan.items.map(\.isConflict) == [true, false, true, true])
    // The first copy takes the first free number after the names already stored ("tvbox 3.json"), then the next.
    #expect(plan.items.map(\.keptName) == ["tvbox 3.json", "other.json", "TVBox 4.json", "TVBox 5.json"])
    #expect(plan.conflictingNames == ["tvbox.json", "tvbox.json", "tvbox.json"])
    #expect(plan.keptNames == ["tvbox 3.json", "TVBox 4.json", "TVBox 5.json"])
    // Every JSON is a subscription of its own (#10799), imported under its kept name, so Keep Both can rename them.
    #expect(plan.siblingConflicts.isEmpty)
    #expect(plan.canKeepBoth)

    // Nothing clashes: every file keeps its own name, whether or not earlier copies stay.
    let fresh = ImportedFiles.plan(forNames: ["a.json", "b.json"], existing: [])
    #expect(!fresh.hasConflicts)
    #expect(fresh.items.map(\.keptName) == ["a.json", "b.json"])
    #expect(fresh.conflictingNames.isEmpty)
    #expect(fresh.keptNames.isEmpty)
    #expect(fresh.canKeepBoth)

    // Two files of one pick with the same new name: the second clashes and keeping both numbers it.
    let samePick = ImportedFiles.plan(forNames: ["dup.json", "dup.json"], existing: [])
    #expect(samePick.items.map(\.isConflict) == [false, true])
    #expect(samePick.items.map(\.keptName) == ["dup.json", "dup 2.json"])
    #expect(samePick.siblingConflicts.isEmpty)
    #expect(samePick.canKeepBoth)
}

@Test func keepBothIsRefusedWhenItWouldRenameAFileTheSubscriptionUsesByName() {
    // A JSON picked with the script its bare `api` names (#2902): renaming the script would leave the JSON on the
    // earlier copy, so Keep Both is not offered.
    let script = ImportedFiles.plan(forNames: ["tvbox.json", "视频1.js"], existing: ["视频1.js"])
    #expect(script.hasConflicts)
    #expect(script.siblingConflicts == ["视频1.js"])
    #expect(!script.canKeepBoth)
    // Letter case doesn't hide the clash.
    #expect(!ImportedFiles.plan(forNames: ["tvbox.json", "Spider.PY"], existing: ["spider.py"]).canKeepBoth)

    // Only the subscription itself clashes: it is stored under a free name, and its scripts keep theirs.
    let subscription = ImportedFiles.plan(forNames: ["tvbox.json", "视频1.js"], existing: ["tvbox.json"])
    #expect(subscription.canKeepBoth)
    #expect(subscription.items.map(\.keptName) == ["tvbox 2.json", "视频1.js"])

    // The subscription is the first file that isn't a script, wherever it is in the pick.
    let later = ImportedFiles.plan(forNames: ["视频1.js", "tvbox.json"], existing: ["tvbox.json"])
    #expect(later.canKeepBoth)
    #expect(!ImportedFiles.plan(forNames: ["视频1.js", "tvbox.json"], existing: ["视频1.js"]).canKeepBoth)

    // Scripts picked on their own are spiders of their own (#4408): each can take a free name.
    let spiders = ImportedFiles.plan(forNames: ["a.js", "b.py"], existing: ["a.js", "b.py"])
    #expect(spiders.canKeepBoth)
    #expect(spiders.items.map(\.keptName) == ["a 2.js", "b 2.py"])
    // One file alone has nothing that refers to it.
    #expect(ImportedFiles.plan(forNames: ["tvbox.json"], existing: ["tvbox.json"]).canKeepBoth)
}

// MARK: A failed import puts back what it replaced (#1682)

private func pickedFile(_ folder: URL, _ name: String, _ text: String) throws -> URL {
    let file = folder.appending(path: name)
    try Data(text.utf8).write(to: file)
    return file
}

private func scratchFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "imported-batch-" + UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

@Test func batchRestoresAReplacedCopyAndRemovesANewFile() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let suffix = UUID().uuidString.prefix(8)
    let kept = "kept-\(suffix).json", added = "added-\(suffix).js"
    let original = try ImportedFiles.add(try pickedFile(folder, "a.json", "original"), as: kept)
    defer { ImportedFiles.remove(original.absoluteString); ImportedFiles.remove(ImportedFiles.address(named: added).absoluteString) }

    let batch = ImportedFiles.Batch()
    let replaced = try batch.add(try pickedFile(folder, "b.json", "new"), as: kept)
    let new = try batch.add(try pickedFile(folder, "c.js", "script"), as: added)
    #expect(replaced == original)
    #expect(try ImportedFiles.data(at: replaced) == Data("new".utf8))
    #expect(ImportedFiles.contains(named: added))
    #expect(new.lastPathComponent == added)

    try batch.restoreAll()
    #expect(try ImportedFiles.data(at: original) == Data("original".utf8))
    #expect(!ImportedFiles.contains(named: added))
    #expect(!FileManager.default.fileExists(atPath: try #require(ImportedFiles.file(named: added)).path))
    batch.finish()
    #expect(try ImportedFiles.data(at: original) == Data("original".utf8))
}

@Test func batchLeavesTheCopyInPlaceWhenThePickedFileCantBeRead() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let name = "unread-\(UUID().uuidString.prefix(8)).json"
    let address = try ImportedFiles.add(try pickedFile(folder, "a.json", "before"), as: name)
    defer { ImportedFiles.remove(address.absoluteString) }

    let batch = ImportedFiles.Batch()
    #expect(throws: (any Error).self) { try batch.add(folder.appending(path: "missing.json"), as: name) }
    #expect(try ImportedFiles.data(at: address) == Data("before".utf8))
    try batch.restoreAll()
    batch.finish()
    #expect(try ImportedFiles.data(at: address) == Data("before".utf8))
}

@Test func failedRecoveryKeepsBothFilesAndReplaceUsesStoredAddress() throws {
    let folder = try scratchFolder()
    let name = "old-\(UUID()).json"
    let original = try ImportedFiles.add(try pickedFile(folder, name, "old"))
    let batch = ImportedFiles.Batch()
    defer {
        ImportedFiles.remove(original.absoluteString)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: batch.backups)
    }
    let updated = try batch.add(try pickedFile(folder, "new", "new"), as: name.uppercased())
    #expect(updated == original)
    batch.restoreBackup = { _, _ in throw CocoaError(.fileWriteNoPermission) }
    #expect(throws: CocoaError.self) { try batch.restoreAll() }
    batch.finish()
    #expect(try ImportedFiles.data(at: original) == Data("new".utf8))
    #expect(try Data(contentsOf: batch.backups.appending(path: name)) == Data("old".utf8))
}

/// A file only another profile added is no clash in this one (#11015).
@Test func importSettlesFilesOnlyAnotherProfileAdded() {
    let existing: Set<String> = ["tv.json", "tv 2.json", "a.js"]
    func settled(_ names: [String], own: Set<String> = [], same: Set<String> = []) -> [Int: ImportedFiles.Settled] {
        ImportedFiles.settledNames(for: names, existing: existing, own: own, others: ["tv.json", "tv 2.json"]) { same.contains($1) }
    }
    #expect(settled(["TV.json"], same: ["tv.json"]) == [0: .init(name: "tv.json")])
    #expect(settled(["tv.json"]) == [0: .init(name: "tv 3.json")])
    #expect(settled(["tv.json"], same: ["tv 2.json"]) == [0: .init(name: "tv 2.json")])
    #expect(settled(["tv.json"], own: ["tv.json"]).isEmpty)
    #expect(settled(["tv.json"], own: ["tv 2.json"]) == [0: .init(name: "tv 2.json", asks: true)])
    #expect(settled(["tv.json", "a.js"], same: ["tv.json", "a.js"]) == [0: .init(name: "tv.json"), 1: .init(name: "a.js")])
    #expect(settled(["tv.json", "a.js"], same: ["tv.json"]) == [0: .init(name: "tv.json")])

    let shared = ImportedFiles.plan(forNames: ["tv.json"], existing: existing, settled: settled(["tv.json"], same: ["tv.json"]))
    #expect(!shared.hasConflicts && shared.items[0].name == "tv.json")
    let again = ImportedFiles.plan(forNames: ["tv.json"], existing: existing, settled: settled(["tv.json"], own: ["tv 2.json"]))
    #expect(again.conflictingNames == ["tv 2.json"])
    #expect(ImportedFiles.storedNames(of: [ImportedFiles.address(named: "TV 1.json").absoluteString, "https://example.com/b.json"]) == ["tv 1.json"])
}
