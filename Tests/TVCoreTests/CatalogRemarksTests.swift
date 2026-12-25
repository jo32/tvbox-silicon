import Testing
@testable import TVCore

/// The source's word on how far a series has got stays beside TMDB's facts (#4665); a quality or a score doesn't.
@Test(arguments: [("更新至26集", true), ("更新至第12期", true), ("全40集", true), ("第 8 集", true), ("已完结", true), ("連載中", true),
                  ("HD中字", false), ("1080P", false), ("豆瓣8.1", false), ("", false)])
func remarksSayProgress(remarks: String, says: Bool) {
    #expect(Video(id: "1", name: "Show", remarks: remarks).saysProgress == says)
}
