import Foundation
import Testing
@testable import TVCore

/// Hide or Show Sections gains Podcasts and Audiobooks (#10079, #10033): each switch is its own,
/// and the parent section and an empty audiobook shelf still keep their page out of More.
@Test func listeningPagesHideOnTheirOwnSwitch() {
    #expect(ListeningPage.shows(.podcasts, hidden: [], parentHidden: false))
    #expect(!ListeningPage.shows(.podcasts, hidden: [.podcasts], parentHidden: false))
    #expect(ListeningPage.shows(.audiobooks, hidden: [.podcasts], parentHidden: false))
    #expect(!ListeningPage.shows(.podcasts, hidden: [], parentHidden: true))
    #expect(!ListeningPage.shows(.audiobooks, hidden: [], parentHidden: false, hasContent: false))
    #expect(ListeningPage.hidden(from: ListeningPage.stored([.podcasts])) == [.podcasts])
    #expect(ListeningPage.hidden(from: "podcasts,unknown") == [.podcasts])
    #expect(ListeningPage.hidden(from: "") == [])
}
