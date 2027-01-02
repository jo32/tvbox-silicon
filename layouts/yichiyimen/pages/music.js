import { M, title, sub, name1 } from "../shared/look.js";
// 音乐: 正在播放卡 + 资料库 + 各榜单横滑
export default ({ page }) => {
  const blocks = [Text("音乐").font(28, "bold").padding({ horizontal: M })];
  if (page.song) {
    blocks.push(HStack({ spacing: 14 },
      Cover(page.song, { ratio: 1, radius: 12 }).width(72),
      VStack({ align: "leading", spacing: 4 },
        Text(page.song.name ?? "", { lines: 1 }).font(17, "bold"),
        sub(page.song.artist ?? "")),
      Button(page.playing ? "pause.fill" : "play.fill", page.playPause),
    ).padding({ horizontal: M }));
  }
  if (page.library?.length) {
    blocks.push(VStack({ align: "leading", spacing: 10 }, title("我的资料库"),
      Rail({ spacing: 12, inset: M }, page.library.map((one) =>
        VStack({ align: "leading", spacing: 4 },
          Text(one.name ?? "", { lines: 2 }).font(15, "bold"),
          sub(one.count != null ? one.count + "" : "")).width(130).onTap(() => page.open(one))))));
  }
  for (const list of page.lists ?? []) {
    if (!list?.items?.length) continue;
    blocks.push(VStack({ align: "leading", spacing: 10 }, title(list.title ?? ""),
      Rail({ spacing: 12, inset: M }, list.items.map((it) =>
        VStack({ align: "leading", spacing: 6 },
          Cover(it, { ratio: 1, radius: 12 }), name1(it.name), sub(it.artist ?? ""))
          .width(130).onTap(() => page.open(it))))));
  }
  return VStack({ spacing: 28, align: "leading" }, blocks.filter(Boolean))
    .padding({ top: 12, bottom: 48 })
    .background(page.dark ? Gradient("#17352e", "#000") : Gradient("#e6f0ec", "#fff"));
};
