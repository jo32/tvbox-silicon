// Each thing in the store on its own, cut out, for where ThreeRT isn't: the Mac, Apple TV and the row in Settings.
// Scripts/store-stills.mjs opens this in Chrome and keeps the pictures.
import { CanvasTexture, WebGPURenderer } from "three/webgpu";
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
stills().then((made) => Object.assign(globalThis, { made }), (problem) => Object.assign(globalThis, { made: { problem: `${problem.stack}` } }));
