import { BoxGeometry, Color, Group, Mesh, PlaneGeometry, ShaderMaterial, Vector3 } from "three";
import { budget, column, fixed } from "./column.js";
import { disc, pill, place } from "./controls.js";
import { box, discard, lens, put } from "./draw.js";
import { hero } from "./hero.js";
import { colors, look } from "./look.js";
import { clamp, ease, mix, smooth } from "./room.js";
import { spot, volume } from "./volume.js";
import { words } from "./words.js";

// A bookshelf. On top the books being read, to leaf through; under them every book on ledges that glow in the books' own colours, by
// their covers or by their backs. A book that is tapped comes off the shelf.
const SHOWN = 0.36, BACK = Math.PI / 2;

export default (page) => {
  const list = column(page);
  lens(page, 34);
  let taken = null;

  function data() {
    const { items = [], filter } = page.data, style = `${page.dark}|${page.width}|${page.height}|${page.safe.top}`, by = page.saved.by ?? "covers", say = words(page), paint = tones(page);
    page.scene.background = new Color(paint.back);
    if (taken) return;
    const reading = items.filter(({ started }) => started).slice(0, 8), rows = by === "spines" ? backs(page, items) : fronts(page, items);
    list.set([
      { key: `top|${style}|${reading.map(({ id, place, progress }) => id + place + progress)}`, make: (body) => reading.length ? stack(page, body, reading, take) : fixed(page, body, page.safe.top + 8, () => {}) },
      { key: `head|${style}|${by}|${filter}|${items.length}`, make: (body) => heading(page, body, items.length, by, filter, (next) => { page.saved.by = next; data(); page.wake(); }) },
      ...(items.length ? rows : [{ key: `none|${style}`, make: (body) => fixed(page, body, 260, (group, buttons) => {
        const width = page.width - 60;
        put(group, page.text(filter ?? say.none, { size: 22, weight: 800, color: paint.ink, width, align: "center" }), 30, 40);
        put(group, page.text(say.add, { size: 15, weight: 500, color: paint.soft, width, lines: 2, align: "center" }), 30, 74);
        const go = pill(page, filter ? say.all : say.browse, () => page.open(filter ? "all" : "browse"), { color: look.accent });
        buttons.push(place(group, go, (page.width - go.userData.width) / 2, 130));
      }) }]),
    ], 40);
  }
  const make = (row) => ({ key: `${page.dark}|${page.width}|${row.by}|${row.items.map(({ id, name, progress, fresh, place }) => `${id}${name}${progress}${fresh}${place}`)}`, make: (body) => ledge(page, body, row, take) });
  function fronts(page, items) {
    const across = Math.max(3, Math.floor(page.width / 180)), out = [];
    for (let i = 0; i < items.length; i += across) out.push(make({ by: "covers", across, items: items.slice(i, i + across) }));
    return out;
  }
  // As many backs as fit side by side.
  function backs(page, items) {
    const room = page.width - look.side * 2, out = []; let row = [], used = 0;
    for (const item of items) { const wide = 30 + Math.min(16, Math.sqrt(item.count ?? 30) * 0.8); if (used + wide > room) { out.push(row); row = []; used = 0; } row.push({ ...item, wide }); used += wide + 2; }
    if (row.length) out.push(row);
    return out.map((items) => make({ by: "spines", items }));
  }

  // Off the shelf: it flies to where its own page has it, turning, while the room takes its colour; then that page opens, or with `on`
  // the reader, which grows out of it.
  function take(item, book, on = false) {
    if (taken) return;
    page.haptic();
    const goes = on ? item.resume : item;
    if (page.still) return page.open(goes);
    const from = new Vector3(), { dark } = page, hues = book.userData.hues, tone = page.scene.background.clone(), goal = new Color(dark ? "#0f0e11" : "#f8f4ea").lerp(hues.main.clone().lerp(dark ? hues.deep : hues.light, dark ? 0.62 : 0.5), dark ? 0.7 : 0.62), low = goal.clone().lerp(new Color(dark ? "#0f0e11" : "#f8f4ea"), 0.75), rgb = (c) => ({ value: new Vector3(c.r, c.g, c.b) });
    const home = { parent: book.parent, at: book.position.clone(), turn: book.rotation.clone(), order: book.renderOrder };
    book.getWorldPosition(from); const angle = book.rotation.y; page.scene.attach(book); book.renderOrder = 90;
    const cover = new Mesh(new PlaneGeometry(page.width * 1.5, page.height * 1.5), new ShaderMaterial({ transparent: true, depthWrite: false, depthTest: false, uniforms: { top: rgb(goal), low: rgb(low), clear: { value: 0 } }, vertexShader: "varying float y; void main(){ vec4 at = projectionMatrix * modelViewMatrix * vec4(position, 1.); y = .5 - at.y / at.w * .5; gl_Position = at; }", fragmentShader: "varying float y; uniform vec3 top, low; uniform float clear; void main(){ gl_FragColor = vec4(mix(low, top, exp(-y * y * 4.2)), clear); }" }));
    cover.position.set(page.width / 2, -page.height / 2, 60); cover.renderOrder = 80;
    book.material.depthTest = false; book.material.transparent = true;
    page.scene.add(cover);
    page.onTap(cover, back, { label: item.name });
    // As LayoutBoard.spot in the app and the hero of title.js. What is nearer looks larger and further from the middle.
    const { room, tall } = stand(page), near = (page.height / 2 / Math.tan((34 * Math.PI) / 360)), larger = near / (near - 120), middle = page.height / 2;
    taken = { at: 0, item, goes, on, book, cover, tone, from, angle, opened: false, home, back: -1, scale: tall / book.userData.height / larger, y: -(middle + (page.safe.top + 6 + room / 2 - middle) / larger), said: null };
    page.wake();
  }
  // The way back: when its reader is gone, when nothing opened, or at a tap.
  const back = () => { if (taken && taken.back < 0) { taken.back = 0; if (taken.said) discard(page, taken.said); taken.said = null; page.wake(); } };
  function fly(passed) {
    const t = taken, away = page.data.away === true;
    // Nobody sees it under the reader.
    if (away && t.back < 0) { t.read = true; if (t.said) { discard(page, t.said); t.said = null; } return false; }
    if (t.read) back();
    if (t.back >= 0) t.back += passed; else t.at += passed;
    if (t.back > 0.5) {
      const { home, book } = t;
      page.remove(t.cover); home.parent.add(book); book.position.copy(home.at); book.rotation.copy(home.turn); book.scale.setScalar(1); book.renderOrder = home.order;
      book.material.depthTest = true; book.material.transparent = false;
      taken = null; data();
      return true;
    }
    const k = smooth(t.back >= 0 ? 1 - t.back / 0.5 : t.at / 0.5), up = Math.sin(clamp(t.back >= 0 ? t.back / 0.5 : t.at / 0.5) * Math.PI), waits = t.on && t.back < 0 && t.at > 0.5 ? Math.sin((t.at - 0.5) * 2.2) * 0.12 : 0;
    t.book.position.set(mix(t.from.x, page.width / 2, k), mix(t.from.y, t.y, k) + up * 26 + Math.abs(waits) * 26, mix(t.from.z, 120, k));
    t.book.scale.setScalar(mix(1, t.scale, k)); t.book.rotation.set(0.1 * k, mix(t.angle, 0.52, k) + up * 0.5 + waits, 0);
    t.cover.material.uniforms.clear.value = k;
    if (t.at > 0.48 && !t.opened) { t.opened = true; page.open(t.goes); }
    if (t.on && t.back < 0 && t.at > 1.3 && !t.said) { t.said = page.text(words(page).wait, { size: 15, weight: 650, color: tones(page).soft, width: 240, align: "center" }); put(page.scene, t.said, page.width / 2 - 120, page.safe.top + Math.min(400, page.height * 0.42) + 14, 61); t.said.renderOrder = 95; }
    if (t.back < 0 && t.at > (t.on && !t.item.audio ? 20 : 2)) back();
    return true;
  }
  data();
  return { data, resize: data, update: (passed) => { const flies = taken && fly(passed), works = list.update(passed); return !!flies || works; } };
};

