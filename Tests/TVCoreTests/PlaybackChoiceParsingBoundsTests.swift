import Testing
@testable import TVCore

struct PlaybackChoiceParsingBoundsTests {
    @Test func alternatingChoicesSkipMalformedPairsWithoutShiftingLaterAddresses() {
        let choices = PlaybackChoice.parse(.array([
            .string("First"), .string("fixture-a"),
            .string("Invalid"), .string(" \n "),
            .null, .string("must-not-be-used"),
            .string(""), .string("fixture-b"),
            .string("unpaired")
        ]), prefix: "parse:", fallbackName: "Fallback")
        #expect(choices.map(\.name) == ["First", "Fallback"])
        #expect(choices.map(\.address) == ["parse:fixture-a", "parse:fixture-b"])
        #expect(choices.map(\.id) == [0, 3])
    }

    @Test func outOfRangePreferredPositionKeepsSourceOrder() {
        let entries: [JSONValue] = [
            .object(["n": .string("First"), "v": .string("fixture-a")]),
            .object(["n": .string("Invalid"), "v": .null]),
            .object(["v": .string("fixture-b")])
        ]
        for position in [-1, 3, Int.max] {
            let response: JSONValue = .object(["values": .array(entries), "position": .string(String(position))])
            let choices = PlaybackChoice.parse(response, fallbackName: "Fallback")
            #expect(choices.map(\.name) == ["First", "Fallback"])
            #expect(choices.map(\.address) == ["fixture-a", "fixture-b"])
            #expect(choices.map(\.id) == [0, 1])
        }
    }

    @Test func unsupportedAndIncompleteChoiceShapesHaveNoChoices() {
        let responses: [JSONValue?] = [nil, .null, .string(" \t\n"), .array([]), .array([.string("unpaired")]), .object(["values": .array([])])]
        for response in responses {
            #expect(PlaybackChoice.parse(response, fallbackName: "Fallback").isEmpty)
        }
    }
}
