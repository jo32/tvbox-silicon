import { M, sub, name1 } from "./look.js";
// 书架: 继续读大卡 + 网格封面墙, 进度条 + 新章节角标
export function shelf(page, heading) {
  const items = page.items ?? [];
  const blocks = [Text(heading).font(28, "bold").padding({ horizontal: M })];
  const first = items.find((it) => it.started) ?? items[0];
  if (first) {
    blocks.push(HStack({ spacing: 14 },
      Cover(first, { ratio: 2 / 3, radius: 12 }).width(84),
      VStack({ align: "leading", spacing: 5 },
        Text(first.name ?? "", { lines: 2 }).font(17, "bold"),
        sub([first.author, first.place].filter(Boolean).join(" · ")),
        first.count ? sub("已读 " + (first.read ?? 0) + " / " + first.count + " 章" + (first.fresh ? " · 新 " + first.fresh + " 章" : "")) : null,
        first.progress ? Progress(first.progress, { width: 4 }) : null,
        Button("book.fill", () => page.open(first.resume ?? first), { label: "继续阅读" }),
      )).padding({ horizontal: M }));
  }
  const rest = items.filter((it) => it !== first);
  if (rest.length) {
    blocks.push(Grid({ columns: 3, spacing: 14 }, rest.map((it) =>
      VStack({ align: "leading", spacing: 6 },
        Cover(it, { ratio: 2 / 3, radius: 10 }),
        name1(it.name),
        sub([it.author, it.fresh ? "新 " + it.fresh : null].filter(Boolean).join(" · ")),
        it.progress ? Progress(it.progress, { width: 3 }) : null,
      ).onTap(() => page.open(it)))).padding({ horizontal: M }));
  }
  if (!items.length) blocks.push(Text("书架是空的").font(14).color("secondary").padding({ horizontal: M }));
  return VStack({ spacing: 24, align: "leading" }, blocks.filter(Boolean))
    .padding({ top: 12, bottom: 48 })
    .background(page.dark ? Gradient("#241e14", "#000") : Gradient("#f4efe4", "#fff"));
}