// Where a book's own page has it, and how large.
const stand = (page) => { const room = Math.min(400, page.height * 0.42) - 34; return { room, tall: room * 0.78 }; };

const tones = (page) => page.dark
  ? { ...colors(page), back: "#0d0c0e", top: "#4a4038", front: "#241e1a", lamp: "#ffb566", power: 0.55, halo: 0.34, shadow: 0.85 }
  : { ...colors(page), back: "#f7f1e4", top: "#fffaf0", front: "#dccdb2", lamp: "#ffffff", power: 0, halo: 0.34, shadow: 0.3, ink: "#241c12", soft: "#6d6252" };

function heading(page, body, count, by, filter, choose) {
  const say = words(page), paint = tones(page);
  return fixed(page, body, 58, (group, buttons) => {
    const name = put(group, page.text(filter ?? say.shelf, { size: 25, weight: 800, color: paint.ink }), look.side, 8);
    put(group, page.text(String(count), { size: 16, weight: 600, color: paint.soft }), look.side + name.userData.width + 9, 17);
    const next = by === "spines" ? "covers" : "spines";
    buttons.push(place(group, disc(page, next, say[next], () => choose(next), { size: 38, color: page.dark ? "#ffffff26" : "#5b48281c", ink: paint.ink }), page.width - look.side - 38, 5));
    if (filter) buttons.push(place(group, pill(page, say.all, () => page.open("all"), { height: 34, size: 13, color: page.dark ? "#2a2a31" : "#e9dfcb" }), page.width - look.side - 38 - 104, 7));
  });
}

