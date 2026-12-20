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
    // A leading-dot name has no extension to keep apart from the number.
    #expect(ImportedFiles.availableName(for: ".hidden", taken: [".hidden"]) == ".hidden 2")
    #expect(ImportedFiles.availableName(for: "...", taken: []) == nil)
}

@Test func importPlanMarksConflictsAgainstStoredAndEarlierPickedFiles() {
    let plan = ImportedFiles.plan(forNames: ["tvbox.json", "other.json", "TVBox.json", "TVBox.json"],
                                  existing: ["tvbox.json", "tvbox 2.json"])
    #expect(plan.hasConflicts)
    #expect(plan.items.map(\.name) == ["tvbox.json", "other.json", "TVBox.json", "TVBox.json"])
    #expect(plan.items.map(\.isConflict) == [true, false, true, true])
    // The first copy takes the first free number after the names already stored ("tvbox 3.json"), then the next.
    #expect(plan.items.map(\.keptName) == ["tvbox 3.json", "other.json", "TVBox 4.json", "TVBox 5.json"])
    #expect(plan.conflictingNames == ["tvbox.json", "TVBox.json", "TVBox.json"])
    #expect(plan.keptNames == ["tvbox 3.json", "TVBox 4.json", "TVBox 5.json"])

    // Nothing clashes: every file keeps its own name, whether or not earlier copies stay.
    let fresh = ImportedFiles.plan(forNames: ["a.json", "b.json"], existing: [])
    #expect(!fresh.hasConflicts)
    #expect(fresh.items.map(\.keptName) == ["a.json", "b.json"])
    #expect(fresh.conflictingNames.isEmpty)
    #expect(fresh.keptNames.isEmpty)

    // Two files of one pick with the same new name: the second clashes and keeping both numbers it.
    let samePick = ImportedFiles.plan(forNames: ["dup.json", "dup.json"], existing: [])
    #expect(samePick.items.map(\.isConflict) == [false, true])
    #expect(samePick.items.map(\.keptName) == ["dup.json", "dup 2.json"])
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
