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

@Test func availableNameKeepsTheExtensionAndCountsUp() {
    #expect(ImportedFiles.availableName(for: "tvbox.json", taken: []) == "tvbox.json")
    #expect(ImportedFiles.availableName(for: "tvbox.json", taken: ["tvbox.json"]) == "tvbox 2.json")
    #expect(ImportedFiles.availableName(for: "tvbox.json", taken: ["tvbox.json", "tvbox 2.json"]) == "tvbox 3.json")
    #expect(ImportedFiles.availableName(for: "tvbox.json", taken: ["TVBOX.JSON"]) == "tvbox 2.json")
    // A name without an extension gets the number after it.
    #expect(ImportedFiles.availableName(for: "notes", taken: ["notes"]) == "notes 2")
    // A dotted name keeps its last part as the extension.
    #expect(ImportedFiles.availableName(for: "backup.tar.gz", taken: ["backup.tar.gz"]) == "backup.tar 2.gz")
    // A leading-dot name is stored without its dot (`storedName(for:)`), so it clashes with that stored name and is
    // numbered after it; a hidden name in `taken` is not the stored one and doesn't clash.
    #expect(ImportedFiles.availableName(for: ".hidden", taken: ["hidden"]) == "hidden 2")
    #expect(ImportedFiles.availableName(for: ".hidden", taken: [".hidden"]) == "hidden")
    #expect(ImportedFiles.availableName(for: ".hidden.json", taken: ["hidden.json"]) == "hidden 2.json")
    #expect(ImportedFiles.availableName(for: "...", taken: []) == nil)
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
    // The first file is the subscription; the later ones are files it may use by name, so Keep Both can't rename them.
    #expect(plan.siblingConflicts == ["tvbox.json", "tvbox.json"])
    #expect(!plan.canKeepBoth)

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
    #expect(samePick.siblingConflicts == ["dup.json"])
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

@Test func importedFileCanBeAddedUnderAFreeNameAndReplaced() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "imported-conflict-" + UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let suffix = UUID().uuidString.prefix(8)

    let first = folder.appending(path: "tvbox.json")
    try Data("{\"sites\":[\"first\"]}".utf8).write(to: first)
    let name = ImportedFiles.storedName(for: "tvbox-\(suffix).json")!
    #expect(ImportedFiles.availableName(for: name, taken: Set(ImportedFiles.names())) == name)
    let address = try ImportedFiles.add(first, as: name)
    defer { ImportedFiles.remove(address.absoluteString) }
    #expect(address.lastPathComponent == name)
    #expect(address.host() == "files.yingxia.invalid")
    #expect(ImportedFiles.contains(named: name))
    #expect(ImportedFiles.contains(named: name.uppercased()))
    #expect(try ImportedFiles.data(at: address) == Data("{\"sites\":[\"first\"]}".utf8))

    // A second copy picked under the same name is a conflict: keeping both stores it under a free name beside it.
    let second = folder.appending(path: "tvbox.json")
    try Data("{\"sites\":[\"second\"]}".utf8).write(to: second)
    let plan = ImportedFiles.plan(forNames: [name], existing: Set(ImportedFiles.names()))
    #expect(plan.items.count == 1)
    #expect(plan.items[0].name == name)
    #expect(plan.items[0].isConflict)
    let keptName = plan.items[0].keptName
    #expect(keptName != name)
    #expect(keptName.hasPrefix(name.dropLast(".json".count)))
    #expect(keptName.hasSuffix(".json"))
    let keptAddress = try ImportedFiles.add(second, as: keptName)
    defer { ImportedFiles.remove(keptAddress.absoluteString) }
    #expect(keptAddress.lastPathComponent == keptName)
    #expect(try ImportedFiles.data(at: keptAddress) == Data("{\"sites\":[\"second\"]}".utf8))
    // The first copy is untouched.
    #expect(try ImportedFiles.data(at: address) == Data("{\"sites\":[\"first\"]}".utf8))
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

@Test func batchRestoresOnlyTheFilesItIsGivenAndKeepsTheRestOnFinish() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let suffix = UUID().uuidString.prefix(8)
    let first = "first-\(suffix).js", second = "second-\(suffix).js"
    let a = try ImportedFiles.add(try pickedFile(folder, "a.js", "a1"), as: first)
    let b = try ImportedFiles.add(try pickedFile(folder, "b.js", "b1"), as: second)
    defer { ImportedFiles.remove(a.absoluteString); ImportedFiles.remove(b.absoluteString) }

    // Two spiders of one pick: the second fails, so only it comes back; the first keeps its new content.
    let batch = ImportedFiles.Batch()
    _ = try batch.add(try pickedFile(folder, "a2.js", "a2"), as: first)
    _ = try batch.add(try pickedFile(folder, "b2.js", "b2"), as: second)
    try batch.restore([b])
    #expect(try ImportedFiles.data(at: a) == Data("a2".utf8))
    #expect(try ImportedFiles.data(at: b) == Data("b1".utf8))
    batch.finish()
    // After finish nothing is put back any more.
    try batch.restoreAll()
    #expect(try ImportedFiles.data(at: a) == Data("a2".utf8))
}

@Test func batchKeepsTheEarliestCopyWhenOnePickWritesANameTwice() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let name = "twice-\(UUID().uuidString.prefix(8)).json"
    let address = try ImportedFiles.add(try pickedFile(folder, "a.json", "before"), as: name)
    defer { ImportedFiles.remove(address.absoluteString) }

    let batch = ImportedFiles.Batch()
    _ = try batch.add(try pickedFile(folder, "b.json", "one"), as: name)
    // Letter case names the same file.
    _ = try batch.add(try pickedFile(folder, "c.json", "two"), as: name.uppercased())
    try batch.restoreAll()
    batch.finish()
    #expect(try ImportedFiles.data(at: address) == Data("before".utf8))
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
