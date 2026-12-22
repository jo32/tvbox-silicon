# Manga vertical reader: side scrubber (#8586)

The redesigned comic reader keeps the pages edge to edge. On iPhone and iPad the vertical reader now
has a quiet scrubber in the right margin for jumping through a long chapter.

## Behaviour

- The bar appears while the column scrolls and fades 1.5 s after scrolling stops. Hovering or dragging
  it keeps it on screen; the hide delay is a `MangaScrollScrubber` initializer argument.
- Narrow by default (4 pt track, 5 pt thumb), it widens on hover/drag (8 pt track, 10 pt thumb).
  The thumb is `viewport / content × viewport` tall with a 40 pt minimum, rounded at both ends,
  and uses the reader's primary color at 0.3 / 0.5 opacity so it follows the dark theme.
- A 24 pt-wide invisible hit area makes the thin bar usable by touch; the visible bar sits 4 pt from
  the right edge and the hit testing is off while the bar is hidden, so page taps behave as before.
- Dragging the thumb (or anywhere on the track) moves the column continuously: the scrubber finds
  the `UIScrollView` behind SwiftUI's `ScrollView` and sets its `contentOffset`, preserving the
  horizontal offset while zoomed. A tap on the track scrolls with UIKit's animation (~0.3 s), and
  a second tap within 0.3 s returns to the top.
- A small percentage appears next to the thumb only while dragging.

## Scope

Only the vertical reading mode on iOS gets the scrubber. Paged reading has no continuous column,
and macOS keeps its native scrollbar; tvOS uses the remote. The bar overlays the column *outside*
the pinch-zoom view, so it stays at the screen edge when a page is zoomed, and the reader's chrome
is drawn above it. No reader settings, saved reading position or page decoding behaviour changes.

## Geometry and tests

`Sources/TVCore/MangaScrubberGeometry.swift` holds the thumb-height, drag-to-fraction, progress and
offset calculations as plain values. `Tests/TVCoreTests/MangaScrubberGeometryTests.swift` verifies
the 40 pt minimum, the end points and middle of the track, and the progress/offset round trip.
Device verification remains with CI: rotate the device, scrub while zoomed, and confirm the bar
never covers artwork or the reader controls.
