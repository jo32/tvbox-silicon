import Foundation
import Testing
@testable import TVCore

@Test func hiddenBrandsLeaveOnlyThoseOff() throws {
    typealias Brand = TMDBCatalog.Brand
    let json = #"[{"feed":"warner","name":"Warner Bros."},{"feed":"universal","name":"Universal"},{"feed":"sony","name":"Sony"}]"#
    let brands = try JSONDecoder().decode([Brand].self, from: Data(json.utf8))
    #expect(Brand.shown(brands, hiding: "").map(\.feed) == [.warner, .universal, .sony])
    var stored = Brand.stored("", .universal, shown: false)
    stored = Brand.stored(stored, .sony, shown: false)
    #expect(stored == "sony,universal")
    #expect(Brand.shown(brands, hiding: stored).map(\.feed) == [.warner])
    #expect(Brand.stored(stored, .sony, shown: true) == "universal")
    // One this build doesn't know hides nothing here and is kept.
    #expect(Brand.shown(brands, hiding: "later").count == 3)
    #expect(Brand.stored("later", .sony, shown: false) == "later,sony")
}