// The plank: lit from under it in the dark, casting a shadow by day.
function plank(page, width, y) {
  const paint = tones(page), tone = (hex) => { const c = new Color(hex); return { value: new Vector3(c.r, c.g, c.b) }; }, group = new Group();
  const board = new Mesh(new BoxGeometry(width + 60, 9, 62), new ShaderMaterial({ uniforms: { top: tone(paint.top), front: tone(paint.front) }, vertexShader: "varying vec3 n, p; void main(){ n = normal; p = position; gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.); }",
    fragmentShader: "varying vec3 n, p; uniform vec3 top, front; void main(){ float grain = sin(p.x * .09 + sin(p.x * .021) * 4. + p.z * .7) * .025 + sin(p.x * .31 + p.z * 1.9) * .012; vec3 c = n.y > .5 ? top * (.72 + .28 * smoothstep(-31., 31., p.z)) : n.y < -.5 ? front * .6 : front * (1. + smoothstep(2.5, 4.5, p.y) * .5); gl_FragColor = vec4(c * (1. + grain), 1.); }" }));
  board.position.set(page.width / 2, y - 4.5, 0);
  group.add(board);
  const under = spot(width * 1.5, 150, paint.power ? paint.lamp : "#6b5122", paint.power ? 0.34 : 0.3);
  under.position.set(page.width / 2, y - (paint.power ? 26 : 22), -30); group.add(under);
  if (paint.power) { const lamp = put(group, box(page, width - 20, 2.4, { radius: 1.2, color: "#ffd9a0" }), 20 + (page.width - width) / 2 - 10, -y + 9.5, 1); lamp.position.z = 28; }
  return group;
}

