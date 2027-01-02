// What the scene's side (src/pages/native.ts) finds where the app would be. Its own file, as it has to be there before that one runs.
export const canvas = document.createElement("canvas");
// WebGL everywhere: it is what was seen to work in Safari on an iPhone. And no more dots than the phone on the page shows.
delete (Navigator.prototype as { gpu?: unknown }).gpu;
Object.defineProperty(globalThis, "devicePixelRatio", { value: Math.min(2, devicePixelRatio) });
let hear: (message: any) => void = () => {};
const early: any[] = [];
let heard = false;
export function listen(action: (message: any) => void) { hear = action; heard = true; for (const one of early.splice(0)) action(one); }
Object.assign(globalThis, {
  __sceneCanvas: canvas,
  __androidPost: (text: string) => { const message = JSON.parse(text); if (heard) hear(message); else early.push(message); },
});
