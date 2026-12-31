import { Color, Group, Mesh, PlaneGeometry, ShaderMaterial, Vector2, Vector3 } from "three";
import { press } from "./column.js";
import { pill, place } from "./controls.js";
import { animate, blank, borrow, box, discard, fade, filled, put } from "./draw.js";
import { colors, look } from "./look.js";

// Two pictures side by side, each moving at half the finger's speed; where they meet the glass is thick and bends them.
// The foot fades into the page, whose light comes from the picture.
const FRAGMENT = `varying vec2 q; uniform sampler2D a, b; uniform vec2 size, fa, fb; uniform vec3 back, ta, tb; uniform float turn, ha, hb, glow, dark, hazy;
vec3 show(sampler2D map, vec2 fit, float x, float y){ vec3 c = texture2D(map, (vec2(clamp(x / size.x, 0., 1.), y) - .5) * fit + .5).rgb;
  // Behind something that stands before it a picture keeps quiet, so that words on it are read.
  if (hazy > 0.) c = dark > 0. ? c * min(1., .3 / max(dot(c, vec3(.3, .59, .11)), .01)) : mix(c, vec3(1.), .42); return c; }
void main(){ float open = sin(turn * 3.1416), x = q.x * size.x, edge = (1. - turn) * size.x + (q.y - .5) * (q.y - .5) * 110. * open - 14. * open;
  float away = x - edge, lens = pow(max(0., 1. - abs(away) / 54.), 2.) * open, y = mix(q.y, .5, lens * .12); vec3 tint = mix(ta, tb, turn);
  float foot = smoothstep(.16, .66, q.y); vec3 c = away < 0. ? mix(ta * .5, show(a, fa, x + turn * size.x * .5 - lens * 60., y), ha) : mix(tb * .5, show(b, fb, x - (1. - turn) * size.x * .5 + lens * 60., y), hb);
  c += lens * .1 + (1. - smoothstep(0., 1.6, abs(away))) * open * .5; c *= mix(1., mix(.62, 1., smoothstep(1., .8, q.y)), dark);
  vec3 page = mix(back, tint, glow * smoothstep(0., .6, q.y)); gl_FragColor = vec4(mix(page, c, foot), 1.); }`;

// A picture as a glow: a few dots of it, drawn large.
export function haze(page, picture) {
  let from = picture.image;
  for (const wide of [9, 18, 40, 96]) {
    const canvas = page.canvas(wide, Math.max(4, Math.round((wide * picture.image.height) / picture.image.width))), c = canvas.getContext("2d");
    c.imageSmoothingQuality = "high"; c.drawImage(from, 0, 0, canvas.width, canvas.height); from = canvas;
  }
  return page.texture(from);
}

