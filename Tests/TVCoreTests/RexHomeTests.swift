import Foundation
import Testing
@testable import TVCore

/// A stored (uncompressed) zip of the named files, as a `.rex` package is. `declaredLength` writes a
/// different expanded size than the stored one, as a package lying about its entries would.
private func package(_ files: [(String, String)], declaredLength: Int? = nil) -> Data {
    var data = Data()
    var central = Data()
    func u16(_ value: Int) -> Data { Data([UInt8(value & 0xff), UInt8(value >> 8 & 0xff)]) }
    func u32(_ value: Int) -> Data { u16(value) + u16(value >> 16) }
    for (name, text) in files {
        let body = Data(text.utf8), offset = data.count
        data += u32(0x0403_4b50) + u16(20) + u16(0) + u16(0) + u16(0) + u16(0)
        data += u32(0) + u32(body.count) + u32(declaredLength ?? body.count) + u16(name.utf8.count) + u16(0)
        data += Data(name.utf8) + body
        central += u32(0x0201_4b50) + u16(20) + u16(20) + u16(0) + u16(0) + u16(0) + u16(0)
        central += u32(0) + u32(body.count) + u32(declaredLength ?? body.count) + u16(name.utf8.count)
        central += u16(0) + u16(0) + u16(0) + u16(0) + u32(0) + u32(offset) + Data(name.utf8)
    }
    let start = data.count
    data += central
    data += u32(0x0605_4b50) + u16(0) + u16(0) + u16(files.count) + u16(files.count)
    data += u32(central.count) + u32(start) + u16(0)
    return data
}

private let layout = """
[
  {"id":"s1","title":"✦ Picks","isActive":true,"items":[
    {"id":"c1","name":"Demo","widgetId":"demo","title":"Movies","functionId":"loadCategory","style":"cover",
     "gridSize":[-1,2],"params":[{"key":"type","value":"movie"}]},
    {"id":"c2","name":"Demo","widgetId":"demo","title":"Some Maker","functionId":"loadMaker","style":"cover",
     "gridSize":[2,1],"params":[{"key":"maker","value":"7R"}]},
    {"id":"c3","name":"Demo","widgetId":"demo","title":"Demo","functionId":"","style":"banner","gridSize":[1,1],"params":[]},
    {"id":"c4","name":"Gone","widgetId":"gone","title":"Nowhere","functionId":"loadLatest","style":"cover","gridSize":[1,1],"params":[]},
    {"id":"c5","name":"Demo","widgetId":"demo","title":"Some Maker","functionId":"loadMaker","style":"cover","gridSize":[2,1],"params":[]}
  ]},
  {"id":"s2","title":"","isActive":false,"items":[
    {"id":"c6","name":"Demo","widgetId":"demo","title":"Hidden","functionId":"loadLatest","style":"cover","gridSize":[1,1],"params":[]}
  ]}
]
"""

@Test func rexHomePackageParsesLayoutAndHome() throws {
    let data = package([
        ("rex-manifest.json", #"{"format":"video.fika.rex.home-package","version":2}"#),
        ("rex-home.json", #"{"title":"Demo Home","description":"Picks","isIndependent":true}"#),
        ("rex-layout.json", layout),
        ("rex-scripts/Demo.js", "not read"),
    ])
    let parsed = try RexHome.parse(data)
    #expect(parsed.title == "Demo Home")
    #expect(parsed.sections.count == 2)
    // Inactive sections' cards are not the home page's.
    #expect(parsed.cards.map(\.title) == ["Movies", "Some Maker", "Demo", "Nowhere", "Some Maker"])
    #expect(parsed.cards[0].gridColumns == -1 && parsed.cards[0].gridRows == 2)
    #expect(parsed.cards[0].params == ["type": "movie"])
    // A bare layout file reads the same.
    #expect(try RexHome.parse(Data(layout.utf8)).cards.count == 5)
    #expect(throws: RexHomeError.notAPackage) { try RexHome.parse(Data("hello".utf8)) }
    #expect(throws: RexHomeError.noLayout) {
        try RexHome.parse(package([("rex-manifest.json", #"{"format":"video.fika.rex.home-package","version":2}"#)]))
    }
}

@Test func rexHomeCardsMapOntoSources() throws {
    let parsed = try RexHome.parse(Data(layout.utf8))
    let sources = [RexHomeMapping.Source(name: "Demo", key: "demo",
                                         categories: [(id: "movie", name: "电影"), (id: "tv", name: "剧集")])]
    let mapped = RexHomeMapping.rows(for: parsed, sources: sources)
    #expect(mapped.rows == [
        // The card's parameter names the category, so its row is that category under the card's title.
        .custom(sourceKey: "demo", kind: .category, value: "movie", title: "Movies"),
        // A maker card becomes the source searched for its title.
        .custom(sourceKey: "demo", kind: .search, value: "Some Maker", title: "Some Maker"),
        .source(key: "demo"),
    ])
    // The widget with no source, and the repeat, are skipped.
    #expect(mapped.skipped == 2)
}

@Test func rexHomeImportIsBounded() throws {
    // The picked file itself is capped before it is read, and again here.
    #expect(throws: RexHomeError.tooLarge) { try RexHome.parse(Data(count: RexHome.fileLimit + 1)) }
    // A bare layout past the entry cap is refused however valid its JSON.
    let bare = "[" + String(repeating: " ", count: RexHome.entryLimit) + "]"
    #expect(throws: RexHomeError.tooLarge) { try RexHome.parse(Data(bare.utf8)) }
    // A layout entry past the cap is never expanded, so the package reads as layout-less.
    let oversized = package([
        ("rex-manifest.json", #"{"format":"video.fika.rex.home-package","version":2}"#),
        ("rex-layout.json", bare),
    ])
    #expect(throws: RexHomeError.noLayout) { try RexHome.parse(oversized) }
    // Repeated entries share one expansion budget: the second layout is not expanded at all.
    let repeated = package([("rex-layout.json", layout), ("rex-layout.json", layout)])
    #expect(ZipArchive.entries(in: repeated, where: { $0 == "rex-layout.json" },
                               entryLimit: RexHome.entryLimit, totalLimit: layout.utf8.count).count == 1)
}

@Test func zipArchiveEntryAndTotalLimits() {
    let archive = package([("a.json", String(repeating: "x", count: 100)),
                           ("b.json", String(repeating: "y", count: 100))])
    // No limits named: every matching entry, as plugin reading has always had.
    #expect(ZipArchive.entries(in: archive, where: { _ in true }).count == 2)
    // One entry past its cap is skipped; together past the total, the later one is.
    #expect(ZipArchive.entries(in: archive, where: { _ in true }, entryLimit: 50, totalLimit: 1000).isEmpty)
    #expect(ZipArchive.entries(in: archive, where: { _ in true }, entryLimit: 200, totalLimit: 150).count == 1)
    // A stored entry declaring a smaller expanded size than it stores is refused outright: it is not
    // copied at its stored size while charged at its declared one, however generous the limits.
    let lying = package([("a.json", String(repeating: "x", count: 100))], declaredLength: 1)
    #expect(ZipArchive.entries(in: lying, where: { _ in true }, entryLimit: 50, totalLimit: 1000).isEmpty)
    #expect(ZipArchive.entries(in: lying, where: { _ in true }).isEmpty)
    // And one declaring more than it stores.
    let padded = package([("a.json", "x")], declaredLength: 100)
    #expect(ZipArchive.entries(in: padded, where: { _ in true }).isEmpty)
}
