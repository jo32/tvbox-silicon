import Foundation
import Testing
@testable import TVCore

// Danmaku servers can be named and dragged into place (#5546).

private func serverDefaults(_ servers: [String]) throws -> UserDefaults {
    let defaults = try #require(UserDefaults(suiteName: "DanmakuServerNames-\(UUID().uuidString)"))
    try DanmakuService.save(servers: servers, defaults: defaults)
    return defaults
}

@Test func aNamedServerShowsItsNameAndAnEmptyNameShowsItsHostAgain() throws {
    let defaults = try serverDefaults(["https://a.example/tok", "https://b.example:8080"])
    #expect(DanmakuService.title(for: "https://a.example/tok", defaults: defaults) == "a.example/…")
    DanmakuService.rename("https://a.example/tok", to: "  家里的 NAS  ", defaults: defaults)
    #expect(DanmakuService.name(for: "https://a.example/tok", defaults: defaults) == "家里的 NAS")
    #expect(DanmakuService.title(for: "https://a.example/tok", defaults: defaults) == "家里的 NAS")
    // The host stays readable under the name, and the other server keeps showing its own.
    #expect(DanmakuService.host(for: "https://a.example/tok") == "a.example/…")
    #expect(DanmakuService.title(for: "https://b.example:8080", defaults: defaults) == "b.example:8080")
    // Only spaces take the name away; the key goes when no name is left.
    DanmakuService.rename("https://a.example/tok", to: "   \n ", defaults: defaults)
    #expect(DanmakuService.name(for: "https://a.example/tok", defaults: defaults) == nil)
    #expect(DanmakuService.title(for: "https://a.example/tok", defaults: defaults) == "a.example/…")
    #expect(defaults.object(forKey: DanmakuService.namesKey) == nil)
}

@Test func aServerNameIsOneLineAndAtMostFortyCharacters() throws {
    let defaults = try serverDefaults(["https://a.example"])
    DanmakuService.rename("https://a.example", to: "第一行\n第二行", defaults: defaults)
    #expect(DanmakuService.name(for: "https://a.example", defaults: defaults) == "第一行 第二行")
    DanmakuService.rename("https://a.example", to: String(repeating: "弹", count: 60), defaults: defaults)
    #expect(DanmakuService.name(for: "https://a.example", defaults: defaults)?.count == DanmakuService.nameLimit)
    // A name cut at the limit doesn't end on a space.
    DanmakuService.rename("https://a.example", to: String(repeating: "a", count: 39) + " tail", defaults: defaults)
    #expect(DanmakuService.name(for: "https://a.example", defaults: defaults) == String(repeating: "a", count: 39))
}

@Test func aNameFollowsTheSavedAddressAndOnlyAListedServerCanBeNamed() throws {
    let defaults = try serverDefaults(["https://A.example/tok/api/v2/"])
    #expect(DanmakuService.servers(defaults: defaults) == ["https://a.example/tok"])
    // Named as typed, found as saved.
    DanmakuService.rename("https://A.example/tok/api/v2", to: "Mine", defaults: defaults)
    #expect(DanmakuService.names(defaults: defaults) == ["https://a.example/tok": "Mine"])
    #expect(DanmakuService.title(for: "https://a.example/tok/", defaults: defaults) == "Mine")
    // A server that isn't listed gets no name.
    DanmakuService.rename("https://other.example", to: "Nope", defaults: defaults)
    #expect(DanmakuService.names(defaults: defaults) == ["https://a.example/tok": "Mine"])
    // A saved entry that isn't text, or is only spaces, is not a name.
    defaults.set(["https://a.example/tok": 3, "https://b.example": "  "], forKey: DanmakuService.namesKey)
    #expect(DanmakuService.names(defaults: defaults).isEmpty)
}

@Test func aRemovedServerTakesItsNameWithIt() throws {
    let defaults = try serverDefaults(["https://a.example", "https://b.example", "https://c.example"])
    DanmakuService.rename("https://a.example", to: "A", defaults: defaults)
    DanmakuService.rename("https://b.example", to: "B", defaults: defaults)
    DanmakuService.rename("https://c.example", to: "C", defaults: defaults)
    try DanmakuService.remove("https://b.example", defaults: defaults)
    #expect(DanmakuService.names(defaults: defaults) == ["https://a.example": "A", "https://c.example": "C"])
    // Added again, it starts without one.
    try DanmakuService.save(servers: DanmakuService.servers(defaults: defaults) + ["https://b.example"], defaults: defaults)
    #expect(DanmakuService.name(for: "https://b.example", defaults: defaults) == nil)
    // The one address the first entry replaces leaves its name behind it.
    try DanmakuService.save(server: "https://d.example", preferredSource: .automatic, automatic: true, defaults: defaults)
    #expect(DanmakuService.servers(defaults: defaults) == ["https://d.example", "https://c.example", "https://b.example"])
    #expect(DanmakuService.names(defaults: defaults) == ["https://c.example": "C"])
    // Removing the last ones leaves the built-in services, with no names.
    try DanmakuService.save(servers: [], defaults: defaults)
    #expect(DanmakuService.names(defaults: defaults).isEmpty && defaults.object(forKey: DanmakuService.namesKey) == nil)
}

