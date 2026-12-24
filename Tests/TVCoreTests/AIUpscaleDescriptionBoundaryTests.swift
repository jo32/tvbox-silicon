import Foundation
import Testing
@testable import TVCore

/// Synthetic parser bytes only. No actual network weights, model loading, image or inference.
private func descriptionBytes(offset: Int, terms: Int, map: Float = 0, words: Int = 24) -> Data {
    let json = """
    {"name":"Synthetic","scale":2,"maps":["MAIN","next"],
     "passes":[{"out":1,"terms":\(terms),"offset":\(offset)}],
     "final":{"kind":"depthToSpace","maps":[1]}}
    """
    let jsonBytes = Data(json.utf8)
    var data = Data("A4K1".utf8)
    data.append(withUnsafeBytes(of: UInt32(jsonBytes.count).littleEndian) { Data($0) })
    data.append(jsonBytes)
    for index in 0..<words {
        data.append(withUnsafeBytes(of: index == offset ? map : Float.zero) { Data($0) })
    }
    return data
}

@Test func anime4KDescriptionRejectsInvalidOffsetsAndTermCounts() throws {
    let exact = try Anime4KNetwork.Description(data: descriptionBytes(offset: 0, terms: 1))
    #expect(exact.passes.first?.terms == 1)
    // The existing allowance for a bias-only pass is unchanged.
    let biasOnly = try Anime4KNetwork.Description(data: descriptionBytes(offset: 0, terms: 0, words: 4))
    #expect(biasOnly.passes.first?.terms == 0)
    for (offset, terms, words) in [(0, Int.max, 24), (Int.max - 3, 1, 24), (0, -1, 24),
                                    (-4, 1, 24), (4, 1, 24), (1, 1, 24), (0, 1, 23), (0, 0, 3)] {
        #expect(throws: AIUpscaleError.self) {
            try Anime4KNetwork.Description(data: descriptionBytes(offset: offset, terms: terms, words: words))
        }
    }
}

@Test func anime4KDescriptionRejectsInvalidMapIndicesWithoutIntegerConversionTraps() {
    for map in [Float.nan, .infinity, -.infinity, .greatestFiniteMagnitude, -1, 0.5, 1] {
        #expect(throws: AIUpscaleError.self) {
            try Anime4KNetwork.Description(data: descriptionBytes(offset: 0, terms: 1, map: map))
        }
    }
}
