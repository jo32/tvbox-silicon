import { Vector3, Vector4 } from "three/webgpu";

// A shirt's cloth, worked out coarsely: a sheet of COLS x ROWS points. shirt.ts bends the fine mesh along it on the GPU
// (a cubic B-spline through these points), so the script moves about a hundred points however fine the shirt is: iPhones run
// it without a JIT.
export const COLS = 10, ROWS = 11, CELL = 0.27;
export const LEFT = -1.215, TOP = 1.27; // the first point's place at rest; the outer ring only leads the spline

export class Cloth {
  /// World places, as the GPU takes them.
  readonly points = Array.from({ length: COLS * ROWS }, () => new Vector4());
  private at = new Float64Array(COLS * ROWS * 3);
  private was = new Float64Array(COLS * ROWS * 3);
  private rest = new Float64Array(COLS * ROWS * 3);
  private hold = new Float64Array(COLS * ROWS);
  private links: number[] = []; // a, b, length, stiffness
  /// The point a finger holds, where it wants it, and how far around it the cloth comes along.
  grab: { index: number; to: Vector3 } | null = null;
  private left = 0;

  constructor() {
    for (let r = 0; r < ROWS; r++) for (let c = 0; c < COLS; c++) {
      const i = r * COLS + c, x = LEFT + c * CELL, y = TOP - r * CELL;
      this.rest.set([x, y, 0], i * 3); // the shirt's own shape is in its mesh
      // The hanger carries the shoulders; the rest only remembers its shape a little.
      this.hold[i] = y > 0.6 && Math.abs(x) < 0.56 ? 1 : 0;
    }
    const link = (a: number, b: number, k: number) => {
      const d = Math.hypot(this.rest[a * 3] - this.rest[b * 3], this.rest[a * 3 + 1] - this.rest[b * 3 + 1], this.rest[a * 3 + 2] - this.rest[b * 3 + 2]);
      if (!(this.hold[a] && this.hold[b])) this.links.push(a, b, d, k);
    };
    for (let r = 0; r < ROWS; r++) for (let c = 0; c < COLS; c++) {
      const i = r * COLS + c;
      if (c + 1 < COLS) link(i, i + 1, 0.9);
      if (r + 1 < ROWS) link(i, i + COLS, 0.95);
      if (c + 1 < COLS && r + 1 < ROWS) { link(i, i + COLS + 1, 0.6); link(i + 1, i + COLS, 0.6); }
      if (c + 2 < COLS) link(i, i + 2, 0.3);
      if (r + 2 < ROWS) link(i, i + 2 * COLS, 0.25);
    }
  }

  /// Hung at rest on a hanger whose hook is at `hook`, turned by `yaw` and leaning by `roll`.
  place(hook: Vector3, yaw: number, roll: number) {
    for (let i = 0; i < COLS * ROWS; i++) { this.goal(i, hook, yaw, roll); this.at.set(GOAL, i * 3); this.was.set(GOAL, i * 3); }
    this.show();
  }
  private goal(i: number, hook: Vector3, yaw: number, roll: number) {
    const x = this.rest[i * 3], y = this.rest[i * 3 + 1] - HOOK, z = this.rest[i * 3 + 2];
    const cr = Math.cos(roll), sr = Math.sin(roll), x2 = x * cr - y * sr, y2 = x * sr + y * cr, cy = Math.cos(yaw), sy = Math.sin(yaw);
    GOAL[0] = hook.x + x2 * cy + z * sy; GOAL[1] = hook.y + y2; GOAL[2] = hook.z - x2 * sy + z * cy;
  }

