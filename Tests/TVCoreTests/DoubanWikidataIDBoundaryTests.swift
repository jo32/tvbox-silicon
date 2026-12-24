import Foundation
import Testing
@testable import TVCore

private func wikidataResponse(_ value: String) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["results": ["bindings": [["d": ["type": "literal", "value": value]]]]])
}

@Test func doubanWikidataOnlyAcceptsCanonicalSubjectIDs() throws {
    // A mapping must provide the numeric ID, not a URL, a reformatted number or other numeric characters.
    for value in ["", "0", "0123", "１２３", "١٢٣", "12²", "一二三", "12345678901234567",
                  " 123 ", "1/2", "https://movie.douban.com/subject/123"] {
        #expect(DoubanRating.parseID(try wikidataResponse(value)) == nil, "\(value)")
    }
    for value in ["1", "1889243", "1234567890123456"] {
        #expect(DoubanRating.parseID(try wikidataResponse(value)) == value)
        #expect(DoubanRating.subjectID(value) == value)
    }
    // The viewer's separate subject input still accepts a real public subject URL.
    #expect(DoubanRating.subjectID("https://movie.douban.com/subject/123") == "123")
}
