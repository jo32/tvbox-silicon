import Foundation
import Testing
@testable import TVCore

/// #3810: guide addresses as playlists and people write them.

/// Several addresses (an M3U's `x-tvg-url`, TVBox's `epg`, or typed in) are all kept, in order, so the next one answers
/// when the first is down. A comma inside one address stays in it.
@Test func guideAddressListKeepsEveryAddressInOrder() {
    #expect(GuideAddress.list("https://a.example/e.xml, https://b.example/e.xml.gz,https://a.example/e.xml")
            == [.xmltv(URL(string: "https://a.example/e.xml")!), .xmltv(URL(string: "https://b.example/e.xml.gz")!)])
    #expect(GuideAddress.list(typed: "epg.a.example/e.xml，epg.b.example/pp.xml")
            == [.xmltv(URL(string: "http://epg.a.example/e.xml")!), .xmltv(URL(string: "http://epg.b.example/pp.xml")!)])
    #expect(GuideAddress.list("https://a.example/e.xml?ids=1,2") == [.xmltv(URL(string: "https://a.example/e.xml?ids=1,2")!)])
    #expect(GuideAddress.list("").isEmpty)
}

/// A DIYP server given the way DIYP players take it, without `{name}`, asks for each channel and day like a
/// `{name}` address. It used to be read as one XMLTV file, which gave nothing.
@Test func diypAddressWithoutPlaceholdersAsksPerChannel() throws {
    let day = Date(timeIntervalSince1970: 1_794_652_200) // 2026-11-14 18:30 +0800
    let base = try #require(GuideAddress(typed: "http://epg.51zmt.top:8000/api/diyp/"))
    #expect(base == .perChannel("http://epg.51zmt.top:8000/api/diyp/?ch={name}&date={date}"))
    #expect(base.address(for: "CCTV1", on: day)?.absoluteString == "http://epg.51zmt.top:8000/api/diyp/?ch=CCTV1&date=2026-11-14")
    #expect(GuideAddress("https://epg.example/?ch=") == .perChannel("https://epg.example/?ch={name}&date={date}"))
    #expect(GuideAddress("https://epg.example/api?ch=&date=") == .perChannel("https://epg.example/api?ch={name}&date={date}"))
    // A file, or one channel's answer, is what it says.
    #expect(GuideAddress("https://epg.example/diyp/e.xml.gz") == .xmltv(URL(string: "https://epg.example/diyp/e.xml.gz")!))
    #expect(GuideAddress("https://epg.example/api/diyp/?ch=CCTV1") == .xmltv(URL(string: "https://epg.example/api/diyp/?ch=CCTV1")!))
    #expect(GuideAddress("https://epg.example/e.xml") == .xmltv(URL(string: "https://epg.example/e.xml")!))
}

/// `20261114190000+0800`, without the space, is the same time as with it; the offset used to be dropped (eight hours
/// off), so what was on now looked like nothing.
@Test func xmltvTimeWithoutASpaceKeepsItsOffset() {
    let time = Date(timeIntervalSince1970: 1_794_654_000)
    #expect(ProgramGuide.xmltvDate("20261114190000+0800") == time)
    #expect(ProgramGuide.xmltvDate("20261114190000 +0800") == time)
    #expect(ProgramGuide.xmltvDate("20261114063000-0430") == time)
    #expect(ProgramGuide.xmltvDate("20261114110000") == time)
}

/// A picture size or a bracketed note in a channel's name doesn't keep it from its guide channel.
@Test func guideKeyIgnoresPictureSizesAndNotes() {
    #expect(ProgramGuide.key("CCTV-1 1080P") == "cctv1")
    #expect(ProgramGuide.key("CCTV-13 新闻 (720p)") == "cctv13")
    #expect(ProgramGuide.key("Anhui TV (1080p) [Not 24/7]") == ProgramGuide.key("Anhui TV"))
    #expect(ProgramGuide.key("湖南卫视 1080i") == ProgramGuide.key("湖南卫视"))
    #expect(ProgramGuide.key("CCTV-4K") == "cctv4k")
    // A name that is only a size keeps it rather than matching every other such name.
    #expect(ProgramGuide.key("1080P") == "1080p")
}

/// A blank primary alias is not a declaration; the first nonblank value of each alias still wins.
@Test func m3uGuideAddressIgnoresBlankAliases() throws {
    let fallback = "https://fallback.example/guide.xml"
    let primary = "https://primary.example/guide.xml"
    for blank in ["", "  ", ",  ,", " ,\t, "] {
        #expect(Playlist.guideAddress(in: """
        #EXTM3U x-tvg-url="\(blank)" url-tvg="\(fallback)"
        """) == fallback)
        #expect(Playlist.guideAddress(in: """
        #EXTM3U url-tvg="\(blank)" url-tvg="\(fallback)" x-tvg-url="\(blank)"
        """) == fallback)
        #expect(Playlist.guideAddress(in: """
        #EXTM3U x-tvg-url="\(blank)" url-tvg="\(fallback)" x-tvg-url="\(primary)" x-tvg-url="https://ignored.example/guide.xml"
        """) == primary)
        #expect(Playlist.guideAddress(in: """
        #EXTM3U x-tvg-url="\(blank)" url-tvg="\(blank)"
        """) == nil)
    }

    let multiple = "\(primary), \(fallback), \(primary)"
    let text = """
    #EXTM3U url-tvg="\(fallback)" x-tvg-url=" , \(multiple), " x-tvg-url="\(primary)"
    """
    let declaration = try #require(Playlist.guideAddress(in: text))
    #expect(declaration == multiple)
    #expect(GuideAddress.list(declaration) == [
        .xmltv(URL(string: primary)!),
        .xmltv(URL(string: fallback)!)
    ])
    let query = primary + "?ids=1,2"
    #expect(Playlist.guideAddress(in: """
    #EXTM3U x-tvg-url=" , \(query), " url-tvg="\(fallback)"
    """) == query)
    #expect(GuideAddress.list(query) == [.xmltv(URL(string: query)!)])
}