function ledge(page, body, { by, across, items }, take) {
  const paint = tones(page), say = words(page), spines = by === "spines", group = new Group(), room = page.width - look.side * 2, each = spines ? 0 : room / across, wide = spines ? 112 : Math.min(150, each - 24), tall = spines ? 168 : wide * 1.44, HEAD = 22, height = HEAD + tall + (spines ? 40 : 92);
  let cards = null, top = 0, born = 0, chosen = -1, dragged = false;
  const rail = spines ? page.rail(`backs|${items[0].id}`, (x, y) => y > top && y < top + height) : null;
  if (rail) { rail.max = 1; rail.step = 1; }
  body.add(group);
  function build() {
    const y = -(HEAD + tall);
    group.add(plank(page, page.width, y));
    let x = look.side;
    cards = items.map((item, i) => {
      const high = spines ? tall * (0.88 + ((item.name.length * 37) % 13) / 100) : tall, halo = spot(wide * (spines ? 0.9 : 2.3), high * 1.7, "#000000", 0), book = volume(page, item, wide, { height: high, thick: spines ? item.wide : undefined, dress: (made) => { const own = made.main; halo.userData.u.tone.value.set(own.r, own.g, own.b); halo.userData.u.clear.value = paint.halo * (spines ? 0.4 : 1); page.wake(); } });
      const own = new Group(), at = spines ? x + item.wide / 2 : look.side + each * (i + 0.5);
      if (spines) x += item.wide + 2;
      halo.position.set(at, y + high * 0.56, -46);
      const shadow = spot(spines ? item.wide * 1.5 : wide * 1.5, 40, page.dark ? "#000000" : "#4a3612", paint.shadow); shadow.rotation.x = -Math.PI / 2; shadow.position.set(at + 4, y + 0.6, 6);
      own.position.set(at, y + high / 2 + 0.5, 0); own.add(book); group.add(halo, shadow, own);
      page.onTap(book, () => { if (spines && chosen !== i) { page.haptic(); chosen = i; page.wake(); } else take(item, book); }, { label: () => [item.name, item.author, item.place, item.fresh ? say.fresh(item.fresh) : ""].filter(Boolean).join(", ") });
      if (!spines) {
        const left = at - wide / 2, w = each - 12;
        put(group, page.text(item.name, { size: 14, weight: 650, color: paint.ink, width: w }), left, -y + 19);
        put(group, page.text(item.author || " ", { size: 12, weight: 500, color: paint.soft, width: w }), left, -y + 38);
        if (item.count && item.started) {
          const n = put(group, page.text(`${item.read ?? 0}/${item.count}`, { size: 11.5, weight: 600, color: paint.soft }), left, -y + 57), bar = w - n.userData.width - 10, from = left;
          n.position.x = from + bar + 6 + n.userData.width / 2;
          put(group, box(page, bar, 3, { radius: 1.5, color: page.dark ? "#3a3530" : "#dfd2b8" }), from, -y + 63, 1);
          put(group, box(page, Math.max(3, bar * clamp(item.progress)), 3, { radius: 1.5, color: look.accent }), from, -y + 63, 2);
        }
        if (item.fresh) { const n = page.text(say.fresh(item.fresh), { size: 10.5, weight: 800, color: "#ffffff" }), w2 = n.userData.width + 14; put(group, box(page, w2, 19, { radius: 9.5, color: look.accent, gloss: 0.8 }), at + wide / 2 - w2 + 10, 12, 3); put(group, n, at + wide / 2 - w2 + 17, 14.5, 4); }
      }
      return { item, own, book, halo, turn: spines ? BACK : SHOWN, out: 0, at };
    });
  }
  return {
    height,
    free() { if (cards) discard(page, group); else group.removeFromParent(); cards = null; if (rail) rail.max = 0; },
    update(place, near, y, passed) {
      top = place; group.visible = near;
      if (!near) { if (cards) { for (const child of [...group.children]) discard(page, child); cards = null; } return false; }
      if (!cards) { build(); born = page.scroll.speed || page.still || budget.swaps ? 1 : 0; }
      if (rail) rail.max = 1;
      group.position.y = -y;
      let works = false;
      if (born < 1) { born = Math.min(1, born + passed / 0.7); works = true; }
      // A finger along the backs draws them out one after the other.
      if (spines) {
        const { finger } = page;
        if (finger && finger.y > place && finger.y < place + height && rail.held) {
          const at = cards.reduce((best, card, i) => (Math.abs(card.at - finger.x) < Math.abs(cards[best].at - finger.x) ? i : best), 0);
          if (at !== chosen) { chosen = at; page.haptic(); }
        }
      }
      const lean = page.still ? 0 : clamp(page.scroll.speed / 9000, -0.14, 0.14);
      cards.forEach((card, i) => {
        if (card.book.parent !== card.own) return;
        const drop = smooth(clamp(born * 1.9 - (i / cards.length) * 0.9)), goal = chosen === i ? 1 : 0, before = card.out;
        card.out = page.still ? goal : ease(card.out, goal, 11, passed);
        works ||= card.out !== before;
        // The others make way for the one that is out.
        const push = spines && chosen >= 0 && chosen !== i ? Math.sign(i - chosen) * 13 * Math.exp(-Math.abs(i - chosen) / 4) : 0, now = card.own.userData.push ?? 0, next = page.still ? push : ease(now, push, 11, passed);
        works ||= now !== next; card.own.userData.push = next;
        const inside = clamp(card.at, wide * 0.62 + 6, page.width - wide * 0.62 - 6);
        card.own.position.x = mix(card.at, inside, card.out) + next; card.own.position.z = card.out * 86;
        card.own.renderOrder = card.out > 0.02 ? 5 : 0;
        const pressed = page.pressed === card.book ? 1 : 0, hand = card.hand ?? 0; card.hand = page.still ? pressed : ease(hand, pressed, 18, passed); works ||= hand !== card.hand;
        card.book.position.y = (1 - drop) * 34 + card.hand * 5; card.book.position.z = card.hand * 22;
        card.book.rotation.set(lean * 0.7, mix(card.turn, 0.3, card.out) + (spines ? 0 : lean - card.hand * 0.12), 0);
        card.book.material.uniforms.light.value = (0.35 + 0.65 * drop) * (spines && chosen >= 0 && chosen !== i ? mix(1, 0.72, cards[chosen]?.out ?? 0) : 1);
        // The light wanders over a cover as it goes up the screen.
        card.book.material.uniforms.shine.value = 1.5 - ((place + HEAD) / page.height) * 1.4 + i * 0.12;
      });
      return works;
    },
  };
}

