import Testing
@testable import TVCore

/// The nine reveals' saved names, as the App's `DotReveal` has them.
private let reveals = ["lens", "halftone", "unzip", "denoise", "spiralWipe", "dissolve", "interference", "stream", "cellBloom"]

@Test func nothingSavedFollowsThePattern() {
    // A viewer who never touched the setting keeps each pattern's own reveal, as before.
    #expect(LoadingReveal(stored: nil, known: reveals) == .matchingPattern)
    #expect(LoadingReveal(stored: "", known: reveals) == .matchingPattern)
    #expect(LoadingReveal(stored: "  ", known: reveals) == .matchingPattern)
    #expect(!LoadingReveal(stored: nil, known: reveals).isOff)
}

@Test func offIsItsOwnChoice() {
    // #8659: the dots stay, the reveal goes.
    let off = LoadingReveal(stored: "off", known: reveals)
    #expect(off == .off)
    #expect(off.isOff)
    #expect(off.stored == "off")
    #expect(LoadingReveal(stored: " off\n", known: reveals).isOff)
    #expect(!reveals.contains(LoadingReveal.offValue))
}

@Test func aPickedRevealStaysPicked() {
    for name in reveals {
        let choice = LoadingReveal(stored: name, known: reveals)
        #expect(choice == .named(name))
        #expect(!choice.isOff)
        #expect(choice.stored == name)
    }
}

@Test func anUnknownValueFollowsThePatternAndNeverTurnsTheRevealOff() {
    // A name from another version, or a typo: back to the pattern's own, not to Off.
    for stored in ["sparkle", "Off", "OFF", "none", "halftone2"] {
        let choice = LoadingReveal(stored: stored, known: reveals)
        #expect(choice == .matchingPattern)
        #expect(!choice.isOff)
    }
}

@Test func savingAndReadingBackGivesTheSameChoice() {
    for choice in [LoadingReveal.matchingPattern, .off] + reveals.map(LoadingReveal.named) {
        #expect(LoadingReveal(stored: choice.stored, known: reveals) == choice)
    }
    #expect(LoadingReveal.key == "player.loadingReveal")
}

@Test func settingsListsMatchingPatternTheRevealsThenOff() {
    let all = LoadingReveal.choices(reveals)
    #expect(all == [""] + reveals + ["off"])
    // Off never shows twice, even if a list of reveals ever named it.
    #expect(LoadingReveal.choices(reveals + ["off", ""]) == all)
}

@Test func theRemoteStepsThroughEveryChoiceAndRoundsBack() {
    // Apple TV: each press of Reveal moves on one, Off comes last, then back to Matching Pattern.
    var stored = ""
    var seen: [String] = []
    for _ in 0..<(reveals.count + 2) {
        stored = LoadingReveal.next(after: stored, known: reveals)
        seen.append(stored)
    }
    #expect(seen == reveals + ["off", ""])
    // From a value it can't read, it starts over from Matching Pattern.
    #expect(LoadingReveal.next(after: "sparkle", known: reveals) == reveals[0])
}
