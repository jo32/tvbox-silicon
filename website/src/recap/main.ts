// The Pro look of a year recap (/y/<id>, worker/recap.ts): a film played by scrolling. The page carries the same year as
// plain HTML; that shows instead without WebGL, with Reduce Motion on, or if this file fails.
import { ACESFilmicToneMapping, NoToneMapping, HalfFloatType, type PerspectiveCamera, type Scene, Vector2, WebGLRenderer, WebGLRenderTarget } from "three";
import { EffectComposer } from "three/addons/postprocessing/EffectComposer.js";
import { OutputPass } from "three/addons/postprocessing/OutputPass.js";
import { RenderPass } from "three/addons/postprocessing/RenderPass.js";
import { ShaderPass } from "three/addons/postprocessing/ShaderPass.js";
import { UnrealBloomPass } from "three/addons/postprocessing/UnrealBloomPass.js";
import { Books } from "./books";
import { Discs } from "./discs";
import { Hall } from "./hall";
import { Ring } from "./ring";
import { Title } from "./title";
import type { Shot } from "./native";
import { type Caption, type Film, type View, clamp, pictures, smooth } from "./util";
import { wish } from "./wish";

interface Part { name: string; screens: number; heading: string; draw: (t: number, time: number) => Caption | null; resize: (view: View) => void }

// How a browser draws the scenes.
function studio(canvas: HTMLCanvasElement, phone: boolean) {
  const renderer = new WebGLRenderer({ canvas, antialias: false, powerPreference: "high-performance" });
  renderer.toneMapping = ACESFilmicToneMapping;
  renderer.shadowMap.enabled = true;
  const composer = new EffectComposer(renderer, new WebGLRenderTarget(4, 4, { type: HalfFloatType, samples: phone ? 2 : 4 }));
  const pass = new RenderPass(undefined as unknown as Scene, undefined as unknown as PerspectiveCamera), bloom = new UnrealBloomPass(new Vector2(4, 4), 0.5, 0.6, 0.9);
  composer.addPass(pass);
  composer.addPass(bloom);
  composer.addPass(new OutputPass());
  // The cinema is nearly black: a little grain keeps its shadows from banding, and its corners fall away.
  const grain = new ShaderPass({
    uniforms: { tDiffuse: { value: null }, time: { value: 0 } },
    vertexShader: "varying vec2 v; void main(){ v = uv; gl_Position = vec4(position.xy, 0., 1.); }",
    fragmentShader: `varying vec2 v; uniform sampler2D tDiffuse; uniform float time;
      float rnd(vec2 p){ vec3 q = fract(vec3(p.xyx) * .1031); q += dot(q, q.yzx + 33.33); return fract((q.x + q.y) * q.z); }
      void main(){ vec3 c = texture2D(tDiffuse, v).rgb; vec2 d = v - .5; c *= 1. - dot(d, d) * .7; c += (rnd(gl_FragCoord.xy + fract(time) * 517.) - .5) * .032; gl_FragColor = vec4(c, 1.); }`,
  });
  composer.addPass(grain);
  const show = (scene: Scene, camera: PerspectiveCamera, strength: number, radius: number, threshold: number, kind: "grain" | "flat" | "" = "") => {
    pass.scene = scene;
    pass.camera = camera;
    bloom.strength = strength;
    bloom.radius = radius;
    bloom.threshold = threshold;
    // The books are flat colour, shown as it is.
    renderer.toneMapping = kind === "flat" ? NoToneMapping : ACESFilmicToneMapping;
    bloom.enabled = strength > 0;
    grain.enabled = kind === "grain";
    grain.uniforms.time.value = performance.now() / 1000;
    composer.render();
  };
  const resize = (view: View) => {
    renderer.setPixelRatio(view.ratio);
    renderer.setSize(view.width, view.height, false);
    composer.setPixelRatio(view.ratio);
    composer.setSize(view.width, view.height);
  };
  return { renderer, show, resize };
}

