// The opening: a spark in the dark, then the year (or a personal recap's name) slams in as sharp pieces. Scrolling throws the pieces apart and the
// cinema (hall.ts) shows behind them. Drawn on a flat canvas over the 3D one.
import { ems, fit } from "../../worker/recap-text";
import { clamp, ease, seeded, smooth } from "./util";

const INK = "#ff4a1c", LIGHT = "#fff3dc";
// Cut figures on a 100 x 140 field: heavy, with bevelled corners and tails drawn out to a point. The second outline, and
// any after it, are holes.
const FIGURES: Record<string, [number, number][][]> = {
  "0": [[[20, 0], [100, 0], [100, 116], [80, 140], [0, 140], [0, 24]], [[38, 42], [62, 31], [62, 98], [38, 109]]],
  "1": [[[0, 34], [38, 0], [76, 0], [76, 140], [38, 140], [38, 44], [8, 62]]],
  "2": [[[0, 44], [16, 0], [100, 0], [100, 66], [46, 105], [116, 105], [96, 140], [-10, 140], [0, 92], [62, 50], [62, 34], [38, 34], [34, 54]]],
  "3": [[[-6, 0], [100, 0], [100, 118], [82, 140], [-12, 140], [6, 106], [62, 106], [62, 86], [22, 86], [38, 54], [62, 54], [62, 34], [8, 34]]],
  "4": [[[0, 0], [38, 0], [38, 58], [62, 58], [62, 14], [100, 0], [100, 140], [62, 140], [62, 92], [0, 92]]],
  "5": [[[0, 0], [112, 0], [94, 34], [38, 34], [38, 52], [100, 52], [100, 118], [82, 140], [-12, 140], [6, 106], [62, 106], [62, 86], [0, 86]]],
  "6": [[[22, 0], [116, 0], [96, 34], [38, 34], [38, 53], [100, 53], [112, 140], [0, 140], [0, 26]], [[38, 87], [62, 80], [64, 102], [38, 109]]],
  "7": [[[-8, 0], [100, 0], [100, 40], [56, 140], [6, 140], [58, 35], [30, 35], [2, 58]]],
  "8": [[[20, 0], [100, 0], [100, 116], [80, 140], [0, 140], [0, 24]], [[38, 37], [62, 30], [62, 49], [38, 56]], [[38, 87], [62, 80], [62, 101], [38, 109]]],
  "9": [[[20, 0], [100, 0], [100, 114], [80, 140], [-16, 140], [4, 106], [62, 106], [62, 87], [0, 87], [0, 24]], [[38, 38], [62, 31], [62, 53], [38, 60]]],
};
interface Shard { path: Path2D; cx: number; cy: number; dx: number; dy: number; delay: number; spin: number }

export class Title {
  private ink = document.createElement("canvas");
  private light = document.createElement("canvas");
  private sheen = document.createElement("canvas");
  private shards: Shard[] = [];
  private box = { x: 0, y: 0, w: 0, h: 0 };
  // How much lower than a year's figures the words end, in CSS pixels: the lines under them move up by it.
  rise = 0;

  constructor(private canvas: HTMLCanvasElement, private text: string) {}

  resize(width: number, height: number, ratio: number) {
    this.canvas.width = Math.round(width * ratio);
    this.canvas.height = Math.round(height * ratio);
    const w = Math.round(Math.min(width * 0.94, height * 1.45, 1250) * ratio), year = /^\d{4}$/.test(this.text);
    // Words may take several lines, more of them on a tall screen.
    const tall = height > width, set = year ? null : fit(this.text, w, w * (tall ? 0.8 : 0.36), 0.95, tall ? (ems(this.text) <= 3.7 ? 1 : 4) : 2);
    const h = Math.round(w * 0.42 * (set && tall ? Math.max(1, Math.min(2.1, 0.8 * set.lines.length)) : 1));
    this.box = { x: (this.canvas.width - w) / 2, y: this.canvas.height * 0.45 - h / 2, w, h };
    this.rise = 0;
    for (const [out, color] of [[this.ink, INK], [this.light, LIGHT]] as const) if (!set) this.letters(out, color); else this.words(out, color, set.lines, ratio);
    this.sheen.width = w;
    this.sheen.height = h;
    this.cut();
  }