@Test func oneDragPutsAServerWhereItGoesAndNamesStayWithTheirServers() throws {
    let all = ["https://a.example", "https://b.example", "https://c.example", "https://d.example"]
    let defaults = try serverDefaults(all)
    DanmakuService.rename("https://d.example", to: "D", defaults: defaults)
    // The last one dragged to the top: one move, not three Move Up.
    try DanmakuService.move(fromOffsets: [3], toOffset: 0, defaults: defaults)
    #expect(DanmakuService.servers(defaults: defaults) == ["https://d.example", "https://a.example", "https://b.example", "https://c.example"])
    #expect(defaults.string(forKey: DanmakuService.serverKey) == "https://d.example")
    // The first dragged below the last, as a list reports a drop at the end.
    try DanmakuService.move(fromOffsets: [0], toOffset: 4, defaults: defaults)
    #expect(DanmakuService.servers(defaults: defaults) == ["https://a.example", "https://b.example", "https://c.example", "https://d.example"])
    // Dropped where it was, and offsets outside the list, change nothing.
    try DanmakuService.move(fromOffsets: [1], toOffset: 1, defaults: defaults)
    try DanmakuService.move(fromOffsets: [9], toOffset: 0, defaults: defaults)
    #expect(DanmakuService.servers(defaults: defaults) == all)
    #expect(DanmakuService.title(for: "https://d.example", defaults: defaults) == "D")
    // Move to Bottom on the menus: the end of the list.
    try DanmakuService.move("https://a.example", to: all.count - 1, defaults: defaults)
    #expect(DanmakuService.servers(defaults: defaults).last == "https://a.example")
}

@Test func aBackupCarriesTheNamesOfTheServersItHoldsOnly() throws {
    let defaults = try serverDefaults(["https://a.example", "https://host.example/SECRET123"])
    DanmakuService.rename("https://a.example", to: "Public", defaults: defaults)
    DanmakuService.rename("https://host.example/SECRET123", to: "Private", defaults: defaults)
    let listed = DanmakuService.servers(defaults: defaults).filter { !DanmakuService.carriesToken($0) }
    // The server left out for its token leaves its name out too.
    #expect(BackupSources.danmakuServerNames(for: listed, defaults: defaults) == ["https://a.example": "Public"])

    var document = BackupDocument(device: "iPhone", appVersion: "1.0")
    document.danmakuServers = listed
    document.danmakuServerNames = ["https://a.example": "Public"]
    let read = try BackupDocument.decode(document.encoded())
    #expect(read.danmakuServerNames == document.danmakuServerNames)
    // Sent without the danmaku servers, without their names.
    #expect(document.only([.subscriptions]).danmakuServers.isEmpty && document.only([.subscriptions]).danmakuServerNames == nil)
    #expect(document.only(Set(BackupPart.allCases)) == document)
    // A new backup made with no names still says so (an empty table), unlike an older backup that lacks the field.
    var cleared = document
    cleared.danmakuServerNames = [:]
    let empty = try BackupDocument.decode(cleared.encoded())
    #expect(empty.danmakuServerNames == [String: String]())
    // A backup from before names has none (nil), not an empty table, and still reads.
    var old = try JSONSerialization.jsonObject(with: document.encoded()) as! [String: Any]
    #expect(old["danmakuServerNames"] != nil)
    old.removeValue(forKey: "danmakuServerNames")
    let older = try BackupDocument.decode(JSONSerialization.data(withJSONObject: old))
    #expect(older.danmakuServers == listed && older.danmakuServerNames == nil)
}

@Test func restoringNamesKeepsThisDevicesOnMergeAndTakesTheBackupsOnReplace() throws {
    let defaults = try serverDefaults(["https://a.example", "https://b.example", "https://c.example"])
    DanmakuService.rename("https://a.example", to: "Here", defaults: defaults)
    DanmakuService.rename("https://b.example", to: "Old", defaults: defaults)
    // A new backup: a and c named, b listed with its name cleared, and an entry for a server it doesn't list.
    let backup = ["https://a.example/": "There", "https://c.example": "C", "https://missing.example": "Gone"]
    let listed = ["https://a.example", "https://b.example", "https://c.example"]
    BackupSources.restoreDanmakuServerNames(backup, servers: listed, mode: .merge, defaults: defaults)
    // Merge: a name given here stays, an unnamed one takes the backup's, a server not here gets nothing.
    #expect(DanmakuService.names(defaults: defaults) == ["https://a.example": "Here", "https://b.example": "Old", "https://c.example": "C"])
    // Replace: the backup's names win, and b, which the backup lists with no name, loses the name this device gave it.
    BackupSources.restoreDanmakuServerNames(backup, servers: listed, mode: .replace, defaults: defaults)
    #expect(DanmakuService.names(defaults: defaults) == ["https://a.example": "There", "https://c.example": "C"])
    // An older backup, with no names field at all, leaves this device's names as they are, even on Replace.
    BackupSources.restoreDanmakuServerNames(nil, servers: listed, mode: .replace, defaults: defaults)
    #expect(DanmakuService.names(defaults: defaults) == ["https://a.example": "There", "https://c.example": "C"])
    // A server the backup doesn't list (a private one, or one added since) keeps its name, even on Replace.
    DanmakuService.rename("https://b.example", to: "Private", defaults: defaults)
    BackupSources.restoreDanmakuServerNames([:], servers: ["https://a.example", "https://c.example"], mode: .replace, defaults: defaults)
    #expect(DanmakuService.names(defaults: defaults) == ["https://b.example": "Private"])
}
