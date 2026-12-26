import CoreGraphics
import Foundation
import Testing
@testable import TVCore

/// A pack in the shape UZN's and Rex's packs have: `isEnabled` as "True"/"False" or a Bool, the lookbehinds their
/// patterns use for %-escaped addresses, and groups listed in their own order.
private let pack = """
{"groups": [{"id": "gr", "name": "Resolution"}, {"id": "video-tech", "name": "HDR"}, {"id": "audio", "name": "Audio"}],
 "filters": [
  {"type": "filter", "id": "atmos", "name": "Dolby Atmos", "groupId": "audio", "isEnabled": "True",
   "pattern": "(?i)(?:\\\\b|(?<=%[0-9A-Fa-f]{2})(?=[A-Za-z0-9]))atmos(?:\\\\b|(?<=%[0-9A-Fa-f]{2})(?=[A-Za-z0-9]))",
   "imageURL": "https://example.com/atmos.png"},
  {"type": "filter", "id": "dv", "name": "Dolby Vision", "groupId": "video-tech", "isEnabled": true,
   "pattern": "(?i)\\\\b(?:dv|dovi)\\\\b", "imageURL": "https://example.com/dv.png"},
  {"type": "filter", "id": "r4", "name": "4K", "groupId": "gr", "isEnabled": "True",
   "pattern": "(?i)^(?!.*\\\\b1080p\\\\b).*?\\\\b(?:2160p|4k)\\\\b", "imageURL": "https://example.com/4k.png"},
  {"type": "filter", "id": "uhd", "name": "UHD", "groupId": "gr", "isEnabled": "True",
   "pattern": "(?i)\\\\b4k\\\\b", "imageURL": "https://example.com/4k.png"},
  {"type": "filter", "id": "off", "name": "Off", "groupId": "gr", "isEnabled": "False",
   "pattern": "4K", "imageURL": "https://example.com/off.png"},
  {"type": "filter", "id": "broken", "name": "Broken", "groupId": "gr", "isEnabled": "True",
   "pattern": "(4K", "imageURL": "https://example.com/broken.png"},
  {"type": "filter", "id": "iqiyi", "name": "iQIYI", "isEnabled": "True",
   "pattern": "(?:爱|%E7%88%B1)(?:奇|%E5%A5%87)(?:艺|%E8%89%BA)", "imageURL": "https://example.com/iqiyi.png"}
 ]}
"""

@Test func badgePackReadsEnabledFiltersInGroupOrder() throws {
    let badges = try BadgePack(data: Data(pack.utf8))
    // The disabled filter and the one that doesn't compile are left out.
    #expect(badges.count == 5)
    let text = BadgePack.text(episode: "The.Movie.2160p.WEB-DL.DV.Atmos.mkv", line: "爱奇艺", address: nil, tags: [], sound: nil)
    // Groups' order first (resolution, HDR, audio), filters without a group last; one badge per picture.
    #expect(badges.badges(for: text).map(\.id) == ["r4", "dv", "atmos", "iqiyi"])
    #expect(badges.badges(for: "").isEmpty)
    #expect(badges.badges(for: "S01E02 1080p").isEmpty)
}

@Test func badgePackMatchesThePlayersTagsAndEscapedAddresses() throws {
    let badges = try BadgePack(data: Data(pack.utf8))
    let address = URL(string: "https://example.com/media/%E7%88%B1%E5%A5%87%E8%89%BA.Atmos.mp4")!
    let text = BadgePack.text(episode: "第1集", line: nil, address: address, tags: ["HW", "DV P8", "H265", "4K"], sound: "E-AC-3 5.1")
    #expect(badges.badges(for: text).map(\.id) == ["r4", "dv", "atmos", "iqiyi"])
    #expect(text == "第1集.爱奇艺.Atmos.mp4.HW.DV P8.H265.4K.E-AC-3 5.1")
}

@Test func badgePackRefusesWhatIsNotAPack() {
    #expect(throws: (any Error).self) { try BadgePack(data: Data("[1, 2]".utf8)) }
    #expect(throws: (any Error).self) { try BadgePack(data: Data("<html>".utf8)) }
}

/// A pack is fetched once a run and read back from the saved copy for each match; `refresh` fetches it again, and
/// only then do texts already matched match again.
@Test func badgePacksMatchFromTheSavedCopy() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("badge-pack-\(UUID().uuidString).json")
    defer {
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: BadgePacks.file(for: file))
    }
    try Data(pack.utf8).write(to: file)
    let packs = BadgePacks()
    // Nothing is saved yet, and reading the saved copy does not fetch the pack (#8073).
    #expect(await packs.saved(file) == nil)
    #expect(await packs.pack(file)?.count == 5)
    #expect(await packs.saved(file)?.count == 5)
    #expect(await packs.badges(file, for: "Show.4K.mkv")?.map(\.id) == ["r4"])
    // The file changes ("UHD" turned off, "4K" now needs "2160p"): until a refresh, matches use the saved copy.
    let changed = pack.replacingOccurrences(of: "\"UHD\", \"groupId\": \"gr\", \"isEnabled\": \"True\"",
                                            with: "\"UHD\", \"groupId\": \"gr\", \"isEnabled\": \"False\"")
        .replacingOccurrences(of: "(?:2160p|4k)", with: "2160p")
    try Data(changed.utf8).write(to: file)
    #expect(await packs.pack(file)?.count == 5)
    #expect(await packs.badges(file, for: "Show.4K.mkv")?.map(\.id) == ["r4"])
    #expect(await packs.refresh(file))
    #expect(await packs.pack(file)?.count == 4)
    #expect(await packs.badges(file, for: "Show.4K.mkv")?.isEmpty == true)
    // A pack that can't be read leaves the saved copy.
    try Data("<html>".utf8).write(to: file)
    #expect(await packs.refresh(file) == false)
    #expect(await packs.pack(file)?.count == 4)
}

