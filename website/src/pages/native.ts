// A page of the iPhone and iPad app (Watch Now, Explore) drawn in 3D by a layout project's own script
// (ScriptAssets/layouts/guide.md). ThreeRT runs it, App/PageScene.swift is the other side. The script gets a scene, a camera and
// what the page shows; it reaches the app only through `page`, and the network not at all: pictures come from the app,
// which gives only the ones it named itself.
import * as THREE from "three/webgpu";
import * as TSL from "three/tsl";
import * as RoomEnvironment from "three/addons/environments/RoomEnvironment.js";
import * as RoundedBoxGeometry from "three/addons/geometries/RoundedBoxGeometry.js";
import * as BloomNode from "three/addons/tsl/display/BloomNode.js";
import * as BufferGeometryUtils from "three/addons/utils/BufferGeometryUtils.js";
import { prepareMaterials } from "threert/materials";
import { allow, link } from "./link";

// Scripts by people nobody knows run here: code made from text would get around the names link.ts hides and its count.
for (const kind of [function () {}, async function () {}, function* () {}, async function* () {}])
  Object.defineProperty(Object.getPrototypeOf(kind), "constructor", { value: () => { throw new Error("Code can't be made from text here"); } });
(globalThis as { eval?: unknown }).eval = undefined;

type Place = { top: number; bottom: number; left: number; right: number };
type Look = { dark: boolean; still: boolean; safe: Place };
type Kept = { x: number; y: number; rails?: Record<string, number>; saved: Record<string, unknown> };
type Open = Look & { files: Record<string, string>; entry: string; data: unknown; kept?: Kept };
type Event = { type: "film"; open?: Open; data?: unknown; look?: Look; down?: [number, number]; move?: [number, number]; up?: boolean; cancel?: boolean; press?: number; turn?: [number, number]; answer?: { id: number; value?: unknown; error?: string } };
type Made = { update?: (seconds: number) => boolean | void; data?: (data: unknown) => void; resize?: (width: number, height: number) => void };
type Target = { id: number; object: THREE.Object3D; action: () => void; label: () => string };

const host = globalThis as unknown as { __shellEvent: (event: Event) => void; __androidPost: (message: string) => void };
const post = host.__androidPost.bind(host), say = (message: object) => post(JSON.stringify({ type: "page", ...message }));
const clamp = (value: number, low: number, high: number) => Math.min(high, Math.max(low, value));
const words = (problem: unknown) => problem instanceof Error ? problem.message : String(problem);

