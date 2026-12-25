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
import { type Caption, type Film, type View, clamp, smooth } from "./util";
import { wish } from "./wish";

interface Part { name: string; screens: number; heading: string; draw: (t: number, time: number) => Caption | null; resize: (view: View) => void }

async function start() {
  const root = document.documentElement, stage = document.querySelector<HTMLElement>(".film")!, film = JSON.parse(document.getElementById("film-data")!.textContent!) as Film & { headings: Record<string, string> };
  const find = <T extends HTMLElement>(name: string) => stage.querySelector<T>(name)!;
  const canvas = find<HTMLCanvasElement>(".f-3d"), flat = find<HTMLCanvasElement>(".f-2d"), intro = find(".f-intro"), caption = find(".f-cap"), big = find(".f-big"), small = find(".f-small"), rank = find(".f-rank"), heading = find(".f-head"), hint = find(".f-hint"), foot = find(".f-foot");
  const view: View = { width: 1, height: 1, ratio: 1, phone: Math.min(innerWidth, innerHeight) < 600 };
  const renderer = new WebGLRenderer({ canvas, antialias: false, powerPreference: "high-performance" });
  renderer.toneMapping = ACESFilmicToneMapping;
  await Promise.race([Promise.all([document.fonts.load("900 100px Inter"), document.fonts.load(`100px ${getComputedStyle(root).getPropertyValue("--serif") || "serif"}`)]), new Promise((done) => setTimeout(done, 1500))]);

  const composer = new EffectComposer(renderer, new WebGLRenderTarget(4, 4, { type: HalfFloatType, samples: view.phone ? 2 : 4 }));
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
  let hall: Hall | null = null;
  renderer.shadowMap.enabled = true;
  const show = (scene: Scene, camera: PerspectiveCamera, strength: number, radius: number, threshold: number) => {
    pass.scene = scene;
    pass.camera = camera;
    bloom.strength = strength;
    bloom.radius = radius;
    bloom.threshold = threshold;
    // The books are flat colour, shown as it is.
    renderer.toneMapping = scene === books?.scene ? NoToneMapping : ACESFilmicToneMapping;
    bloom.enabled = strength > 0;
    grain.enabled = scene === hall?.scene;
    grain.uniforms.time.value = performance.now() / 1000;
    composer.render();
  };

  let current = "";
  const pointer = { x: 0, y: 0, sx: 0, sy: 0, held: false };
  const title = new Title(flat, String(film.year)), parts: Part[] = [];
  let titleOut = 0, dial = 0;
  if (film.top.length) {
    const made = (hall = new Hall(film, canvas));
    parts.push({ name: "hall", screens: made.screens, heading: film.headings.most, resize: (v) => made.resize(v), draw: (t, time) => { const c = made.update(t, time, pointer.sx, pointer.sy, pointer.held); show(made.scene, made.camera, 0.16, 0.45, 0.86); return c; } });
  }
  let ring: Ring | null = null;
  if (film.wall.length >= 6) {
    const made = (ring = new Ring(film));
    parts.push({ name: "ring", screens: 4.2, heading: film.headings.wall, resize: (v) => made.resize(v), draw: (t, time) => { const c = made.update(t, time, pointer.held); made.render(renderer); return c; } });
  }
  let discs: Discs | null = null;
  if (film.songs.length >= 3) {
    const made = (discs = new Discs(film, renderer));
    parts.push({ name: "discs", screens: 1.2 + film.songs.length * 0.5, heading: film.headings.music, resize: (v) => made.resize(v), draw: (t, time) => { const c = made.update(t, time, pointer.sx, pointer.sy, pointer.held); show(made.scene, made.camera, 0.14, 0.5, 0.95); dial = smooth(0.03, 0.09, t) * (1 - smooth(0.94, 0.99, t)); return c; } });
  }
  let books: Books | null = null;
  if (film.books.length >= 3) {
    const made = (books = new Books(film));
    parts.push({ name: "books", screens: 1.4 + film.books.length * 0.5, heading: film.headings.books, resize: (v) => made.resize(v), draw: (t, time) => { const c = made.update(t, time, pointer.sx, pointer.sy, pointer.held); show(made.scene, made.camera, 0, 0, 1); return c; } });
  }
  // The parts whose items are dragged along one by one.
  const rows: Record<string, Discs | Books | null> = { discs, books };
  // The opening lies over the first part's beginning.
  const OPEN = 1.1, total = OPEN + parts.reduce((sum, part) => sum + part.screens, 0);
  stage.style.height = `${(total + 1) * 100}vh`;

  const resize = () => {
    const frame = find(".f-stage");
    view.width = frame.clientWidth;
    view.height = frame.clientHeight;
    view.phone = Math.min(view.width, view.height) < 600;
    view.ratio = Math.min(devicePixelRatio || 1, view.phone ? 2 : 1.5);
    renderer.setPixelRatio(view.ratio);
    renderer.setSize(view.width, view.height, false);
    composer.setPixelRatio(view.ratio);
    composer.setSize(view.width, view.height);
    title.resize(view.width, view.height, view.ratio);
    parts.forEach((part) => part.resize(view));
  };
  resize();
  let width = innerWidth;
  // A phone's address bar coming and going changes only the height: not worth a rebuild.
  addEventListener("resize", () => { if (innerWidth !== width || !view.phone) { width = innerWidth; resize(); } });
  // Getting around: every place is a scroll position, so scrolling, dragging, keys and buttons all agree.
  const surface = find(".f-stage"), cut = find(".f-cut"), nav = document.querySelector<HTMLElement>(".f-nav")!, button = (name: string) => nav.querySelector<HTMLButtonElement>(`.f-${name}`)!;
  const up = button("up"), down = button("down"), left = button("left"), right = button("right");
  const top = () => stage.getBoundingClientRect().top + scrollY, end = () => root.scrollHeight - root.clientHeight;
  let glide: { from: number; to: number; start: number; time: number } | null = null, section = -1, cutting = 0;
  const stop = () => { glide = null; section = -1; clearTimeout(cutting); cutting = 0; cut.classList.remove("on"); };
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
    // The next scene plays its way in; anything further off is a cut, not a rush through what lies between.
    if (!to.film) return go(to.rest, 900);
    if (here === 0 && next === 1) return go(to.rest, 6600);
    cut.classList.add("on");
    cutting = window.setTimeout(() => {
      cutting = 0;
      jump(to.start);
      at = -1;
      if (next === 0) opened = 0;
      else go(to.rest, clamp(((to.rest - to.start) / innerHeight) * 1200, 900, 4800));
      cut.classList.remove("on");
      if (next === 0) section = -1;
    }, 240);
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
    if (cutting) return;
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
  for (const name of ["wheel", "touchstart"]) addEventListener(name, (event) => { if (!(event.target as Element).closest?.(".f-nav")) stop(); }, { passive: true });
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
    if (pointer.held && current === "ring") ring?.drag(event.clientX - lastX);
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
    stop();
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
    } else slideTo(row.landing());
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
    if (glide) {
      const k = clamp((now - glide.start) / glide.time, 0, 1), { from, to } = glide;
      jump(from + (to - from) * (glide.time > 2500 ? (1 - Math.cos(k * Math.PI)) / 2 : k < 0.5 ? 4 * k ** 3 : 1 - (2 - 2 * k) ** 3 / 2));
      if (k === 1) { glide = null; section = -1; }
    }
    buttons();
    const passed = Math.min(0.05, (now - last) / 1000), screen = innerHeight, target = clamp(-stage.getBoundingClientRect().top / screen, 0, total + 1);
    last = now;
    if (current !== "hall" || target >= total + 0.999) hall?.trailers.rest();
    if (target >= total + 0.999) return; // scrolled past: the page below is plain HTML
    clock += passed;
    opened += passed;
    // Follows the scroll softly, whatever the wheel does.
    at = at < 0 ? target : at + (target - at) * (1 - Math.exp(-passed * (pointer.held ? 24 : 9)));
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
      canvas.style.opacity = fade.toFixed(3);
      write(words, part.name);
      heading.textContent = part.heading;
      heading.style.opacity = String(part.heading ? (index === 0 ? smooth(0.12, 0.2, t) : smooth(edge * 0.5, edge * 1.5, t)) * (1 - smooth(1 - edge, 1, t)) : 0);
    }
    title.draw(opened, titleOut);
    intro.style.opacity = String(smooth(1.2, 1.9, opened) * (1 - smooth(0.02, 0.22, titleOut)));
    hint.style.opacity = intro.style.opacity;
    if (dial && discs) discs.dial(flat.getContext("2d")!, view, dial);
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
