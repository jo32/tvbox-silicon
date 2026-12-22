# Novel reading-page back gestures

Two opt-in gestures let the reader leave a book without reaching for the top bar's Close button. Both are off by default, so existing installations keep their current swipes and scrolls.

## Settings

Open the reader's bottom panel and tap **Back Gestures** (non-tvOS):

- **Swipe from Side Edges to Go Back** (`novel.swipeBack`): drag inward from the left edge moving right, or from the right edge moving left.
- **Swipe Up from Bottom Edge to Go Back** (`novel.swipeUpBack`): drag up from the bottom edge.

Both values live in `NovelStore`, are included in the settings snapshot, and are restored by Reset.

## Arbitration

`Sources/TVCore/NovelBackGesture.swift` holds pure-value rules shared by the gesture view and the page-turn gesture:

- Edge width: 28 pt (leading, trailing and bottom).
- Minimum travel: 80 pt along the edge's axis.
- Main-axis ratio: 1.3, so a diagonal drag near an edge still scrolls or turns the page.
- A drag starting in the content always keeps its old meaning: horizontal swipe turns the page, vertical drag scrolls the chapter.
- A side-edge drag only yields the page turn when it already qualifies as a back (edge + direction + travel). A reverse swipe from the same edge still turns the page.

A gesture back calls `close()`, the same action as the top-bar Close button, so the reading position is saved. Gestures are ignored while a panel or sheet is open, and are not installed on tvOS.

## Verification

1. Enable only side-edge back: a drag from the left edge to the right and from the right edge to the left both close the book; a reverse drag from either edge still turns a page.
2. Enable side-edge back and swipe inward from the middle of the page: turns a page, never closes the book.
3. Enable bottom-edge swipe-up: a drag up from the bottom edge closes the book; a downward drag in the content still scrolls toward earlier text.
4. With a panel, contents sheet, sources sheet, download sheet or read-aloud sheet open, none of the edge gestures fire.
5. Toggle each setting off: only that gesture stops; the other keeps working.
6. Reset settings: both switches return to off.
7. Check that the bottom-edge swipe-up does not compete with the iOS Home Indicator system gesture.

`Tests/TVCoreTests/NovelBackGestureTests.swift` pins edge bounds, direction, diagonal rejection and mutual exclusion.

## Build note

This patch was prepared on Windows without an Xcode/Swift toolchain, so it was not compiled or run locally. `swift test` and on-device verification are requested from CI/maintainers.
