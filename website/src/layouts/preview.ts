// A layout's music player, running in a browser: the page of a shared layout (worker/layout.ts) has it in a phone. The scripts are the
// ones the app runs, by people nobody knows, so worker/layout.ts serves this in a frame with an origin of its own and no network; what
// the app would do for them is done here, with a few songs (songs.ts) and no sound.
import { canvas, listen } from "./host";
import * as THREE from "three/webgpu";
import "../pages/native";
import { allow, link } from "../pages/link";
import "../../../Sources/TVCore/ScriptAssets/player/prelude.js";
import { icon } from "./icons";
import { cover, LINES, SONGS } from "./songs";
import { make, press, square, view, type Made, type Node } from "./views";

type Answer = { view: unknown; commands: { name: string; value?: number; text?: string }[]; asks: { key: string }[]; run: number };
type Layout = { use: (module: object) => void; page: (data: object) => Answer; answered: (key: string, value: unknown) => Answer; call: (index: number, value: unknown, run: number) => Answer };
type Given = { files: Record<string, string>; assets: Record<string, string>; words: Record<string, string>; language: string };

const layout = (globalThis as unknown as { __layout: Layout }).__layout, tell = (globalThis as unknown as { __shellEvent: (event: object) => void }).__shellEvent;
const given = JSON.parse(document.getElementById("layout")!.textContent!) as Given, still = matchMedia("(prefers-reduced-motion: reduce)").matches;
const say = (kind: string) => parent.postMessage({ layoutPreview: kind }, "*");
// The app's: the status bar with the grabber under it, and the line at the foot.
const TOP = 97, FOOT = 40;

let index = 0, position = 72, playing = true, panel: string | null = null, order = "", repeats = false, scene = false, saved: Record<string, unknown> = {}, answer: Answer | null = null, room: HTMLElement | null = null, over = false;
const liked = new Set<number>([0]), song = () => SONGS[index];
const follow: (() => void)[] = [];
const ground = make("div", "position:fixed;inset:0;overflow:hidden;background:#000"), board = make("div", `position:fixed;inset:0;box-sizing:border-box;padding:${TOP}px 0 ${FOOT}px;display:grid;grid-template:minmax(0,1fr)/minmax(0,1fr)`);