async function start() {
  const root = document.documentElement, stage = document.querySelector<HTMLElement>(".film")!, film = JSON.parse(document.getElementById("film-data")!.textContent!) as Film & { headings: Record<string, string> };
  const find = <T extends HTMLElement>(name: string) => stage.querySelector<T>(name)!;
  const canvas = find<HTMLCanvasElement>(".f-3d"), flat = find<HTMLCanvasElement>(".f-2d"), intro = find(".f-intro"), caption = find(".f-cap"), big = find(".f-big"), small = find(".f-small"), rank = find(".f-rank"), heading = find(".f-head"), hint = find(".f-hint"), foot = find(".f-foot");
  const view: View = { width: 1, height: 1, ratio: 1, phone: Math.min(innerWidth, innerHeight) < 600 };
  // The iPhone app can draw the scenes itself, under this page (native.ts): then the page only says where everything is.
  const app = (window as unknown as { yingxia?: { film?: number } }).yingxia?.film === 1 ? (window as unknown as { webkit?: { messageHandlers?: { film?: { postMessage: (message: object) => void } } } }).webkit?.messageHandlers?.film ?? null : null;
  pictures.off = !!app;
  await Promise.race([Promise.all([document.fonts.load("900 100px Inter"), document.fonts.load(`100px ${getComputedStyle(root).getPropertyValue("--serif") || "serif"}`)]), new Promise((done) => setTimeout(done, 1500))]);

  const gl = app ? null : studio(canvas, view.phone);
  if (app) {
    root.classList.add("film-under");
    app.postMessage({ open: document.getElementById("film-data")!.textContent });
  }
  let hall: Hall | null = null;

  let current = "";
  const pointer = { x: 0, y: 0, sx: 0, sy: 0, held: false };
  const title = new Title(flat, film.title), parts: Part[] = [];
  let titleOut = 0, dial = 0;
  if (film.top.length) {
    const made = (hall = new Hall(film, canvas, !!app));
    parts.push({ name: "hall", screens: made.screens, heading: film.headings.most, resize: (v) => made.resize(v), draw: (t, time) => { const c = made.update(t, time, pointer.sx, pointer.sy, pointer.held); gl?.show(made.scene, made.camera, 0.16, 0.45, 0.86, "grain"); return c; } });
  }
  let ring: Ring | null = null;
  if (film.wall.length >= 6) {
    const made = (ring = new Ring(film));
    parts.push({ name: "ring", screens: 4.2, heading: film.headings.wall, resize: (v) => made.resize(v), draw: (t, time) => { const c = made.update(t, time, pointer.held); if (gl) made.render(gl.renderer); return c; } });
  }
  let discs: Discs | null = null;
  if (film.songs.length >= 3) {
    const made = (discs = new Discs(film, gl?.renderer ?? null));
    parts.push({ name: "discs", screens: 1.2 + film.songs.length * 0.5, heading: film.headings.music, resize: (v) => made.resize(v), draw: (t, time) => { const c = made.update(t, time, pointer.sx, pointer.sy, pointer.held); gl?.show(made.scene, made.camera, 0.14, 0.5, 0.95); dial = smooth(0.03, 0.09, t) * (1 - smooth(0.94, 0.99, t)); return c; } });
  }
  let books: Books | null = null;
  if (film.books.length >= 3) {
    const made = (books = new Books(film));
    parts.push({ name: "books", screens: 1.4 + film.books.length * 0.5, heading: film.headings.books, resize: (v) => made.resize(v), draw: (t, time) => { const c = made.update(t, time, pointer.sx, pointer.sy, pointer.held); gl?.show(made.scene, made.camera, 0, 0, 1, "flat"); return c; } });
  }
  // The parts whose items are dragged along one by one.
  const rows: Record<string, Discs | Books | null> = { discs, books };
  // The opening lies over the first part's beginning.
  const OPEN = 1.1, total = OPEN + parts.reduce((sum, part) => sum + part.screens, 0);
  stage.style.height = `${(total + 1) * 100}vh`;
  if (app) {
    // The page is clear as far as the film goes, and rises over it after that.
    const below = document.createElement("div");
    below.className = "f-below";
    document.body.append(below);
    new ResizeObserver(() => { below.style.top = `${stage.offsetHeight + stage.getBoundingClientRect().top + scrollY}px`; }).observe(stage);
  }

  const resize = () => {
    const frame = find(".f-stage");
    view.width = frame.clientWidth;
    view.height = frame.clientHeight;
    view.phone = Math.min(view.width, view.height) < 600;
    view.ratio = Math.min(devicePixelRatio || 1, view.phone ? 2 : 1.5);
    gl?.resize(view);
    title.resize(view.width, view.height, view.ratio);
    intro.style.setProperty("--rise", `${title.rise}px`);
    parts.forEach((part) => part.resize(view));
  };
  resize();
  let width = innerWidth;
  // A phone's address bar coming and going changes only the height: not worth a rebuild.
  addEventListener("resize", () => { if (innerWidth !== width || !view.phone) { width = innerWidth; resize(); } });
  // Getting around: every place is a scroll position, so scrolling, dragging, keys and buttons all agree.
  const surface = find(".f-stage"), nav = document.querySelector<HTMLElement>(".f-nav")!, button = (name: string) => nav.querySelector<HTMLButtonElement>(`.f-${name}`)!;
  const up = button("up"), down = button("down"), left = button("left"), right = button("right");
  const top = () => stage.getBoundingClientRect().top + scrollY, end = () => root.scrollHeight - root.clientHeight;
  let glide: { from: number; to: number; start: number; time: number; swiped?: boolean } | null = null, section = -1;
  // A change of scene: waits for the words to go, then runs behind a still of the old scene, which melts away.
  const still = document.createElement("canvas");
  still.className = "f-still gone";
  flat.after(still);
  let turning: (() => void) | null = null, turnAt = 0, fresh = 0;
  const stop = () => { if (discs) discs.free = false; if (books) books.free = false; glide = null; section = -1; turning = null; if (!fresh) surface.classList.remove("turning"); };
  const jump = (y: number) => scrollTo({ top: y, behavior: "instant" });
  const go = (to: number, time = 650) => { glide = { from: scrollY, to: clamp(to, 0, end()), start: performance.now(), time }; };
  // Titles, songs and books inside a part: how many, which one a place (0-1) is at, and where each one rests.
  const items: Record<string, { count: number; at: (t: number) => number; place: (item: number) => number }> = {
    hall: { count: film.top.length, at: (t) => hall!.item(t), place: (item) => hall!.place(item) },
    discs: { count: film.songs.length, at: (t) => discs!.item(t), place: (item) => discs!.place(item) },
    books: { count: film.books.length, at: (t) => books!.item(t), place: (item) => books!.place(item) },
  };
  // The part of the film at a scroll position; null in the opening and below the film.
  const partAt = (y: number) => {
    const pos = (y - top()) / innerHeight;
    let begin = OPEN;
    for (const part of parts) {
      if (pos >= begin - 0.01 && pos < begin + part.screens) return { name: part.name, t: (pos - begin) / part.screens, scroll: (t: number) => top() + (begin + t * part.screens) * innerHeight };
      begin += part.screens;
    }
    return null;
  };
  // The opening, each part, each section of the page below, and its end.
  const sections = () => {
    let begin = OPEN;
    const list = [{ start: 0, rest: 0, film: true }, ...parts.map((part) => {
      const start = top() + begin * innerHeight, rest = part.name === "ring" ? 0.6 : items[part.name].place(0);
      begin += part.screens;
      return { start, rest: start + rest * part.screens * innerHeight, film: true };
    })];
    const below = [...document.querySelectorAll<HTMLElement>(".y>section:not(.f-alt)")].map((element) => { const box = element.getBoundingClientRect(); return box.top + scrollY - (box.height > innerHeight * 0.95 ? 0 : Math.max(84, (innerHeight - box.height) / 2)); });
    for (const y of [...below, end()]) if (Math.min(y, end()) > list[list.length - 1].start + 60) list.push({ start: Math.min(y, end()), rest: Math.min(y, end()), film: false });
    return list;
  };
  const turnSection = (way: number) => {
    const list = sections(), here = section >= 0 ? section : list.findLastIndex(({ start }) => scrollY >= start - 8);
    const back = section < 0 && way < 0 && !list[here].film && scrollY > list[here].rest + 40, next = clamp(back ? here : here + way, 0, list.length - 1), to = list[next];
    if (next === here && !back && Math.abs(scrollY - to.rest) < 4) return;
    stop();
    section = next;
    const melt = (from: number, then: () => void) => {
      surface.classList.add("turning");
      turnAt = performance.now() + 170;
      turning = () => { jump(from); at = -1; then(); };
    };
    const part = parts[parts.length - 1], { place, count } = items[part.name] ?? { place: () => 0.6, count: 1 }, last = list.findLast(({ film }) => film)!.start + place(count - 1) * part.screens * innerHeight;
    // Out of the film: past its last picture, without racing through the ones before it.
    if (!to.film) return list[here].film && last - scrollY > innerHeight * 0.8 ? melt(last, () => { rows[part.name]?.put(count - 1); go(to.rest, 1500); }) : go(to.rest, 900);
    if (here === 0 && next === 1) return go(to.rest, 6600);
    // And back in, over that same picture.
    if (!list[here].film) return go(last, 1100);
    // Any other scene is too far off to rush to: this one melts into it. Down, it plays its way in; up, only the last of it.
    const lit = to.start + 0.34 * innerHeight, from = next === 0 ? 0 : way > 0 ? Math.min(lit, to.rest) : Math.max(Math.min(lit, to.rest), to.rest - 0.3 * innerHeight);
    melt(from, () => { if (next === 0) { opened = 2; section = -1; } else go(to.rest, clamp(((to.rest - from) / innerHeight) * 1200, 900, 4800)); });
  };
  // The page is put at an item at once; the row swings there by itself, at the speed it already has.
  const slideTo = (item: number) => {
    const part = partAt(glide ? glide.to : scrollY), row = part && rows[part.name];
    if (!row) return;
    stop();
    jump(part.scroll(row.place(item)));
    at = -1;
  };
  const turnItem = (way: number) => {
    if (turning) return;
    const part = partAt(glide ? glide.to : scrollY);
    if (!part) return;
    if (part.name === "ring") return ring?.step(way);
    const { count, at: which, place } = items[part.name], now = which(part.t), next = Math.round(now) + way;
    stop();
    if (next < 0 || next >= count) return;
    if (rows[part.name]) slideTo(next);
    else go(part.scroll(place(next)));
  };
  up.addEventListener("click", () => turnSection(-1));
  down.addEventListener("click", () => turnSection(1));
  left.addEventListener("click", () => turnItem(-1));
  right.addEventListener("click", () => turnItem(1));
  addEventListener("wheel", () => stop(), { passive: true });

  // Fingers: the page follows one, and each swipe then lands on the next stop, however hard or gentle it was. A phone's
  // own scrolling flew past several titles or stopped between two.
  interface Swipe { x: number; y: number; from: number; aim: number | null; axis: "" | "x" | "y"; trail: { time: number; x: number; y: number }[] }
  let swipe: Swipe | null = null;
  const FLICK = 0.2; // pixels a millisecond
  const stops = () => {
    let begin = OPEN;
    const list = [0];
    for (const part of parts) {
      const places = part.name === "ring" ? [0.6] : Array.from({ length: items[part.name].count }, (_, i) => items[part.name].place(i));
      for (const place of places) list.push(top() + (begin + place * part.screens) * innerHeight);
      begin += part.screens;
    }
    // The page below: each section, and the foot of one taller than the screen.
    for (const { rest, film: inFilm } of sections()) if (!inFilm) list.push(rest);
    for (const element of document.querySelectorAll<HTMLElement>(".y>section:not(.f-alt)")) { const box = element.getBoundingClientRect(); if (box.height > innerHeight * 1.12) list.push(box.bottom + scrollY - innerHeight); }
    return list.map((y) => Math.min(y, end())).sort((a, b) => a - b).filter((y, i, all) => !i || y - all[i - 1] > 60);
  };
  const speed = (axis: "x" | "y", now: number) => {
    const recent = swipe!.trail.filter(({ time }) => now - time < 100), first = recent[0], final = recent[recent.length - 1];
    return recent.length > 1 && now - final.time < 60 ? (final[axis] - first[axis]) / Math.max(8, final.time - first.time) : 0;
  };
  // Which way a swipe goes, 0 when it was too small or taken back.
  const direction = (moved: number, fast: number, enough: number) => (Math.abs(fast) > FLICK && Math.abs(moved) > 14 ? (fast * moved > 0 ? Math.sign(moved) : 0) : Math.abs(moved) > enough ? Math.sign(moved) : 0);
  // The greeting holds the page: its letters take a while to form and Copy Link is only a little below, so no swipe goes
  // past it before they have. Only one that starts after that does.
  const greeting = document.querySelector<HTMLElement>(".y-wish"), FORMED = 3200;
  let reached = 0, held = Infinity;
  const greetingTop = () => (greeting ? Math.min(greeting.getBoundingClientRect().top + scrollY, end()) : Infinity);
  const watchGreeting = (now: number) => { if (scrollY < greetingTop() - 8) reached = 0; else reached ||= now; };
  const land = (way: number, aim: number | null) => {
    const list = stops(), y = scrollY, nearest = list.reduce((a, b) => (Math.abs(b - y) < Math.abs(a - y) ? b : a));
    // Swiped on during a long way in: get there sooner instead of leaving it out.
    const hurry = aim !== null && way !== 0 && (aim - y) * way > innerHeight * 1.2, base = aim ?? swipe!.from;
    let to = hurry ? aim! : !way ? aim ?? nearest : (way > 0 ? list.find((s) => s > base + 8) : list.findLast((s) => s < base - 8)) ?? nearest;
    // Dragged past more than one stop: the one it is at.
    if (way && (nearest - to) * way > 0) to = nearest;
    to = Math.min(to, held);
    const far = Math.abs(to - y) / innerHeight;
    if (far * innerHeight < 1) return;
    // The way into the first scene keeps its slow flight.
    if (!hurry && to === list[1] && y < to) return go(to, Math.max(700, (6600 * (to - y)) / to));
    glide = { from: y, to: clamp(to, 0, end()), start: performance.now(), time: clamp(420 + far * 520, 420, 2400), swiped: true };
  };
  const letGo = () => {
    if (!pointer.held) return;
    pointer.held = false;
    surface.classList.remove("held");
    if (rows[current]) rows[current]!.beyond = 0;
  };
  addEventListener("touchstart", (event) => {
    if ((event.target as Element).closest?.(".f-nav")) return;
    if (event.touches.length > 1) { swipe = null; return; }
    const { clientX: x, clientY: y } = event.touches[0], aim = glide ? glide.to : null;
    stop();
    const wall = greetingTop();
    held = scrollY > wall + 60 || (reached && performance.now() - reached > FORMED) ? Infinity : wall;
    swipe = { x, y, from: scrollY, aim, axis: "", trail: [{ time: event.timeStamp, x, y }] };
  }, { passive: true });
  addEventListener("touchmove", (event) => {
    if (!swipe || event.touches.length > 1) return;
    if (event.cancelable) event.preventDefault();
    const { clientX: x, clientY: y } = event.touches[0];
    swipe.trail.push({ time: event.timeStamp, x, y });
    if (!swipe.axis && Math.hypot(x - swipe.x, y - swipe.y) > 7) {
      // Posters, discs and books are there to be spun: only a clearly upright swipe leaves them.
      swipe.axis = Math.abs(y - swipe.y) >= Math.abs(x - swipe.x) * (current === "hall" ? 1 : 1.6) ? "y" : "x";
      if (swipe.axis === "y") { if (current === "ring" && pointer.held) ring?.still(); letGo(); }
    }
    if (swipe.axis === "y") { const to = swipe.from + swipe.y - y; jump(clamp(to > held ? held + (to - held) * 0.2 : to, 0, end())); }
  }, { passive: false });
  const lifted = (event: TouchEvent) => {
    if (!swipe || event.touches.length) return;
    const { axis, aim, from, trail } = swipe, final = trail[trail.length - 1];
    if (axis === "y") land(event.type === "touchcancel" ? 0 : direction(swipe.y - final.y, -speed("y", event.timeStamp), 40), aim);
    else {
      if (aim !== null && Math.abs(scrollY - from) < 2) land(0, aim);
      // In the cinema a drag looks around; a flick changes the title.
      const fast = axis ? speed("x", event.timeStamp) : 0;
      if (current === "hall" && Math.abs(fast) > FLICK) turnItem(fast < 0 ? 1 : -1);
    }
    swipe = null;
  };
  for (const name of ["touchend", "touchcancel"] as const) addEventListener(name, lifted, { passive: true });
  addEventListener("keydown", (event) => {
    if (event.metaKey || event.altKey || event.ctrlKey || event.shiftKey || event.defaultPrevented) return;
    const across = event.key === "ArrowRight" ? 1 : event.key === "ArrowLeft" ? -1 : 0, along = event.key === "ArrowDown" ? 1 : event.key === "ArrowUp" ? -1 : 0;
    if (event.key === "Enter" && current === "books" && !(event.target as Element).closest?.("a,button")) { books?.toggle(); return; }
    if (!across && !along) { if ([" ", "PageDown", "PageUp", "Home", "End"].includes(event.key)) stop(); return; }
    event.preventDefault();
    if (across) turnItem(across);
    else if (!event.repeat) turnSection(along);
  });
  const sound = button("sound");
  sound.addEventListener("click", () => {
    if (!hall) return;
    hall.trailers.sound = !hall.trailers.sound;
    // Asked for in the tap itself, or a phone won't allow it.
    hall.trailers.listen();
  });
  // Which buttons have somewhere to go.
  const buttons = () => {
    const heard = !!hall?.trailers.sound;
    nav.classList.toggle("sound", current === "hall" && !!hall?.trailers.playing);
    if (sound.ariaPressed !== String(heard)) { sound.ariaPressed = String(heard); sound.textContent = heard ? sound.dataset.off! : sound.dataset.on!; }
    const part = partAt(scrollY), list = part && items[part.name], item = part && list ? Math.round(list.at(part.t)) : 0;
    nav.classList.toggle("items", !!part);
    up.disabled = scrollY < 8;
    down.disabled = scrollY > end() - 8;
    left.disabled = !part || (!!list && item <= 0);
    right.disabled = !part || (!!list && item >= list.count - 1);
  };
  const grab = { x: 0, item: 0, moved: 0 };
  addEventListener("pointermove", (event) => {
    if (pointer.held && current === "ring") ring?.drag(event.clientX - lastX, event.pointerType === "touch");
    if (pointer.held && current === "hall") hall?.drag(event.clientX - lastX, event.clientY - lastY, view.width);
    const row = rows[current];
    if (pointer.held && row) {
      grab.moved = Math.max(grab.moved, Math.abs(event.clientX - grab.x));
      const part = partAt(scrollY), item = grab.item - (event.clientX - grab.x) / (view.phone ? 130 : 230);
      if (part?.name === current) jump(part.scroll(row.place(item)));
      row.beyond = (item - clamp(item, 0, items[current].count - 1)) * 0.3;
    }
    lastX = event.clientX;
    lastY = event.clientY;
    if (event.pointerType === "mouse") { pointer.x = (event.clientX / innerWidth) * 2 - 1; pointer.y = (event.clientY / innerHeight) * 2 - 1; }
  });
  let lastX = 0, lastY = 0;
  surface.addEventListener("pointerdown", (event) => {
    if (event.button || !["hall", "ring", "discs", "books"].includes(current)) return;
    // A finger's own start, right after this, notes where the page was heading first.
    if (event.pointerType !== "touch") stop();
    pointer.held = true;
    lastX = event.clientX;
    lastY = event.clientY;
    surface.classList.add("held");
    const row = rows[current];
    if (row) Object.assign(grab, { x: event.clientX, item: row.item(partAt(scrollY)?.t ?? 0), moved: 0 });
  });
  const release = (event: Event) => {
    if (!pointer.held) return;
    pointer.held = false;
    surface.classList.remove("held");
    const row = rows[current];
    if (!row) return;
    row.beyond = 0;
    if (event.type !== "pointerup") return;
    const { clientX, clientY } = event as PointerEvent;
    // A tap goes to what is under it; a drag carries on and swings to rest.
    if (grab.moved < 6) {
      const box = surface.getBoundingClientRect(), hit = row.pick(((clientX - box.left) / box.width) * 2 - 1, 1 - ((clientY - box.top) / box.height) * 2);
      if (hit >= 0 && !(row === books && books?.toggle(hit))) slideTo(hit);
    } else if ((event as PointerEvent).pointerType === "touch") row.throw(grab.item);
    else slideTo(row.landing());
  };
  for (const name of ["pointerup", "pointercancel", "blur"]) addEventListener(name, release);

  let at = -1, last = performance.now(), written = "", clock = 0, opened = 0;
  const write = (value: Caption | null, name: string) => {
    const key = value ? `${name}|${value.big}|${value.small}|${value.count ?? ""}` : "";
    if (key === written) return;
    written = key;
    caption.classList.toggle("on", !!value);
    if (!value) return;
    caption.dataset.part = name;
    big.textContent = value.big;
    small.textContent = value.small;
    rank.textContent = value.count ?? "";
    // Each new title rises in; the ring's changes too often for that.
    if (name !== "ring") for (const line of [big, small, rank]) line.getAnimations().forEach((a) => { a.cancel(); a.play(); });
  };
  const tick = (now: number) => {
    requestAnimationFrame(tick);
    watchGreeting(now);
    // The new scene may take a moment over its first pictures: its clock starts after them.
    if (fresh && glide) glide.start = now;
    if (glide) {
      const k = clamp((now - glide.start) / glide.time, 0, 1), { from, to } = glide;
      jump(from + (to - from) * (glide.swiped ? 1 - (1 - k) ** 3 : glide.time > 2500 ? (1 - Math.cos(k * Math.PI)) / 2 : k < 0.5 ? 4 * k ** 3 : 1 - (2 - 2 * k) ** 3 / 2));
      if (k === 1) { glide = null; section = -1; }
    }
    // A row running free takes the page along.
    const loose = rows[current], under = loose?.free && !pointer.held ? partAt(scrollY) : null;
    if (loose && under?.name === current) { jump(under.scroll(loose.place(loose.resting))); at = -1; }
    buttons();
    const passed = Math.min(0.05, (now - last) / 1000), screen = innerHeight, target = clamp(-stage.getBoundingClientRect().top / screen, 0, total + 1);
    last = now;
    if (current !== "hall" || target >= total + 0.999) hall?.trailers.rest();
    if (target >= total + 0.999) return; // scrolled past: the page below is plain HTML
    clock += passed;
    opened += passed;
    // Follows the scroll softly, whatever the wheel does.
    at = at < 0 ? target : at + (target - at) * (1 - Math.exp(-passed * (pointer.held ? 24 : swipe?.axis === "y" ? 18 : 9)));
    pointer.sx += (pointer.x - pointer.sx) * (1 - Math.exp(-passed * 4));
    pointer.sy += (pointer.y - pointer.sy) * (1 - Math.exp(-passed * 4));
    titleOut = clamp(at / OPEN, 0, 1);
    let begin = OPEN, index = 0;
    while (index < parts.length - 1 && at >= begin + parts[index].screens) begin += parts[index++].screens;
    const part = parts[index];
    dial = 0;
    if (part) {
      if (current !== part.name) surface.dataset.part = current = part.name;
      const t = clamp((at - begin) / part.screens, 0, 1), edge = 0.32 / part.screens;
      const words = part.draw(t, clock);
      // The last scene stays lit and scrolls away with the page; the others fade into the next.
      const gone = index === parts.length - 1 ? 0 : smooth(1 - edge, 1, t);
      foot.style.opacity = String(index === parts.length - 1 && part.name !== "books" ? smooth(0.9, 1, t) : 0);
      const fade = (index === 0 ? 0.16 + 0.84 * smooth(0.25, 1, titleOut) : smooth(0, edge, t)) * (1 - gone);
      // How far the pinned scene has left with the film, by the film itself: right after a scroll, as in every sideways
      // drag, the scene can still say it is where it was, and the app's picture jumped up for a frame.
      if (app) app.postMessage({ draw: JSON.stringify({ part: part.name, t, clock, x: pointer.sx, y: pointer.sy, held: pointer.held, fade, at: (part.name === "ring" ? ring : rows[part.name])?.at ?? 0, open: books?.opened ?? -1, head: hall ? [hall.turn.sx, hall.turn.sy] : [0, 0] } satisfies Shot), rise: Math.min(0, stage.getBoundingClientRect().bottom - surface.offsetHeight) });
      else canvas.style.opacity = fade.toFixed(3);
      write(words, part.name);
      heading.textContent = part.heading;
      heading.style.opacity = String(part.heading ? (index === 0 ? smooth(0.12, 0.2, t) : smooth(edge * 0.5, edge * 1.5, t)) * (1 - smooth(1 - edge, 1, t)) : 0);
    }
    title.draw(opened, titleOut);
    intro.style.opacity = String(smooth(1.2, 1.9, opened) * (1 - smooth(0.02, 0.22, titleOut)));
    hint.style.opacity = intro.style.opacity;
    if (dial && discs) discs.dial(flat.getContext("2d")!, view, dial);
    if (fresh && !--fresh) { still.classList.add("gone"); surface.classList.remove("turning"); }
    if (turning && now >= turnAt) {
      // Only now, in the frame it was drawn, can the 3D picture be copied.
      const c = still.getContext("2d")!, turn = turning;
      still.width = flat.width;
      still.height = flat.height;
      c.fillRect(0, 0, still.width, still.height);
      c.globalAlpha = Number(canvas.style.opacity || 1);
      // (What the app draws can't be: there it turns through the dark.)
      if (gl) c.drawImage(canvas, 0, 0, still.width, still.height);
      c.globalAlpha = 1;
      c.drawImage(flat, 0, 0, still.width, still.height);
      still.classList.remove("gone");
      turning = null;
      fresh = 3;
      turn();
    }
  };
  requestAnimationFrame(tick);
  root.classList.add("film-ready");
}

if (document.documentElement.classList.contains("film-on")) start().catch((problem) => {
  console.error(problem);
  document.documentElement.classList.remove("film-on");
});
const closing = document.querySelector<HTMLElement>(".y-wish");
if (closing && matchMedia("(prefers-reduced-motion:no-preference)").matches) try { wish(closing); } catch (problem) { console.error(problem); closing.classList.remove("on"); closing.querySelector("canvas")?.remove(); }
