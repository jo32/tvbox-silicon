// How a page of a layout project scrolls (native.ts).
const clamp = (value: number, low: number, high: number) => Math.min(high, Math.max(low, value));
/** Points a second: the fastest throw, and the most that is left of it at an end. */
const FAST = 7000, BOUNCE = 2400;

/** Along one side: follows the finger, runs on when let go, and springs back from past its ends. In points. */
export class Scroll {
  private ground: { still: () => boolean; height: () => number; wake: () => void };
  constructor(ground: Scroll["ground"]) { this.ground = ground; }
  at = 0; max = 0; speed = 0; held = false;
  /** Stops only at multiples of this. */
  step = 0;
  /** How many steps a throw may carry it. */
  far = 1;
  /** Or it stops at these places, in order; `seconds` is how long the way there from the one before takes. */
  stops: (number | { at: number; seconds?: number })[] = [];
  private goal: number | null = null; private rate = 12; private from = 0; private aim: number | null = null;
  private glide: { from: number; to: number; time: number; passed: number } | null = null;
  /** Where the finger was, lately: its speed is taken from the last tenth of a second. */
  private trail: [time: number, way: number][] = []; private way = 0;
  hold(time: number) { this.held = true; this.way = 0; this.trail = [[time, 0]]; this.from = this.at; this.aim = this.glide?.to ?? null; this.glide = this.goal = null; }
  private stop(moved: number) {
    const stops = this.stops.map((one) => typeof one === "number" ? { at: one, seconds: undefined } : one), here = this.at;
    const nearest = stops.reduce((a, b) => Math.abs(b.at - here) < Math.abs(a.at - here) ? b : a), way = Math.abs(this.speed) > 250 ? Math.sign(this.speed) : Math.abs(moved) > 60 ? Math.sign(moved) : 0;
    // Swiped on during a long way: there sooner, instead of leaving it out.
    const aim = this.aim, hurry = aim !== null && way !== 0 && (aim - here) * way > this.ground.height() * 1.2, base = aim ?? this.from;
    let next = hurry ? { at: aim, seconds: undefined } : !way ? (aim === null ? nearest : { at: aim, seconds: undefined }) : (way > 0 ? stops.find((one) => one.at > base + 8) : stops.findLast((one) => one.at < base - 8)) ?? nearest;
    if (way && (nearest.at - next.at) * way > 0) next = nearest;
    this.to(next.at, false, way > 0 && !hurry ? next.seconds : undefined);
  }
  drag(by: number, time: number) {
    // Past an end it gives way less and less.
    const past = this.at < 0 ? -this.at : Math.max(0, this.at - this.max);
    this.at -= past ? by * 0.55 * (1 - Math.min(1, past / this.ground.height())) ** 2 : by;
    this.trail.push([time, this.way -= by]);
    while (this.trail.length > 2 && time - this.trail[0][0] > 100) this.trail.shift();
    const [from, way] = this.trail[0];
    this.speed = time - from > 4 ? clamp(((this.way - way) / (time - from)) * 1000, -FAST, FAST) : 0;
    this.goal = null;
  }
  let() {
    this.held = false; this.rate = 12;
    if (this.at < 0 || this.at > this.max) this.speed = clamp(this.speed, -BOUNCE / 2, BOUNCE / 2);
    if (this.stops.length) return this.stop(this.at - this.from);
    if (this.step <= 0) return;
    // One at a time, as pages are turned: a short pull is enough, however slow.
    const moved = this.at - this.from;
    if (this.far === 1 && Math.abs(moved) > Math.min(44, this.step * 0.2) && this.speed * moved >= 0) {
      this.goal = clamp((Math.round(this.from / this.step) + Math.sign(moved)) * this.step, 0, this.max);
      if (Math.abs(this.at - this.from) > this.step) this.goal = clamp(Math.round(this.at / this.step) * this.step, 0, this.max);
      return;
    }
    const most = this.step * this.far, thrown = clamp(this.speed * (this.far > 1 ? 0.45 : 0.25), -most, most);
    this.goal = clamp(Math.round((this.at + thrown) / this.step) * this.step, 0, this.max);
    // Slows down onto it from the finger's own speed.
    if (this.far > 1) this.rate = clamp(Math.abs(this.speed) / Math.max(1, Math.abs(this.goal - this.at)), 3, 12);
  }
  to(at: number, jump = false, seconds?: number) {
    const end = clamp(at, 0, this.max);
    this.glide = null; this.goal = null; this.rate = 12;
    if (jump || this.ground.still()) { this.at = end; this.speed = 0; }
    else if (seconds || this.stops.length) this.glide = { from: this.at, to: end, time: seconds || clamp(0.42 + (Math.abs(end - this.at) / this.ground.height()) * 0.52, 0.42, 2.4), passed: 0 };
    else this.goal = end;
    this.ground.wake();
  }
  /** Whether it still moves. */
  run(passed: number): boolean {
    if (this.held) return true;
    if (this.glide) {
      const { from, to, time } = this.glide, k = clamp((this.glide.passed += passed) / time, 0, 1), before = this.at;
      this.at = from + (to - from) * (time > 2.5 ? (1 - Math.cos(k * Math.PI)) / 2 : 1 - (1 - k) ** 3);
      this.speed = k < 1 ? (this.at - before) / passed : 0;
      if (k === 1) this.glide = null;
      return true;
    }
    const end = this.goal ?? (this.at < 0 ? 0 : this.at > this.max ? this.max : null);
    if (end !== null) {
      // A spring that doesn't swing, and goes only a little past where it is to stop.
      const away = this.at - end, rate = this.goal === null ? 12 : this.rate, most = this.goal === null ? BOUNCE : rate * Math.abs(away) + BOUNCE / 4;
      this.speed = clamp(this.speed, -most, most);
      const push = this.speed + rate * away, less = Math.exp(-rate * passed);
      this.at = end + (away + push * passed) * less;
      this.speed = (this.speed - rate * push * passed) * less;
      if (Math.abs(this.at - end) < 0.2 && Math.abs(this.speed) < 4) { this.at = end; this.speed = 0; this.goal = null; return false; }
      return true;
    }
    if (Math.abs(this.speed) < 6) { this.speed = 0; return false; }
    this.at += this.speed * passed;
    // Thrown against an end: a short bounce, however fast it came.
    if (this.at < 0 || this.at > this.max) { this.at = clamp(this.at, 0, this.max) + Math.sign(this.speed) * 0.01; this.speed = clamp(this.speed, -BOUNCE, BOUNCE); return true; }
    this.speed *= Math.exp(-2.1 * passed);
    return true;
  }
}
