// What the scenes share. `start(page)` comes first.
let page, plain;
export function start(from) { page = from; plain = null; }

export const clamp = (value, low, high) => Math.min(high, Math.max(low, value));
export const mix = (a, b, t) => a + (b - a) * t;
export const smooth = (from, to, value) => { const t = clamp((value - from) / (to - from), 0, 1); return t * t * (3 - 2 * t); };
export const ease = (value) => { const t = clamp(value, 0, 1); return t === 0 ? 0 : t === 1 ? 1 : 1 - Math.pow(2, -10 * t); };
export const wrap = (value, length) => ((((value + length / 2) % length) + length) % length) - length / 2;
export const seeded = (seed) => () => { seed = (seed * 16807) % 2147483647; return (seed & 0xffffff) / 0x1000000; };

export const canvas = (width, height) => page.canvas(width, height);
export const printed = (from) => page.texture(from);
// A grey picture for a shape whose own isn't there yet: a shape that gets its first picture later needs a new shader.
export function blank() {
  if (!plain) { const c = canvas(4, 4).getContext("2d"); c.fillStyle = "#26282f"; c.fillRect(0, 0, 4, 4); plain = printed(c.canvas); }
  return plain;
}
// A picture for a shape; `fallback` draws one where there is none.
export function picture(address, fallback, ready) {
  const set = (texture) => { ready(texture); page.wake(); };
  if (address) page.image(address).then(set, () => set(printed(fallback()))); else set(printed(fallback()));
}

const HUES = [["#ff7a3d", "#7a2cff"], ["#00c2c7", "#0b2a6f"], ["#ff8fb1", "#b84dff"], ["#2ec4b6", "#ff9f1c"], ["#6a5cff", "#1b1464"], ["#2af598", "#009efd"]];
// A printed label: two colours and the title.
export function label(text, index, width, height) {
  const c = canvas(width, height).getContext("2d"), [from, to] = HUES[index % HUES.length], fill = c.createLinearGradient(0, 0, width, height);
  fill.addColorStop(0, from);
  fill.addColorStop(1, to);
  c.fillStyle = fill;
  c.fillRect(0, 0, width, height);
  c.fillStyle = "#fff";
  c.textAlign = "center";
  c.font = `600 ${Math.round(width * 0.09)}px -apple-system, "PingFang SC", "Hiragino Sans", sans-serif`;
  c.fillText([...text].slice(0, 18).join(""), width / 2, height * (width > height ? 0.52 : 0.24), width * 0.7);
  return c.canvas;
}

// Something heavy on a spring.
export class Spring {
  at = 0;
  speed = 0;
  constructor(pull, drag) { this.pull = pull; this.drag = drag; }
  settle(goal, passed) {
    for (let i = 0; i < 4; i++) {
      this.speed += ((goal - this.at) * this.pull - this.speed * this.drag) * (passed / 4);
      this.at += this.speed * (passed / 4);
    }
  }
  rest(at) { this.at = at; this.speed = 0; }
}
