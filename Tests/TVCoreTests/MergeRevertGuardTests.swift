import Foundation
import Testing

// Fixes in the app's views that a merge's conflict resolution once undid without anyone noticing: #3825's merge took
// its own side of App/PlayerView.swift and dropped #3767, #3791 (#3687) and #3420's guard (restored in #3999), and
// #3829's merge took #3771's App/PlaybackView.swift and dropped #3802 (#3582). The views can't run in a unit test, so
// this reads their source: a merge that takes an old side of these files fails here instead of shipping.
// Changing one of these on purpose? Update its marker with the change.

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func source(_ path: String) throws -> String {
    try String(contentsOf: root.appending(path: path), encoding: .utf8)
}

@Test func soundIsHeldOnlyForAStreamThatListsAPicture() throws {
    // #3802 (#3582): the hold is for a playlist that lists a picture this device may not draw, never radio, and every
    // way out of the wait gives the sound back.
    let text = try source("App/PlaybackView.swift")
    #expect(text.contains("private func holdSound()"))
    #expect(text.contains("private func releaseSound()"))
    #expect(text.contains("await HLSPicture.listed(upstream, headers: channel.headers)"))
    #expect(text.contains("countPlay(.failed); releaseSound()"))
    #expect(text.contains("private var generation = UUID() { didSet { releaseSound() } }"))
    // #3771's hold at attach muted every item, radio included, and showed the hold as the viewer's own mute.
    #expect(!text.contains("audioHeldForPicture"))
}

@Test func playerFailureScreensAndSubtitleStyleMenuStay() throws {
    let text = try source("App/PlayerView.swift")
    // #3767 (#3734, #3560): Apple TV changes the subtitle style in the player instead of opening Settings over it.
    #expect(text.contains("TVSubtitleStyleMenu.make("))
    #expect(!text.contains("SubtitleSettingsSheet()), over: controller"))
    // #3791 (#3687): Next Episode / Next Channel on the failure screens (Apple TV, iPhone/iPad full screen, Mac).
    #expect(text.contains("next: store.step(back: false, from: channel, session: session),"))
    #expect(text.components(separatedBy: "next: nextAction").count - 1 >= 2)
    // #3420: "another line may be faster" only when the video has another line.
    #expect(text.contains("!store.alternateLines(for: channel).isEmpty"))
}

@Test func privateScriptsAreDeclaredFileTypes() throws {
    // #6840: a downloaded .yxjs was greyed out in the Add from File picker and Open With never offered Yingxia,
    // because the private-script types were declared nowhere. Both app targets declare them in project.yml, the
    // Subscription File document type claims them, and the picker names them by extension.
    let project = try source("project.yml")
    #expect(project.components(separatedBy: "UTTypeIdentifier: com.jo32.yingxia.yxjs").count - 1 == 2)
    #expect(project.components(separatedBy: "UTTypeIdentifier: com.jo32.yingxia.yxpy").count - 1 == 2)
    #expect(project.components(separatedBy: "com.jo32.yingxia.yxjs, com.jo32.yingxia.yxpy]").count - 1 == 2)
    let settings = try source("App/SettingsView.swift")
    #expect(settings.contains(#"["yxjs", "yxpy"].compactMap { UTType(filenameExtension: $0) }"#))
}

@Test func addSubscriptionFilePickerSaysWhyItFailed() throws {
    // #3786 (#3683): the sheet's picker goes through `Store.importSubscriptionFiles(_ result:)`, as the Sources page's does.
    let text = try source("App/SettingsView.swift")
    #expect(text.contains("await store.importSubscriptionFiles(result)"))
}

@Test func danmakuOffsetButtonsAreIndependent() throws {
    // #6882: in a Form, an HStack of Buttons is one tappable row, so tapping one offset button fired them all and a
    // single tap shifted the offset by +/-5.5 s. Both the advance and delay button rows must opt out with .plain so
    // each Button keeps its own hit target; the Video view can't run here, so guard the source instead.
    let text = try source("App/CatalogDanmakuView.swift")
    #expect(text.contains("Button(L10n.text(\"Advance 5 s\")) { shift(by: -5) }"))
    #expect(text.contains("Button(L10n.text(\"Delay 5 s\")) { shift(by: 5) }"))
    // Each of the two offset rows carries .buttonStyle(.plain) immediately after its closing brace.
    let advanceRow = """
                            HStack {
                                Button(L10n.text("Advance 5 s")) { shift(by: -5) }
                                Button(L10n.text("Advance 0.5 s")) { shift(by: -0.5) }
                            }
                            .buttonStyle(.plain)
    """
    let delayRow = """
                            HStack {
                                Button(L10n.text("Delay 0.5 s")) { shift(by: 0.5) }
                                Button(L10n.text("Delay 5 s")) { shift(by: 5) }
                                Button(L10n.text("Reset Timing")) { model.offset = 0 }.disabled(model.offset == 0)
                            }
                            .buttonStyle(.plain)
    """
    #expect(text.contains(advanceRow))
    #expect(text.contains(delayRow))
}
