# Manga paged turn modes (#8408)

The paged manga reader can now move between screens in three ways. The choice lives in the reader's
settings button (the sliders icon) → **Page Turn**, is remembered in `manga.turnStyle`, and applies to
every comic until changed. `Slide` is the default, so existing behaviour is unchanged.

| Mode | What it does |
| --- | --- |
| **Slide** | The existing paged `TabView`: the screen slides sideways under the finger. |
| **Curl** | UIKit's paper page curl. The leaf follows the finger, its back shows the mirrored page, the shadow grows with the turn and the page settles with a bounce. On release, UIKit decides between turning and springing back from the finger's speed and displacement. |
| **Cover Turn** | The next screen is laid over the current one, as a card put on top. |

## Scope

- **Only the paged reader.** The vertical (webtoon) reader keeps its continuous scrolling and never
  uses a turn mode: a strip has no leaf to curl. Changing **Page Turn** does not affect it.
- **Reading direction.** `Right to Left` flips the gesture automatically: a Japanese manga turns
  forward by dragging right, a left-to-right comic by dragging left. Tap zones follow the same rule.
- **Zoomed pages pan only.** While a page is magnified (zoom scale > 1.01), the curl's pan gesture is
  disabled and the page's own scroll view handles the drag; it is re-enabled when the page returns to 1×.
- **iOS only.** The option is hidden on Apple TV (the remote has no drag) and on macOS. Those platforms
  keep the slide pager.

## Layout and smoothness

- The curl uses a single-sided leaf, the arrangement UIKit accepts with the edge spine in every
  orientation. Taps are left to the reader, so the side zones still turn and the middle still shows the
  controls.
- The neighbouring screens on either side are laid out before the gesture starts, so a turn does not
  reveal a page that still has to find its place. The page behind the leaf is painted in the reader's
  paper colour, so a turn never flashes white over the dark reader.
- Travel is capped at one screen: a page cannot keep following the finger past the screen it is
  turning to. The turn-versus-rebound decision uses both displacement and velocity, so a short fast
  flick still turns and a short slow drag springs back.

## Files

- `Sources/TVCore/MangaTurnStyle.swift` — the three modes and the testable geometry: travel clamp,
  progress, speed + displacement decision, RTL direction and neighbour screens.
- `App/MangaCurlPager.swift` — the UIKit page-curl pager, built on the novel reader's shipped curl.
- `App/MangaCoverTurnPager.swift` — the optional overlay pager.
- `App/MangaStore.swift` — the remembered setting.
- `App/MangaReaderView.swift` — pager selection, shared zoom state and the settings picker.
- `Tests/TVCoreTests/MangaTurnStyleTests.swift` — five unit tests for the pure logic.
