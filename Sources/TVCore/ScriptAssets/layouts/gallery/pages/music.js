import { Color, Group } from "three";
import { column, fixed, press, row } from "../shared/column.js";
import { disc, pill, place as set } from "../shared/controls.js";
import { box, cover, discard, lens, put } from "../shared/draw.js";
import { icon } from "../shared/icons.js";
import { colors, look } from "../shared/look.js";
import { clamp, ease } from "../shared/room.js";
import { sleeve, vinyl } from "../shared/sleeve.js";
import { spot } from "../shared/volume.js";
import { clock, words } from "../shared/words.js";

// The Music tab. What plays on top, its record half out of the sleeve; the library; then a crate of sleeves to leaf through, records,
// songs to tap, whatever the lists are.
export default (page) => {
  const list = column(page);
  lens(page, 38);
  function data() {
    const { lists = [], library = [], song, source, loading } = page.data, paint = colors(page), style = `${page.dark}|${page.width}|${page.height}|${page.safe.top}`;
    page.scene.background = new Color(paint.back);
    const blocks = [song ? { key: `song|${style}|${song.name}|${song.artist}|${song.poster}`, make: (body) => playing(page, body, song) } : { key: `top|${style}`, make: (body) => fixed(page, body, page.safe.top + 6, () => {}) }];
    if (library.length) blocks.push({ key: `library|${style}|${library.map(({ name, count }) => name + count)}`, make: (body) => places(page, body, library) });
    let crates = 0, named = false;
    for (const one of lists) {
      if (one.id.startsWith("source/") && !named) { named = true; blocks.push(from(source, loading, style)); }
      const kind = one.kind === "songs" ? records : one.kind === "recent" ? tracks : (one.kind === "albums" || one.kind === "playlists") && one.items.length > 4 && crates < 2 && ++crates ? crate : sleeves;
      blocks.push({ key: `${one.id}|${style}|${kind.name}|${one.items.map(({ name, current }) => name + (current ? "*" : ""))}`, make: (body) => kind(page, body, one) });
    }
    if (!named) blocks.push(from(source, loading, style));
    list.set(blocks);
  }
  const from = (source, loading, style) => ({ key: `from|${source}|${loading}|${style}`, make: (body) => fixed(page, body, 62, (group, buttons) => {
    const dark = page.dark, color = dark ? "#24262e" : "#ffffff";
    const name = pill(page, source || " ", () => page.open("source"), { sign: "swap", height: 40, size: 14.5, color });
    buttons.push(set(group, name, look.side, 2), set(group, disc(page, "refresh", words(page).trending, () => page.open("refresh"), { size: 40, color, ink: loading ? "#88888888" : dark ? "#ffffff" : "#15161a" }), look.side + name.userData.width + 8, 2));
  }) });
  data();
  return { data, resize: data, update: (seconds) => list.update(seconds) };
};

// What plays: a finger on it opens the player.
function playing(page, body, song) {
  const paint = colors(page), say = words(page), group = new Group(), size = Math.min(210, page.width * 0.5), lead = page.safe.top + 18, height = lead + size + 142;
  const light = spot(page.width * 2, height * 1.3, "#000000", 0), own = new Group(), disc_ = vinyl(page, song.poster, size * 0.94, (made) => { const c = page.dark ? made.main : made.light; light.userData.u.tone.value.set(c.r, c.g, c.b); light.userData.u.clear.value = page.dark ? 0.6 : 0.75; page.wake(); }), card = sleeve(page, song, size, { mirror: page.dark ? 0.3 : 0.2 });
  light.position.set(page.width / 2, -(lead + size * 0.5), -260);
  own.position.set(page.width / 2 - size * 0.2, -(lead + size / 2), 0); disc_.position.z = -4; own.add(disc_, card);
  body.add(group); group.add(light, own);
  const room = page.width - look.side * 2, y = lead + size + 26, texts = room - 70;
  put(group, page.text(song.name, { size: 23, weight: 800, color: paint.ink, width: texts }), look.side, y);
  put(group, page.text([song.artist, song.album].filter(Boolean).join("  ·  ") || " ", { size: 14.5, weight: 550, color: paint.soft, width: texts }), look.side, y + 32);
  page.onTap(card, () => { page.haptic(); page.open("player"); }, { label: `${say.listening}, ${song.name}, ${song.artist}` });
  let button = null, on = null, out = page.data.playing ? 1 : 0.35, spin = 0;
  return {
    height,
    free() { discard(page, group); },
    update(place, near, top, passed) {
      group.visible = near;
      if (!near) return false;
      const { playing, still } = { playing: page.data.playing, still: page.still };
      group.position.y = -top;
      if (on !== playing) { on = playing; if (button) discard(page, button); button = set(group, disc(page, playing ? "pause" : "play", playing ? "Pause" : "Play", () => page.open("resume"), { size: 56, color: page.dark ? "#ffffff" : "#15161a", ink: page.dark ? "#15161a" : "#ffffff" }), page.width - look.side - 56, y); }
      const before = out; out = still ? (playing ? 1 : 0.35) : ease(out, playing ? 1 : 0.35, 4, passed);
      spin = ease(spin, playing && !still ? 1 : 0, 2.4, passed);
      disc_.userData.u.turn.value -= spin * passed * 2.1;
      disc_.position.x = size * 0.5 * out; card.position.x = -size * 0.04 * out;
      own.rotation.y = still ? 0.12 : 0.2 + clamp(place / page.height, -1, 1) * 0.5; own.rotation.x = still ? 0 : clamp(-place / page.height) * -0.5;
      card.userData.card.material.uniforms.shine.value = 0.4 - (place / page.height) * 1.6;
      own.scale.setScalar(page.pressed === card ? 0.97 : 1); light.position.y = -(lead + size * 0.5) + Math.min(0, place) * 0.35;
      const seen = place + height > page.safe.top;
      return press(page, button, passed) || before !== out || (seen && spin > 0.002);
    },
  };
}

