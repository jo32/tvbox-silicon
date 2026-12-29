// Yingxia's standard player layout. Copy this file, change it, put it on a web address and add that address in
// Sources › Player Layouts. Everything here is explained in Docs/player-layouts.md.
//
// A part the video doesn't offer (Next on a film, Subtitles turned off in Settings) takes no room, so there is no
// need to check for it.

export const name = "Standard";
export const author = "Yingxia";
export const version = "1";

export default ({ player }) => {
  const { inline, upright, bottom } = player;
  // Held upright, the buttons have a row of their own under the seek bar, except beside a live channel's badge.
  const ownRow = upright && !inline && bottom !== "live";

  // ---- The top: Back, the title, and the buttons in one capsule ----

  const toolbar = audio => HStack({ spacing: 0 },
    Status(), AirPlay(), PictureSize(), PictureAspect(), Favorite(), PictureInPicture(),
    ChangeSource(), SkipIntro(), audio && Audio(), Settings(),
  ).glass();

  const title = () => HStack({ spacing: 12 }, Title(), Spacer(), TitleStatus());

  // One row when it fits. Else the title gets a row to itself; on the narrowest screens the buttons do, and Back
  // stands beside the title.
  const topRows = audio => inline
    ? HStack({ spacing: 0 }, Back(), Spacer(), toolbar(audio))
    : ViewThatFits(
        HStack({ spacing: 12 }, Back(), title().minWidth(160), toolbar(audio)),
        VStack({ spacing: 10, align: "trailing" }, HStack({ spacing: 12 }, Back(), Spacer(), toolbar(audio)), title()),
        VStack({ spacing: 10, align: "trailing" }, HStack(Spacer(), toolbar(audio)), HStack({ spacing: 12 }, Back(), title())),
      );

  // Too many buttons for the screen: Audio goes under them.
  const top = ViewThatFits(
    topRows(true),
    VStack({ spacing: 10, align: "trailing" }, topRows(false), Audio().glass()),
  );

  // ---- The middle: play and skip, or the channel before and after ----

  const middle = HStack({ spacing: player.channelSteps ? (player.transport ? 28 : 60) : 20 },
    SkipBack().size(inline ? 40 : 52),
    PlayPause().size(inline ? 50 : 68).keepsPlace(),
    SkipForward().size(inline ? 40 : 52),
  );

  // ---- The bottom: the seek bar and the buttons by it ----

  const lists = names => HStack({ spacing: 0 },
    Next(), Episodes({ names }), Channels({ names }), Guide({ names }), BackToLive({ names })).glass();
  const choices = () => [HStack({ spacing: 0 }, Unmute(), Danmaku(), Subtitles(), Speed(), Rotate()).glass(), FullScreen()];

  // The time stands beside the bar (Settings › Playback): with the buttons elsewhere the bar needs one row only.
  const bar = SeekBar({ timeRow: !(player.timeBeside && ownRow) });

  // In each, the names go when the row is too narrow for them.
  let controls;
  if (ownRow) {
    // The lists at the row's start, the rest at its end. The row keeps its place with nothing in it.
    const row = ViewThatFits(
      HStack({ spacing: 8 }, lists(true), Spacer(), choices()),
      ZStack(lists(false).align("leading"), HStack({ spacing: 8 }, choices()).align("trailing")),
    ).hidesWhileScrubbing();
    controls = VStack({ spacing: 8 }, bar, ReplayBar(), Rectangle().fill("clear").height(36).overlay(row));
  } else if (bottom === "replay") {
    const row = names => HStack({ spacing: 8, align: "bottom" },
      ReplayBar(), HStack({ spacing: 8 }, lists(names), choices()).hidesWhileScrubbing());
    controls = ViewThatFits(row(true), row(false));
  } else {
    // In the seek bar's own row, over the bar; or beside a live channel's badge.
    const row = names => HStack({ spacing: 8 }, LiveBadge(), Spacer(), lists(names), choices());
    controls = ZStack({ align: "top" }, bar, ViewThatFits(row(true), row(false)).height(36).hidesWhileScrubbing());
  }

  const below = VStack({ spacing: 2 },
    HStack({ spacing: 0, align: "bottom" }, Logo(), Spacer(), Tags()).hidesWhileScrubbing(),
    controls,
  );

  // ---- All of it ----

  const lockSide = player.lockOnRight ? "trailing" : "leading", otherSide = player.lockOnRight ? "leading" : "trailing";
  return ZStack(
    Shade("top", inline ? 70 : 150),
    Shade("bottom", inline ? 80 : 150),
    ZStack(
      top.topBar().align("topTrailing"),
      below.align("bottomTrailing"),
    ).padding(inline ? 8 : 16),
    middle.hidesWhileScrubbing(),
    Lock().padding({ horizontal: 16 }).align(lockSide),
    SaveFrame().padding({ horizontal: 16 }).align(otherSide),
  );
};
