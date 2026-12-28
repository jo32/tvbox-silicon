import Testing
@testable import TVCore

/// #10459 and #10498: a series page opened on the details playback last remembered, so episodes added
/// that evening never appeared on entry, although search already listed them. The page now asks the
/// source again behind the remembered list and swaps only on a real change.
@Test func rememberedEpisodesGiveWayOnlyToARealChange() {
    let shown = [
        Episode(id: "0-0", name: "第20集", address: "ep20", flag: "线路一", videoID: "show"),
        Episode(id: "0-1", name: "第21集", address: "ep21", flag: "线路一", videoID: "show"),
    ]
    // The same answer again: the list on screen stays, so nothing flickers or moves under the viewer.
    #expect(!DetailRevalidation.shouldReplace(shown: shown, fresh: shown))
    // The new episode the reports were missing.
    let updated = shown + [Episode(id: "0-2", name: "第22集", address: "ep22", flag: "线路一", videoID: "show")]
    #expect(DetailRevalidation.shouldReplace(shown: shown, fresh: updated))
    // A line added, an episode renamed, and an address replaced are changes too.
    #expect(DetailRevalidation.shouldReplace(shown: shown, fresh: shown + [
        Episode(id: "1-0", name: "第20集", address: "ep20-4k", flag: "4K", videoID: "show"),
    ]))
    var renamed = shown
    renamed[1] = Episode(id: "0-1", name: "第21集 修复版", address: "ep21", flag: "线路一", videoID: "show")
    #expect(DetailRevalidation.shouldReplace(shown: shown, fresh: renamed))
    // An answer with no episodes is a source glitch or a settings page, never a series losing its list.
    #expect(!DetailRevalidation.shouldReplace(shown: shown, fresh: []))
}
