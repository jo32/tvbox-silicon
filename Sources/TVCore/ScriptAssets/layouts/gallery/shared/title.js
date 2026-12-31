import { Color, Group, Mesh, MeshBasicMaterial, MeshBasicNodeMaterial, PlaneGeometry, Vector3 } from "three";
import { exp, fract, mix as blend, screenUV, sin, uniform, uv, vec2, vec3 } from "three/tsl";
import { book, HIGH, WIDE } from "./book.js";
import { column, fixed, press, row } from "./column.js";
import { disc, pill, place as set, readable } from "./controls.js";
import { box, discard, lens, put } from "./draw.js";
import { icon } from "./icons.js";
import { colors, look } from "./look.js";
import { panels, rowsOf } from "./panels.js";
import { clamp, ease, mix, room, smooth } from "./room.js";
import { spot, volume } from "./volume.js";
import { words } from "./words.js";

// A comic's or a novel's page. The book itself in a room of its cover's colour: a finger turns it round, reading opens it and goes in
// between its pages. Under it what it is, a comic's chapters as panels or a novel's as its table of contents, and books like it.
const REST = 0.52, OPENING = 0.95;

export default (page) => {
  const view = room(page, { plain: true }), { scene } = view, paint = () => colors(page);
  lens(page, 40);
  const paper = uniform(new Color()), wash = uniform(new Color()), strong = uniform(0.4), ink = uniform(0.3), dip = uniform(0), top = new Color();
  const down = screenUV.y.add(dip), side = screenUV.x.sub(0.5);
  scene.backgroundNode = blend(vec3(paper), vec3(wash), exp(down.mul(down).mul(-4.2).sub(side.mul(side).mul(0.8))).mul(strong)).add(fract(sin(screenUV.dot(vec2(12.9898, 78.233)).mul(43758.5453))).sub(0.5).div(200));
  const shadow = new MeshBasicNodeMaterial({ transparent: true, depthWrite: false });
  shadow.colorNode = vec3(0); shadow.opacityNode = exp(uv().sub(0.5).length().mul(5.2).pow(2).negate()).mul(ink);
  const under = new Mesh(new PlaneGeometry(1, 1), shadow);
  under.rotation.x = -Math.PI / 2; under.position.y = -HIGH / 2 - 0.2;
  scene.add(under);
  const list = column(page, { back: () => `#${top.getHexString()}` });
  const HERO = () => page.safe.top + Math.min(400, page.height * 0.42);

  let mine = null, key = "", came = page.saved.came || page.data.held ? 1 : 0, turn = page.saved.came || page.data.held ? REST : REST + 4.2, speed = 0, held = null, opening = -1, open = 0, asked = false, hue = null, wide = false;
  let items = [], asking = false, whole = page.saved.whole === true;
  // Asked for before its chapters are there, the book stays ajar, its leaves moving, and opens once they are. Another tap shuts it.
  let waiting = 0, left = false, led = false;
  const known = () => Math.max(page.data.title?.count ?? 0, items.length);
  const read = () => {
    if (opening >= 0) return;
    page.haptic();
    if (page.data.title?.failed) return page.run("retry");
    if (known()) opening = open; else { waiting = waiting ? 0 : 0.001; data(); }
    page.wake();
  };
  const rail = page.rail("turn", (x, y) => y < HERO() - page.scroll.at); rail.max = 1; rail.step = 1;
  const target = new Vector3();

  let coming = null;
  function change(own, hues) {
    if (mine !== own) { if (mine) discard(page, mine.group); mine = own; coming = null; scene.add(own.group); }
    dress(hues);
  }
  function dress(made) {
    hue = made; const { dark } = page;
    wash.value.copy(made.main).lerp(dark ? made.deep : made.light, dark ? 0.62 : 0.5);
    top.copy(paper.value).lerp(wash.value, strong.value); page.scene.background = top.clone();
    data(); page.wake();
  }
  const plate = (width, height) => box(page, width, height, { radius: 20, color: page.dark ? "#ffffff" : "#ffffff", clear: page.dark ? 0.085 : 0.62, gloss: page.dark ? 0.5 : 0 });

  function data() {
    const { title = {}, items: first = [], related = [] } = page.data, c = paint(), say = words(page), { dark } = page, comic = title.kind === "comic";
    paper.value.set(dark ? "#0f0e11" : "#f8f4ea"); strong.value = dark ? 0.7 : 0.62; ink.value = dark ? 0.75 : 0.34;
    wide = !!page.data.wide;
    const now = `${title.name}|${title.poster}|${title.author}|${dark}`;
    if (title.name && now !== key) {
      key = now;
      // What is known of it may change while it stands there: the one before stays until the new one has its picture.
      const seen = []; let made = null;
      made = book(page, title, { soft: comic, thick: comic ? 0.17 : 0.34, dress: (hues) => { seen.push(hues); if (made && key === now) change(made, hues); } });
      if (coming) discard(page, coming.own.group);
      coming = null;
      if (mine && seen.length < 2) coming = { own: made, hues: seen[0], late: 0 }; else { change(made, seen.at(-1)); return; }
    }
    if (items.length <= first.length || items[0]?.name !== first[0]?.name) items = [...first]; else first.forEach((one, i) => { items[i] = one; });
    const width = Math.min(page.width - look.side * 2, 640), left = (page.width - width) / 2, tone = hue ? `#${hue.main.getHexString()}` : look.accent, style = `${dark}|${page.width}|${page.height}|${page.safe.top}|${tone}`, count = Math.max(title.count ?? 0, items.length);
    // `busy`: the app opens the reader by itself, the book only stands ajar until then.
    if (title.busy && !count && !waiting) { waiting = 0.001; led = true; }
    if (waiting && (count || title.failed || (led && !title.busy))) { waiting = 0; if (count && !led) opening = open; led = false; }
    const blocks = [
      { key: `hero|${style}`, make: (body) => hero(body) },
      { key: `name|${style}|${title.name}|${title.author}|${title.place}|${title.status}|${title.rating}|${title.source}|${title.saved}|${title.failed}|${count > 0}|${waiting > 0}`, make: (body) => heading(body, title, { width, left, tone, comic, ready: count > 0 }) },
    ];
    if (title.overview) blocks.push({ key: `about|${style}|${whole}|${title.overview.length}|${title.tags}`, make: (body) => about(body, title, width, left) });
    if (count) {
      const back = !!page.saved.back, place = items.findIndex(({ current }) => current), at = (i) => items[back ? count - 1 - i : i];
      const shown = comic ? count : Math.min(count, 14), from = comic ? 0 : clamp(place - 3, 0, count - shown);
      blocks.push({ key: `chapters|${style}|${count}|${back}|${place}|${from}`, make: (body) => chapterHead(body, count, comic, place, back) });
      if (comic) for (const cut of rowsOf(count)) {
        const seen = cut.cut.map((_, i) => at(cut.at + i)).map((one) => (one ? `${one.id}${one.name}${one.read}${one.current}` : ""));
        blocks.push({ key: `row|${style}|${cut.at}|${title.poster}|${seen}`, make: (body) => panels(page, body, cut, at, title.poster), missing: seen.some((one, i) => !one && cut.at + i < count) });
      }
      else blocks.push({ key: `toc|${style}|${from}|${place}|${items.slice(from, from + shown).map(({ name }) => name)}`, make: (body) => contents(body, items.slice(from, from + shown), from, count, width, left, tone) });
      blocks.push({ key: "gap", make: (body) => fixed(page, body, 26, () => {}) });
    }
    else if (!title.failed) blocks.push({ key: `soon|${style}`, make: (body) => soon(body, width, left) });
    if (related.length) blocks.push({ key: `related|${style}|${related.map(({ id }) => id)}`, make: (body) => row(page, body, { key: "related", title: say.related, items: related, ...mini(page) }) });
    list.set(blocks, 30);
    more(count);
    page.wake();
  }
  // The app gives three hundred chapters at a time.
  function more(count) {
    if (asking || items.length >= count || !items.length || page.data.title?.kind !== "comic") return;
    asking = true;
    page.fetch("page.items", { from: items.length }).then(({ items: next }) => { asking = false; if (next.length) { items = [...items, ...next]; data(); } }, () => {});
  }

  let from = 0;
  function hero(body) {
    const group = new Group(), touch = new Mesh(new PlaneGeometry(1, 1), new MeshBasicMaterial({ transparent: true, opacity: 0, depthWrite: false }));
    group.add(touch); body.add(group);
    page.onTap(touch, read, { label: () => `${words(page).read}, ${page.data.title?.name ?? ""}` });
    const height = HERO();
    return { height, free() { discard(page, group); }, update(place, near, y) { from = place; group.position.y = -y; touch.position.set(page.width / 2, -height / 2, 0); touch.scale.set(page.width, height, 1); return false; } };
  }
  function heading(body, title, { width, left, tone, comic, ready }) {
    const c = paint(), say = words(page), align = page.width < 700 ? "left" : "center", name = page.text(title.name, { size: 30, weight: 800, color: c.ink, width, lines: 3, align }), facts = title.failed ? "" : [title.status, title.source].filter(Boolean).join("  ·  ");
    let y = 0; const parts = [[name, 0]]; y += name.userData.height + 5;
    if (title.author) { const by = page.text(title.author, { size: 15.5, weight: 550, color: c.soft, width, lines: 1, align }); parts.push([by, y]); y += by.userData.height + 2; }
    if (facts) { const by = page.text(facts, { size: 13.5, weight: 500, color: c.soft, width, align }); parts.push([by, y]); y += by.userData.height + 2; }
    // Why it can't be read, and the way to try once more, where the eye is.
    if (title.failed) { const why = page.text(title.failed, { size: 14.5, weight: 550, color: c.ink, width, lines: 6, align }); parts.push([why, y + 4]); y += why.userData.height + 6; }
    y += 14;
    const buttons = y; y += 54 + 22;
    return fixed(page, body, y, (group, pressed) => {
      for (const [shape, at] of parts) put(group, shape, left, at);
      const signs = comic ? [[title.saved ? "liked" : "heart", say.saved, () => page.run("favorite"), title.saved], ["save", say.select, () => page.run("select")]] : [[title.saved ? "added" : "add", say.shelf, () => page.run("favorite"), title.saved], ["list", say.contents, () => page.run("contents")], ["swap", say.source, () => page.run("source")]];
      const room = Math.min(width, 460), x = (page.width - room) / 2, long = room - signs.length * 62, color = page.dark ? lift(tone) : tone;
      const go = title.failed ? pill(page, say.again, read, { sign: "refresh", width: long, height: 54, color, size: 17 }) : pill(page, waiting ? say.wait : title.place ? say.go : say.read, read, { sign: title.kind === "audiobook" ? "play" : "book", sub: title.place, width: long, height: 54, color, size: 17 });
      if (!ready && !waiting && !title.failed) go.traverse((one) => { if (one.material?.uniforms?.clear) one.material.uniforms.clear.value *= 0.5; });
      pressed.push(set(group, go, x, buttons));
      signs.forEach(([sign, label, action, on], i) => pressed.push(set(group, disc(page, sign, label, action, { size: 54, color: page.dark ? "#ffffff24" : "#ffffffb0", ink: on ? "#ff4d63" : c.ink }), x + long + 8 + i * 62, buttons)));
    });
  }
  // Where the chapters will be.
  const soon = (body, width, left) => fixed(page, body, 54 + 5 * 46 + 40, (group) => {
    put(group, page.text(words(page).chapters, { size: 23, weight: 800, color: paint().soft }), look.side, 6);
    put(group, plate(width, 5 * 46 + 14), left, 54, 1);
    for (let i = 0; i < 5; i++) put(group, box(page, (width - 60) * [0.62, 0.8, 0.5, 0.72, 0.58][i], 12, { radius: 6, color: page.dark ? "#ffffff" : "#000000", clear: 0.09 }), left + 22, 54 + 24 + i * 46, 2);
  });
  const lift = (hex) => { const one = new Color(hex), hsl = {}; one.getHSL(hsl); return `#${one.setHSL(hsl.h, hsl.s, Math.max(0.5, hsl.l)).getHexString()}`; };
  function about(body, title, width, left) {
    const c = paint(), say = words(page), inner = width - 36, text = page.text(title.overview, { size: 15, weight: 450, color: page.dark ? "#ffffffd8" : "#2a2620", width: inner, lines: whole ? 60 : 4 }), tags = [];
    let x = 0, y = text.userData.height + 14, rows = 1;
    for (const tag of (title.tags ?? []).slice(0, whole ? 20 : 8)) { const word = page.text(tag, { size: 12.5, weight: 650, color: c.soft }), w = word.userData.width + 22; if (x + w > inner) { if (!whole && rows === 1) break; x = 0; y += 34; rows++; } tags.push([word, x, y, w]); x += w + 7; }
    const high = (tags.length ? y + 28 : text.userData.height) + 32;
    return fixed(page, body, high + 26, (group, pressed) => {
      const card = new Group(), into = new Group();
      card.position.set(left + width / 2, -high / 2, 0); into.position.set(-width / 2, high / 2, 0); card.add(into); group.add(card);
      put(into, plate(width, high), 0, 0, 1); put(into, text, 18, 16, 2);
      for (const [word, tx, ty, w] of tags) { put(into, box(page, w, 27, { radius: 13.5, color: page.dark ? "#ffffff" : "#000000", clear: page.dark ? 0.1 : 0.06 }), 18 + tx, 16 + ty, 2); put(into, word, 18 + tx + 11, 16 + ty + 5.5, 3); }
      page.onTap(card, () => { page.haptic(); whole = !whole; page.saved.whole = whole; data(); }, { label: `${title.overview}. ${whole ? say.less : say.more}` });
      pressed.push(card);
    });
  }
  function chapterHead(body, count, comic, place, back) {
    const c = paint(), say = words(page);
    return fixed(page, body, 54, (group, pressed) => {
      const name = put(group, page.text(say.chapters, { size: 23, weight: 800, color: c.ink }), look.side, 6), round = { size: 38, color: page.dark ? "#ffffff24" : "#ffffffb0", ink: c.ink };
      put(group, page.text(String(count), { size: 15.5, weight: 600, color: c.soft }), look.side + name.userData.width + 9, 14);
      if (!comic) return;
      pressed.push(set(group, disc(page, "order", say.order, () => { page.saved.back = !back; data(); }, round), page.width - look.side - 38, 2));
      if (place >= 0 && count > 12) pressed.push(set(group, disc(page, "target", say.here, () => { const at = back ? count - 1 - place : place, rows = rowsOf(count), r = rows.findLastIndex((one) => one.at <= at); page.scroll.to(page.scroll.at + headAt + 54 + r * 102 - page.height * 0.4); }, round), page.width - look.side - 38 - 46, 2));
    }, (top) => { headAt = top; });
  }
  let headAt = 0;
  // A page of the book itself: numbers, names, and a ribbon where you are.
  function contents(body, items, first, count, width, left, tone) {
    const say = words(page), LINE = 46, high = items.length * LINE + 74, dark = page.dark, inkOf = dark ? "#f3efe6" : "#2a241a";
    return fixed(page, body, high + 6, (group, pressed) => {
      put(group, box(page, width, high, { radius: 16, color: dark ? "#211f22" : "#fffdf6", clear: dark ? 0.8 : 0.95, gloss: 0.4 }), left, 0, 1);
      items.forEach((item, i) => {
        const line = new Group(), y = 12 + i * LINE, number = page.text(String(first + i + 1), { size: 13, weight: 700, color: item.current ? look.accent : dark ? "#ffffff66" : "#2a241a70", width: 40, align: "right" });
        const touch = box(page, width - 12, LINE - 4, { radius: 10, color: item.current ? look.accent : "#808080", clear: item.current ? 0.16 : 0.002 });
        line.position.set(left + width / 2, -y - LINE / 2, 2); touch.renderOrder = 2; line.add(touch);
        const into = new Group(); into.position.set(-width / 2, LINE / 2, 0); line.add(into);
        put(into, number, 8, 14, 3);
        const name = put(into, page.text(item.name, { size: 15.5, weight: item.current ? 750 : 550, color: inkOf, width: width - 58 - 34 }), 58, 12, 3);
        if (item.read) { name.material.opacity = 0.45; put(into, icon(page, "added", 14, dark ? "#ffffff66" : "#2a241a70"), width - 30, 15, 3); }
        if (item.current) put(into, icon(page, "book", 17, look.accent), width - 34, 14, 3);
        if (i) put(group, box(page, width - 74, 0.8, { radius: 0, color: dark ? "#ffffff" : "#2a241a", clear: 0.09 }), left + 58, y, 2);
        group.add(line); pressed.push(line);
        page.onTap(line, () => { page.haptic(); page.open(item); }, { label: item.name });
      });
      const all = pill(page, `${say.contents}  ·  ${count}`, () => page.run("contents"), { sign: "list", height: 40, size: 14.5, color: dark ? "#3a363c" : "#efe7d5" });
      pressed.push(set(group, all, (page.width - all.userData.width) / 2, high - 52, 3));
    });
  }

  data();
  view.stage.warm().then(page.wake);
  page.show(view.stage);

  return {
    data() { key = page.dark === seen ? key : ""; seen = page.dark; data(); }, resize: data,
    update(seconds) {
      const flat = list.update(seconds);
      if (!mine) return flat;
      if (coming && (coming.late += seconds) > 3) change(coming.own, coming.hues);
      const { still, finger } = page, goal = REST + Math.round((turn - REST) / (Math.PI * 2)) * Math.PI * 2, height = HERO(), up = clamp((page.safe.top * 0 - from) / height, 0, 1);
      if (finger && rail.held) { if (held !== null) { speed = (finger.x - held) * 0.011 / Math.max(seconds, 0.004); turn += (finger.x - held) * 0.011; } held = finger.x; }
      else {
        held = null;
        if (still) { turn = goal; speed = 0; } else { speed += ((goal - turn) * 26 - speed * 6.4) * seconds; turn += speed * seconds; }
      }
      const settled = held === null && Math.abs(goal - turn) < 0.002 && Math.abs(speed) < 0.01;
      if (settled) { turn = goal; speed = 0; page.saved.came = true; }
      came = ease(came, 1, 5, seconds);
      if (opening >= 0) {
        // Under the reader it stays open, and shuts when that is gone.
        if (asked && page.data.away) { left = true; return flat; }
        if (left) { left = false; opening = 9; }
        opening += seconds / (still ? 0.2 : OPENING); open = clamp(opening);
        if (opening >= 0.84 && !asked) { asked = true; page.run("read"); }
        // Shut again when the reader has gone, or never came.
        if (opening > 2.4) { opening = -1; asked = false; }
      } else if (waiting) {
        waiting += seconds; open = ease(open, still ? 0.15 : 0.2 + Math.sin(waiting * 2.6) * 0.07, 5, seconds);
        if (waiting > 30) { waiting = 0; data(); }
      } else open = still ? 0 : clamp(open - seconds * 1.4);
      // From wherever the page is, the book comes to the middle and in.
      const o = smooth(open), space = { x: 0, y: mix(from + page.safe.top + 6, page.height * 0.16, o), width: page.width, height: mix(height - page.safe.top - 34, page.height * 0.62, o) };
      list.shift = o * page.height * 0.75;
      mine.open(open);
      mine.group.rotation.set(mix(0.1 + up * 0.55, 0.3, o), mix(turn, goal - REST, o), 0);
      mine.group.position.set(o * WIDE * 0.5, (1 - came) * -0.5, 0); mine.light.value = came;
      under.scale.set(mix(Math.abs(Math.cos(turn)) * WIDE + 0.5, WIDE * 2, o) * 2, 1.7, 1);
      dip.value = clamp(page.scroll.at / page.height, 0, 1) * 0.35;
      target.set(0, -0.06, 0);
      const into = smooth((open - 0.55) / 0.45);
      view.at(target, 0, mix(0.1, 0.16, o), mix(2.2, 3.2, o) * (1 - into * 0.55), mix(2.5, 2.95, o) * (1 - into * 0.55), space);
      return flat || !settled || came < 1 || !!coming || opening >= 0 || waiting > 0 || open > 0;
    },
  };
};
let seen;

// Books like it: small ones, standing.
const mini = (page) => { const width = 104, high = 150; return { width: width + 14, height: high + 46, gap: 12, make(item) {
  const c = colors(page), whole = new Group(), one = volume(page, item, width, { height: high, thick: 16 }), under = spot(width * 1.4, 34, "#000000", page.dark ? 0.7 : 0.3);
  one.position.set(0, 23, 0); one.rotation.y = 0.34; under.position.set(4, 23 - high / 2 - 5, -14); whole.add(under, one);
  put(whole, page.text(item.name, { size: 13, weight: 650, color: c.ink, width: width + 10 }), -width / 2 - 5, high / 2 - 23 + 13);
  put(whole, page.text(item.author || " ", { size: 11.5, weight: 500, color: c.soft, width: width + 10 }), -width / 2 - 5, high / 2 - 23 + 31);
  return whole;
} }; };
