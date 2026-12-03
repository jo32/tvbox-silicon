import Foundation
import Testing
@testable import TVCore

/// Continue Watching finds a title again by the source's own search when the saved id answers nothing (#3938).
struct ResumeRefindTests {
    let context = PlaybackHistoryContext(origin: URL(string: "https://s.example")!, sourceKey: "pan", sourceName: "Pan", videoID: "old-session-7",
                                         videoName: "泥面人 Clayface (2026)", episodeID: "e", episodeName: "Clayface.2026.1080p.mkv", episodeFlag: "Quark")

    @Test func aResultIsTheSavedTitleByItsIDOrName() {
        #expect(CatalogClient.sameTitle(Video(id: "old-session-7", name: "Other", poster: nil), as: context))
        #expect(CatalogClient.sameTitle(Video(id: "new-1", name: "泥面人  clayface　(2026)", poster: nil), as: context))
        #expect(!CatalogClient.sameTitle(Video(id: "new-2", name: "泥面人 2", poster: nil), as: context))
        #expect(CatalogClient.titleKey(" A b\u{3000}C ") == "abc")
    }
}