  // The year in heavy type, bent into an arch whose outer figures grow and lean away. Every edge is drawn in its bent
  // place, so it stays sharp at any size.
  private letters(out: HTMLCanvasElement, color: string) {
    const { w, h } = this.box, step = 125, wide = this.text.length * step + 4;
    const bend = (px: number, py: number) => {
      const flat = (px / wide) * 2 - 1, u = Math.sign(flat) * Math.pow(Math.abs(flat), 1 / 0.86), far = Math.abs(u);
      return [((u + 1) / 2) * w, h * (0.02 + 0.2 * u * u) + (py / 140) * h * (0.56 + 0.22 * Math.pow(far, 2.4))] as const;
    };
    out.width = w;
    out.height = h;
    const c = out.getContext("2d")!;
    c.fillStyle = color;
    [...this.text].forEach((figure, i) => {
      c.beginPath();
      for (const outline of FIGURES[figure] ?? FIGURES["0"]) {
        outline.forEach(([ax, ay], n) => {
          const [bx, by] = outline[(n + 1) % outline.length];
          for (let k = 0; k < 24; k++) {
            const [x, y] = bend(12 + i * step + ax + ((bx - ax) * k) / 24, ay + ((by - ay) * k) / 24);
            if (n || k) c.lineTo(x, y); else c.moveTo(x, y);
          }
        });
        c.closePath();
      }
      c.fill("evenodd");
    });
  }

  // Anything else: set in heavy type, then bent into the same arch column by column. Long words get lower, short ones
  // don't fill the width.
  private words(out: HTMLCanvasElement, color: string, lines: string[], ratio: number) {
    const { w, h } = this.box, size = Math.round((h * 0.95) / lines.length), han = /[\u2e80-\u9fff\uac00-\ud7af]/.test(this.text);
    const flat = document.createElement("canvas"), c = flat.getContext("2d")!, font = `900 ${size}px Inter, "PingFang SC", "Hiragino Sans", "Apple SD Gothic Neo", "Noto Sans CJK SC", sans-serif`;
    c.font = font;
    c.letterSpacing = `${han ? 0 : -size * 0.05}px`;
    const inks = lines.map((line) => c.measureText(line)), fat = han ? size * 0.035 : 0, leading = size * (han ? 1.06 : 0.92), last = inks[inks.length - 1];
    const high = inks[0].actualBoundingBoxAscent + leading * (lines.length - 1) + last.actualBoundingBoxDescent + fat * 2, long = Math.max(...inks.map((ink) => ink.actualBoundingBoxRight + ink.actualBoundingBoxLeft)) + fat * 2;
    // A long line is set smaller, or its picture would be too wide to keep.
    const k = Math.min(1, 6000 / long);
    flat.width = Math.ceil(long * k);
    flat.height = Math.ceil(high * k);
    c.scale(k, k);
    c.font = font;
    c.letterSpacing = `${han ? 0 : -size * 0.05}px`;
    c.fillStyle = c.strokeStyle = color;
    c.lineJoin = "round";
    c.lineWidth = fat * 2;
    lines.forEach((line, i) => {
      const x = (long - inks[i].actualBoundingBoxRight + inks[i].actualBoundingBoxLeft) / 2, y = inks[0].actualBoundingBoxAscent + fat + leading * i;
      c.fillText(line, x, y);
      // Chinese, Japanese and Korean system type is lighter than Inter's: thickened to match.
      if (fat) c.strokeText(line, x, y);
    });
    const shape = long / high, wide = Math.min(w, h * 0.72 * shape * 1.3), low = Math.min(1, ((w / shape) * 1.9) / (h * 0.62));
    this.rise = (w * 0.21 - (h / 2) * low) / ratio;
    out.width = w;
    out.height = h;
    const o = out.getContext("2d")!;
    o.imageSmoothingQuality = "high";
    const from = (w - wide) / 2, step = flat.width / wide;
    for (let x = Math.floor(from); x < from + wide; x++) {
      const u = ((x + 0.5) / w) * 2 - 1, far = Math.abs(u), top = h * (0.02 + 0.2 * u * u), tall = h * (0.56 + 0.22 * Math.pow(far, 2.4)), at = clamp((x - from) * step, 0, flat.width - step);
      o.drawImage(flat, at, 0, step, flat.height, x, h / 2 + (top - h / 2) * low, 1, tall * low);
    }
  }

  // Slanted strips that fan out from the middle, each split once.
  private cut() {
    const { w, h } = this.box, random = seeded(3), count = 11;
    const edge = Array.from({ length: count + 1 }, (_, i) => {
      const u = i / count + (i && i < count ? (random() - 0.5) * 0.045 : 0), lean = (u - 0.5) * 0.24;
      return i === 0 ? { a: -0.1, b: -0.1 } : i === count ? { a: 1.1, b: 1.1 } : { a: u - lean * 0.6, b: u + lean * 0.6 };
    });
    this.shards = [];
    for (let i = 0; i < count; i++) {
      const left = edge[i], right = edge[i + 1], split = 0.26 + random() * 0.3, tilt = (random() - 0.5) * 0.16;
      const at = (side: { a: number; b: number }, v: number) => side.a + (side.b - side.a) * v;
      for (const [v0l, v0r, v1l, v1r] of [[0, 0, split - tilt, split + tilt], [split - tilt, split + tilt, 1, 1]]) {
        // Each a little over its neighbours, or a hairline shows where they meet.
        const path = new Path2D(), over = 1.5;
        path.moveTo(at(left, v0l) * w - over, v0l * h - over);
        path.lineTo(at(right, v0r) * w + over, v0r * h - over);
        path.lineTo(at(right, v1r) * w + over, v1r * h + over);
        path.lineTo(at(left, v1l) * w - over, v1l * h + over);
        path.closePath();
        const cx = (at(left, 0.5) + at(right, 0.5)) / 2, cy = (v0l + v1r) / 2, side = cx - 0.5;
        this.shards.push({
          path, cx: cx * w, cy: cy * h, dx: side * 2.4 + (random() - 0.5) * 0.3, dy: (cy < 0.4 ? -1 : 1) * (0.35 + random() * 0.6),
          delay: Math.abs(side) * 0.5 + random() * 0.12, spin: (random() - 0.5) * 1.1,
        });
      }
    }
  }