// The books being read, one to a page as on Explore: each stands before its own cover, large and out of focus, just where its page has it.
function stack(page, body, items, take) {
  const paint = tones(page), say = words(page), { room, tall } = stand(page), wide = tall / 1.44, middle = page.safe.top + 6 + room / 2, books = new Map();
  const go = (item, on) => { const own = books.get(items.indexOf(item)); if (own) take(item, own.book, on); else page.open(on ? item.resume : item); };
  function make(group, i) {
    const item = items[i], book = volume(page, item, wide), under = spot(wide * 1.9, 70, page.dark ? "#000000" : "#3b2a0c", page.dark ? 0.9 : 0.45), own = new Group();
    under.rotation.x = -Math.PI / 2; under.position.y = -tall / 2 - 10; own.add(under, book); group.add(own);
    page.onTap(book, () => { const rail = page.rail("hero", hit); if (i === Math.round(rail.at / page.width)) take(item, book); else rail.to(i * page.width); }, { label: [item.name, item.author, item.place].filter(Boolean).join(", ") });
    return { own, book };
  }
  let place = 0;
  const height = Math.round(Math.min(page.height * 0.74, 700)), hit = (x, y) => y > place && y < place + height;
  return hero(page, body, items, {
    picture: (item) => item.poster, hazy: true, tap: (item) => go(item, false),
    write(item, words, at) {
      at.button(say.go, () => go(item, true), "book");
      const long = Math.min(at.room, 220);
      put(words, box(page, long, 4, { radius: 2, color: paint.ink, clear: 0.22 }), at.left, at.y - 8, 2);
      put(words, box(page, Math.max(4, long * clamp(item.progress)), 4, { radius: 2, color: look.accent }), at.left, at.y - 8, 3);
      at.y -= 20;
      const about = [item.author, item.place].filter(Boolean).join(" · ");
      if (about) at.over(page.text(about, { size: 15, weight: 550, color: paint.soft, width: at.room }), 5);
      at.over(page.text(item.name, { size: 30, weight: 800, color: paint.ink, width: at.room, lines: 2 }));
    },
    stands({ at, group }, passed, top) {
      place = top;
      items.forEach((item, i) => {
        const away = i - at;
        if (Math.abs(away) > 1.6) { if (books.has(i)) { discard(page, books.get(i).own); books.delete(i); } return; }
        if (!books.has(i)) books.set(i, make(group, i));
        const { own, book } = books.get(i), side = clamp(away, -1, 1);
        if (book.parent !== own) return;
        // The next one looks in from the side; a push turns them past each other. Scrolled away they lean back.
        own.position.set(page.width / 2 + away * (page.width * 0.5 + wide * 0.3), -middle + Math.min(0, top) * 0.18, -Math.abs(side) * 90);
        book.rotation.set(0.1 + (page.still ? 0 : clamp(-top / height) * -0.5), 0.52 - side * 1.05, 0);
        own.scale.setScalar(page.pressed === book ? 0.97 : 1);
        book.material.uniforms.light.value = 1 - Math.abs(side) * 0.35; book.material.uniforms.shine.value = 0.9 - away * 0.8 + top / height;
      });
      return false;
    },
  });
}