/** Along one side: follows the finger, runs on when let go, and springs back from past its ends. In points. */
class Scroll {
  at = 0; max = 0; speed = 0; held = false;
  /** Stops only at multiples of this. */
  step = 0;
  /** How many steps a throw may carry it. */
  far = 1;
  /** Or it stops at these places, in order; `seconds` is how long the way there from the one before takes. */
  stops: (number | { at: number; seconds?: number })[] = [];
  private goal: number | null = null; private rate = 12; private from = 0; private aim: number | null = null;
  private glide: { from: number; to: number; time: number; passed: number } | null = null;
  hold() { this.held = true; this.from = this.at; this.aim = this.glide?.to ?? null; this.glide = this.goal = null; }
  private stop(moved: number) {
    const stops = this.stops.map((one) => typeof one === "number" ? { at: one, seconds: undefined } : one), here = this.at;
    const nearest = stops.reduce((a, b) => Math.abs(b.at - here) < Math.abs(a.at - here) ? b : a), way = Math.abs(this.speed) > 250 ? Math.sign(this.speed) : Math.abs(moved) > 60 ? Math.sign(moved) : 0;
    // Swiped on during a long way: there sooner, instead of leaving it out.
    const aim = this.aim, hurry = aim !== null && way !== 0 && (aim - here) * way > innerHeight * 1.2, base = aim ?? this.from;
    let next = hurry ? { at: aim, seconds: undefined } : !way ? (aim === null ? nearest : { at: aim, seconds: undefined }) : (way > 0 ? stops.find((one) => one.at > base + 8) : stops.findLast((one) => one.at < base - 8)) ?? nearest;
    if (way && (nearest.at - next.at) * way > 0) next = nearest;
    this.to(next.at, false, way > 0 && !hurry ? next.seconds : undefined);
  }
  drag(by: number, passed: number) {
    const past = this.at < 0 || this.at > this.max;
    this.at -= past ? by * 0.45 : by;
    if (passed > 0) this.speed += (-by / passed - this.speed) * 0.5;
    this.goal = null;
  }
  let() {
    this.held = false; this.rate = 12;
    if (this.stops.length) return this.stop(this.at - this.from);
    if (this.step <= 0) return;
    // One at a time, as pages are turned: a short pull is enough, however slow.
    const moved = this.at - this.from;
    if (this.far === 1 && Math.abs(moved) > Math.min(44, this.step * 0.2) && this.speed * moved >= 0) {
      this.goal = clamp((Math.round(this.from / this.step) + Math.sign(moved)) * this.step, 0, this.max);
      if (Math.abs(this.at - this.from) > this.step) this.goal = clamp(Math.round(this.at / this.step) * this.step, 0, this.max);
      return;
    }
    const most = this.step * this.far, thrown = clamp(this.speed * (this.far > 1 ? 0.45 : 0.25), -most, most);
    this.goal = clamp(Math.round((this.at + thrown) / this.step) * this.step, 0, this.max);
    // Slows down onto it from the finger's own speed.
    if (this.far > 1) this.rate = clamp(Math.abs(this.speed) / Math.max(1, Math.abs(this.goal - this.at)), 3, 12);
  }
  to(at: number, jump = false, seconds?: number) {
    const end = clamp(at, 0, this.max);
    this.glide = null; this.goal = null; this.rate = 12;
    if (jump || look.still) { this.at = end; this.speed = 0; }
    else if (seconds || this.stops.length) this.glide = { from: this.at, to: end, time: seconds || clamp(0.42 + (Math.abs(end - this.at) / innerHeight) * 0.52, 0.42, 2.4), passed: 0 };
    else this.goal = end;
    wake();
  }
  /** Whether it still moves. */
  run(passed: number): boolean {
    if (this.held) return true;
    if (this.glide) {
      const { from, to, time } = this.glide, k = clamp((this.glide.passed += passed) / time, 0, 1), before = this.at;
      this.at = from + (to - from) * (time > 2.5 ? (1 - Math.cos(k * Math.PI)) / 2 : 1 - (1 - k) ** 3);
      this.speed = k < 1 ? (this.at - before) / passed : 0;
      if (k === 1) this.glide = null;
      return true;
    }
    const end = this.goal ?? (this.at < 0 ? 0 : this.at > this.max ? this.max : null);
    if (end !== null) {
      // A spring that doesn't swing.
      const away = this.at - end, rate = this.goal === null ? 12 : this.rate, push = this.speed + rate * away, less = Math.exp(-rate * passed);
      this.at = end + (away + push * passed) * less;
      this.speed = (this.speed - rate * push * passed) * less;
      if (Math.abs(this.at - end) < 0.2 && Math.abs(this.speed) < 4) { this.at = end; this.speed = 0; this.goal = null; return false; }
      return true;
    }
    if (Math.abs(this.speed) < 6) { this.speed = 0; return false; }
    this.at += this.speed * passed;
    this.speed *= Math.exp(-2.1 * passed);
    return true;
  }
}

let renderer: THREE.WebGPURenderer, made: Made | null = null, awake = 3, last = 0, broken = false, told = true;
const scene = new THREE.Scene(), camera = new THREE.PerspectiveCamera(50, 1, 0.1, 5000), x = new Scroll(), y = new Scroll();
const targets: Target[] = [], waiting = new Map<number, [(value: unknown) => void, (problem: Error) => void]>(), pictures = new Map<string, Promise<THREE.Texture>>();
let asks = 0, ids = 0, look: Look = { dark: true, still: false, safe: { top: 0, bottom: 0, left: 0, right: 0 } }, shown: unknown = null;
function wake() { awake = Math.max(awake, 3); }
function fail(problem: unknown) { if (broken) return; broken = true; post(JSON.stringify({ type: "error", message: words(problem) })); }

