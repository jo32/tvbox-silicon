import Foundation
import Testing

// #11417: after clearing the watch history the holiday banner showed cut at the phone's right
// edge, and the recommendations row's refresh circle was gone. Both were one bug: the row wraps
// its controls in `fixedSize`, and the controls carried a `Spacer` inside — measured under the
// nil proposal `fixedSize` gives, iOS 26 sized that spacer past the screen, so the whole Watch
// Now column stretched and the banner, which fills the column, went past the edge with it. The
// view can't run in a unit test, so this reads the source: the spacer may only ride with the
// Apple TV pills, whose callers have no spacer of their own, and every caller that spaces the
// controls itself keeps doing so.

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func source(_ path: String) throws -> String {
    try String(contentsOf: root.appending(path: path), encoding: .utf8)
}

@Test func theControlsCarryNoSpacerOffAppleTV() throws {
    let text = try source("App/DiscoveryView.swift")
    // The spacer sits inside the tvOS branch, next to the pill it spaces (16-space body).
    #expect(text.contains("#if os(tvOS)\n                Spacer(minLength: 0)\n                Button { refresh() }"))
    // The iPhone/Mac circle follows the #else without a spacer of its own.
    #expect(text.contains("#else\n                Button { refresh() }"))
    // The old shape — a bare spacer ahead of the platform branch — is gone.
    #expect(!text.contains("Spacer(minLength: 0)\n#if os(tvOS)"))
}

@Test func everyCallerThatSpacesTheControlsKeepsItsOwnSpacer() throws {
    let text = try source("App/DiscoveryView.swift")
    // The SourceStrip row has no picker capsule to space from, so it spaces the controls itself.
    #expect(text.contains("// The controls no longer carry their own spacer (#11417): this row pushes the refresh right.\n                    Spacer(minLength: 0)\n                    recommendationControls.fixedSize()"))
    // The rows that show the picker already stand a spacer between it and the controls.
    #expect(text.contains("sourcePickerButton(site)\n                    Spacer(minLength: 0)\n                    recommendationControls.fixedSize()"))
    // The rails header keeps its fixed-width spacer ahead of the controls.
    #expect(text.contains("Spacer(minLength: 8)"))
}