  private spark(c: CanvasRenderingContext2D, x: number, y: number, size: number, turn: number, alpha: number) {
    if (size <= 0 || alpha <= 0) return;
    c.save();
    c.translate(x, y);
    c.rotate(turn);
    c.globalAlpha = alpha;
    c.fillStyle = LIGHT;
    c.beginPath();
    for (let i = 0; i < 4; i++) {
      const a = (i * Math.PI) / 2, b = a + Math.PI / 4, long = i % 2 ? size * 0.72 : size;
      if (!i) c.moveTo(Math.cos(a) * long, Math.sin(a) * long);
      const next = a + Math.PI / 2, longNext = i % 2 ? size : size * 0.72;
      c.quadraticCurveTo(Math.cos(b) * size * 0.09, Math.sin(b) * size * 0.09, Math.cos(next) * longNext, Math.sin(next) * longNext);
    }
    c.fill();
    c.restore();
  }

  // `time`: seconds since the page opened. `out`: 0 whole, 1 flown apart.
  draw(time: number, out: number) {
    const c = this.canvas.getContext("2d")!, { x, y, w, h } = this.box;
    c.setTransform(1, 0, 0, 1, 0, 0);
    c.clearRect(0, 0, this.canvas.width, this.canvas.height);
    if (out >= 1) return;
    const home = { x: x + w / 2, y: y - h * 0.1 };
    const born = smooth(0.1, 0.55, time), settled = smooth(0.7, 1.15, time);
    // Whole, it is one picture.
    if (time > 2 && !out) c.drawImage(this.ink, x, y);
    else for (const shard of this.shards) {
      const p = ease((time - 0.62 - shard.delay * 0.55) / 0.62);
      if (p <= 0) continue;
      const away = 1 - p, o = Math.pow(clamp(out * 1.35 - shard.delay * 0.35, 0, 1), 1.7);
      c.save();
      c.globalAlpha = 1 - smooth(0.62, 1, o);
      c.translate(x + shard.cx + shard.dx * (away * w * 0.5 + o * w * 1.1), y + shard.cy + shard.dy * (away * h * 0.55 + o * h * 1.5));
      c.rotate(shard.spin * (away * 0.7 + o * 1.3));
      const grow = 1 + o * 1.5;
      c.scale(grow * (1 + away * 0.5), grow * Math.max(0.05, 1 - away * 0.75));
      c.translate(-shard.cx, -shard.cy);
      c.clip(shard.path);
      c.drawImage(this.ink, 0, 0);
      const flash = 1 - smooth(0.86, 1, p);
      if (flash > 0) {
        c.globalAlpha *= flash;
        c.drawImage(this.light, 0, 0);
      }
      c.restore();
    }
    // A light passes over the letters now and then.
    const pass = ((time - 2) % 5) / 1.3;
    if (time > 2 && pass < 1 && out < 0.02) {
      const s = this.sheen.getContext("2d")!, at = pass * 1.5 - 0.25;
      s.globalCompositeOperation = "source-over";
      s.clearRect(0, 0, w, h);
      const band = s.createLinearGradient(w * (at - 0.1), 0, w * (at + 0.1), h * 0.5);
      band.addColorStop(0, "rgba(255,243,220,0)");
      band.addColorStop(0.5, "rgba(255,243,220,.85)");
      band.addColorStop(1, "rgba(255,243,220,0)");
      s.fillStyle = band;
      s.fillRect(0, 0, w, h);
      s.globalCompositeOperation = "destination-in";
      s.drawImage(this.ink, 0, 0);
      c.drawImage(this.sheen, x, y);
    }
    const burst = born * (1 - settled) + settled * (0.34 + 0.05 * Math.sin(time * 2.2));
    this.spark(c, home.x, home.y + (1 - settled) * h * 0.35, h * 0.26 * burst * (1 + out * 9), settled * Math.PI + out * 1.5, born * (1 - smooth(0.1, 0.5, out)));
  }
}