const loader = new THREE.TextureLoader();
function sharp<T extends THREE.Texture>(texture: T): T {
  texture.colorSpace = THREE.SRGBColorSpace; texture.minFilter = THREE.LinearMipmapLinearFilter; texture.magFilter = THREE.LinearFilter; texture.anisotropy = 4;
  return texture;
}
const where = (address: string) => /^https?:/.test(address) ? address : `https://layout.local/${String(address).replace(/^\.?\//, "")}`;
/** A cover or another picture the app named, or a picture of the project (`./shelf.webp`). */
function image(address: string): Promise<THREE.Texture> {
  const url = where(address);
  let found = pictures.get(url);
  if (!found) {
    if (pictures.size >= 300) throw new Error("A page can have 300 pictures at a time; let go of some with page.drop(address)");
    found = new Promise((done, not) => loader.load(url, (texture) => { sharp(texture); wake(); done(texture); }, undefined, () => { pictures.delete(url); not(new Error(`No picture: ${address}`)); }));
    pictures.set(url, found);
  }
  return found;
}
function drop(address: string) {
  const url = where(address);
  pictures.get(url)?.then((texture) => texture.dispose(), () => {});
  pictures.delete(url);
}
/** Words as a flat shape, in points. `width`: where lines break, `lines`: how many at most. */
function text(value: string, { size = 17, weight = 600, color = "#fff", width = 0, lines = 1, align = "left" }: { size?: number; weight?: number; color?: string; width?: number; lines?: number; align?: "left" | "center" | "right" } = {}) {
  const sharpness = Math.min(3, devicePixelRatio), font = `${weight} ${size}px -apple-system, "PingFang SC", "Hiragino Sans", "Apple SD Gothic Neo", sans-serif`;
  const canvas = document.createElement("canvas"), c = canvas.getContext("2d")!;
  c.font = font;
  const rows: string[] = [];
  let line = "";
  // Between words, or between any two characters of a language without spaces.
  for (const part of String(value).slice(0, 2000).match(/\n|[\u2e80-\u9fff\uac00-\ud7af\uf900-\ufaff\uff00-\uffef]|[^\s\u2e80-\u9fff\uac00-\ud7af\uf900-\ufaff\uff00-\uffef]+|[^\S\n]+/g) ?? []) {
    if (part === "\n" || (width && line && c.measureText(line + part).width > width)) { rows.push(line.trimEnd()); line = part.trim(); } else line += part;
  }
  rows.push(line);
  if (rows.length > lines) {
    // The last line goes on to the edge, within a word if need be.
    const [last, next] = rows.slice(lines - 1);
    rows.length = lines;
    rows[lines - 1] = `${last}${/[\u2e80-\uffef]$/.test(last) ? "" : " "}${next}\u2026`;
  }
  if (width) for (const [i, row] of rows.entries()) { let cut = [...row]; while (cut.length > 1 && c.measureText(cut.join("")).width > width) cut = [...cut.slice(0, -2), "\u2026"]; rows[i] = cut.join(""); }
  const wide = Math.max(1, Math.ceil(width || Math.max(...rows.map((row) => c.measureText(row).width)))), step = Math.ceil(size * 1.28), tall = step * rows.length;
  canvas.width = Math.min(4096, wide * sharpness); canvas.height = Math.min(4096, tall * sharpness);
  const d = canvas.getContext("2d")!;
  d.scale(sharpness, sharpness);
  d.font = font; d.fillStyle = color; d.textBaseline = "middle"; d.textAlign = align;
  rows.forEach((row, i) => d.fillText(row, align === "left" ? 0 : align === "right" ? wide : wide / 2, step * (i + 0.5)));
  const mesh = new THREE.Mesh(new THREE.PlaneGeometry(wide, tall), new THREE.MeshBasicMaterial({ map: sharp(new THREE.CanvasTexture(canvas)), transparent: true, depthWrite: false }));
  mesh.userData.width = wide; mesh.userData.height = tall;
  return mesh;
}
/** A scene of the script's own under `page.scene`, with its camera, and `finish`: what its picture goes through (bloom, grain, a
 * lens), as a TSL node made from the picture's. Without one it is toned as film is. */
