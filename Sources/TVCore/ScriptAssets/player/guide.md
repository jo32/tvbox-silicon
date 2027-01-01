# Player layouts

A player layout is a JavaScript file that says where the video player's controls go on iPhone and iPad. Write or paste it
in **Sources › Layouts**, open it there as a file, or add its web address. The assistant, and agents connected
to Yingxia, can write and change one too. It needs New Player Controls (Settings › Playback, on
unless turned off). The Mac's and Apple TV's players don't use layouts.

The template is the standard layout written this way: `Sources/TVCore/ScriptAssets/player/standard.js`, or **Copy
Template** on that page. It starts with a list of every size, glass, colour and gap, so much can be changed without touching
the arrangement below it.

## A layout

```js
export const name = "My Layout";
export const author = "Me";
export const version = "1";

export default ({ player, state }) => {
  const more = state(false);
  return ZStack(
    Shade("top"), Shade("bottom"),
    VStack(
      HStack(Back(), Title(), Spacer(), AirPlay().glass(), Settings().glass()).topBar(),
      Spacer(),
      SeekBar().color("#ff5a5f"),
      HStack(
        PlayPause().size(48), Next().glass(),
        Spacer(),
        more.value && HStack({ spacing: 0 }, Danmaku(), Subtitles(), Speed()).glass(),
        Button("ellipsis", () => more.toggle(), { label: "More" }).glass(),
      ),
    ).padding(16),
  );
};
```

The names and rules are SwiftUI's where they can be. Two differ: a `Spacer` takes the place of the gap it stands in, and
it gets what the other views leave.

## When it runs

The script runs when something in `player` changes and after one of your functions ran. It never runs for each frame.
What moves with the video is a **live value**, which the app follows by itself:

| Live value | As a width or offset | As text |
|---|---|---|
| `player.progress`, `player.buffered` | 0 to 1 of the room there is | `42%` |
| `player.time`, `player.duration`, `player.remaining` | | `1:02:03` |

```js
ZStack({ align: "leading" },
  Capsule().fill("#ffffff40").height(4),
  Capsule().fill("#ff5a5f").height(4).width(player.progress),
  Circle().width(14).height(14).offset(player.progress),   // from one end to the other
).height(32).onDrag(player.scrub)          // a seek bar of your own
Text(player.time).font(13, "semibold")
```

`player.progress.map(0.1, 0.9)` puts it on another scale. A live value has no number inside the script.

## `player`

`width`, `height`, `landscape`, `upright` (a phone held upright, or a narrow window), `pad`, `inline` (in a page, not
filling the screen), `isFullScreen` (whether the player is in full screen), `paused`, `live`, `muted`, `locked`,
`scrubbing`, `speed`, `transport` (Play shows; not while a video loads), `channelSteps` (the channel before and after
stand beside Play), `bottom` (`"timeline"`, `"live"`, `"replay"`, `"connecting"` or `"none"`), and the viewer's settings
`classic`, `lockOnRight` and `timeBeside`.

For your own buttons: `playPause()`, `skip(seconds)`, `next()`, `previous()`, `settings()`, `episodes()`, `channels()`,
`guide()`, `subtitles()`, `audio()`, `source()`, `favorite()`, `pictureInPicture()`, `rotate()`, `fullScreen()`, `lock()`,
`saveFrame()`, `unmute()`, `backToLive()`, `close()`. One the video doesn't offer does nothing.

`title`, `episode` and `nextEpisode` (its name, when there is one) say what is playing, and `poster` is its cover:
`Cover(player.poster, { radius: 8 }).height(64)`. They can be empty or missing, and change only with the video. Where it plays
from isn't told.

## The player's parts

`Back` `Title` `TitleStatus` `Status` `AirPlay` `PictureSize` `PictureAspect` `Favorite` `PictureInPicture` `ChangeSource`
`SkipIntro` `Audio` `Settings` `PlayPause` `SkipBack` `SkipForward` `Previous` `Next` `Episodes` `Channels` `Guide` `BackToLive` `Unmute`
`Danmaku` `Subtitles` `Speed` `Rotate` `FullScreen` `Lock` `SaveFrame` `SeekBar` `ReplayBar` `LiveBadge` `Logo` `Tags`

They do what they do in the standard layout, menus included. A part the video doesn't offer, or that is turned off in
Settings › Player Buttons, takes no room, so there is no need to check for it. Each part can be placed once.

