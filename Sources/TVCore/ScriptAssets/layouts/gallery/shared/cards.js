import { Group } from "three";
import { box, cover, put, rated } from "./draw.js";
import { colors, look } from "./look.js";
import { clock, facts, words } from "./words.js";

// The kinds of cards: each { width, height, make(item, i) }, a card's middle at 0. `inner` counts from its top left corner.
function card(width, height, draw) {
  return { width, height, make(item, i) {
    const whole = new Group(), inner = new Group();
    inner.position.set(-width / 2, height / 2, 0);
    whole.add(inner);
    whole.userData.shiny = [draw(inner, item, i)].flat();
    return whole;
  } };
}

// A cover, its name, and how good and how old it is.
export const poster = (page, width = 128) => card(width, width * 1.5 + 48, (inner, item) => {
  const paint = colors(page), high = width * 1.5, face = put(inner, cover(page, item.poster, item.name, width, high), 0, 0, 0);
  put(inner, page.text(item.name, { size: 14, weight: 600, color: paint.ink, width }), 0, high + 8);
  if (item.rating || item.year) rated(page, inner, item, String(item.year ?? ""), 0, high + 28, width, paint.soft, 12);
  else if (item.source) put(inner, page.text(item.source, { size: 12, weight: 500, color: paint.soft, width }), 0, high + 28);
  return face;
});

// Its place in the list, as a figure the cover stands in front of.
export const ranked = (page, width = 128) => card(width + 52, width * 1.5 + 48, (inner, item, i) => {
  const paint = colors(page), high = width * 1.5, figure = page.text(String(i + 1), { size: i < 9 ? 128 : 96, weight: 900, color: i < 3 ? look.accent : paint.faint });
  put(inner, figure, i < 9 ? -4 : -10, high - figure.userData.height * 0.86, 0);
  const face = put(inner, cover(page, item.poster, item.name, width, high), 52, 0, 1);
  put(inner, page.text(item.name, { size: 14, weight: 600, color: paint.ink, width }), 52, high + 8);
  rated(page, inner, item, [item.year, words(page)[item.kind]].filter(Boolean).join(" · "), 52, high + 28, width, paint.soft, 12);
  return face;
});

// A wide picture.
export const wide = (page) => { const width = Math.min(320, page.width * 0.76), high = (width * 9) / 16; return card(width, high + 50, (inner, item) => {
  const paint = colors(page), face = put(inner, cover(page, item.backdrop ?? item.poster, item.backdrop ? "" : item.name, width, high, { radius: 16 }), 0, 0, 0);
  put(inner, page.text(item.name, { size: 16, weight: 700, color: paint.ink, width }), 0, high + 9);
  rated(page, inner, item, facts(item, words(page)), 0, high + 31, width, paint.soft);
  return face;
}); };

// A cover with everything there is to say next to it.
export const story = (page) => { const width = Math.min(360, page.width - 52), high = 178; return card(width, high, (inner, item) => {
  const paint = colors(page), back = put(inner, box(page, width, high, { radius: 20, color: paint.card, gloss: page.dark ? 0.7 : 0 }), 0, 0, 0), left = 128, room = width - left - 14;
  const face = put(inner, cover(page, item.poster, item.name, 102, 154), 12, 12, 1), name = put(inner, page.text(item.name, { size: 17, weight: 700, color: paint.ink, width: room, lines: 2 }), left, 13), under = 13 + name.userData.height;
  rated(page, inner, item, facts(item, words(page)), left, under + 3, room, paint.soft, 12);
  if (item.overview) put(inner, page.text(item.overview, { size: 12.5, weight: 400, color: paint.soft, width: room, lines: Math.floor((high - under - 36) / 16) }), left, under + 26);
  return page.dark ? [back, face] : face;
}); };

// How far something was watched.
export function progress(page, parent, part, left, top, width, z = 2) {
  put(parent, box(page, width, 4, { radius: 2, color: page.dark ? "#3a3d47" : "#d9d7d3" }), left, top, z);
  put(parent, box(page, Math.max(4, width * Math.min(1, part || 0)), 4, { radius: 2, color: look.accent }), left, top, z + 1);
}
// What is being watched: the episode, where from, and how much is left.
export const watching = (page) => { const width = Math.min(340, page.width - 72), high = 136; return card(width, high, (inner, item) => {
  const paint = colors(page), say = words(page), left = 98, room = width - left - 14, rest = Math.round((item.duration - item.position) / 60);
  const back = put(inner, box(page, width, high, { radius: 18, color: paint.card, gloss: page.dark ? 0.7 : 0 }), 0, 0, 0), face = put(inner, cover(page, item.poster, item.name, 75, 112), 12, 12, 1);
  put(inner, page.text(item.name, { size: 16, weight: 700, color: paint.ink, width: room }), left, 14);
  if (item.episode) put(inner, page.text(item.episode, { size: 13, weight: 500, color: paint.soft, width: room }), left, 38);
  if (item.source) put(inner, page.text(item.source, { size: 12, weight: 500, color: paint.soft, width: room }), left, 58);
  put(inner, page.text(item.duration > 0 ? `${clock(item.position)} / ${clock(item.duration)}${rest > 0 ? `  ·  ${say.left(rest)}` : ""}` : clock(item.position), { size: 11.5, weight: 500, color: paint.soft, width: room }), left, 90);
  progress(page, inner, item.progress, left, 112, room);
  return page.dark ? [back, face] : face;
}); };