const COVER = "https://layout.local/__cover/";
function picture(address: string): string {
  const own = address.replace("https://layout.local/", "").replace(/^\.\//, ""), song = /^__cover\/(\d)$/.exec(own);
  return song ? cover(Number(song[1])) : Object.hasOwn(given.assets, own) ? given.assets[own] : "";
}
THREE.DefaultLoadingManager.setURLModifier((url) => url.startsWith("https://layout.local/") ? picture(decodeURIComponent(url)) || "data:," : url);

const row = (at: number, kind: string, current = false) => { const one = SONGS[at]; return { id: `${kind}/${at}`, name: one.name, artist: one.artist, album: one.album, duration: one.duration, poster: COVER + at, read: false, current }; };
const next = () => SONGS.map((_, i) => (index + 1 + i) % SONGS.length).slice(0, -1);
const data = () => ({ language: given.language, song: row(index, "song", true), upNext: next().map((at) => row(at, "next")), playing, busy: false, order, repeats, podcast: false, panel, sideways: false, wide: false });

// MARK: What can be done

function go(at: number) { index = (at + SONGS.length) % SONGS.length; position = 0; playing = true; }
function run(name: string, value?: number, text = "") {
  switch (name) {
    case "playPause": playing = !playing; break;
    case "next": go(index + 1); break;
    case "previous": if (position > 4) position = 0; else go(index - 1); break;
    case "seek": position = Math.min(song().duration, Math.max(0, Number(value) || 0)); break;
    case "shuffle": order = order ? "" : "shuffled"; break;
    case "repeat": repeats = !repeats; break;
    case "show": panel = text === "lyrics" || text === "queue" ? text : null; break;
    case "favorite": if (!liked.delete(index)) liked.add(index); break;
    case "open": case "play": { const at = /\/(\d)$/.exec(text); if (at) go(Number(at[1])); break; }
    case "save": try { saved = { ...saved, ...JSON.parse(text) }; } catch {} break;
    default: return;
  }
  clock();
  refresh();
}

// MARK: The app's own parts

const button = (name: string, size: number, label: string, action: () => void, side = 44): Made => {
  const el = make("button", `display:grid;place-items:center;width:${side}px;height:${side}px`);
  el.append(icon(name, size)); el.setAttribute("aria-label", label); press(el, action);
  return { el, w: false, h: false, solid: true };
};
const time = (seconds: number) => `${Math.floor(seconds / 60)}:${String(Math.floor(seconds % 60)).padStart(2, "0")}`;
const lines = LINES[given.language] ?? LINES.en, line = () => { const { duration } = song(); return Math.min(lines.length * 3 - 1, Math.floor((position / duration) * lines.length * 3)); };
function spread(...list: Made[]): Made { const el = make("div", "display:flex;align-items:center;justify-content:space-evenly"); el.append(...list.map((one) => one.el)); return { el, w: true, h: false }; }

function scrubber(): Made {
  const el = make("div", "padding:8px 0 0;touch-action:none;cursor:pointer"), bar = make("div", "height:6px;border-radius:3px;background:#ffffff40;overflow:hidden"), done = make("div", "height:100%;border-radius:3px;background:#fff");
  const times = make("div", "display:flex;justify-content:space-between;margin-top:6px;font-size:11px;font-weight:500;opacity:.7;font-variant-numeric:tabular-nums"), now = make("span"), left = make("span");
  bar.append(done); times.append(now, left); el.append(bar, times);
  let held: number | null = null;
  const show = () => { const { duration } = song(), at = held ?? position; done.style.width = `${(at / duration) * 100}%`; now.textContent = time(at); left.textContent = `-${time(duration - at)}`; };
  const at = (event: PointerEvent) => { const { left, width } = bar.getBoundingClientRect(); held = Math.min(1, Math.max(0, (event.clientX - left) / width)) * song().duration; show(); };
  el.onpointerdown = (event) => { el.setPointerCapture(event.pointerId); at(event); };
  el.onpointermove = (event) => { if (held !== null) at(event); };
  el.onpointerup = () => { if (held !== null) { position = held; held = null; clock(); show(); } };
  el.onpointercancel = () => { held = null; show(); };
  follow.push(show); show();
  return { el, w: true, h: false };
}
function lyrics(): Made {
  const el = make("div", "overflow-y:auto;min-height:0;mask:linear-gradient(#0000,#000 12%,#000 82%,#0000)"), all = [...lines, ...lines, ...lines];
  el.append(make("div", "height:22%"), ...all.map((text, i) => { const one = make("button", "display:block;text-align:start;width:100%;padding:9px 0;font-size:26px;line-height:1.22;font-weight:700;transition:opacity .3s", text); press(one, () => run("seek", ((i + 0.05) / all.length) * song().duration)); return one; }), make("div", "height:45%"));
  let shown = -1;
  const show = () => {
    const at = line();
    if (at === shown) return;
    const first = shown < 0; shown = at;
    all.forEach((_, i) => { (el.children[i + 1] as HTMLElement).style.opacity = i === at ? "1" : "0.35"; });
    const one = el.children[at + 1] as HTMLElement;
    el.scrollTo({ top: one.offsetTop - el.offsetTop - el.clientHeight * 0.28, behavior: first || still ? "auto" : "smooth" });
  };
  follow.push(show); requestAnimationFrame(show);
  return { el, w: true, h: true };
}
function queue(): Made {
  const el = make("div", "overflow-y:auto;min-height:0");
  for (const at of next()) {
    const one = make("button", "display:flex;width:100%;align-items:center;gap:12px;padding:7px 0;text-align:start"), art = make("img", "width:46px;height:46px;border-radius:8px") as HTMLImageElement, words = make("span", "display:grid;gap:2px");
    art.src = cover(at); art.alt = ""; words.append(make("span", "font-size:16px;font-weight:500", SONGS[at].name), make("span", "font-size:13px;opacity:.6", SONGS[at].artist));
    one.append(art, words); press(one, () => run("open", undefined, `next/${at}`)); el.append(one);
  }
  return { el, w: true, h: true };
}
function artwork(side: number | null): Made {
  const art = make("img", `border-radius:${side && side < 100 ? 8 : 14}px;box-shadow:0 12px 32px #00000059;transition:transform .5s;transform:scale(${side || playing ? 1 : 0.88})`) as HTMLImageElement;
  art.src = cover(index); art.alt = ""; art.draggable = false;
  return square(art, side);
}
function heading(): Made {
  const el = make("div", "display:flex;align-items:center"), words = make("div", "flex:1;min-width:0;display:grid;gap:2px");
  words.append(make("div", "font-size:20px;font-weight:700;white-space:nowrap;overflow:hidden;text-overflow:ellipsis", song().name), make("div", "font-size:18px;opacity:.6;white-space:nowrap;overflow:hidden;text-overflow:ellipsis", song().artist));
  el.append(words, heart(24).el, button("ellipsis", 20, "Menu", () => {}).el);
  return { el, w: true, h: false };
}
const heart = (size: number) => button(liked.has(index) ? "heart.fill" : "heart", size, "Favorite", () => run("favorite"));
const previous = () => button("backward.fill", 30, "Previous", () => run("previous"), 62), forward = () => button("forward.fill", 30, "Next", () => run("next"), 62), play = () => button(playing ? "pause.fill" : "play.fill", 42, playing ? "Pause" : "Play", () => run("playPause"), 72);
const lit = (made: Made, on: boolean) => { if (on) { made.el.style.background = "#fff"; made.el.style.color = "#111"; made.el.style.borderRadius = "50%"; made.el.style.transform = "scale(.82)"; } return made; };
const shuffled = () => lit(button("shuffle", 18, "Shuffle", () => run("shuffle")), !!order), repeated = () => lit(button("repeat", 18, "Repeat", () => run("repeat")), repeats), airplay = () => button("airplayaudio", 19, "AirPlay", () => {});
const options = () => spread(shuffled(), lit(button("quote.bubble", 19, "Lyrics", () => run("show", undefined, panel === "lyrics" ? "" : "lyrics")), panel === "lyrics"), airplay(), lit(button("list.bullet", 18, "Queue", () => run("show", undefined, panel === "queue" ? "" : "queue")), panel === "queue"), repeated());

function part(name: string, o: Record<string, any>): Made | null {
  const side = typeof o.size === "number" ? Math.min(2000, Math.max(10, o.size)) : null;
  switch (name === "Section" ? `section ${o.section}` : name) {
    case "SceneSpace": return { el: room = touched(make("div", "touch-action:none;cursor:grab")), w: true, h: true };
    case "Artwork": return artwork(side);
    case "Heading": return heading();
    case "Scrubber": return scrubber();
    case "Transport": return spread(previous(), play(), forward());
    case "Options": return options();
    case "PlayPause": return play();
    case "Previous": return previous();
    case "Next": return forward();
    case "Shuffle": return shuffled();
    case "Repeat": return repeated();
    case "AirPlay": return airplay();
    case "Favorite": return heart(side ?? 24);
    case "Menu": return button("ellipsis", 20, "Menu", () => {});
    case "Lyrics": return lyrics();
    case "Queue": return queue();
    case "LyricLine": case "section lyrics": {
      const el = make("button", "padding:12px 0;font-size:16px;font-weight:600;opacity:.8"), show = () => { el.textContent = lines[line() % lines.length]; };
      press(el, () => run("show", undefined, "lyrics")); follow.push(show); show();
      const made: Made = { el, w: name !== "LyricLine", h: false };
      return made;
    }
    case "section space": return { el: make("div", "min-height:12px"), w: false, h: true };
    case "section cover": { const el = make("div", "display:grid;padding:0 26px"); el.append(artwork(null).el); return { el, w: true, h: false }; }
    case "section heading": { const made = heading(); made.el.style.padding = "0 26px"; return made; }
    case "section panel": { const made = panel === "queue" ? queue() : lyrics(); made.el.style.padding = "0 26px"; return made; }
    case "section controls": { const el = make("div", "display:grid;gap:22px;padding:14px 26px 0"); el.append(scrubber().el, spread(previous(), play(), forward()).el, options().el); return { el, w: true, h: false }; }
    default: return null;
  }
}

/** A finger in the scene's room is the scene's. */
function touched(el: HTMLElement): HTMLElement {
  const at = (name: string) => (event: PointerEvent) => tell({ type: "film", [name]: name === "up" || name === "cancel" ? true : [event.clientX, event.clientY], time: event.timeStamp });
  let down = false;
  el.onpointerdown = (event) => { down = true; el.setPointerCapture(event.pointerId); at("down")(event); };
  el.onpointermove = (event) => { if (down) at("move")(event); };
  el.onpointerup = (event) => { down = false; at("up")(event); };
  el.onpointercancel = (event) => { down = false; at("cancel")(event); };
  return el;
}

// MARK: Drawing

let sent = "";
function refresh() {
  const now = JSON.stringify(data());
  if (scene && now !== sent) tell({ type: "film", data: JSON.parse(now) });
  sent = now;
  draw(() => layout.page({ ...JSON.parse(now), dark: true, scene, saved }));
}
/** The script's answer on the screen, after what it asked for: what a viewer's own device would know is empty here. */
function draw(ask: () => Answer) {
  if (over) return;
  try {
    allow(true);
    answer = ask();
    for (let i = 0; i < 20 && answer.asks.length; i++) for (const { key } of answer.asks) answer = layout.answered(key, { items: [] });
    follow.length = 0; room = null;
    const tree = JSON.parse(JSON.stringify(answer.view)) as Node, made = view(tree, { part, picture, call }, true);
    if (made) { made.el.style.justifySelf = made.w ? "stretch" : "center"; made.el.style.alignSelf = made.h ? "stretch" : "center"; }
    // What was scrolled or held keeps its place only while the page is the same one; the app's parts are made anew, as they are small.
    board.replaceChildren(...(made ? [made.el] : []));
    if (!scene) backdrop(tree);
    place();
  } catch (problem) { fail(problem); }
}
function call(handler: number, value?: unknown) {
  const { run: of } = answer!;
  draw(() => { const next = layout.call(handler, value, of); queueMicrotask(() => next.commands.forEach((one) => run(one.name, one.value, one.text))); return { ...next, commands: [] }; });
}
function backdrop(tree: Node) {
  const own = tree.m.filter(([name]) => name === "background").map(([, value]) => value.view as Node);
  const layers = own.flatMap((one) => {
    const made = view(one, { part, picture, call });
    if (!made) return [];
    const room = make("div", "position:absolute;inset:0;display:grid;grid-template:minmax(0,1fr)/minmax(0,1fr)");
    made.el.style.justifySelf = made.w ? "stretch" : "center"; made.el.style.alignSelf = made.h ? "stretch" : "center";
    room.append(made.el);
    return [room];
  });
  if (!layers.length) { const art = make("img", "position:absolute;inset:-20%;width:140%;height:140%;object-fit:cover;filter:blur(60px) saturate(1.3) brightness(.55)") as HTMLImageElement; art.src = cover(index); art.alt = ""; layers.push(art); }
  ground.replaceChildren(...layers);
}
let placed = "";
function place() {
  if (!scene || !room) return;
  const { left, top, width, height } = room.getBoundingClientRect(), now = [left, top, width, height];
  if (String(now) !== placed) { placed = String(now); tell({ type: "film", place: now }); }
}
function clock() { if (scene) tell({ type: "film", moment: [position, song().duration] }); follow.forEach((one) => one()); }
function fail(problem: unknown) { if (over) return; over = true; console.error(problem); say("failed"); }

/** The scene is shown once something is on it; one that stays empty leaves the layout's picture on the page. */
function seen() {
  const small = document.createElement("canvas"), c = small.getContext("2d", { willReadFrequently: true })!, from = performance.now();
  small.width = 20; small.height = 40;
  canvas.addEventListener("webglcontextlost", () => fail("The scene was lost"));
  const look = () => {
    if (over || !scene) return;
    c.clearRect(0, 0, 20, 40); c.drawImage(canvas, 0, 0, 20, 40);
    const { data } = c.getImageData(0, 0, 20, 40);
    // Private windows change colors a little.
    for (let i = 4; i < data.length; i++) if (Math.abs(data[i] - data[i % 4]) > 12) { say("ready"); return; }
    if (performance.now() - from > 5000) fail("The scene stayed empty"); else requestAnimationFrame(look);
  };
  // After the scene's own turn in the same frame, while its picture can be read.
  requestAnimationFrame(look);
}

// MARK: Starting

listen((message) => {
  if (message.type === "error") {
    console.warn(message.message);
    // As in the app, the page goes on without its scene.
    if (scene) { scene = false; canvas.remove(); refresh(); say("ready"); }
  } else if (message.type === "film") { place(); seen(); }
  else {
    if (message.ask) tell({ type: "film", answer: { id: message.ask, value: { items: [] } } });
    if (message.run) run(message.run, message.value, message.text);
    if (message.open) run("open", undefined, message.open);
  }
});
try {
  // Out of reach of what makes other people's pages dark: such styles paint every layer, and the scene is under one.
  const own = make("div", "position:fixed;inset:0"), inside = own.attachShadow({ mode: "closed" });
  inside.append((document.getElementById("own") ?? document.querySelector("style")!).cloneNode(true), ground, board, document.querySelector(".bar")!);
  document.body.append(own);
  const entry = JSON.parse(given.files["project.json"]).pages["music-player"], file = typeof entry === "string" ? entry : entry.file, drawn = typeof entry === "string" ? undefined : entry.scene;
  allow(true);
  // Without a scene the app keeps the page off the sides.
  if (!drawn) board.style.paddingInline = "24px";
  layout.use(link(given.files, file, {}, console));
  scene = !!drawn;
  if (scene) { canvas.style.cssText = "position:fixed;inset:0;width:100%;height:100%"; ground.append(canvas); }
  refresh();
  if (scene) { const at = (room as HTMLElement | null)?.getBoundingClientRect(); tell({ type: "film", open: { files: given.files, entry: drawn, data: data(), dark: true, still, safe: { top: TOP, bottom: FOOT, left: 0, right: 0 }, place: at ? [at.left, at.top, at.width, at.height] : undefined, moment: [position, song().duration] } }); }
  else say("ready");
  let last = performance.now(), told = 0;
  setInterval(() => {
    const now = performance.now(), passed = Math.min(1, (now - last) / 1000);
    last = now;
    if (!playing || document.hidden) return;
    position += passed;
    if (position >= song().duration) { if (repeats) position = 0; else { go(index + 1); refresh(); } }
    follow.forEach((one) => one());
    if (scene && now - told > 2000) { told = now; tell({ type: "film", moment: [position, song().duration] }); }
  }, 250);
  addEventListener("resize", place);
} catch (problem) { fail(problem); }