type Stage = { scene: THREE.Scene; camera: THREE.Camera; pipeline: THREE.RenderPipeline; warm: () => Promise<unknown> };
const fade = TSL.uniform(1), stages = new Set<Stage>();
let staged: Stage | null = null, over: ReturnType<typeof TSL.pass> | null = null;
function stage(under: THREE.Scene, eye: THREE.Camera, finish: (picture: any) => any = (picture) => TSL.renderOutput(picture, THREE.ACESFilmicToneMapping).rgb): Stage {
  if (stages.size >= 8) throw new Error("A page can have 8 stages; let go of one with page.show(null) and stage.dispose()");
  const pipeline = new THREE.RenderPipeline(renderer), picture = TSL.pass(under, eye, { samples: 4 });
  pipeline.outputColorTransform = false;
  // `page.scene` lies over it: drawn apart on nothing, as a second `render` would begin with an empty picture.
  const words = (over ??= TSL.pass(scene, camera, { samples: 4 })).getTextureNode(), flat = TSL.renderOutput(TSL.vec4(words.rgb.div(TSL.max(words.a, 0.001)), 1), THREE.NoToneMapping).rgb;
  pipeline.outputNode = TSL.vec4(TSL.mix(finish(picture.getTextureNode()).mul(fade), flat, words.a), 1);
  const made = { scene: under, camera: eye, pipeline, warm: () => picture.compileAsync(renderer), dispose() { stages.delete(made); if (staged === made) staged = null; picture.dispose(); pipeline.dispose(); } };
  stages.add(made);
  return made;
}
/** Which stage is drawn under `page.scene`, and how bright (0-1). */
function show(one: Stage | null, light = 1) { staged = one; fade.value = light; }
/** Something to draw on in two dimensions, and that as a picture for a shape. */
function canvas(width: number, height: number) {
  const made = document.createElement("canvas");
  made.width = clamp(Math.round(width), 1, 4096); made.height = clamp(Math.round(height), 1, 4096);
  return made;
}
function draw() {
  if (!staged) return renderer.render(scene, camera);
  const { background } = scene;
  scene.background = null;
  staged.pipeline.render();
  scene.background = background;
}
/** Lets go of a shape's memory, with everything in it but the covers, which `drop` lets go of. */
function remove(object: THREE.Object3D) {
  object.removeFromParent();
  object.traverse((one) => {
    const mesh = one as THREE.Mesh;
    mesh.geometry?.dispose();
    for (const material of [mesh.material].flat().filter(Boolean)) { const map = (material as THREE.MeshBasicMaterial).map; if (map instanceof THREE.CanvasTexture) map.dispose(); material.dispose(); }
    const at = targets.findIndex((target) => target.object === one);
    if (at >= 0) targets.splice(at, 1);
  });
  wake();
}
function ask(name: string, options: object = {}): Promise<unknown> {
  if (waiting.size >= 20) return Promise.reject(new Error("Too many questions at once: 20 at most"));
  const id = ++asks;
  return new Promise((done, not) => { waiting.set(id, [done, not]); say({ ask: id, name: String(name), options }); });
}

/** Rows that scroll sideways by themselves. `hit` says whether a finger at that place is on it. The same key gives the same row. */
const rails = new Map<string, Scroll & { hit: (x: number, y: number) => boolean }>();
let left: Record<string, number> = {}, pressed: THREE.Object3D | null = null;
function rail(key: string, hit: (x: number, y: number) => boolean) {
  let found = rails.get(key);
  if (!found) {
    if (rails.size >= 100) throw new Error("A page can have 100 rails");
    found = Object.assign(new Scroll(), { hit, at: Number(left[key]) || 0 });
    rails.set(key, found);
  }
  found.hit = hit;
  return found;
}
const across = (px: number, py: number): Scroll => [...rails.values()].find((one) => one.max > 0 && one.hit(px, py)) ?? (x.max > 0 ? x : y);

const page = {
  scene, camera, image, drop, text, remove, wake, scroll: y, slide: x, rail, stage, show, canvas,
  texture: (from: HTMLCanvasElement) => sharp(new THREE.CanvasTexture(from)),
  /** Soft light from all around, for what shines: `scene.environment = page.room(0.03)`. */
  room(blur = 0.03) { const maker = new THREE.PMREMGenerator(renderer), made = maker.fromScene(new RoomEnvironment.RoomEnvironment(), blur).texture; maker.dispose(); return made; },
  /** A data question of the guide's list: `await page.fetch("explore.list", { list: "trending", page: 2 })`. */
  fetch: ask,
  /** Opens what an item of the data stands for, or a page of the app by name. */
  open: (item: { id?: string } | string) => { keep(); say({ open: typeof item === "string" ? item : item?.id ?? "" }); },
  haptic: () => say({ haptic: true }),
  /** `label` is what VoiceOver says; without one it can't be found by those who don't see it. */
  onTap(object: THREE.Object3D, action: () => void, { label = "" }: { label?: string | (() => string) } = {}) {
    if (typeof action !== "function") throw new TypeError("onTap needs a function");
    targets.push({ id: ++ids, object, action, label: () => String((typeof label === "function" ? label() : label) ?? "") }); told = false;
    return object;
  },
  /** The script's own notes, as JSON: they are there again when the page is, as `scroll` and `slide` are. */
  saved: {} as Record<string, unknown>,
  /** What a finger is on, until it moves or leaves. */
  get pressed() { return pressed; },
  get data() { return shown; }, get width() { return innerWidth; }, get height() { return innerHeight; },
  get dark() { return look.dark; }, get still() { return look.still; }, get safe() { return look.safe; },
};

