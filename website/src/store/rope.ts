import { Vector3, Vector4 } from "three/webgpu";

// The line as a string under tension: how far each of its points is from where it would hang. Held somewhere it runs
// straight to the finger from both sides; let go, it swings back and soon hangs still. A place on it is counted in
// things: 0 is the first one's hook, 1 the second's.
export const FIRST = -2.4, SPAN = 6.8, POINTS = 85, GAP = SPAN / (POINTS - 1);
const SPEED = 9, REACH = 0.95, DRAG = 11, STIFF = 0.05, STEP = 1 / 240;

export class Rope {
  readonly points = Array.from({ length: POINTS }, () => new Vector4());
  private at = new Float64Array(POINTS * 3);
  private speed = new Float64Array(POINTS * 3);
  private left = 0;
  held: { place: number; to: Vector3 } | null = null;

  /// Goes on by `passed` seconds; says whether it still moves.
  step(passed: number) {
    this.left = Math.min(this.left + passed, 0.05);
    const { at, speed, held } = this, pull = (SPEED / GAP) ** 2, home = (SPEED / REACH) ** 2, rub = STIFF / GAP ** 2;
    let most = 0;
    while (this.left >= STEP) {
      this.left -= STEP;
      for (let i = 3; i < POINTS * 3 - 3; i++) speed[i] += ((at[i - 3] + at[i + 3] - 2 * at[i]) * pull - at[i] * home - speed[i] * DRAG + (speed[i - 3] + speed[i + 3] - 2 * speed[i]) * rub) * STEP;
      for (let i = 3; i < POINTS * 3 - 3; i++) at[i] += speed[i] * STEP;
      if (held) {
        // The two points beside the finger go where the straight line to it would have them.
        const u = (held.place - FIRST) / GAP, i = Math.min(POINTS - 3, Math.max(1, Math.floor(u))), t = u - i;
        for (let a = 0; a < 3; a++) {
          const now = at[i * 3 + a] * (1 - t) + at[i * 3 + 3 + a] * t, by = ((held.to as unknown as Record<string, number>)["xyz"[a]] - now) * 0.35;
          for (const k of [i, i + 1]) { at[k * 3 + a] += by; speed[k * 3 + a] = 0; }
        }
      }
    }
    const ago = STEP - this.left;
    for (let i = 0; i < POINTS; i++) {
      // As far back as the time left over, so that it moves evenly on any screen.
      this.points[i].set(at[i * 3] - speed[i * 3] * ago, at[i * 3 + 1] - speed[i * 3 + 1] * ago, at[i * 3 + 2] - speed[i * 3 + 2] * ago, 0);
      most = Math.max(most, Math.abs(speed[i * 3]) + Math.abs(speed[i * 3 + 1]), (Math.abs(at[i * 3]) + Math.abs(at[i * 3 + 1])) * 2);
    }
    if (!held && most < 0.004) { at.fill(0); speed.fill(0); for (const p of this.points) p.set(0, 0, 0, 0); return false; }
    return true;
  }
  find(place: number, to: Vector3) {
    const u = Math.min(POINTS - 1.001, Math.max(0, (place - FIRST) / GAP)), i = Math.floor(u), t = u - i, a = this.points[i], b = this.points[i + 1];
    return to.set(a.x * (1 - t) + b.x * t, a.y * (1 - t) + b.y * t, a.z * (1 - t) + b.z * t);
  }
  /// Plucked at a place.
  pluck(place: number, x: number, y: number) {
    for (let i = 1; i < POINTS - 1; i++) { const w = Math.exp(-(((FIRST + i * GAP - place) / 0.3) ** 2)); this.speed[i * 3] += x * w; this.speed[i * 3 + 1] += y * w; }
  }
}
