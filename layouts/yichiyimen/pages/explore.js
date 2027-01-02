import { M, title, sub, railRow, posterCard } from "../shared/look.js";
// 影视发现: 大图打底, 继续观看大卡 + 热门横滑; 豆瓣榜单置前
export default ({ page }) => {
  const cont = page.load("watch.continue", { limit: 10 });
  const douban = page.load("explore.douban", { list: "movies" });
  const blocks = [];
  const first = cont?.items?.[0];
  if (first) {
    blocks.push(VStack({ align: "leading", spacing: 8 },
      title("继续观看"),
      VStack({ align: "leading", spacing: 6 },
        Cover(first, { wide: true, ratio: 16 / 9, radius: 16 }),
        Text(first.name ?? "", { lines: 1 }).font(16, "bold"),
        sub([first.episode, first.duration ? "剩 " + Math.max(1, Math.round((first.duration * (1 - (first.progress ?? 0))) / 60)) + " 分钟" : null].filter(Boolean).join(" · ")),
        first.progress ? Progress(first.progress, { width: 4 }) : null,
      ).padding({ horizontal: M }).onTap(() => page.play(first))));
  }
  if (douban?.items?.length) blocks.push(railRow(page, { title: "豆瓣热门", items: douban.items }));
  for (const list of page.lists ?? []) blocks.push(railRow(page, list));
  if (!blocks.filter(Boolean).length) blocks.push(Text("正在加载…").font(14).color("secondary").padding({ horizontal: M }));
  return VStack({ spacing: 28, align: "leading" }, blocks.filter(Boolean))
    .padding({ top: 12, bottom: 48 })
    .background(page.dark ? Gradient("#16222e", "#000") : Gradient("#e8eef4", "#fff"));
};
