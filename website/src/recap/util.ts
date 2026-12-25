import { CanvasTexture, LinearFilter, LinearMipmapLinearFilter, SRGBColorSpace, Texture, TextureLoader } from "three";

// What worker/recap.ts puts on the page for the film.
export interface Film {
  title: string; // the year, or a personal recap's name or words
  top: { name: string; facts: string; picture: string; trailer: string }[]; // most watched first
  wall: { name: string; poster: string }[];
  songs: { title: string; artists: string; plays: string; art: string }[];
  books: { title: string; author: string; kind: string; chapters: number; facts: string; cover: string }[];
}
export interface View { width: number; height: number; ratio: number; phone: boolean }
export interface Caption { big: string; small: string; count?: string }

export const clamp = (value: number, low: number, high: number) => Math.min(high, Math.max(low, value));
export const mix = (a: number, b: number, t: number) => a + (b - a) * t;
export const smooth = (from: number, to: number, value: number) => { const t = clamp((value - from) / (to - from), 0, 1); return t * t * (3 - 2 * t); };
export const ease = (value: number) => { const t = clamp(value, 0, 1); return t === 0 ? 0 : t === 1 ? 1 : 1 - Math.pow(2, -10 * t); };
export const wrap = (value: number, length: number) => ((((value + length / 2) % length) + length) % length) - length / 2;
export const seeded = (seed: number) => () => { seed = (seed * 16807) % 2147483647; return (seed & 0xffffff) / 0x1000000; };

// Off where the page only works out what moves and the app draws it.
export const pictures = { off: false };
const loader = new TextureLoader().setCrossOrigin("anonymous");

// A picture for a shape; `fallback` draws one where there is none, or its host won't let a page draw with it.
export function picture(url: string, fallback: () => HTMLCanvasElement, ready: (texture: Texture) => void) {
  const set = (texture: Texture) => {
    texture.colorSpace = SRGBColorSpace;
    texture.minFilter = LinearMipmapLinearFilter;
    texture.magFilter = LinearFilter;
    texture.anisotropy = 8;
    ready(texture);
  };
  if (pictures.off) return;
  if (url) loader.load(url, set, undefined, () => set(new CanvasTexture(fallback())));
  else set(new CanvasTexture(fallback()));
}

const HUES = [["#ff7a3d", "#7a2cff"], ["#00c2c7", "#0b2a6f"], ["#ff8fb1", "#b84dff"], ["#2ec4b6", "#ff9f1c"], ["#6a5cff", "#1b1464"], ["#2af598", "#009efd"]];

// A printed label: two colours and the title.
export function label(text: string, index: number, width: number, height: number) {
  const canvas = document.createElement("canvas");
  canvas.width = width;
  canvas.height = height;
  const c = canvas.getContext("2d")!, [from, to] = HUES[index % HUES.length];
  const fill = c.createLinearGradient(0, 0, width, height);
  fill.addColorStop(0, from);
  fill.addColorStop(1, to);
  c.fillStyle = fill;
  c.fillRect(0, 0, width, height);
  c.fillStyle = "#fff";
  c.textAlign = "center";
  c.font = `600 ${Math.round(width * 0.09)}px Inter, "PingFang SC", "Hiragino Sans", sans-serif`;
  c.fillText([...text].slice(0, 18).join(""), width / 2, height * 0.24, width * 0.7);
  return canvas;
}

// Something heavy on a spring. Under a finger it follows and keeps count of its speed; let go, it carries on at that
// speed and swings to rest on its goal.
export class Spring {
  at = 0;
  speed = 0;
  led = false; // moved from outside: `at` is given
  constructor(private pull: number, private drag: number) {}
  follow(to: number, passed: number) {
    if (this.led) return;
    if (passed > 0) this.speed += ((to - this.at) / passed - this.speed) * 0.35;
    this.at = to;
  }
  settle(goal: number, passed: number) {
    if (this.led) return;
    for (let i = 0; i < 4; i++) {
      this.speed += ((goal - this.at) * this.pull - this.speed * this.drag) * (passed / 4);
      this.at += this.speed * (passed / 4);
    }
  }
  // Let go by a finger, it would run on to `thrown`. The item nearest to that is its goal (`throwTo`); `glide` then slows
  // down onto it in one movement, starting at the finger's own speed: no snap, no swing.
  private ease = 4;
  thrown(brake: number, most: number) { this.speed = clamp(this.speed, -most, most); return this.at + this.speed / brake; }
  throwTo(goal: number) { this.ease = clamp(Math.abs(this.speed) / Math.max(1e-6, Math.abs(goal - this.at)), 2, 9); }
  glide(goal: number, passed: number) {
    if (this.led) return;
    // The exact course of a spring that just doesn't overshoot.
    const away = this.at - goal, push = this.speed + this.ease * away, less = Math.exp(-this.ease * passed);
    this.at = goal + (away + push * passed) * less;
    this.speed = (this.speed - this.ease * push * passed) * less;
  }
  rest(at: number) { if (this.led) return; this.at = at; this.speed = 0; }
}
