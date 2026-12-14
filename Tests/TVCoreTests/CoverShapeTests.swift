import Foundation
import Testing
@testable import TVCore

private func json(_ text: String) throws -> [String: JSONValue] {
    try JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8))
}
private let origin = URL(string: "https://example.com/config.json")!

/// #3622: a source's own word on its covers' shape, on a category (TVBox `style`, CatPaw `ratio`) or a list answer.
@Test func coverShapeComesFromCategoriesAndAnswers() throws {
    let page = CatalogPage(json: try json("""
    {"class": [{"type_id": "1", "type_name": "Films"},
               {"type_id": "2", "type_name": "Clips", "style": {"type": "rect", "ratio": 1.78}},
               {"type_id": "3", "type_name": "Charts", "ratio": 1},
               {"type_id": "4", "type_name": "People", "style": {"type": "oval"}}],
     "style": {"type": "rect", "ratio": "1.33"}, "list": []}
    """), origin: origin)
    #expect(page.categories.map(\.coverRatio) == [nil, 1.78, 1, nil])
    #expect(page.coverRatio == 1.33)
    #expect(CatalogPage(json: try json(#"{"list": []}"#), origin: origin).coverRatio == nil)
    // Nonsense stays out, and extremes are kept within 1:2 and 2:1.
    #expect(CoverShape.ratio(.string("wide")) == nil)
    #expect(CoverShape.ratio(.number(-1)) == nil)
    #expect(CoverShape.ratio(.number(5)) == 2)
    #expect(CoverShape.ratio(style: .object(["type": .string("list")])) == nil)
}

/// #3622: most of the first covers wide makes the list landscape; a few wide ones among posters don't.
@Test func coverSamplerDecidesFromTheFirstCovers() {
    var wide = CoverSampler()
    for (index, aspect) in [1.49, 1.5, 1.48].enumerated() { wide.add(aspect, id: "\(index)", listed: 30) }
    #expect(!wide.decided)
    wide.add(0.67, id: "3", listed: 30)
    #expect(wide.decided)
    #expect(wide.ratio == 1.49)
    // Decided once: later covers don't flip it.
    for index in 4..<10 { wide.add(0.67, id: "\(index)", listed: 30) }
    #expect(wide.ratio == 1.49)

    var posters = CoverSampler()
    for (index, aspect) in [0.67, 1.78, 0.7, 1.78].enumerated() { posters.add(aspect, id: "\(index)", listed: 30) }
    #expect(posters.decided)
    #expect(posters.ratio == nil)

    // The same cover loading twice counts once; a short list decides with what it has; shapes are kept within 4:3–16:9.
    var short = CoverSampler()
    short.add(2.4, id: "a", listed: 2)
    short.add(2.4, id: "a", listed: 2)
    #expect(!short.decided)
    short.add(2.0, id: "b", listed: 2)
    #expect(short.ratio == 16.0 / 9)

    // Square covers (albums) and posters keep posters.
    var square = CoverSampler()
    for index in 0..<4 { square.add(1.0, id: "\(index)", listed: 10) }
    #expect(square.decided && square.ratio == nil)
}

/// #3622: what a list's covers showed carries over to the next visit, and only that list's covers count.
@MainActor @Test func coverShapesRememberEachList() {
    let list = "test-\(UUID().uuidString)"
    let shapes = CoverShapes()
    shapes.show(list)
    for index in 0..<4 { shapes.add(1.78, id: "\(index)", listed: 20, key: list) }
    #expect(shapes.sampled == 16.0 / 9)
    shapes.show(list + "-other")
    #expect(shapes.sampled == nil)
    shapes.add(1.78, id: "x", listed: 20, key: list)
    #expect(shapes.sampled == nil)
    let again = CoverShapes()
    again.show(list)
    #expect(again.sampled == 16.0 / 9)
}

/// #6433: a search grid takes the shape its first covers decide while the viewer hasn't scrolled (#3622), and keeps the
/// shape it has once they have, so the columns never change under the finger. `sampled` and the remembered shape still
/// follow the covers, so the next visit starts at the decided shape.
@MainActor @Test func coverShapesSessionShapeHoldsOnceScrolled() {
    let list = "session-\(UUID().uuidString)"
    let shapes = CoverShapes()
    shapes.show(list)
    #expect(shapes.sessionShape == nil)              // undecided: posters
    for index in 0..<4 { shapes.add(1.78, id: "\(index)", listed: 20, key: list) }
    #expect(shapes.sessionShape == 16.0 / 9)         // not scrolled yet: the grid turns wide
    let held = "held-\(UUID().uuidString)"
    shapes.show(held)
    #expect(shapes.sessionShape == nil)
    shapes.hold()
    for index in 0..<4 { shapes.add(1.78, id: "\(index)", listed: 20, key: held) }
    #expect(shapes.sampled == 16.0 / 9)              // the live sampler did decide wide...
    #expect(shapes.sessionShape == nil)              // ...but the scrolled grid keeps its poster columns
    let again = CoverShapes()
    again.show(held)
    #expect(again.sessionShape == 16.0 / 9)          // the next visit starts wide, decided before anything shows
    again.hold()
    #expect(again.sessionShape == 16.0 / 9)
}

/// #3739: CatPaw's sub-lists (`cate: {}`, a Douban chart) open as lists, as `vod_tag: "folder"` does, also on an index
/// source, whose plain titles are searched for instead.
@Test func catPawSubListsOpenAsFolders() throws {
    let chart = try #require(Video(json: try json(#"{"vod_id": "cr_1", "vod_name": "Comedies", "vod_pic": "", "cate": {}}"#), origin: origin))
    #expect(chart.isFolder)
    let title = try #require(Video(json: try json(#"{"vod_id": "42", "vod_name": "A Film"}"#), origin: origin))
    #expect(!title.isFolder)
    let tagged = try #require(Video(json: try json(#"{"vod_id": "9", "vod_name": "Dir", "vod_tag": "folder", "cate": {}}"#), origin: origin))
    #expect(tagged.category == "folder")

    let listed = try #require(Recommendation(json: try json(#"{"vod_id": "cr_1", "vod_name": "Comedies", "cate": {}}"#), origin: origin, isIndex: true))
    guard case .detail(let video) = listed.destination else { Issue.record("a sub-list should open"); return }
    #expect(video.id == "cr_1")
    let named = try #require(Recommendation(json: try json(#"{"vod_id": "42", "vod_name": "A Film"}"#), origin: origin, isIndex: true))
    #expect(named.destination == .search("A Film"))
}
