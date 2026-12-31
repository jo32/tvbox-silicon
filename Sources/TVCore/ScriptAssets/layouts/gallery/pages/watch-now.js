import { Color, Group } from "three";
import { poster, progress, ranked, watching } from "../shared/cards.js";
import { column, fixed, press, row } from "../shared/column.js";
import { box, cover, put, shade } from "../shared/draw.js";
import { colors, look } from "../shared/look.js";
import { clock, words } from "../shared/words.js";

// Watch Now: what was watched last with a button to go on, then the others, the favorites, and what everyone watches.
export default (page) => {
  const list = column(page);
  let trending = null;
  page.fetch("explore.list", { list: "trending" }).then((answer) => { trending = answer.items; data(); page.wake(); }, () => {});

  function data() {
    const { lists = [] } = page.data, find = (id) => lists.find((one) => one.id === id), seen = find("continue")?.items ?? [], liked = find("favorites")?.items ?? [];
    const style = `${page.dark}|${page.width}|${page.height}|${page.safe.top}`, say = words(page), blocks = [];
    page.scene.background = new Color(colors(page).back);
    if (seen.length) blocks.push({ key: `last|${style}|${JSON.stringify(seen[0])}`, make: (body) => last(page, body, seen[0]) });
    else blocks.push({ key: `none|${style}|${!liked.length}`, make: (body) => nothing(page, body, !liked.length) });
    if (seen.length > 1) blocks.push({ key: `continue|${style}|${JSON.stringify(seen)}`, make: (body) => row(page, body, { key: "continue", title: find("continue").title, items: seen.slice(1), ...watching(page), label: (item) => [item.name, item.episode].filter(Boolean).join(", ") }) });
    // The favorites as a grid, a row at a time.
    const across = Math.max(3, Math.floor((page.width - look.side * 2) / 150)), gap = 12, width = (page.width - look.side * 2 - gap * (across - 1)) / across;
    for (let i = 0; i < liked.length; i += across) {
      const some = liked.slice(i, i + across), title = i ? "" : find("favorites").title;
      blocks.push({ key: `liked|${style}|${i}|${some.map(({ id }) => id)}`, make: (body) => shelf(page, body, title, some, poster(page, width), gap, i + across >= liked.length) });
    }
    if (trending?.length) blocks.push({ key: `trending|${style}`, make: (body) => row(page, body, { key: "trending", title: say.trending, items: trending, ...ranked(page) }) });
    list.set(blocks);
  }
  data();
  return { data, resize: data, update: list.update };
};

function button(page, text, width, action, label = text) {
  const whole = new Group(), words = page.text(text, { size: 17, weight: 700, color: "#ffffff" });
  whole.add(box(page, width, 50, { radius: 25, color: look.accent, gloss: 0.6 }));
  words.position.z = 1; words.material.depthTest = false; whole.add(words);
  page.onTap(whole, () => { page.haptic(); action(); }, { label });
  return whole;
}

// The last one, in the light of its own cover.
function last(page, body, item) {
  const top = page.safe.top + 10, high = 204, wide = 136, height = top + high + 116, say = words(page), paint = colors(page), room = Math.min(page.width - look.side * 2, 620), left = look.side + wide + 18, text = room - wide - 18;
  return fixed(page, body, height + look.space, (group, buttons) => {
    const { width } = page, tall = height + 330;
    // Its cover, out of focus, far beyond the top so that it is there when the page is pulled down.
    if (item.poster) put(group, box(page, width, tall, { radius: 0, picture: item.poster, blur: 5, color: paint.back, clear: page.dark ? 0.2 : 0.35 }), 0, -300, -2);
    put(group, shade(page, width, 260, paint.back), 0, height - 228, -1);
    const face = put(group, cover(page, item.poster, item.name, wide, high, { radius: 14 }), look.side, top, 1);
    face.material.uniforms.sheen.value = 0.8;
    page.onTap(face, () => page.open(item));
    const name = put(group, page.text(item.name, { size: 25, weight: 800, color: paint.ink, width: text, lines: 3 }), left, top + 4);
    let y = top + 4 + name.userData.height + 8;
    if (item.episode) y += put(group, page.text(item.episode, { size: 15, weight: 600, color: paint.ink, width: text, lines: 2 }), left, y).userData.height + 6;
    if (item.source) put(group, page.text(item.source, { size: 13, weight: 500, color: paint.soft, width: text }), left, y);
    const rest = Math.round((item.duration - item.position) / 60), line = top + high + 18;
    progress(page, group, item.progress, look.side, line, room);
    put(group, page.text(item.duration > 0 ? `${clock(item.position)} / ${clock(item.duration)}` : clock(item.position), { size: 12, weight: 600, color: paint.soft }), look.side, line + 10);
    if (rest > 0) { const words = page.text(say.left(rest), { size: 12, weight: 600, color: paint.soft }); put(group, words, look.side + room - words.userData.width, line + 10); }
    const go = button(page, `▶\uFE0E  ${say.resume}`, room, () => page.open(item), [say.resume, item.name, item.episode].filter(Boolean).join(", "));
    go.position.set(look.side + room / 2, -(line + 38 + 25), 2);
    group.add(go); buttons.push(go);
  });
}
function nothing(page, body, empty) {
  const top = page.safe.top + 16, say = words(page), paint = colors(page), { width } = page;
  if (!empty) return fixed(page, body, top, () => {});
  return fixed(page, body, top + 270, (group, buttons) => {
    put(group, page.text(say.empty, { size: 26, weight: 800, color: paint.ink, width: width - 60, align: "center" }), 30, top + 56);
    put(group, page.text(say.hint, { size: 15, weight: 400, color: paint.soft, width: width - 80, lines: 3, align: "center" }), 40, top + 98);
    const find = button(page, say.search, 180, () => page.open("search"));
    find.position.set(width / 2, -(top + 180), 2);
    group.add(find); buttons.push(find);
  });
}

// A row that stays where it is.
function shelf(page, body, title, items, kind, gap, end) {
  const head = title ? 44 : 0;
  return fixed(page, body, head + kind.height + (end ? look.space : 10), (group, buttons) => {
    if (title) put(group, page.text(title, { size: 21, weight: 800, color: colors(page).ink, width: page.width - look.side * 2 }), look.side, 2);
    items.forEach((item, i) => {
      const card = kind.make(item, i);
      card.position.set(look.side + i * (kind.width + gap) + kind.width / 2, -head - kind.height / 2, 0);
      page.onTap(card, () => { page.haptic(); page.open(item); }, { label: item.name });
      group.add(card); buttons.push(card);
    });
  });
}