const TINTS = { recentlyPlayed: "#6c6cf5", liked: "#ff4d63", likedCollections: "#ff9a3c", likedArtists: "#28b8ae", playlists: "#27b4e8", podcasts: "#e8506e", radio: "#ff8a3c", audiobooks: "#a667f0", videos: "#f0569b", cached: "#3cbf6c", server: "#4a8cf5", local: "#4a8cf5" };
const places = (page, body, items) => { const width = 112, height = 86; return row(page, body, { key: "library", title: words(page).library, items, width, height, gap: 10, make(item) {
  const paint = colors(page), whole = new Group(), into = new Group(), tint = TINTS[item.kind] ?? "#4a8cf5";
  into.position.set(-width / 2, height / 2, 0); whole.add(into);
  whole.userData.shiny = [put(into, box(page, width, height, { radius: 20, color: paint.card, gloss: page.dark ? 0.8 : 0 }), 0, 0, 0)];
  put(into, box(page, 34, 34, { radius: 11, color: tint, gloss: 0.9 }), 12, 12, 1); put(into, icon(page, item.kind, 19, "#ffffff"), 19.5, 19.5, 2);
  if (item.count !== null) { const n = page.text(String(item.count), { size: 16, weight: 750, color: paint.soft }); put(into, n, width - 13 - n.userData.width, 18, 2); }
  put(into, page.text(item.name, { size: 13.5, weight: 700, color: paint.ink, width: width - 22 }), 12, 56, 2);
  return whole;
}, label: (item) => `${item.name}, ${item.count ?? ""}` }); };

// A heading's way to all of a list.
const all = (page, list) => list.all ? () => { page.haptic(); page.open(list.all); } : null;

// Records that look out of their sleeves.
const records = (page, body, list) => { const size = 132; return row(page, body, { key: list.id, title: list.title, onTitle: all(page, list), items: list.items, width: size + 34, height: size + 48, gap: 8, make(item, i) {
  const paint = colors(page), whole = new Group(), own = new Group(), record = vinyl(page, item.poster, size * 0.93), card = sleeve(page, item, size);
  own.position.set(-17, 24, 0); record.position.set(size * (item.current ? 0.36 : 0.24), 0, -3); own.rotation.y = 0.16; own.add(record, card); whole.add(own);
  put(whole, page.text(item.name, { size: 14.5, weight: 700, color: item.current ? look.accent : paint.ink, width: size + 20 }), -(size + 34) / 2, size / 2 - 24 + 10);
  put(whole, page.text(item.artist || " ", { size: 12.5, weight: 500, color: paint.soft, width: size + 20 }), -(size + 34) / 2, size / 2 - 24 + 30);
  return whole;
}, label: (item) => `${item.name}, ${item.artist}` }); };

// Sleeves side by side.
const sleeves = (page, body, list) => { const size = 142; return row(page, body, { key: list.id, title: list.title, onTitle: all(page, list), items: list.items, width: size, height: size + 46, gap: 14, make(item) {
  const paint = colors(page), whole = new Group(), into = new Group();
  into.position.set(-size / 2, (size + 46) / 2, 0); whole.add(into);
  whole.userData.shiny = [put(into, cover(page, item.poster, item.name, size, size, { radius: 10 }), 0, 0, 1)];
  put(into, page.text(item.name, { size: 14, weight: 650, color: paint.ink, width: size }), 0, size + 8);
  if (item.artist) put(into, page.text(item.artist, { size: 12, weight: 500, color: paint.soft, width: size }), 0, size + 27);
  return whole;
}, label: (item) => [item.name, item.artist].filter(Boolean).join(", ") }); };