/** One unit is one point at z = 0, from the top left corner; y goes down as -y. A script can move the camera as it likes. */
function frame() {
  const w = innerWidth, h = innerHeight;
  renderer.setPixelRatio(devicePixelRatio); renderer.setSize(w, h);
  camera.aspect = w / h; camera.position.set(w / 2, -h / 2, h / 2 / Math.tan((camera.fov * Math.PI) / 360));
  camera.near = 1; camera.far = h * 12; camera.updateProjectionMatrix();
}

const ray = new THREE.Raycaster(), spot = new THREE.Vector2();
function under(px: number, py: number): Target | undefined {
  spot.set((px / innerWidth) * 2 - 1, 1 - (py / innerHeight) * 2);
  ray.setFromCamera(spot, camera);
  for (const hit of ray.intersectObjects(targets.map((target) => target.object), true)) {
    let one: THREE.Object3D | null = hit.object, seen = true, found: Target | undefined;
    for (; one; one = one.parent) { seen &&= one.visible; found ??= targets.find((target) => target.object === one); }
    if (seen && found) return found;
  }
}
/** Where what can be tapped is, for VoiceOver, once the page stands still. */
function tell() {
  told = true;
  const box = new THREE.Box3(), corner = new THREE.Vector3(), list: object[] = [];
  for (const { id, object, label } of targets) {
    const words = object.visible ? label() : "";
    if (!words) continue;
    box.setFromObject(object);
    let l = Infinity, t = Infinity, r = -Infinity, b = -Infinity;
    for (let i = 0; i < 8; i++) {
      corner.set(i & 1 ? box.max.x : box.min.x, i & 2 ? box.max.y : box.min.y, i & 4 ? box.max.z : box.min.z).project(camera);
      const px = ((corner.x + 1) / 2) * innerWidth, py = ((1 - corner.y) / 2) * innerHeight;
      l = Math.min(l, px); r = Math.max(r, px); t = Math.min(t, py); b = Math.max(b, py);
    }
    if (r > 0 && b > 0 && l < innerWidth && t < innerHeight) list.push({ id, label: words.slice(0, 200), frame: [l, t, r - l, b - t].map(Math.round) });
    if (list.length >= 80) break;
  }
  say({ targets: list });
  keep();
}
/** How the page is left, for when it comes back; and whether it is a dark one, for the buttons over it. */
let kept = "", keptAt = 0;
function keep() {
  const saved = JSON.stringify(page.saved) ?? "{}", color = scene.background as THREE.Color | null, light = color?.isColor ? 0.2126 * color.r + 0.7152 * color.g + 0.0722 * color.b : null;
  const now = { kept: { x: x.at, y: y.at, rails: Object.fromEntries([...rails].filter(([, one]) => one.at > 0).map(([key, one]) => [key, Math.round(one.at)])), saved: saved.length < 20000 ? JSON.parse(saved) : {} }, night: light === null ? null : light < 0.18 }, words = JSON.stringify(now);
  keptAt = performance.now();
  if (words !== kept) { kept = words; say(now); }
}

