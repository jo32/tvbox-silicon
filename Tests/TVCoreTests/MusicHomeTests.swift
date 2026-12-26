import Foundation
import Testing
@testable import TVCore

@Test func musicHomeSourceIDsRoundTrip() {
    let spiderID = SourceMediaKinds.id(origin: URL(string: "https://example.com/tvbox.json")!, sourceKey: "csp_Music")
    for source in [MusicHomeSource.catalog(.qq), .catalog(.netease), .spider(spiderID), .ext("abc")] {
        #expect(MusicHomeSource(id: source.id) == source)
    }
    // A catalog with no lists of its own, or a stored value from elsewhere, is no home.
    #expect(MusicHomeSource(id: "catalog:migu") == nil)
    #expect(MusicHomeSource(id: "nonsense") == nil)
    #expect(MusicHomeSource.standard == .catalog(.qq))
}

@Test func musicHomeFallsBackToQQWhenTheSourceIsGone() {
    // No source marked music and no such extension: the page shows QQ Music's lists, not an empty page.
    #expect(MusicHomeSource.chosen("spider:https://example.com/none.json|gone") == .catalog(.qq))
    #expect(MusicHomeSource.chosen("ext:missing") == .catalog(.qq))
    #expect(MusicHomeSource.chosen("catalog:netease") == .catalog(.netease))
    #expect(MusicHomeSource.chosen("") == .catalog(.qq))
}

@Test @MainActor func musicHomeShowsMoreSourcesOnlyOncePicked() {
    let qq = MusicHomeSource.catalog(.qq), netease = MusicHomeSource.catalog(.netease)
    #expect(MusicHomeSource.extras("", besides: qq) == [])
    let saved = MusicHomeSource.togglingExtra(netease, in: "", besides: qq)
    #expect(MusicHomeSource.extras(saved, besides: qq) == [netease])
    // The chosen source is on the page already, and one that is gone is left out.
    #expect(MusicHomeSource.extras(saved, besides: netease) == [])
    #expect(MusicHomeSource.togglingExtra(qq, in: "", besides: qq) == "")
    #expect(MusicHomeSource.extras("ext:missing\ncatalog:netease\ncatalog:netease", besides: qq) == [netease])
    #expect(MusicHomeSource.togglingExtra(netease, in: saved, besides: qq) == "")
}