/// A picture's transparent margins are trimmed, so pictures padded differently show at one height.
@Test func badgePackTrimsTransparentMargins() throws {
    let width = 40, height = 20
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    // Drawing space runs up from the bottom: 3 from the left, 5 from the bottom, so 4 from the top.
    context.fill(CGRect(x: 3, y: 5, width: 30, height: 11))
    let picture = try #require(context.makeImage())
    let ink = BadgePack.ink(picture)
    #expect(ink.width == 30 && ink.height == 11)
    // Nothing to trim, or nothing drawn: the picture as it is.
    #expect(BadgePack.ink(ink).width == 30)
    let empty = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
    #expect(BadgePack.ink(empty).width == 8)
}

/// HDR10's star: its points, narrow rows above and below the letters, don't set the badge's height.
@Test func badgeTipsLeaveThinPointsOutOfTheHeight() throws {
    let context = try #require(CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 160, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    // CoreGraphics counts rows from the bottom: the band is rows 5..<25 from the top, a 1-pixel point above it
    // (rows 2..<5) and below it (rows 25..<28).
    context.fill(CGRect(x: 0, y: 5, width: 40, height: 20))
    context.fill(CGRect(x: 10, y: 25, width: 1, height: 3))
    context.fill(CGRect(x: 10, y: 2, width: 1, height: 3))
    let ink = BadgePack.ink(try #require(context.makeImage()))
    #expect(ink.height == 26)
    let tips = BadgePack.tips(ink, limit: 0.3)
    #expect(tips.top == 0.15 && tips.bottom == 0.15)
    // Tips past the limit would leave the tile: the whole picture sets the height.
    let none = BadgePack.tips(ink, limit: 0.1)
    #expect(none.top == 0 && none.bottom == 0)
    // A plain block has no tips.
    context.clear(CGRect(x: 0, y: 0, width: 40, height: 30))
    context.fill(CGRect(x: 0, y: 5, width: 40, height: 20))
    let block = BadgePack.tips(BadgePack.ink(try #require(context.makeImage())), limit: 0.3)
    #expect(block.top == 0 && block.bottom == 0)
}

/// SVG pictures can't be drawn (Image I/O doesn't read SVG), so their filters are left out: a pack of SVGs alone has no
/// badges and the plain tags show, instead of a bar of empty slots (#6250).
@Test func badgePackLeavesOutSVGPictures() throws {
    let mixed = """
    {"filters": [
      {"id": "r4", "name": "4K", "pattern": "(?i)\\\\b4k\\\\b", "imageURL": "https://example.com/4k.svg"},
      {"id": "dv", "name": "DV", "pattern": "(?i)\\\\bdv\\\\b", "imageURL": "https://example.com/dv.png"}
    ]}
    """
    let pack = try BadgePack(data: Data(mixed.utf8))
    #expect(pack.count == 1)
    #expect(pack.badges(for: "Movie 4K DV").map(\.id) == ["dv"])
    let svgOnly = #"{"filters": [{"id": "r4", "pattern": "4K", "imageURL": "https://example.com/4K.SVG"}]}"#
    #expect(try BadgePack(data: Data(svgOnly.utf8)).count == 0)
}

/// Badge pictures are saved by address and read back, so a later launch doesn't download them again (#10032,
/// #8079); Refresh Badge Pack forgets them, oversized pictures aren't saved, and pruning keeps the newest.
@Test func badgePicturesAreSavedReadBackAndForgotten() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("badge-pictures-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let one = URL(string: "https://example.com/4k.png")!
    let two = URL(string: "https://example.com/dv.png")!
    let three = URL(string: "https://example.com/atmos.png")!
    #expect(BadgePictures.saved(for: one, in: directory) == nil)
    #expect(BadgePictures.save(Data([1, 2, 3]), for: one, in: directory))
    #expect(BadgePictures.saved(for: one, in: directory) == Data([1, 2, 3]))
    #expect(BadgePictures.file(for: one, in: directory) != BadgePictures.file(for: two, in: directory))
    BadgePictures.forget(one, in: directory)
    #expect(BadgePictures.saved(for: one, in: directory) == nil)
    // A picture over the bound is shown by the caller but never saved.
    #expect(!BadgePictures.save(Data(count: BadgePictures.largest + 1), for: one, in: directory))
    #expect(BadgePictures.saved(for: one, in: directory) == nil)
    // Pruning keeps the most recently used.
    for (url, byte) in [(one, UInt8(1)), (two, UInt8(2)), (three, UInt8(3))] {
        #expect(BadgePictures.save(Data([byte]), for: url, in: directory))
    }
    let old = Date(timeIntervalSince1970: 1_700_000_000)
    try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: BadgePictures.file(for: one, in: directory).path)
    try FileManager.default.setAttributes([.modificationDate: old.addingTimeInterval(60)], ofItemAtPath: BadgePictures.file(for: two, in: directory).path)
    try FileManager.default.setAttributes([.modificationDate: old.addingTimeInterval(120)], ofItemAtPath: BadgePictures.file(for: three, in: directory).path)
    BadgePictures.prune(directory, keeping: 2)
    #expect(BadgePictures.saved(for: one, in: directory) == nil)
    #expect(BadgePictures.saved(for: two, in: directory) == Data([2]))
    #expect(BadgePictures.saved(for: three, in: directory) == Data([3]))
}
