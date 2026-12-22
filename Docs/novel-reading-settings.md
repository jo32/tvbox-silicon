# Categorised novel reading settings

Reading options that used to live only inside a book are now reachable from one categorised page, `App/NovelReadingSettingsView.swift`:

- **Settings › Novel Reading** on iOS, iPadOS and macOS (also reachable from Settings search).
- **Settings › Novel Reading** on tvOS.
- The **gear** on the Novels tab (`App/NovelView.swift`), replacing the old sheet that offered only the page-turn animation and a reset.
- The **Settings** gear in the reader's bottom panel.

All four routes read and write the same `NovelStore`, which also owns the reader's quick controls. The page has five groups: Pages & Scrolling, Text & Spacing, Theme & Background, and Reset (plus the back-gesture group once the separate gesture change lands). The old Page Turn control and the destructive **Reset Reading Settings** action with its confirmation alert are both kept, so the recovery entry from #7901 stays available even when a saved value prevents a book from opening. Reset touches only reading settings, leaving books, sources and the bookshelf alone.

## Platform details

- iOS / iPadOS / macOS use `SettingsPage`, `SettingsGroup`, `FormLabel`, `Toggle`, `Picker` and `Stepper`. `FormLink` is called without its unsupported `subtitle` argument.
- tvOS uses `TVSettingsSubpage`, `TVSettingsSection`, `TVSettingsToggle` and `TVSettingsAction` (with `tvCycle` and `tvStep` helpers), so it does not rely on iOS form helpers.
- The reset confirmation `.alert` is attached to the page root rather than to a section of a pushed page.
- Every `FormLabel` / `FormLink` symbol is mapped in `KubaiSymbols.settings` to a Kubai artwork that exists in `App/Assets.xcassets/Kubai`, as `Tests/TVCoreTests/KubaiRowIconTests.swift` requires.

## Verification

1. Open the Novels gear, the reader's Settings gear and Settings › Novel Reading; confirm they show the same values and stay in sync after editing.
2. Verify Page Turn (Paged / Scroll, Slide / Curl on iOS), Tap to Turn, Automatic Reading Speed, every text and spacing stepper, script and all four appearance pickers.
3. Trigger Reset Reading Settings from the pushed page; confirm the alert appears, Cancel does nothing, and Reset restores reading defaults only.
4. Confirm Settings search finds Novel Reading and opens it on iOS.
5. On tvOS, navigate to Settings › Novel Reading and confirm every row is focusable, selectable and updates the reader.

## Build note

This patch was prepared on Windows without an Xcode/Swift toolchain, so it was not compiled or run locally. `swift test` (including `KubaiRowIconTests`) and on-device verification are requested from CI/maintainers.
