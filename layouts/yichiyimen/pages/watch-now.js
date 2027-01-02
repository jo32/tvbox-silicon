import { M, title, sub, railRow } from "../shared/look.js";
// 现在观看: 继续观看宽卡列表 + 收藏海报墙 + 直播收藏入口
export default ({ page }) => {
  const live = page.load("live.favorites", { limit: 20 });
  const blocks = [Text("现在观看").font(28, "bold").padding({ horizontal: M })];
  for (const list of page.lists ?? []) {
    if (!list?.items?.length) continue;
    if (list.id === "continue") {
      blocks.push(VStack({ align: "leading", spacing: 10 }, title(list.title ?? "继续观看"),
        list.items.map((it) => HStack({ spacing: 12 },
          Cover(it, { wide: true, ratio: 16 / 9, radius: 10 }).width(140),
          VStack({ align: "leading", spacing: 4 },
            Text(it.name ?? "", { lines: 2 }).font(15, "bold"),
            sub([it.episode, it.source].filter(Boolean).join(" · ")),
            it.progress ? Progress(it.progress, { width: 4 }) : null),
        ).padding({ horizontal: M }).onTap(() => page.play(it)))));
    } else blocks.push(railRow(page, list));
  }
  if (live?.items?.length) {
    blocks.push(VStack({ align: "leading", spacing: 10 }, title("直播收藏"),
      live.items.map((ch) => HStack({ spacing: 12 },
        Text(ch.name ?? "", { lines: 1 }).font(15),
        sub(ch.group ?? "")).padding({ horizontal: M }).onTap(() => page.open(ch)))));
  }
  return VStack({ spacing: 28, align: "leading" }, blocks.filter(Boolean))
    .padding({ top: 12, bottom: 48 })
    .background(page.dark ? Gradient("#1d2b3a", "#000") : Gradient("#eef2f6", "#fff"));
};
