export const name = "一池一面 · 播放器";
export const author = "muse-backup3";
export const version = "1";
// 直播时频道/节目单前置; 点播时选集/换源前置
export default ({ player, state }) => {
  const more = state(false);
  return ZStack(
    Shade("top"), Shade("bottom"),
    VStack(
      HStack(Back(), Title(), Spacer(), LiveBadge(), AirPlay().glass(), Settings().glass()).topBar(),
      Spacer(),
      player.live ? null : SeekBar().color("#ff5a5f"),
      HStack(
        PlayPause().size(48),
        player.live ? Channels().glass() : Episodes().glass(),
        player.live ? Guide().glass() : ChangeSource().glass(),
        Next().glass(),
        Spacer(),
        more.value && HStack({ spacing: 0 }, Danmaku(), Subtitles(), Speed(), Audio()).glass(),
        Button("ellipsis", () => more.toggle(), { label: "更多" }).glass(),
        FullScreen().glass(),
      ),
    ).padding(16),
  );
};
