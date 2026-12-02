import Foundation
import Testing
@testable import TVCore

@Test func mediumHDRStrengthIsTheCurveTheConversionAlwaysUsed() {
    // The shader's parameters before the choice existed (#3494): knee 0.5, lift 0.35, reference white 0.203.
    #expect(HDRStrength.standard == .medium)
    #expect(HDRStrength.medium.curve == SIMD4<Float>(0.5, 0.35, 0.203, 0))
    #expect(HDRStrength.stored(nil) == .medium)
    #expect(HDRStrength.stored("") == .medium)
    #expect(HDRStrength.stored("brightest") == .medium)
    #expect(HDRStrength.stored("high") == .high)
    #expect(HDRStrength.stored("low") == .low)
}

@Test func hdrStrengthMovesOnlyTheHighlights() {
    // Below every knee the picture keeps its place under reference white, whatever the strength.
    for light in stride(from: Float(0), through: 0.4, by: 0.05) {
        let expected = HDRStrength.referenceWhite * light
        for strength in HDRStrength.allCases { #expect(abs(strength.target(light) - expected) < 1e-6) }
    }
    // Above it, stronger is never darker, and every curve rises.
    for light in stride(from: Float(0), through: 1, by: 0.01) {
        #expect(HDRStrength.low.target(light) <= HDRStrength.medium.target(light) + 1e-6)
        #expect(HDRStrength.medium.target(light) <= HDRStrength.high.target(light) + 1e-6)
        for strength in HDRStrength.allCases {
            #expect(strength.target(min(light + 0.01, 1)) >= strength.target(light))
            #expect(strength.target(light) <= 1)
        }
    }
}

@Test func hdrStrengthPutsSDRWhiteAtDistinctPeaks() {
    // SDR peak white on a 1,000-nit screen: Medium is today's ~480 nits, Low and High clearly apart from it.
    #expect(HDRStrength.low.peakNits == 362)
    #expect(HDRStrength.medium.peakNits == 482)
    #expect(HDRStrength.high.peakNits == 681)
    // A bright sky at 80% SDR light: lifted a little at Low, more at High.
    #expect(HDRStrength.low.target(0.8) > HDRStrength.referenceWhite * 0.8)
    #expect(HDRStrength.high.target(0.8) - HDRStrength.low.target(0.8) > 0.1)
}
