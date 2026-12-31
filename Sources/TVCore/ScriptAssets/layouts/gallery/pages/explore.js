import { Color, Group, Mesh, PlaneGeometry, ShaderMaterial, Vector2, Vector3 } from "three";
import { poster, ranked, story, wide } from "../shared/cards.js";
import { column, press, row } from "../shared/column.js";
import { animate, blank, borrow, box, discard, fade, filled, put, rated } from "../shared/draw.js";
import { colors, look } from "../shared/look.js";
import { facts, words } from "../shared/words.js";

// Explore: the featured titles large on top, then a row for every list. How the rows look, in turn:
const ROWS = [ranked, poster, wide, poster, story];

export default (page) => {
  const list = column(page);
  let paint;

  function data() {
    const { lists = [] } = page.data, style = `${page.dark}|${page.width}|${page.height}|${page.safe.top}`;
    paint = colors(page);
    page.scene.background = new Color(paint.back);
    const [top, ...rest] = lists[0]?.id === "featured" ? lists : [null, ...lists];
    list.set([
      { key: `hero|${style}|${top?.items.map(({ id }) => id)}`, make: (body) => hero(page, body, (top?.items ?? []).slice(0, 10)) },
      ...rest.map(({ id, title, items }, i) => ({
        key: `${id}|${style}|${i}|${items.map((item) => item.id)}`,
        make: (body) => row(page, body, {
          key: id, title, items, ...ROWS[i % ROWS.length](page), label: (item) => [item.name, facts(item, words(page)), item.rating?.toFixed(1)].filter(Boolean).join(", "),
          more: (turn) => page.fetch("explore.list", { list: id, page: turn }).then((answer) => answer.items),
        }),
      })),
    ]);
  }
  data();
  return { data, resize: data, update: list.update };
};

// Two pictures side by side, each moving at half the finger's speed; where they meet the glass is thick and bends them.
// The foot fades into the page, whose light comes from the picture.
const FRAGMENT = `varying vec2 q; uniform sampler2D a, b; uniform vec2 size, fa, fb; uniform vec3 back, ta, tb; uniform float turn, ha, hb, glow, dark;
vec3 show(sampler2D map, vec2 fit, float x, float y){ return texture2D(map, (vec2(clamp(x / size.x, 0., 1.), y) - .5) * fit + .5).rgb; }
void main(){ float open = sin(turn * 3.1416), x = q.x * size.x, edge = (1. - turn) * size.x + (q.y - .5) * (q.y - .5) * 110. * open - 14. * open;
  float away = x - edge, lens = pow(max(0., 1. - abs(away) / 54.), 2.) * open, y = mix(q.y, .5, lens * .12); vec3 tint = mix(ta, tb, turn);
  float foot = smoothstep(.16, .66, q.y); vec3 c = away < 0. ? mix(ta * .5, show(a, fa, x + turn * size.x * .5 - lens * 60., y), ha) : mix(tb * .5, show(b, fb, x - (1. - turn) * size.x * .5 + lens * 60., y), hb);
  c += lens * .1 + (1. - smoothstep(0., 1.6, abs(away))) * open * .5; c *= mix(1., mix(.62, 1., smoothstep(1., .8, q.y)), dark);
  vec3 page = mix(back, tint, glow * smoothstep(-.05, .6, q.y)); gl_FragColor = vec4(mix(page, c, foot), 1.); }`;

