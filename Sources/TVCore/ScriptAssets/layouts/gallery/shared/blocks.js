import { look, colors } from "./look.js";

// What the pages of views share.

// A soft light at the top of a page, behind what stands there and the bar over it.
export const glow = (page) => {
  const light = look.accent + (page.dark ? "66" : "40");
  return VStack({ spacing: 0 }, Rectangle().fill(light).height(400), Rectangle().fill(Gradient(light, look.accent + "00")).height(420)).offset(0, -400).align("top");
};

// A plate for a block of text or rows.
export const card = (page, view) => view.padding(16).width("fill")
  .background(RoundedRectangle(20).fill(page.dark ? "#ffffff14" : "#ffffffcc"));

// Short facts side by side: "Ongoing", "128", "Drama".
export const pills = (page, words) => {
  const list = words.filter(Boolean).slice(0, 4);
  return list.length > 0 && Rail({ spacing: 8, inset: look.side }, list.map((word) =>
    Text(word, { lines: 1 }).font(13, "semibold").color(colors(page).soft).padding({ horizontal: 12, vertical: 7 }).background(Capsule().fill(page.dark ? "#ffffff1c" : "#0000000d"))));
};

export const side = (view) => view.padding({ horizontal: look.side });
