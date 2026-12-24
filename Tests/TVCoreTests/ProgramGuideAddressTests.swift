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

/// All supported minute/second spellings and explicit timezone offsets identify the same instant.
@Test func xmltvDateAcceptsValidClocksAndZones() {
    let time = Date(timeIntervalSince1970: 1_794_654_000)
    for text in [
        "202611141100", "20261114110000", "  20261114110000  ",
        "202611141900 +08", "20261114190000+0800", "20261114190000 +08:00",
        "\t20261114190000\t+0800\r\n", "20261114053000-05:30", "202611140630 -0430",
        "20261115010000 +1400", "20261113210000 -14:00",
        "20261114110000+00", "20261114110000 -0000", "20261114110000+00:00",
        "20261114110000 UTC", "20261114110000 GMT", "20261114110000Z", "202611141200 BST"
    ] {
        #expect(ProgramGuide.xmltvDate(text) == time, Comment(rawValue: text))
    }
    #expect(ProgramGuide.xmltvDate("20240229000000 +0000") == Date(timeIntervalSince1970: 1_709_164_800))
    #expect(ProgramGuide.xmltvDate("20000229000000") != nil)
    #expect(ProgramGuide.xmltvDate("20261114110059") == time.addingTimeInterval(59))
}

/// An explicit bad date, time, or timezone must never roll into a different programme's time or silently use UTC.
@Test func xmltvDateRejectsMalformedClocksAndZones() {
    for text in [
        "", "20261114110", "2026111411000", "202611141100000", "20261114110000abc", "2026111411000+0800",
        "00001114110000", "20260014110000", "20261314110000", "20261100110000",
        "20260431110000", "20230229110000", "19000229110000", "20240230110000", "20260132110000",
        "20261114240000", "20261114116000", "20261114110060", "20261114110099",
        "20261114110000 +8", "20261114110000 +080", "20261114110000 +0860",
        "20261114110000 +14:59", "20261114110000 -1500", "20261114110000 +0:800",
        "20261114110000 +08::00", "20261114110000 +08:", "20261114110000 0800",
        "20261114110000 +", "20261114110000 +08 trailing", "20261114110000 PST?",
        "20261114110000 +０８００", "20261114110000+0800 +0800"
    ] {
        #expect(ProgramGuide.xmltvDate(text) == nil, Comment(rawValue: text))
    }
    #expect(ProgramGuide.xmltvDate(nil) == nil)
}

@Test func xmltvGuideDropsMalformedExplicitTimesAndKeepsMissingEndInference() throws {
    let xml = """
    <tv>
      <channel id="c"><display-name>Test</display-name></channel>
      <programme channel="c" start="20261114110000"><title>missing end</title></programme>
      <programme channel="c" start="20261114113000" stop="20261114120000 +14:59"><title>bad end</title></programme>
      <programme channel="c" start="20261114116900" stop="20261114130000"><title>bad start</title></programme>
      <programme channel="c" start="20261114120000" stop="  "><title>blank end</title></programme>
      <programme channel="c" start="20261114123000" stop=""><title>empty end</title></programme>
      <programme channel="c" start="20261114130000" stop="20261114133000"><title>valid end</title></programme>
    </tv>
    """
    let time = Date(timeIntervalSince1970: 1_794_654_000)
    let guide = try ProgramGuide.xmltv(Data(xml.utf8), wanted: nil,
                                      from: time, to: time.addingTimeInterval(3 * 3600))
    let schedule = try #require(guide.exact["c"])
    #expect(schedule.map(\.title) == ["missing end", "blank end", "empty end", "valid end"])
    #expect(schedule.map(\.end) == [time.addingTimeInterval(3600), time.addingTimeInterval(5400),
                                  time.addingTimeInterval(7200), time.addingTimeInterval(9000)])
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
