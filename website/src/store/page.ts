// The store's stage on the Mac (App/StoreView.swift), drawn by a web view: ThreeRT is for iPhone and iPad. The app has the
// words and the buttons and sends them here as it does to native.ts; the pointer, the trackpad and the arrow keys are
// this page's own. Built into one file by Scripts/build-store-page.mjs.
import { pass } from "three/tsl";
import { CanvasTexture, RenderPipeline, WebGPURenderer } from "three/webgpu";
import { art } from "./art";
import { crisp } from "./shirt";
import { KINDS, Shop, cardFace } from "./shop";

type Command = { go?: number; turn?: boolean; close?: boolean };
const host = window as unknown as { webkit?: { messageHandlers: { store: { postMessage(message: object): void } } }; store: { open(index: number, still: boolean): void; send(command: Command): void } };
const say = (message: object) => host.webkit?.messageHandlers.store.postMessage(message);
const fail = (problem: unknown) => say({ type: "error", message: `${problem} ${(problem as Error)?.stack ?? ""}` });
let shop: Shop | null = null, renderer: WebGPURenderer, pipeline: RenderPipeline, drawing = false, last = 0, pace = 1 / 60;

function tick(now: number) {
  // WebKit rounds the time to whole milliseconds: what is about the usual gap between frames counts as just that.
  const gap = last ? (now - last) / 1000 : pace;
  pace += (gap - pace) * (Math.abs(gap - pace) < 0.002 ? 0.1 : 0.5);
  const moving = shop!.update(Math.abs(gap - pace) < 0.002 ? pace : gap);
  last = now;
  pipeline.render();
  // At rest nothing runs until something is asked for.
  if (moving) requestAnimationFrame(tick);
  else { drawing = false; last = 0; own()?.stop(); }
}
function wake() { if (shop && !drawing) { drawing = true; own()?.start(); requestAnimationFrame(tick); } }
// three.js has a frame loop of its own, which would go on at rest.
const own = () => (renderer as unknown as { _animation?: { start(): void; stop(): void } })._animation;
const tell = () => { if (shop) say({ type: "store", index: shop.index, turned: shop.turned, close: shop.close > 0 }); };
function resize() {
  if (!shop || !innerWidth || !innerHeight) return;
  // Fine on a screen that isn't Retina as well.
  renderer.setPixelRatio(2);
  renderer.setSize(innerWidth, innerHeight);
  shop.resize(innerWidth, innerHeight);
  wake();
}

async function open(index: number, still: boolean) {
  renderer = new WebGPURenderer({ antialias: false, forceWebGL: true });
  await renderer.init();
  const made = new Shop(await art(), crisp(new CanvasTexture(cardFace()), false), tell);
  // As native.ts draws it.
  const picture = pass(made.scene, made.camera, { samples: 4 });
  pipeline = new RenderPipeline(renderer);
  pipeline.outputNode = picture;
  renderer.setPixelRatio(2);
  renderer.setSize(innerWidth || 1, innerHeight || 1);
  made.resize(innerWidth || 1, innerHeight || 1);
  await picture.compileAsync(renderer);
  document.body.append(renderer.domElement);
  shop = made;
  made.start(index, still);
  resize();
  pointer(renderer.domElement);
  requestAnimationFrame(() => requestAnimationFrame(() => say({ type: "ready" })));
}

function pointer(canvas: HTMLCanvasElement) {
  const at = (e: PointerEvent): [number, number] => [(e.clientX / innerWidth) * 2 - 1, 1 - (e.clientY / innerHeight) * 2];
  let held = false;
  const let_go = () => { if (!held) return; held = false; canvas.style.cursor = ""; shop!.up(); say({ type: "held", on: false }); wake(); };
  canvas.addEventListener("pointerdown", (e) => {
    if (e.button) return;
    held = true;
    canvas.setPointerCapture(e.pointerId);
    canvas.style.cursor = "grabbing";
    shop!.down(...at(e));
    say({ type: "held", on: true });
    wake();
  });
  canvas.addEventListener("pointermove", (e) => { if (held) { shop!.move(...at(e)); wake(); } });
  for (const name of ["pointerup", "pointercancel", "lostpointercapture"] as const) canvas.addEventListener(name, let_go);
  // Two fingers sideways on a trackpad: one thing each time, however long the push rolls on.
  let far = 0, before = 0, gone = false;
  addEventListener("wheel", (e) => {
    e.preventDefault();
    if (e.timeStamp - before > 160) { far = 0; gone = false; }
    before = e.timeStamp;
    if (held || gone || Math.abs(e.deltaX) < Math.abs(e.deltaY)) return;
    far += e.deltaX;
    if (Math.abs(far) > 50) { gone = true; shop!.go(shop!.index + (far > 0 ? 1 : -1)); wake(); }
  }, { passive: false });
  // The page has the keys once it was clicked.
  addEventListener("keydown", (e) => {
    const by = e.key === "ArrowRight" ? 1 : e.key === "ArrowLeft" ? -1 : 0;
    if (!by) return;
    e.preventDefault();
    shop!.go(Math.min(KINDS.length - 1, Math.max(0, shop!.index + by)));
    wake();
  });
}

addEventListener("resize", resize);
addEventListener("contextmenu", (e) => e.preventDefault());
addEventListener("error", (e) => fail(e.error ?? e.message));
addEventListener("unhandledrejection", (e) => fail(e.reason));
host.store = {
  open: (index, still) => { open(index, still).catch(fail); },
  send(command) {
    if (!shop) return;
    if (command.go !== undefined) shop.go(command.go);
    if (command.turn !== undefined) shop.turned = command.turn;
    if (command.close !== undefined) shop.close = command.close ? 1 : 0;
    wake();
  },
};