function hero(page, body, items) {
  const height = Math.round(Math.min(page.height * 0.74, 700)), { width } = page, paint = colors(page), say = words(page), group = new Group(), slides = new Map(), shown = new Map(), room = Math.min(width - look.side * 2, 560), back = new Color(paint.back);
  let top = 0;
  const rail = page.rail("hero", (x, y) => y > top && y < top + height);
  rail.step = width; rail.max = Math.max(0, items.length - 1) * width; rail.at = Math.min(rail.at, rail.max);
  const u = { a: { value: blank(page) }, b: { value: blank(page) }, size: { value: new Vector2(width, height) }, fa: { value: new Vector2(1, 1) }, fb: { value: new Vector2(1, 1) }, back: { value: new Vector3(back.r, back.g, back.b) },
    ta: { value: new Vector3() }, tb: { value: new Vector3() }, turn: { value: 0 }, ha: { value: 0 }, hb: { value: 0 }, glow: { value: paint.glow }, dark: { value: page.dark ? 1 : 0 } };
  const picture = new Mesh(new PlaneGeometry(width, height), new ShaderMaterial({ uniforms: u, vertexShader: "varying vec2 q; void main(){ q = uv; gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.); }", fragmentShader: FRAGMENT, depthTest: false, depthWrite: false }));
  picture.renderOrder = -1;
  group.add(picture); body.add(group);
  page.onTap(picture, () => { const item = items[Math.round(rail.at / width)]; if (item) page.open(item); });
  const dots = items.map((_, i) => put(group, box(page, 6, 6, { radius: 3, color: paint.ink, clear: 0.3 }), look.side + i * 13, height - 16, 3));

  function load(i) {
    if (shown.has(i) || !items[i]) return;
    const one = { texture: blank(page), fit: [1, 1], tint: new Vector3(back.r, back.g, back.b), has: 0, free: null }, address = items[i].backdrop ?? items[i].poster;
    shown.set(i, one);
    if (address) one.free = borrow(page, address, (texture) => { one.texture = texture; one.fit = filled(texture, width, height); one.tint = tintOf(page, texture); animate(page, 0.5, (k) => { one.has = k; }); });
  }
  // The words of a title, from the foot up.
  function write(i) {
    const item = items[i], words = new Group(), base = height - 34;
    const button = new Group(), label = page.text(say.details, { size: 16, weight: 700, color: page.dark ? "#111216" : "#ffffff" }), wide = label.userData.width + 52;
    button.add(box(page, wide, 46, { radius: 23, color: paint.ink })); label.position.z = 1; label.material.depthTest = false; button.add(label);
    button.position.set(look.side + wide / 2, -(base - 23), 2);
    page.onTap(button, () => { page.haptic(); page.open(item); }, { label: `${say.details}, ${item.name}` });
    words.add(button); words.userData.button = button;
    let y = base - 46 - 14;
    const over = (text) => { y -= text.userData.height; put(words, text, look.side, y, 2); y -= 8; };
    if (item.overview) over(page.text(item.overview, { size: 14, weight: 400, color: paint.soft, width: room, lines: 3 }));
    y -= 18; rated(page, words, item, facts(item, say), look.side, y, room, paint.ink, 14); y -= 8;
    over(page.text(item.name, { size: 34, weight: 800, color: paint.ink, width: room, lines: 2 }));
    group.add(words);
    return words;
  }
  return {
    height: height + 14,
    free() { for (const one of shown.values()) one.free?.(); discard(page, group); },
    update(place, near, y, passed) {
      top = place; group.visible = near;
      if (!near) return false;
      const at = Math.max(0, Math.min(items.length - 1, rail.at / width)), first = Math.floor(at), turn = at - first;
      group.position.y = -y;
      // Pulled down it grows; scrolled away it goes slower than the page.
      const pull = Math.max(0, place), grow = 1 + (pull / height) * 1.1;
      picture.scale.setScalar(grow);
      picture.position.set(width / 2, -height / 2 + (pull ? pull - (height * (grow - 1)) / 2 : 0), 0);
      for (const i of [first, first + 1, first - 1]) load(i);
      for (const [i, one] of shown) if (Math.abs(i - at) > 2.5) { one.free?.(); shown.delete(i); }
      const a = shown.get(first), b = shown.get(first + 1) ?? a;
      if (a) { u.a.value = a.texture; u.b.value = b.texture; u.fa.value.set(...a.fit); u.fb.value.set(...b.fit); u.ta.value.copy(a.tint); u.tb.value.copy(b.tint); u.ha.value = a.has; u.hb.value = b.has; }
      u.turn.value = turn;
      let works = false;
      for (let i = 0; i < items.length; i++) {
        const away = i - at, seen = Math.abs(away) < 0.98;
        dots[i].material.uniforms.clear.value = 0.28 + 0.72 * Math.max(0, 1 - Math.abs(away));
        let words = slides.get(i);
        if (!seen && Math.abs(away) > 1.5) { if (words) { discard(page, words); slides.delete(i); } continue; }
        if (!words) slides.set(i, words = write(i));
        words.visible = seen;
        words.position.x = away * width * 0.45;
        fade(words, Math.max(0, 1 - Math.abs(away) * 1.9));
        works = press(page, words.userData.button, passed) || works;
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
