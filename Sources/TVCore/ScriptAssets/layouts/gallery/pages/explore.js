import { PlaneGeometry, Mesh, MeshBasicMaterial, ACESFilmicToneMapping, NoToneMapping, Color, DirectionalLight } from "three";
import { dot, fract, renderOutput, screenCoordinate, screenUV, uniform, vec3, vec4 } from "three/tsl";
import { bloom } from "three/addons/tsl/display/BloomNode.js";
import { Books } from "../film/books.js";
import { Discs } from "../film/discs.js";
import { Hall } from "../film/hall.js";
import { Opening } from "../film/opening.js";
import { Ring } from "../film/ring.js";
import { clamp, smooth, start } from "../film/tools.js";
import { Words } from "../film/words.js";

// Explore as a film, made like the yearly recap: the year, then the featured titles in a cinema, then each list on a ring of
// posters, as discs or as books. Swipe up for the next scene, sideways through a list, and tap what is in front.
const OPENING = 1.1, KINDS = ["ring", "discs", "books"]; // screens the opening takes; how the lists take turns
const HELLO = { en: "What everyone is watching", hans: "大家都在看什么", hant: "大家都在看什麼", ja: "いま、みんなが観ているもの", ko: "지금 모두가 보는 작품" };

export default (page) => {
  start(page);
  page.scene.background = new Color(0x000000);
  const words = new Words(page), opening = new Opening(String(new Date().getFullYear())), grain = uniform(0);
  page.scene.add(opening.group);
  const language = page.data.language ?? "en", hello = page.text(HELLO[/^zh/.test(language) ? (/TW|HK|Hant/.test(language) ? "hant" : "hans") : language.slice(0, 2)] ?? HELLO.en, { size: 19, weight: 600, color: "#fff3dc" });
  page.scene.add(hello);

  // The scenes. Each is made when it is first needed, or in a quiet moment before, and drawn once all its shaders are there.
  const stages = {}, makers = {
    hall: () => ({ made: new Hall(Math.min(5, chapters[0].items.length)), finish: (seen) => {
      const lit = renderOutput(vec4(seen.rgb.add(bloom(seen, 0.16, 0.45, 0.86).rgb), 1), ACESFilmicToneMapping).rgb;
      // Its corners fall away, and a little grain keeps its shadows from banding.
      const d = screenUV.sub(0.5), p = screenCoordinate.xy.add(fract(grain).mul(517)), q = fract(vec3(p.x, p.y, p.x).mul(0.1031)), n = q.add(dot(q, q.yzx.add(33.33)));
      return lit.mul(dot(d, d).mul(-0.7).add(1)).add(fract(n.x.add(n.y).mul(n.z)).sub(0.5).mul(0.032));
    } }),
    ring: () => { const made = new Ring(); return { made, finish: made.finish }; },
    discs: () => ({ made: new Discs(page.room(0.03)), finish: (seen) => renderOutput(vec4(seen.rgb.add(bloom(seen, 0.14, 0.5, 0.95).rgb), 1), ACESFilmicToneMapping).rgb }),
    books: () => ({ made: new Books(), finish: (seen) => renderOutput(seen, NoToneMapping).rgb }),
  };
  function stage(kind) {
    if (stages[kind]) return stages[kind];
    const { made, finish } = makers[kind](), one = (stages[kind] = { made, drawn: page.stage(made.scene, made.camera, finish), ready: false, since: 0, list: null });
    made.resize({ width: page.width, height: page.height });
    // A scene with nothing in it has no shaders to make.
    const next = chapters.find((chapter) => chapter.kind === kind);
    if (next) { put(one, next); play(one, next, 0.5, 0, 0); }
    one.drawn.warm().then(() => { one.ready = true; page.wake(); }, (problem) => { one.ready = true; console.warn(String(problem)); page.wake(); });
    return one;
  }
  function put(one, chapter) {
    if (one.list === chapter.key) return;
    // Its covers go with the list it had.
    for (const item of one.items ?? []) if (!chapter.items.includes(item) && item.poster) page.drop(item.poster);
    one.list = chapter.key; one.items = chapter.items;
    one.made.fill(one.made instanceof Hall ? chapter.items.slice(0, one.made.count) : chapter.items);
  }

  // What comes after what, in screens.
  let chapters = [], current = null;
  function plan(data) {
    const facts = (item) => ({ ...item, facts: [item.year, (item.genres ?? "").split(/[/,、]/)[0].trim(), item.rating && `★ ${item.rating.toFixed(1)}`].filter(Boolean).join(" · ") });
    const lists = (data.lists ?? []).filter(({ items }) => items.length >= 3), at = current && (page.scroll.at / page.height - current.begin) / current.screens;
    let begin = OPENING;
    chapters = lists.map(({ id, title, items }, i) => {
      const kind = i ? KINDS[(i - 1) % KINDS.length] : "hall", known = chapters.find((one) => one.id === id && one.key === kind + items.map((item) => item.id).join());
      const chapter = { id, title, kind, items: known?.items ?? items.slice(0, 20).map(facts), key: kind + items.map((item) => item.id).join(), begin, screens: kind === "hall" ? 3.9 + Math.min(5, items.length) * 0.85 : kind === "ring" ? 2.4 : 1.8 };
      begin += chapter.screens;
      return chapter;
    });
    // Where a swipe stops: the way down into the cinema takes its time.
    page.scroll.stops = [0, ...chapters.flatMap(({ kind, items, begin, screens }) => {
      const places = kind === "hall" ? items.slice(0, 5).map((_, i, all) => seat(i, all.length)) : kind === "ring" ? [0.26, 0.72] : [0.5];
      return places.map((t, i) => ({ at: (begin + t * screens) * page.height, seconds: kind === "hall" && !i ? 5.6 : undefined }));
    })];
    page.scroll.max = page.scroll.stops.at(-1).at ?? 0;
    // More lists came in before this one: stay with it.
    const same = current && chapters.find(({ id }) => id === current.id);
    if (same && same.begin !== current.begin) page.scroll.to((same.begin + at * same.screens) * page.height, true);
    current = null;
  }
  // Hall.place, before there is a hall.
  function seat(i, count) { const rest = 2.2 + count * 0.85, down = (rest * 0.24 + 1.7) / (rest + 1.7), at = 0.2 + (0.62 * (i + 0.6)) / count; return at < 0.24 ? (at / 0.24) * down : down + ((at - 0.24) / 0.76) * (1 - down); }

  // How far sideways each list was left, in its own steps.
  const step = (kind) => kind === "ring" ? stages.ring.made.step : Math.min(150, page.width * 0.34);
  function enter(chapter) {
    current = chapter;
    const { slide } = page, { kind, items, id } = chapter;
    if (kind === "hall") { slide.step = 0; slide.max = 1; slide.to(0, true); return; }
    // The ring has no ends: far from where its row does.
    const count = kind === "ring" ? stage(kind).made.count || items.length : 0;
    slide.step = step(kind); slide.far = 12;
    slide.max = (kind === "ring" ? count * 100 : items.length - 1) * slide.step;
    slide.to((page.saved[id] ?? (kind === "ring" ? count * 50 : 0)) * slide.step, true);
  }

  let opened = -1, life = 1, time = 0, front = null, shadows = 0, turnedLast = 0;
  // `t`: 0-1 through the chapter. Gives what is in front, and whether something still moves by itself.
  function play(one, { kind, items, id }, t, passed, place = page.slide.at / (page.slide.step || 1)) {
    const { made } = one, moving = page.slide.held || Math.abs(page.slide.speed) > 40;
    if (kind === "hall") {
      const rank = made.update(t, time, page.still ? 0 : -(page.slide.at / page.width) * 1.6);
      return { item: items[rank], count: String(rank + 1), steady: true };
    }
    if (current?.id === id) page.saved[id] = Math.round(place);
    if (kind === "ring") {
      made.update(smooth(0.36, 0.62, t), place);
      return { item: items[((Math.round(place) % items.length) + items.length) % items.length], steady: !moving, turning: turnedLast !== (turnedLast = t) };
    }
    if (kind === "discs") { made.update(t, passed, place); return { item: items[clamp(Math.round(place), 0, items.length - 1)], steady: !moving }; }
    return { moves: made.update(t, time, passed, place, !moving), item: items[clamp(Math.round(place), 0, items.length - 1)], steady: !moving, quiet: made.opened >= 0 };
  }

  // What a tap means: the thing in front, or its neighbours. These sheets are never drawn.
  const area = (action, label) => { const sheet = new Mesh(new PlaneGeometry(1, 1), new MeshBasicMaterial({ visible: false })); page.scene.add(sheet); page.onTap(sheet, action, { label }); return sheet; };
  const press = () => {
    const books = current?.kind === "books" && stages.books.made;
    if (!front) return page.scroll.at < 10 && page.scroll.to(page.scroll.stops[1]?.at ?? 0, false, 5.6);
    // A book opens first; a tap on the open one goes on to the title.
    if (books && books.opened < 0) { books.opened = Math.round(page.slide.at / page.slide.step); page.haptic(); } else page.open(front);
  };
  const middle = area(press, () => front?.name ?? "");
  const beside = [-1, 1].map((way) => area(() => { if (current && current.kind !== "hall") page.slide.to(page.slide.at + way * page.slide.step); else press(); }));
  // For those who listen instead of looking: the list's title goes on to the next one.
  const onward = area(() => { const next = page.scroll.stops.find((one) => (one.at ?? one) > page.scroll.at + 8); if (next) page.scroll.to(next.at ?? next); }, () => current?.title ?? "");

  function resize() {
    const view = { width: page.width, height: page.height };
    opening.resize(view);
    hello.position.set(view.width / 2, -(view.height * 0.42 + opening.box.h * 0.62 + 34), 0);
    for (const { made } of Object.values(stages)) made.resize(view);
    words.headed = null; words.written = "";
    middle.position.set(view.width / 2, -view.height * 0.46, 0); middle.scale.set(view.width * 0.68, view.height * 0.56, 1);
    beside.forEach((sheet, i) => { sheet.position.set(view.width * (i ? 0.92 : 0.08), -view.height * 0.46, 0); sheet.scale.set(view.width * 0.16, view.height * 0.56, 1); });
    onward.position.set(view.width * 0.35, -(page.safe.top + 18), 0); onward.scale.set(view.width * 0.6, 40, 1);
    plan(page.data);
  }
  resize();

  return {
    data: resize,
    resize,
    update(passed) {
      const { scroll, slide } = page, at = scroll.at / page.height, busy = scroll.held || slide.held || Math.abs(scroll.speed) > 5 || Math.abs(slide.speed) > 5;
      // What sways by itself dies away a while after the last touch, and then nothing is drawn.
      // Back from a title: the film goes on where it was.
      if (opened < 0) opened = at > 0 ? 9 : 0;
      life = page.still ? 0 : busy ? 1 : Math.max(0, life - passed / 14);
      const calm = smooth(0, 0.4, life);
      time += passed * calm; opened += passed; grain.value = time;

      const out = clamp(at / OPENING, 0, 1);
      opening.update(page.still ? 1.9 : opened < 2 ? opened : 2 + time, out);
      hello.material.opacity = smooth(1.2, 1.9, page.still ? 9 : opened) * (1 - smooth(0.02, 0.22, out));

      const chapter = chapters.findLast(({ begin }) => at >= begin) ?? chapters[0];
      front = null;
      if (!chapter) { page.show(null); words.heading("", 0); words.write(""); words.dial(0); return opened < 2.2 || calm > 0; }
      const one = stage(chapter.kind), t = clamp((at - chapter.begin) / chapter.screens, 0, 1), edge = 0.32 / chapter.screens;
      if (one.ready) put(one, chapter);
      if (current !== chapter) enter(chapter);
      const seen = play(one, chapter, t, passed * calm || passed * (busy ? 1 : 0)), last = chapter === chapters.at(-1);
      // The cinema's shadows are drawn once its shaders are there.
      if (chapter.kind === "hall" && one.ready && shadows < 3) { shadows++; one.made.scene.traverse((light) => { if (light instanceof DirectionalLight) light.shadow.needsUpdate = true; }); }
      one.since = one.ready ? Math.min(1, one.since + passed * 2.5) : 0;
      const light = (chapter.kind === "hall" && chapter === chapters[0] ? 0.16 + 0.84 * smooth(0.25, 1, out) : smooth(0, edge, t)) * (last ? 1 : 1 - smooth(1 - edge, 1, t)) * one.since;
      page.show(one.ready ? one.drawn : null, light);

      const named = out < 1 ? 0 : light * (chapter.kind === "hall" ? smooth(0.12, 0.2, t) : 1);
      words.heading(chapter.title, named);
      front = named > 0.6 ? seen.item ?? null : null;
      // Names that would only flash by aren't written.
      const fast = Math.abs(slide.speed) > page.width * 2.2;
      if (!front || seen.quiet) words.write(""); else if (!fast) words.write(front.name, front.facts, chapter.kind === "hall" ? seen.count : "");
      words.dial(chapter.kind === "discs" ? light : 0, slide.at / slide.step, chapter.items.length);
      const rising = words.update(passed, chapter.kind === "hall" ? 1 : named);
      // The next scene gets ready while this one rests.
      if (one.ready && !busy && opened > 2.2) { const next = chapters.map(({ kind }) => kind).find((kind) => !stages[kind]); if (next) stage(next); }
      return opened < 2.2 || calm > 0 || rising || seen.moves || one.since < 1 || (chapter.kind === "hall" && shadows < 3) || busy;
    },
  };
};