- `.size(44)`: a button's size. For `Previous`, `Next`, `Episodes`, `Channels`, `Guide`, `BackToLive`, `Unmute`, `Danmaku`, `Subtitles`, `Speed`
  and `Rotate` its height (36), with the symbol and the name in proportion; for `Tags` (13) and `LiveBadge` (12) their type.
- `.color("#fff")`: its symbol's colour; `Title`'s; the played part of `SeekBar`; what is behind `LiveBadge`.
- `.glass(false)`: without the glass it comes with (`Back`, `PlayPause`, `SkipBack`, `SkipForward`, `FullScreen`, `Lock`, `SaveFrame`,
  the time of `SeekBar`, each badge of `Tags`) or, for `LiveBadge`, without its red. `.glass({ style: "clear" })` puts yours in its place.
- `.font(17, "semibold")`: `Title`, and the time of `SeekBar`. It grows with the system's text size.
- `SeekBar({ thickness: 4, knob: 14, track: "#ffffff40" })`: how thick the bar is, its handle (0: only while held) and what hasn't played.
- `Tags({ look: "capsules", show: ["resolution", "range"] })`: `look` is `"badges"`, `"plain"`, `"capsules"` or `"colors"`; `show` picks
  from `decoding`, `range`, `codec`, `resolution`, `frameRate`, `bitrate`, `fileSize` (not in a badge pack's pictures). What you leave out
  stays as chosen in Settings.
- `.keepsPlace()`: keeps its room while it isn't offered.
- `Episodes({ names: false })`: the symbol alone; `Channels`, `Guide` and `BackToLive` too.
- `SeekBar({ timeRow: false })`: without the row over the bar where the time stands.

`Lock` and `SaveFrame` fade on their own, so `opacity`, `scale` and `hidesWhileScrubbing` do nothing to them.

## Views

- `VStack`, `HStack`, `ZStack`: `HStack({ spacing: 8, align: "bottom" }, …)`. The gap is 8 unless given.
- `ViewThatFits(a, b, c)`: the first that fits the width, else the last.
- `Spacer()`
- `Text("…")`, `Icon("star.fill").size(20)` (an SF Symbol's name)
- `Rectangle()`, `RoundedRectangle(12)`, `Capsule()`, `Circle()` with `.fill("#rrggbbaa")`, `.fill(Gradient("#000", "clear"))`, `.stroke("#fff", 1)`
- `Shade("top", 150)`, `Shade("bottom", 150)`: darkens the picture out to the screen's edge.
- `Button("star", () => …, { label: "What VoiceOver says" })`: a symbol's name or a view.

## Modifiers

In order, as in SwiftUI: `.padding(8).glass()` has glass around the padding.

- `.padding(16)`, `.padding({ horizontal: 16, top: 8 })`
- `.width()`, `.height()`, `.minWidth()`, `.maxWidth()`, `.minHeight()`, `.maxHeight()`, `.frame({ … })`: points, `"50%"` or `"fill"`
- `.align("bottomTrailing")`: takes all the room and stands there.
- `.offset(x, y)`, `.opacity(0.8)`
- `.scale(1.2)`: any view or part larger or smaller as a whole, with the room it takes. For parts with a `size`, that one is sharper.
- `.background("#0008", 12)` (a colour or gradient and its corners, or a view), `.overlay(view)`, `.glass()`, `.glass(12)`,
  `.glass({ radius: 12, style: "clear", tint: "#ff5a5f55" })`. With Classic controls there is no glass.
- `.font(14, "semibold")` (a third word sets the design: `serif`, `rounded`, `monospaced`), `.color("#fff")`, `.shadow(4)`
- `.onTap(fn)`, `.onLongPress(fn)`, `.onDrag(player.scrub)` or `.onDrag(fraction => …)`, called when the finger lifts
- `.hidesWhileScrubbing()`: makes way while the seek bar is held.
- `.animation("spring")` or `.animation(0.3)`: moves to its next place instead of jumping.
- `.topBar()`: notices that drop from the top come under this view.

## What a layout can't do

It has no network, files, accounts, timers or other modules. Every answer has to hold `Back`; without it, or when the
script fails or takes longer than half a second, the player shows the standard layout and Sources › Layouts says
why. While the controls are locked with no `Lock` in the layout, the standard lock shows. A layout can hold 600 views and
32 MB of memory, and its file can be 256 KB.

The app keeps a copy of the file. One added by address follows Auto Update Subscriptions and Update All like other sources,
and **Update** in the layout's menu fetches it again; changing it here makes a copy, which stays as you leave it.
