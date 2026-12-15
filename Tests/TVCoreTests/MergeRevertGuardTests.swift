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

@Test func rememberedSourcesOffsetResetsWhenContentChanges() throws {
    // #6601: KeepsScrollPosition holds a raw offset. #6622 stopped the id-based scroll on the Music Sources entry,
    // but selecting the shorter Music section rebuilt the list under a stale offset and still left a blank page.
    // The modifier must therefore reset the position when its content identity changes, while still keeping the
    // offset on a plain return (#3638, #5440). The view can't run here, so guard the source.
    let text = try source("App/SourcesLibraryView.swift")
    // The modifier exposes the reset hook and clears both the offset bookkeeping and the ScrollPosition on change.
    #expect(text.contains("var resetKey: String?"))
    #expect(text.contains("Kept(lead: lead, resetKey: resetKey)"))
    #expect(text.contains("let resetKey: String?"))
    #expect(text.contains(".onChange(of: resetKey) { old, new in"))
    #expect(text.contains("scrolled.offset = 0"))
    #expect(text.contains("position = ScrollPosition()"))
    // The Sources page passes its filter as that identity; other callers (SitesView) leave it nil and are unchanged.
    #expect(text.contains(".modifier(KeepsScrollPosition(resetKey: filterKey))"))
}

@Test func sourcesPageReturnsToTopOnFilterChangeForIOS17() throws {
    // #6897 (#6601): iOS 17 has no ScrollPosition, so KeepsScrollPosition is a no-op there. When the filter
    // shortens the list (Music Sources entry), the page must still return to the top or it shows a blank view.
    // Guard the source: an onChange of filterKey scrolls to the always-present top anchor, but only below iOS 18
    // (where proxy.scrollTo would fight the scrollPosition binding that caused #6601).
    let text = try source("App/SourcesLibraryView.swift")
    #expect(text.contains(".onChange(of: filterKey) { _, _ in"))
    #expect(text.contains("if #available(iOS 18, macOS 15, tvOS 18, *) { return }"))
    #expect(text.contains("proxy.scrollTo(\"library.top\", anchor: .top)"))
    // The top anchor must exist for that scrollTo to land.
    #expect(text.contains(".id(\"library.top\")"))
}

@Test func playerCanvasButtonsStayTapToBindAndProfileIsolated() throws {
    // Custom buttons on the player's fixed canvas areas: the viewer taps a slot and picks a control (not drag/drop),
    // the layout lives in the profile's defaults, and a tap reports the action back to the player to perform. A merge
    // that switches it back to drag gestures, drops the profile store, or removes the action runner fails here.
    let overlay = try source("App/PlayerCanvasOverlay.swift")
    #expect(overlay.contains("struct PlayerCanvasOverlay: View"))
    #expect(overlay.contains("@Binding var layout: PlayerCanvasLayout"))
    // Tap to open the picker, then bind / clear — no DragGesture or dropDestination.
    #expect(overlay.contains("Button { picking = CanvasSlotSelection(slot: slot.id) }"))
    #expect(!overlay.contains("DragGesture"))
    #expect(!overlay.contains("dropDestination"))
    #expect(overlay.contains("layout.set(action, in: slot)"))
    #expect(overlay.contains("layout.set(nil, in: slot)"))
    // Every slot is a fixed area; the empty gaps pass taps through to the picture's own gestures.
    #expect(overlay.contains("ForEach(PlayerCanvasSlots.all"))
    #expect(overlay.contains(".buttonStyle(.plain)"))

    let player = try source("App/MobilePlayer.swift")
    #expect(player.contains("@StoredSetting(PlayerCanvasLayout.key, store: Profiles.shared.currentDefaults)"))
    #expect(player.contains("private func perform(canvasAction: PlayerCanvasAction)"))
    #expect(player.contains("onAction: perform(canvasAction:)"))
    // Editing is entered from the player's own options menu.
    #expect(player.contains("editingCanvas = true"))
}