  /// Goes on by `passed` seconds. Says how fast its fastest point is.
  step(passed: number, hook: Vector3, yaw: number, roll: number) {
    this.left = Math.min(this.left + passed, 0.05);
    let fastest = 0;
    while (this.left >= STEP) {
      this.left -= STEP;
      const { at, was, hold, links, grab } = this;
      for (let i = 0; i < COLS * ROWS; i++) {
        const o = i * 3;
        this.goal(i, hook, yaw, roll);
        if (hold[i]) { at[o] = GOAL[0]; at[o + 1] = GOAL[1]; at[o + 2] = GOAL[2]; was[o] = GOAL[0]; was[o + 1] = GOAL[1]; was[o + 2] = GOAL[2]; continue; }
        // Its goal hangs still, so gravity is in it already: a weaker pull lower down lets the hem swing behind.
        const y = this.rest[o + 1], k = 42 + 60 * Math.max(0, (y + 0.9) / 1.8) ** 2;
        for (let a = 0; a < 3; a++) {
          const v = (at[o + a] - was[o + a]) * 0.966;
          fastest = Math.max(fastest, Math.abs(v));
          was[o + a] = at[o + a];
          at[o + a] += v + (GOAL[a] - at[o + a]) * k * STEP * STEP;
        }
      }
      if (grab) {
        // Fingers take a handful, not a point.
        const gc = grab.index % COLS, gr = (grab.index - gc) / COLS, g = grab.index * 3, dx = grab.to.x - at[g], dy = grab.to.y - at[g + 1], dz = grab.to.z - at[g + 2];
        for (let r = Math.max(0, gr - 2); r <= Math.min(ROWS - 1, gr + 2); r++) for (let c = Math.max(0, gc - 2); c <= Math.min(COLS - 1, gc + 2); c++) {
          const i = r * COLS + c, w = 0.4 * Math.exp(-((c - gc) ** 2 + (r - gr) ** 2) * 0.45);
          if (hold[i]) continue;
          at[i * 3] += dx * w; at[i * 3 + 1] += dy * w; at[i * 3 + 2] += dz * w;
        }
      }
      for (let n = 0; n < 3; n++) for (let l = 0; l < links.length; l += 4) {
        const a = links[l], b = links[l + 1], p = a * 3, q = b * 3;
        const x = at[q] - at[p], y = at[q + 1] - at[p + 1], z = at[q + 2] - at[p + 2], d = Math.sqrt(x * x + y * y + z * z) || 1e-6;
        const wa = hold[a] ? 0 : 1, wb = hold[b] ? 0 : 1, s = ((d - links[l + 2]) / d) * links[l + 3] / (wa + wb);
        if (wa) { at[p] += x * s; at[p + 1] += y * s; at[p + 2] += z * s; }
        if (wb) { at[q] -= x * s; at[q + 1] -= y * s; at[q + 2] -= z * s; }
      }
    }
    this.show();
    return fastest / STEP;
  }
  /// Between the last two steps, by the time left over: screens don't keep step with the cloth, and it would judder.
  private show() {
    const { at, was } = this, t = this.left / STEP, on = (o: number) => was[o] + (at[o] - was[o]) * t;
    for (let i = 0; i < COLS * ROWS; i++) this.points[i].set(on(i * 3), on(i * 3 + 1), on(i * 3 + 2), 0);
  }

  /// The point nearest to a place in the shirt's own terms.
  static index(x: number, y: number) {
    const c = Math.min(COLS - 2, Math.max(1, Math.round((x - LEFT) / CELL))), r = Math.min(ROWS - 2, Math.max(1, Math.round((TOP - y) / CELL)));
    return r * COLS + c;
  }
  point(i: number, to: Vector3) { const p = this.points[i]; return to.set(p.x, p.y, p.z); }
  /// Where a place of the sheet is now, and which way the cloth faces there: the same spline the GPU has.
  find(x: number, y: number, place: Vector3, facing: Vector3) {
    const u = (x - LEFT) / CELL, v = (TOP - y) / CELL, c = Math.min(COLS - 3, Math.max(1, Math.floor(u))), r = Math.min(ROWS - 3, Math.max(1, Math.floor(v)));
    spline(u - c, WU, DU); spline(v - r, WV, DV);
    place.set(0, 0, 0); A.set(0, 0, 0); B.set(0, 0, 0);
    for (let j = 0; j < 4; j++) for (let i = 0; i < 4; i++) {
      this.point((r + j - 1) * COLS + c + i - 1, C);
      place.addScaledVector(C, WU[i] * WV[j]); A.addScaledVector(C, DU[i] * WV[j]); B.addScaledVector(C, -WU[i] * DV[j]);
    }
    facing.crossVectors(A, B).normalize();
    return place;
  }
}

export const HOOK = 1.17; // the hanger's hook, over the middle of the shirt
const STEP = 1 / 120, GOAL = [0, 0, 0];
const A = new Vector3(), B = new Vector3(), C = new Vector3(), WU = [0, 0, 0, 0], WV = [0, 0, 0, 0], DU = [0, 0, 0, 0], DV = [0, 0, 0, 0];
function spline(k: number, w: number[], d: number[]) {
  const o = 1 - k, k2 = k * k;
  w[0] = (o * o * o) / 6; w[1] = (3 * k2 * k - 6 * k2 + 4) / 6; w[2] = (-3 * k2 * k + 3 * k2 + 3 * k + 1) / 6; w[3] = (k2 * k) / 6;
  d[0] = -o * o / 2; d[1] = 1.5 * k2 - 2 * k; d[2] = -1.5 * k2 + k + 0.5; d[3] = k2 / 2;
}
