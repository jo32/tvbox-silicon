// 一池一面 shared look: margins, corners, fallbacks
export const M = 20;
export const title = (t) => Text(t).font(22, "bold").padding({ horizontal: M });
export const sub = (t) => Text(t, { lines: 1 }).font(12).color("secondary");
export const name1 = (t) => Text(t ?? "", { lines: 1 }).font(13);
export function posterCard(page, item, w = 130) {
  const bits = [Cover(item, { ratio: 2 / 3, radius: 12 }), name1(item.name)];
  if (item.rating) bits.push(sub("★ " + item.rating + (item.year ? " · " + item.year : "")));
  else if (item.year) bits.push(sub("" + item.year));
  return VStack({ align: "leading", spacing: 6 }, bits).width(w).onTap(() => page.open(item));
}
export function railRow(page, list, w = 130) {
  if (!list?.items?.length) return null;
  return VStack({ align: "leading", spacing: 10 },
    title(list.title ?? ""),
    Rail({ spacing: 12, inset: M }, list.items.map((it) => posterCard(page, it, w))));
}
