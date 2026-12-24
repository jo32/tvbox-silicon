---
name: continuous-motion
description: Keep Yingxia's interface continuous, so that what someone touches carries into what comes next instead of vanishing and being replaced. Covers pages that open from covers, bars that open into players, chips and tabs, menus, rows that are added, removed or reordered, filters, and Reduce Motion, with the app's own helpers (`ContinuousMotion`, `CoverZoom`, `lingers`, `ChipRow`). Use this whenever you add or change any SwiftUI screen, sheet, list, filter, chip row or button that shows or hides something in this repository, when you merge or review a pull request that does, and when someone says a change is abrupt, jumps, flashes, pops in or disappears, even if nobody mentions animation.
---

# Continuous motion

A jump is when someone acts on one thing and the next state appears from nowhere: a row vanishes, a section pops in, a
highlight leaps to another chip. People lose their place. In this app the thing they touched carries into what follows.

This changes only how one state becomes the next. What each action does, what each screen shows and where everything ends
up stay the same, and a screen at rest looks exactly as it did.

It applies to every piece of interface that is added, contributors' pull requests included. A row that pops in is a defect
to fix before merging, not polish for later.

## Use what is there

All in `App/`. Don't write durations or curves at the call site: these already follow the platform and Reduce Motion.

| What happens | Use |
|---|---|
| Rows leave, arrive or change order | `withAnimation(ContinuousMotion.rows) { … }` around the change |
| Something opens or closes in its place (a panel, a section, a select mode) | `ContinuousMotion.settle`, with `.transition(ContinuousMotion.panelTransition)` on what comes and goes |
| A value from a model makes a view come and go | `.lingers(value, in: $shown)`, and read `shown ?? value`, so nothing animates in with the page |
| Category chips | `ChipRow` and `Chip` (`GlassKit.swift`): the highlight already travels |
| A cover opens a page | `.zoomCover(cornerRadius:)` on the cover and `.grows(from:)` on the page (`CoverZoom.swift`) |
| A book's cover opens its reader | `.readerCover(_:cornerRadius:)` |
| A bar rises from the bottom edge | `ContinuousMotion.barTransition` |
| Now Playing changes layout | `ContinuousMotion.nowPlaying` |
| A cover travels between two view trees | `MusicCoverFlight` is the example: measure both ends, fly one copy, hide the real ones meanwhile |

## What makes it work

- **One thing, not two.** What moves is the same element, or one matched by identity. A copy that fades in while the old
  one fades out reads as a flicker.
- **Old content leaves first.** It fades in the first third; new content fades in after about half. Otherwise two lines of
  text are drawn on each other. `panelTransition` does this.
- **Move with transforms** (scale, offset, position), not by animating the size of something that makes a page lay out again.
- **Never block.** A second tap takes over from wherever the movement is. Nothing waits for an animation to end.
- **A panel that grows stays opaque**, and corners change smoothly between the two shapes.
- **Sizes of time:** 350 to 500 ms on a phone for menus, sheets and highlights, a little more for a full screen, about two
  thirds of that on the Mac. Hover never moves the layout.
- **Reduce Motion:** a cross-fade of about 0.15 s and no movement. The helpers do this; check any animation of your own.
- **Apple TV** has its own focus movement. Don't add to it, and skip what has no counterpart there.

## Traps met here

- **A filter that swaps whole sections:** animating each section makes a `LazyVGrid` jump to its place while its heading
  slides there. Put the sections in one `VStack` with `.id(filter)` and `panelTransition`, so the block changes as one.
- **`withAnimation` around a change made later** (inside a `Task`, or by a store that publishes afterwards) animates
  nothing. Wrap the line that changes the state, or put `.animation(_:value:)` on the container.
- **`.animation(_:value:)` on a page** also animates everything else that changes in that moment. Keep it on the smallest
  container that holds what moves.
- **Lists turned into grids:** cards that become rows cross over each other. The episode list switches at once on purpose.
- **More on the iPhone:** Music and Novels can live in the More stack, so an environment value such as `coverZoomSpace` has
  to be set on that destination too.
- **A toolbar button** is a zoom source only through its `ToolbarItem`, not through its label.
- **Readers** turn off the swipe back into the cover, because it would turn a page.
- **Pinned bars:** pin one slim row. A tall bar is cut off and blurs what is under it, so rarer filters go into a toolbar
  menu. Attach `.refreshable` before `.topBar`, or the pinned row can be pulled to refresh as well.
- **Decoration that runs forever** (shimmer, waveforms, glows) is a different matter: use the `swiftui-idle-cpu` skill.

## Finding jumps

Go through what the change adds and ask of each action: what did they touch, and where is it one moment later?

```bash
git diff origin/main -- App | grep -nE '^\+.*(if |\.toggle\(\)|= (true|false|nil)|remove|append|insert|\.sheet|\.id\()'
```

For a request to review the whole app, first report at most ten places, the frequent and disorienting ones with little risk
first: where, what happens now, what should carry over, and what it costs. Build what is picked.

## Checking

Stills can't show this. Record a simulator you created for the test, cut the moment after the tap into frames, and look at
them side by side:

```bash
xcrun simctl io <udid> recordVideo --codec=h264 --force out.mov    # Ctrl-C to stop
ffmpeg -ss <second of the tap> -t 0.8 -i out.mov -vf 'fps=15,scale=240:-1,tile=6x2' -frames:v 1 frames.jpg
```

1. No frame shows two texts on each other, an empty gap that then fills, or something already in its final place while the
   rest still moves.
2. The first and last frames are the real screens; nothing shifts when the movement ends.
3. Tap fast several times, and go back in the middle.
4. Try the first and the last item, one item, none, a scrolled list, and a missing picture.
5. Turn on Reduce Motion.
6. Build iOS, macOS and tvOS.

Say in the pull request what you looked at and what you did not.