// Songs in columns of four.
function tracks(page, body, list) {
  const paint = colors(page), width = Math.min(360, page.width - 56), LINE = 58, items = []; for (let i = 0; i < list.items.length; i += 4) items.push({ id: list.items[i].id, name: list.items[i].name, songs: list.items.slice(i, i + 4) });
  return row(page, body, { key: list.id, title: list.title, onTitle: all(page, list), items, width, height: LINE * Math.min(4, list.items.length), gap: 14, still: true, make({ songs }) {
    const whole = new Group();
    songs.forEach((song, i) => {
      const line = new Group(), into = new Group(); line.position.set(0, (LINE * Math.min(4, list.items.length)) / 2 - LINE * (i + 0.5), 0); into.position.set(-width / 2, LINE / 2, 0); line.add(into); whole.add(line);
      put(into, box(page, width, LINE, { radius: 12, color: "#808080", clear: song.current ? 0.12 : 0.002 }), 0, 0, 0);
      put(into, cover(page, song.poster, "", 46, 46, { radius: 8 }), 6, 6, 1);
      const time = song.duration ? page.text(clock(song.duration), { size: 12.5, weight: 500, color: paint.soft }) : null, room = width - 64 - (time ? time.userData.width + 18 : 8);
      put(into, page.text(song.name, { size: 15.5, weight: 650, color: song.current ? look.accent : paint.ink, width: room }), 63, 9);
      put(into, page.text(song.artist || " ", { size: 12.5, weight: 500, color: paint.soft, width: room }), 63, 31);
      if (time) put(into, time, width - 8 - time.userData.width, 21);
      page.onTap(line, () => { page.haptic(); page.open(song); }, { label: `${song.name}, ${song.artist}` });
    });
    return whole;
  } });
}

// A crate to leaf through: the sleeve in the middle faces you over a floor that shines.
function crate(page, body, list) {
  const paint = colors(page), { items, title } = list, group = new Group(), size = Math.min(220, page.width * 0.52), STEP = size * 0.62, HEAD = 48, height = HEAD + size + 112 + look.space, cards = new Map();
  let top = 0, shown = -1, label = null, head = null;
  const rail = page.rail(list.id, (x, y) => y > top + HEAD * 0.5 && y < top + height - look.space);
  rail.step = STEP; rail.far = 8; rail.max = (items.length - 1) * STEP;
  if (!page.saved[list.id]) { page.saved[list.id] = 1; rail.at = Math.min(rail.max, STEP * 2); }
  rail.at = Math.min(rail.at, rail.max);
  body.add(group);
  const clear = () => { for (const child of [...group.children]) discard(page, child); cards.clear(); label = head = null; shown = -1; };
  return {
    height,
    free() { clear(); group.removeFromParent(); rail.max = 0; },
    update(place, near, y, passed) {
      top = place; group.visible = near;
      if (!near) { if (head) clear(); return false; }
      if (!head) head = heading(page, group, title, all(page, list));
      group.position.y = -y;
      const at = rail.at / STEP, middle = clamp(Math.round(at), 0, items.length - 1);
      for (const [i, own] of cards) if (Math.abs(i - at) > 5) { discard(page, own); cards.delete(i); }
      for (let i = Math.max(0, Math.ceil(at - 4)); i <= Math.min(items.length - 1, at + 4); i++) {
        let own = cards.get(i);
        if (!own) {
          own = sleeve(page, items[i], size, { mirror: page.dark ? 0.34 : 0.22 }); cards.set(i, own); group.add(own);
          page.onTap(own.userData.card, () => { page.haptic(); if (i === Math.round(rail.at / STEP)) page.open(items[i]); else { rail.to(i * STEP); page.wake(); } }, { label: [items[i].name, items[i].artist].filter(Boolean).join(", ") });
        }
        const away = i - at, side = clamp(away, -1, 1), beyond = away - side;
        own.position.set(page.width / 2 + side * size * 0.7 + beyond * size * 0.3, -(HEAD + size / 2), -Math.abs(side) * size * 0.45 - Math.abs(beyond) * 14);
        own.rotation.y = -side * 1.12; own.scale.setScalar(page.pressed === own.userData.card ? 0.97 : 1);
        const u = own.userData.card.material.uniforms; u.light.value = 1.06 - Math.abs(side) * 0.34 - Math.min(0.4, Math.abs(beyond) * 0.12); u.shine.value = 0.7 - away * 0.9;
        if (own.userData.mirror) own.userData.mirror.power.value = (page.dark ? 0.34 : 0.22) * (1 - Math.min(0.8, Math.abs(beyond) * 0.25));
      }
      if (middle !== shown) {
        if (shown >= 0 && (rail.held || Math.abs(rail.speed) > 1)) page.haptic();
        shown = middle; if (label) discard(page, label);
        label = new Group(); group.add(label);
        const room = page.width - 70, under = HEAD + size + 40;
        put(label, page.text(items[middle].name, { size: 17.5, weight: 750, color: paint.ink, width: room, align: "center" }), 35, under, 3);
        put(label, page.text(items[middle].artist || `${middle + 1} / ${items.length}`, { size: 13.5, weight: 500, color: paint.soft, width: room, align: "center" }), 35, under + 25, 3);
      }
      return false;
    },
  };
}
function heading(page, group, title, open) {
  const paint = colors(page), own = new Group(), name = put(own, page.text(title, { size: 21, weight: 800, color: paint.ink, width: 0 }), look.side, 2);
  if (open) { put(own, icon(page, "more", 17, paint.soft), look.side + name.userData.width + 5, 7); page.onTap(own, open, { label: title }); }
  group.add(own);
  return own;
}
