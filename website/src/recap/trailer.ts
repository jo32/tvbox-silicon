// The trailers for the cinema's screen: each asked for only once its title is up, muted until the viewer wants sound. Until
// one plays, or where none can, the title's still picture stays. `above`: never drawn with, always laid over the picture,
// as where the app draws that.
import { Color, LinearFilter, Matrix4, type PerspectiveCamera, VideoTexture } from "three";
import { clamp } from "./util";

// `flat`: IMDb lets a page show some of its films but not draw with them; those lie over the canvas, on the screen's place.
interface Reel { video: HTMLVideoElement; texture: VideoTexture | null; flat: HTMLElement | null; live: number }

export class Trailers {
  readonly tint = new Color(1, 1, 1);
  bright = 1; // of the picture now, 0-1, for the light it throws
  sound = false;
  private reels: (Reel | null)[];
  private asked = new Set<number>();
  private up = -1;
  private since = 0;
  private read = 0;
  private small = document.createElement("canvas").getContext("2d", { willReadFrequently: true })!;
  private now = { tint: new Color(1, 1, 1), bright: 1 };

  constructor(private keys: string[], private phone: boolean, private over: HTMLElement, private above = false) {
    this.reels = keys.map(() => null);
    this.small.canvas.width = this.small.canvas.height = 8;
    document.addEventListener("visibilitychange", () => { if (document.hidden) this.rest(); });
  }

  get playing() { return this.up >= 0 && (this.reels[this.up]?.live ?? 0) > 0.5; }

  // Title `i` is on the screen; every frame.
  show(i: number, stills: Color[]) {
    const time = performance.now(), reel = this.reels[i];
    if (i !== this.up) { this.rest(); this.up = i; this.since = time; }
    // Passing by on the way to something else asks for nothing.
    if (time - this.since > 450) { if (!this.asked.has(i)) void this.ask(i); else if (reel?.video.paused) this.play(reel); }
    this.reels.forEach((each) => { if (each && each.video.readyState >= 2 && each.video.currentTime > 0) each.live = Math.min(1, each.live + 0.03); });
    if (reel) reel.video.muted = !this.sound;
    if (reel?.texture && reel.live > 0 && time - this.read > 110) { this.read = time; this.look(reel.video); }
    const goal = reel?.texture && reel.live > 0 ? this.now : { tint: stills[i], bright: 1 };
    this.tint.lerp(goal.tint, 0.09);
    this.bright += (goal.bright - this.bright) * 0.12;
  }

  picture(i: number) { const reel = this.reels[i]; return { texture: reel?.texture ?? null, live: reel?.live ?? 0, shape: reel?.video.videoWidth ? reel.video.videoWidth / reel.video.videoHeight : 1.78 }; }

  rest() {
    if (this.up < 0) return;
    const reel = this.reels[this.up];
    reel?.video.pause();
    if (reel?.flat) reel.flat.style.visibility = "hidden";
    this.up = -1;
  }

  listen() { const reel = this.reels[this.up]; if (reel) { reel.video.muted = !this.sound; this.play(reel); } }

  private play(reel: Reel) { reel.video.play().catch(() => { reel.video.muted = true; this.sound = false; }); }

  private async ask(i: number) {
    this.asked.add(i);
    const saver = (navigator as unknown as { connection?: { saveData?: boolean } }).connection?.saveData;
    if (!this.keys[i] || saver) return;
    try {
      const answer = await fetch(`/y/trailer/${this.keys[i]}${this.phone ? "?small" : ""}`);
      if (!answer.ok) return;
      this.load(i, ((await answer.json()) as { url: string }).url, !this.above);
    } catch { /* the still stays */ }
  }

  private load(i: number, url: string, drawn: boolean) {
    const video = document.createElement("video");
    if (drawn) video.crossOrigin = "anonymous";
    video.muted = video.loop = video.playsInline = true;
    video.setAttribute("playsinline", "");
    video.preload = "auto";
    let texture: VideoTexture | null = null, flat: HTMLElement | null = null;
    if (drawn) {
      texture = new VideoTexture(video);
      texture.minFilter = texture.magFilter = LinearFilter;
      video.addEventListener("error", () => { texture!.dispose(); this.reels[i] = null; this.load(i, url, false); }, { once: true });
    } else {
      flat = document.createElement("div");
      flat.className = "f-reel";
      flat.append(video);
      this.over.after(flat);
      video.addEventListener("error", () => { flat!.remove(); this.reels[i] = null; }, { once: true });
    }
    const reel = (this.reels[i] = { video, texture, flat, live: 0 });
    video.src = `${url}#t=4`; // past the rating card
    if (this.up === i) this.play(reel);
  }

  // Lays the films that can't be drawn where the screen is seen: `sheet` is its width, height, middle and depth.
  lay(camera: PerspectiveCamera, sheet: { width: number; height: number; y: number; z: number }, shown: (i: number) => number) {
    if (!this.reels.some((reel) => reel?.flat)) return;
    const { clientWidth: w, clientHeight: h } = this.over, W = 920, H = 400;
    camera.updateMatrixWorld();
    const m = new Matrix4().set(w / 2, 0, 0, w / 2, 0, -h / 2, 0, h / 2, 0, 0, 1, 0, 0, 0, 0, 1).multiply(camera.projectionMatrix).multiply(camera.matrixWorldInverse)
      .multiply(new Matrix4().set(sheet.width / W, 0, 0, -sheet.width / 2, 0, -sheet.height / H, 0, sheet.y + sheet.height / 2, 0, 0, 1, sheet.z, 0, 0, 0, 1));
    // Only a browser's own scale is lost by dividing through; it keeps the numbers printable.
    const e = m.elements, by = 1 / (e[15] || 1), css = `matrix3d(${e.map((value) => (value * by).toFixed(9)).join(",")})`;
    this.reels.forEach((reel, i) => {
      if (!reel?.flat) return;
      const seen = reel.live * shown(i);
      reel.flat.style.opacity = seen.toFixed(3);
      reel.flat.style.visibility = seen > 0 ? "visible" : "hidden";
      if (seen > 0) reel.flat.style.transform = css;
    });
  }

  private look(video: HTMLVideoElement) {
    const c = this.small;
    try {
      c.drawImage(video, 0, 0, 8, 8);
      const d = c.getImageData(0, 0, 8, 8).data;
      let r = 0, g = 0, b = 0;
      for (let i = 0; i < d.length; i += 4) { r += d[i]; g += d[i + 1]; b += d[i + 2]; }
      const most = Math.max(r, g, b, 1);
      this.now.tint.setRGB((r / most) * 0.85 + 0.15, (g / most) * 0.85 + 0.15, (b / most) * 0.85 + 0.15);
      this.now.bright = clamp(0.12 + (most / 64 / 255) * 2.4, 0.12, 1.6);
    } catch { this.now.bright = 1; }
  }
}
