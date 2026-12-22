import Foundation
import Testing
@testable import TVCore

/// The novel reader's five page-turn modes: the saved choice, the modes that hand the finger to UIKit, and the
/// motion measured from the two reference recordings. These pin the migration from the old `novel.curl` Bool
/// so an existing reader keeps its mode and every mode answers the same gesture.
@Test func novelTurnStyleRestoresTheLegacyCurlSwitch() {
    // No new key yet: an old curl reader keeps curling, everyone else keeps sliding.
    #expect(NovelTurnStyle.restore(nil, legacyCurl: true) == .curl)
    #expect(NovelTurnStyle.restore(nil, legacyCurl: false) == .slide)
    // Once written, the named choice wins over the old switch.
    #expect(NovelTurnStyle.restore("ripple", legacyCurl: true) == .ripple)
    #expect(NovelTurnStyle.restore("ink", legacyCurl: false) == .ink)
    // An unknown value (a newer build's mode) falls back to the slide the reader always used.
    #expect(NovelTurnStyle.restore("unknown", legacyCurl: false) == .slide)
    #expect(NovelTurnStyle.restore("none", legacyCurl: true) == .instant)
    #expect(NovelTurnStyle.restore("", legacyCurl: false) == .slide)
}

@Test func novelTurnStyleKeepsItsModes() {
    #expect(NovelTurnStyle.allCases.map(\.rawValue) == ["slide", "curl", "cover", "ripple", "ink", "none"])
    #expect(Set(NovelTurnStyle.allCases.map(\.id)).count == 6)
    // Only UIKit's curl takes the finger; the three effects reveal the next page over the current one.
    #expect(NovelTurnStyle.allCases.filter(\.usesUIKitPager) == [.curl])
    #expect(NovelTurnStyle.allCases.filter(\.usesEffect) == [.cover, .ripple, .ink])
}

@Test func novelTurnTimingsFollowTheReferenceRecordings() {
    let ripple = NovelTurnStyle.ripple.timing
    let ink = NovelTurnStyle.ink.timing
    // The ripple crosses the page faster than the ink bleeds in; both are measured from the recordings.
    #expect(ripple.duration < ink.duration)
    #expect(ripple.curve == .easeOut)
    #expect(ink.curve == .easeInOut)
    #expect(ripple.waves == 3)
    #expect(ripple.spread > 1)
    #expect(ink.spread > 1)
    #expect(ink.inkBlur > 0)
    #expect(ripple.inkBlur == 0)
    // Cover keeps the reader's own 0.30 s smooth/easeOut motion.
    #expect(NovelTurnStyle.cover.timing.duration == 0.30)

    // One set of gesture numbers for every mode: the effects answer the same drag and the same tap zones.
    for style in NovelTurnStyle.allCases {
        #expect(style.timing.commitFraction == 0.3)
        #expect(style.timing.minimumDistance == 14)
    }
}
