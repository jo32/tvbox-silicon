// The store's stage in the iPhone and iPad app (App/StoreView.swift), drawn by ThreeRT. The app has the words, the
// buttons and the fingers; it sends them here, and hears back which thing is in front. Built into the app by
// Scripts/build-apple-threert.sh. The shirt's real art goes into art.ts.
import { pass } from "three/tsl";
import { RenderPipeline, WebGPURenderer } from "three/webgpu";
import { standIn } from "./art";
import { Shop, cardFace, printed } from "./shop";

type Event = { type: "film"; open?: { index: number; still: boolean }; down?: [number, number]; move?: [number, number]; up?: boolean; go?: number; turn?: boolean; close?: boolean };
const host = globalThis as unknown as { __shellEvent: (event: Event) => void; __androidPost: (message: string) => void };
const say = (message: object) => host.__androidPost(JSON.stringify(message));
let shop: Shop | null = null, awake = true, last = 0;

async function open({ index, still }: { index: number; still: boolean }) {
  const renderer = new WebGPURenderer({ antialias: false });
  await renderer.init();
  const made = new Shop({ front: printed(standIn(false)), back: printed(standIn(true)), colour: "#f7f5f0" }, printed(cardFace(), false), tell);
  const pipeline = new RenderPipeline(renderer), picture = pass(made.scene, made.camera, { samples: 4 });
  pipeline.outputNode = picture;
  const resize = () => { renderer.setPixelRatio(devicePixelRatio); renderer.setSize(innerWidth, innerHeight); made.resize(innerWidth, innerHeight); awake = true; };
  resize();
  addEventListener("resize", resize);
  // Every shader before anything shows.
  await picture.compileAsync(renderer);
  shop = made;
  made.start(index, still);
  const tick = (now: number) => {
    requestAnimationFrame(tick);
    // At rest nothing is drawn.
    if (!awake) { last = 0; return; }
    awake = made.update(last ? (now - last) / 1000 : 1 / 60);
    last = now;
    pipeline.render();
  };
  requestAnimationFrame(tick);
  say({ type: "film", ready: true });
}
function tell() { if (shop) say({ type: "store", index: shop.index, turned: shop.turned, close: shop.close > 0 }); }

host.__shellEvent = (event) => {
  if (event.open) open(event.open).catch((problem: Error) => say({ type: "error", message: `${problem} ${problem.stack}` }));
  if (!shop) return;
  if (event.down) shop.down(...event.down);
  if (event.move) shop.move(...event.move);
  if (event.up) shop.up();
  if (event.go !== undefined) shop.go(event.go);
  if (event.turn !== undefined) shop.turned = event.turn;
  if (event.close !== undefined) shop.close = event.close ? 1 : 0;
  awake = true;
};
