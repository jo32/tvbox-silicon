import Testing
@testable import TVCore

struct CatalogPosterBackfillBoundsTests {
    @Test func blankDetailPostersCannotOverwriteAUsablePosterForTheSameID() {
        let list: [JSONValue] = [
            .object(["vod_id": .string("a"), "vod_pic": .string(" \n\t "), "vod_remarks": .string("keep")]),
            .object(["vod_id": .string("b"), "vod_pic": .string("existing.jpg")]),
            .object(["vod_id": .string("c")]),
            .object(["vod_id": .number(42)])
        ]
        let details: [JSONValue] = [
            .object(["vod_id": .string("a"), "vod_pic": .string("fixture-a.jpg")]),
            .object(["vod_id": .string("b"), "vod_pic": .string("different.jpg")]),
            .object(["vod_id": .string("a"), "vod_pic": .string(" \n\t ")]),
            .object(["vod_id": .string("c"), "vod_pic": .string("\r\n")]),
            .object(["vod_id": .string("42"), "vod_pic": .string("fixture-42.jpg")]),
            .object(["vod_id": .string("unrelated"), "vod_pic": .string("unrelated.jpg")])
        ]
        #expect(CatalogClient.idsMissingPosters(list) == ["a", "c", "42"])
        let filled = CatalogClient.fillingPosters(list, from: details)
        #expect(filled == [
            .object(["vod_id": .string("a"), "vod_pic": .string("fixture-a.jpg"), "vod_remarks": .string("keep")]),
            list[1],
            list[2],
            .object(["vod_id": .number(42), "vod_pic": .string("fixture-42.jpg")])
        ])
    }

    @Test func missingIdentityIsNotRequestedOrBackfilledFromAnotherEmptyIdentity() {
        let list: [JSONValue] = [
            .object(["vod_id": .string(""), "vod_name": .string("fixture")]),
            .object(["vod_name": .string("missing")])
        ]
        let details: [JSONValue] = [
            .object(["vod_id": .string(""), "vod_pic": .string("wrong.jpg")]),
            .object(["vod_pic": .string("also-wrong.jpg")])
        ]
        #expect(CatalogClient.idsMissingPosters(list).isEmpty)
        #expect(CatalogClient.fillingPosters(list, from: details) == list)
    }
}
