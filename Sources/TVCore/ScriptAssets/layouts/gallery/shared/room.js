import { ACESFilmicToneMapping, Color, NoToneMapping, PerspectiveCamera, Scene } from "three";
import { exp, float, fract, renderOutput, screenUV, sin, uniform, vec2, vec3, vec4 } from "three/tsl";
import { bloom } from "three/addons/tsl/display/BloomNode.js";

// What the scenes behind the pages share: a dark room with a camera that keeps what it looks at in the room the page's views
// leave for it (`page.place`), light that spills over, and numbers that ease.

export const clamp = (value, low = 0, high = 1) => Math.min(high, Math.max(low, value));
export const mix = (a, b, k) => a + (b - a) * k;
export const smooth = (value) => { const k = clamp(value); return k * k * k * (k * (k * 6 - 15) + 10); };
// How far `value` is from `from` to `to`, eased.
export const part = (value, from, to) => smooth((value - from) / (to - from));
// Toward `goal` by at most `step`.
export const near = (value, goal, step) => value < goal ? Math.min(goal, value + step) : Math.max(goal, value - step);
// Toward `goal`, faster the further away; exactly there in the end.
export const ease = (value, goal, rate, seconds) => { const next = value + (goal - value) * (1 - Math.exp(-rate * seconds)); return Math.abs(goal - next) < 0.0005 ? goal : next; };

// A stage with a glow of one colour in the back. `at(target, turn, tilt, wide, high)`: the camera looks at `target` from `tilt` above and
// `turn` aside, so far away that `wide` by `high` units fill the place.
export function room(page, { shine = 0.32, halo = 0.05, fov = 30, plain = false } = {}) {
  const scene = new Scene(), camera = new PerspectiveCamera(fov, 1, 0.1, 80), tint = uniform(new Color(0)), middle = uniform(vec2(0.5, 0.4)), wide = uniform(1), glow = uniform(1);
  // `plain`: as it is painted, for paper in daylight.
  const stage = page.stage(scene, camera, plain ? (seen) => renderOutput(vec4(seen.rgb, 1), NoToneMapping).rgb : (seen) => {
    const away = screenUV.sub(middle).mul(vec2(wide, 1)).length(), grain = fract(sin(screenUV.dot(vec2(12.9898, 78.233)).mul(43758.5453))).sub(0.5).div(255);
    const light = seen.rgb.add(bloom(seen, shine, 0.55, 0.9).rgb).add(vec3(tint).mul(exp(away.mul(away).mul(-7)).mul(halo).mul(glow)));
    return renderOutput(vec4(light, 1), ACESFilmicToneMapping).rgb.add(grain);
  });
  let zoom = 1;
  return {
    scene, camera, stage, tint, glow,
    get unit() { return zoom; },
    at(target, turn, tilt, across, high, place = page.place) {
      const { width, height } = page, tall = Math.tan((fov * Math.PI) / 360);
      zoom = Math.max(1, Math.min(Math.max(place.width, 60) / across, Math.max(place.height, 60) / high));
      const far = height / zoom / 2 / tall;
      camera.aspect = width / height;
      camera.position.set(target.x + Math.sin(turn) * Math.cos(tilt) * far, target.y + Math.sin(tilt) * far, target.z + Math.cos(turn) * Math.cos(tilt) * far);
      camera.lookAt(target.x, target.y, target.z);
      const x = place.x + place.width / 2, y = place.y + place.height / 2;
      camera.setViewOffset(width, height, width / 2 - x, height / 2 - y, width, height);
      middle.value.set(x / width, y / height); wide.value = width / height;
    },
  };
}

// The colours of a cover: its strongest one as vinyl or cloth is dyed, a deeper and a lighter one. A grey cover gives ivory or smoke.
const hues = new Map();
export const grey = () => ({ main: new Color("#8b8f99"), deep: new Color("#2b2d33"), light: new Color("#d9dbe0") });
export function palette(page, address, picture) {
  if (!hues.has(address)) {
    const canvas = page.canvas(24, 24), c = canvas.getContext("2d"), bins = Array.from({ length: 24 }, () => [0, 0, 0, 0]), hsl = {}, one = new Color();
    c.drawImage(picture.image, 0, 0, 24, 24);
    const { data } = c.getImageData(0, 0, 24, 24);
    let bright = 0;
    for (let i = 0; i < data.length; i += 4) {
      one.setRGB(data[i] / 255, data[i + 1] / 255, data[i + 2] / 255).getHSL(hsl);
      bright += hsl.l / 576;
      const weight = (Math.max(data[i], data[i + 1], data[i + 2]) - Math.min(data[i], data[i + 1], data[i + 2])) / 255, bin = bins[Math.floor(hsl.h * 24) % 24];
      if (weight > 0.07) { bin[0] += weight; bin[1] += (hsl.h * 24 % 1) * weight; bin[2] += hsl.s * weight; bin[3] += hsl.l * weight; }
    }
    const best = bins.reduce((a, b) => (b[0] > a[0] ? b : a)), at = bins.indexOf(best), made = grey();
    if (best[0] > 5) {
      const hue = (at + best[1] / best[0]) / 24, full = clamp(best[2] / best[0] * 1.3, 0.62, 0.95), light = clamp(best[3] / best[0] * 0.92, 0.36, 0.5);
      made.main.setHSL(hue, full, light); made.deep.setHSL((hue + 0.97) % 1, full, light * 0.36); made.light.setHSL((hue + 0.025) % 1, full * 0.95, Math.min(0.68, light * 1.32));
    } else if (bright > 0.45) { made.main.set("#cfc8b8"); made.deep.set("#8d8574"); made.light.set("#f4efe4"); }
    else { made.main.set("#4a4e58"); made.deep.set("#15161a"); made.light.set("#8a909e"); }
    hues.set(address, made);
  }
  return hues.get(address);
}
