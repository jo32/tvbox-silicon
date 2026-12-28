// Each thing in the store on its own, cut out, for where ThreeRT isn't: Apple TV and the row in Settings;
// and the whole stage filmed for Apple TV.
// Scripts/store-stills.mjs opens this in Chrome and keeps the pictures.
import { pass } from "three/tsl";
import { CanvasTexture, RenderPipeline, WebGPURenderer } from "three/webgpu";
import { art } from "./art";
import { crisp } from "./shirt";
import { KINDS, Shop, cardFace } from "./shop";

async function stills() {
  const renderer = new WebGPURenderer({ antialias: true, alpha: true, forceWebGL: true });
  await renderer.init();
  renderer.setPixelRatio(1); renderer.setSize(1000, 1000); renderer.setClearColor(0, 0);
  const made: Record<string, string> = {};
  for (const [index, kind] of KINDS.entries()) {
    const shop = new Shop(await art(), crisp(new CanvasTexture(cardFace()), false), () => {}, true);
    // Only the middle, where the things are: StorePictures (App/StoreView.swift) knows where the hook ends up.
    shop.camera.setViewOffset(1850, 1850, 425, 260, 1000, 1000);
    shop.resize(1000, 1000);
    shop.start(index, true);
    for (let i = 0; i < 240; i++) shop.update(1 / 60);
    shop.only(index);
    await renderer.renderAsync(shop.scene, shop.camera); await new Promise((r) => setTimeout(r, 400));
    await renderer.renderAsync(shop.scene, shop.camera);
    made[kind] = renderer.domElement.toDataURL("image/png");
  }
  return made;
}

// The whole stage for Apple TV, one move after another, 60 pictures a second. App/StoreView.swift (FilmedStage) plays the one it
// needs and stops at its end, so their lengths and order are known there too.
const MOVES: [frames: number, move: (shop: Shop) => void][] = [
  [150, (s) => s.go(1)], [120, (s) => (s.turned = true)], [120, (s) => (s.turned = false)],
  [150, (s) => s.go(2)], [120, (s) => (s.turned = true)], [120, (s) => (s.turned = false)],
  [150, (s) => s.go(1)], [150, (s) => s.go(0)],
];
const WIDE = 2560, HIGH = 1440;
async function* film() {
  const renderer = new WebGPURenderer({ antialias: false, forceWebGL: true });
  await renderer.init();
  renderer.setPixelRatio(1); renderer.setSize(WIDE, HIGH);
  const shop = new Shop(await art(), crisp(new CanvasTexture(cardFace()), false), () => {});
  shop.resize(WIDE, HIGH);
  const pipeline = new RenderPipeline(renderer);
  pipeline.outputNode = pass(shop.scene, shop.camera, { samples: 4 });
  shop.start(0, true);
  for (let i = 0; i < 240; i++) shop.update(1 / 60);
  pipeline.render(); await new Promise((r) => setTimeout(r, 600));
  for (const [frames, move] of MOVES) {
    move(shop);
    for (let i = 0; i < frames; i++) { pipeline.render(); yield renderer.domElement.toDataURL("image/jpeg", 0.97); shop.update(1 / 60); }
  }
}
let reel: AsyncGenerator<string> | null = null;
const more = async () => { reel ??= film(); const some: string[] = []; while (some.length < 10) { const next = await reel.next(); if (next.done) break; some.push(next.value); } return some; };
Object.assign(globalThis, { more });
stills().then((made) => Object.assign(globalThis, { made }), (problem) => Object.assign(globalThis, { made: { problem: `${problem.stack}` } }));