async function open(event: Open) {
  look = event; shown = event.data;
  renderer = new THREE.WebGPURenderer({ antialias: true });
  // Shaders written for browsers are put in ThreeRT's terms.
  prepareMaterials(renderer, null);
  await renderer.init();
  renderer.shadowMap.enabled = true;
  renderer.setClearColor(0x000000, 0);
  frame();
  const log = (kind: string) => (...list: unknown[]) => say({ log: `${kind}: ${list.map((one) => { try { return typeof one === "string" ? one : JSON.stringify(one) ?? String(one); } catch { return String(one); } }).join(" ").slice(0, 500)}` });
  allow(true);
  const module = link(event.files, event.entry, {
    three: THREE, "three/webgpu": THREE, "three/tsl": TSL,
    "three/addons/environments/RoomEnvironment.js": RoomEnvironment, "three/addons/geometries/RoundedBoxGeometry.js": RoundedBoxGeometry,
    "three/addons/tsl/display/BloomNode.js": BloomNode, "three/addons/utils/BufferGeometryUtils.js": BufferGeometryUtils,
  }, { log: log("log"), info: log("log"), debug: log("log"), warn: log("warn"), error: log("error") });
  if (typeof module.default !== "function") throw new Error(`${event.entry} needs \`export default (page) => ({ update(seconds) { … } })\``);
  allow(true);
  missed = false;
  // The page starts anew when it comes back from another: as it was left.
  if (event.kept) { page.saved = event.kept.saved; left = event.kept.rails ?? {}; }
  made = ((await module.default(page)) ?? {}) as Made;
  if (event.kept) { x.at = clamp(event.kept.x, 0, x.max); y.at = clamp(event.kept.y, 0, y.max); }
  if (missed) { allow(true); made.data?.(shown); }
  await renderer.compileAsync(scene, camera);
  addEventListener("resize", () => { try { frame(); allow(true); made?.resize?.(innerWidth, innerHeight); wake(); } catch (problem) { fail(problem); } });
  requestAnimationFrame(tick);
}
let first = true, missed = false;
function tick(now: number) {
  if (broken) return;
  requestAnimationFrame(tick);
  // At rest nothing is worked out or drawn.
  if (awake <= 0) { last = 0; if (!told) tell(); return; }
  const passed = last ? Math.min(0.05, (now - last) / 1000) : 1 / 60;
  last = now; awake--; told = false;
  try {
    const moves = [x, y, ...rails.values()].map((one) => one.run(passed)).some(Boolean);
    allow();
    if (made?.update?.(passed) === true || moves) wake();
    draw();
    if (first) { first = false; post(JSON.stringify({ type: "film", ready: true })); }
    // A page that sways never rests.
    if (now - keptAt > 1000) keep();
  } catch (problem) { fail(problem); }
}

// A finger: a tap, or a scroll along the way it first went.
let touch: { x: number; y: number; px: number; py: number; at: number; way: Scroll | null; sideways: boolean; moved: boolean; caught: boolean } | null = null;
function act(target: Target | undefined) { if (!target) return; allow(true); target.action(); wake(); }
host.__shellEvent = (event) => {
  if (event.type !== "film") return;
  if (event.open) { open(event.open).catch(fail); return; }
  // While the script starts: what it finds when it asks, and what it is told once it is there.
  if (!made || broken) { if (event.data !== undefined) { shown = event.data; missed = true; } if (event.look) { look = event.look; missed = true; } return; }
  try {
    const now = performance.now();
    if (event.look) { look = event.look; allow(true); made.data?.(shown); }
    if (event.data !== undefined) { shown = event.data; allow(true); made.data?.(shown); }
    if (event.answer) { const { id, value, error } = event.answer, one = waiting.get(id); waiting.delete(id); allow(true); if (error === undefined) one?.[0](value); else one?.[1](new Error(error)); }
    if (event.down) {
      const [px, py] = event.down, all = [x, y, ...rails.values()], caught = all.some((one) => Math.abs(one.speed) > 40);
      for (const one of all) one.speed = 0;
      pressed = caught ? null : under(px, py)?.object ?? null;
      touch = { x: px, y: py, px, py, at: now, way: null, sideways: false, moved: false, caught };
    }
    if (event.move && touch) {
      const [px, py] = event.move, dx = px - touch.x, dy = py - touch.y;
      if (!touch.moved && Math.hypot(dx, dy) > 8) { touch.moved = true; pressed = null; touch.way = Math.abs(dx) > Math.abs(dy) ? across(touch.x, touch.y) : y.max > 0 ? y : null; touch.sideways = touch.way !== y; touch.way?.hold(); }
      if (touch.moved) touch.way?.drag(touch.sideways ? px - touch.px : py - touch.py, (now - touch.at) / 1000);
      touch.px = px; touch.py = py; touch.at = now;
    }
    if ((event.up || event.cancel) && touch) {
      const ended = touch;
      touch = pressed = null;
      // A finger that rested before it left throws nothing.
      if (ended.way) { if (now - ended.at > 80) ended.way.speed = 0; ended.way.let(); }
      else if (!event.cancel && !ended.moved && !ended.caught) act(under(ended.x, ended.y));
    }
    // VoiceOver's three fingers: most of a screen on, or along the row in the middle.
    if (event.turn) {
      const [dx, dy] = event.turn;
      if (dy) y.to(y.at + dy * innerHeight * 0.7);
      const row = dx ? across(innerWidth / 2, innerHeight / 2) : y;
      if (row !== y) row.to(row.at + dx * innerWidth * 0.8);
    }
    if (event.press !== undefined) act(targets.find((target) => target.id === event.press));
    wake();
  } catch (problem) { fail(problem); }
};