// The top of a page: pictures from edge to edge that a finger pushes on, the words of each over its foot. `write(item, words, at)` puts
// the words there from the foot up: `at.over(text)` one more line, `at.button(...)` the button. `hazy`: only the picture's light, for something
// that stands before it; `stands(at, passed, place)` moves that.
export function hero(page, body, items, { key = "hero", high = 0.74, picture = (item) => item.backdrop ?? item.poster, hazy = false, tap = (item) => page.open(item), write, stands = () => false, free = () => {} } = {}) {
  const height = Math.round(Math.min(page.height * high, 700)), { width } = page, paint = colors(page), group = new Group(), slides = new Map(), shown = new Map(), room = Math.min(width - look.side * 2, 560), back = page.scene.background?.clone() ?? new Color(paint.back);
  let top = 0;
  const rail = page.rail(key, (x, y) => y > top && y < top + height);
  const u = { a: { value: blank(page) }, b: { value: blank(page) }, size: { value: new Vector2(width, height) }, fa: { value: new Vector2(1, 1) }, fb: { value: new Vector2(1, 1) }, back: { value: new Vector3(back.r, back.g, back.b) },
    ta: { value: new Vector3() }, tb: { value: new Vector3() }, turn: { value: 0 }, ha: { value: 0 }, hb: { value: 0 }, glow: { value: paint.glow }, dark: { value: page.dark ? 1 : 0 }, hazy: { value: hazy ? 1 : 0 } };
  const sheet = new Mesh(new PlaneGeometry(width, height), new ShaderMaterial({ uniforms: u, vertexShader: "varying vec2 q; void main(){ q = uv; gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.); }", fragmentShader: FRAGMENT, depthTest: false, depthWrite: false }));
  sheet.renderOrder = -1;
  // Not seen before it is in its place.
  group.visible = false; group.add(sheet); body.add(group);
  page.onTap(sheet, () => { const item = items[Math.round(rail.at / width)]; if (item) tap(item); });
  const dots = items.length > 1 ? items.map((_, i) => put(group, box(page, 6, 6, { radius: 3, color: paint.ink, clear: 0.3 }), look.side + i * 13, height - 16, 3)) : [];

  function load(i) {
    if (shown.has(i) || !items[i]) return;
    const one = { texture: blank(page), fit: [1, 1], tint: new Vector3(back.r, back.g, back.b), has: 0, free: null }, address = picture(items[i]);
    shown.set(i, one);
    if (!address) return;
    let own = null;
    const release = borrow(page, address, (texture, known) => {
      one.texture = texture; try { if (hazy) one.texture = own = haze(page, texture); } catch { /* As it is. */ }
      one.fit = filled(texture, width, height); one.tint = tintOf(page, texture); if (known) one.has = 1; else animate(page, 0.5, (k) => { one.has = k; });
    });
    one.free = () => { release(); own?.dispose(); };
  }
  // The words, from the foot up.
  function make(i) {
    const words = new Group(), base = height - (dots.length ? 34 : 14), at = {
      y: base, left: look.side, room, i, buttons: [],
      over(text, gap = 8) { at.y -= text.userData.height; put(words, text, look.side, at.y, 2); at.y -= gap; return text; },
      button(name, action, sign) {
        const own = pill(page, name, action, { sign, height: 46, color: paint.ink, ink: page.dark ? "#111216" : "#ffffff" });
        at.buttons.push(place(words, own, look.side, at.y - 46, 2)); at.y -= 60; return own;
      },
    };
    write(items[i], words, at);
    words.userData.buttons = at.buttons;
    group.add(words);
    return words;
  }
  return {
    height: height + 14,
    free() { for (const one of shown.values()) one.free?.(); free(); discard(page, group); },
    update(where, near, y, passed) {
      top = where; group.visible = near;
      // The rail is the page's: another top may have had it.
      rail.step = width; rail.max = Math.max(0, items.length - 1) * width; rail.at = Math.min(rail.at, rail.max);
      if (!near) return false;
      const at = Math.max(0, Math.min(items.length - 1, rail.at / width)), first = Math.floor(at), turn = at - first;
      group.position.y = -y;
      // Pulled down it grows; scrolled away it goes slower than the page.
      const pull = Math.max(0, where), grow = 1 + (pull / height) * 1.1;
      sheet.scale.setScalar(grow);
      sheet.position.set(width / 2, -height / 2 + (pull ? pull - (height * (grow - 1)) / 2 : 0), 0);
      for (const i of [first, first + 1, first - 1]) load(i);
      for (const [i, one] of shown) if (Math.abs(i - at) > 2.5) { one.free?.(); shown.delete(i); }
      const a = shown.get(first), b = shown.get(first + 1) ?? a;
      if (a) { u.a.value = a.texture; u.b.value = b.texture; u.fa.value.set(...a.fit); u.fb.value.set(...b.fit); u.ta.value.copy(a.tint); u.tb.value.copy(b.tint); u.ha.value = a.has; u.hb.value = b.has; }
      u.turn.value = turn;
      let works = stands({ at, group, height, slides }, passed, where);
      for (let i = 0; i < items.length; i++) {
        const away = i - at, seen = Math.abs(away) < 0.98;
        if (dots[i]) dots[i].material.uniforms.clear.value = 0.28 + 0.72 * Math.max(0, 1 - Math.abs(away));
        let words = slides.get(i);
        if (!seen && Math.abs(away) > 1.5) { if (words) { discard(page, words); slides.delete(i); } continue; }
        if (!words) slides.set(i, words = make(i));
        words.visible = seen;
        words.position.x = away * width * 0.45;
        fade(words, Math.max(0, 1 - Math.abs(away) * 1.9));
        for (const button of words.userData.buttons) works = press(page, button, passed) || works;
      }
      return works;
    },
  };
}
// A picture's own colour, for the light around it.
function tintOf(page, texture) {
  const c = page.canvas(8, 8).getContext("2d", { willReadFrequently: true }), sum = [0, 0, 0];
  try {
    c.drawImage(texture.image, 0, 0, 8, 8);
    const { data } = c.getImageData(0, 0, 8, 8);
    for (let i = 0; i < data.length; i += 4) for (let k = 0; k < 3; k++) sum[k] += data[i + k] / 64 / 255;
  } catch { sum.fill(0.3); }
  const most = Math.max(...sum, 0.05), lift = 0.75 / most;
  const color = new Color().setRGB(...sum.map((one) => Math.min(1, one * lift)), "srgb");
  return new Vector3(color.r, color.g, color.b);
}
