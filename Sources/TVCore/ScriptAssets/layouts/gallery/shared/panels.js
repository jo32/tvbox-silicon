import { Color, Group, Mesh, PlaneGeometry, ShaderMaterial, Vector2, Vector3 } from "three";
import { budget, press } from "./column.js";
import { blank, borrow, discard, put } from "./draw.js";
import { colors, look } from "./look.js";
import { clamp, smooth } from "./room.js";

// A comic's chapters as the panels of its pages: cut aslant out of the cover, in colour while they wait to be read, in ink and dots
// once they have been. The one you are in glows.
const CUTS = [[0.34, 0.33, 0.33], [0.58, 0.42], [0.3, 0.38, 0.32], [0.4, 0.27, 0.33], [0.42, 0.58]];
export const rowsOf = (count) => { const rows = []; for (let at = 0, r = 0; at < count; r++) { let cut = CUTS[r % CUTS.length]; const left = count - at; if (left < cut.length) cut = Array(left).fill(1 / Math.max(2, left)); rows.push({ at, cut, r }); at += cut.length; } return rows; };
export const PANEL = 96, GAP = 6;
const FRAGMENT = `varying vec2 q; uniform sampler2D map; uniform vec2 size, room, from, part, lean; uniform vec3 tone, edge; uniform float has, read, line, lit;
void main(){ vec2 p = (q - .5) * room; float up = p.y / size.y * 2., l = -size.x * .5 + lean.x * up, r = size.x * .5 + lean.y * up;
  float d = max(max(l - p.x, p.x - r), abs(p.y) - size.y * .5), alpha = 1. - smoothstep(-.7, .3, d); if (alpha < .01) discard;
  vec2 u = from + (p / size) * part; vec3 c = mix(tone, texture2D(map, clamp(u, .002, .998)).rgb, has); float grey = dot(c, vec3(.3, .59, .11));
  vec2 dots = mat2(.7071, -.7071, .7071, .7071) * p / 3.1; float ink = smoothstep(-.12, .12, length(fract(dots) - .5) - sqrt(max(0., 1. - grey * 1.25)) * .62);
  c = mix(c, mix(vec3(.13, .12, .14), vec3(.86, .84, .8), ink) * .62, read);
  c *= mix(.2, 1., smoothstep(-.52, .16, p.y / size.y)); c = mix(edge, c, 1. - smoothstep(-line - .6, -line + .4, d)); gl_FragColor = vec4(c * lit, alpha); }`;

export function panels(page, body, { at, cut, r }, items, poster) {
  const paint = colors(page), group = new Group(), room = page.width - look.side * 2; let cards = null, freed = [], born = 0;
  body.add(group);
  function build() {
    let x = look.side; const total = room - GAP * (cut.length - 1), slant = r % 2 ? 7 : -7;
    cards = cut.map((part, i) => {
      const item = items(at + i), wide = total * part, last = i === cut.length - 1 && cut.reduce((a, b) => a + b, 0) > 0.99, own = new Group(), left = x; x += wide + GAP;
      if (!item) return null;
      const accent = new Color(look.accent), ink = new Color(page.dark ? "#e9e6df" : "#17150f"), edge = item.current ? accent : ink, seed = Math.sin((at + i + 1) * 12.9898) * 43758.5453, any = seed - Math.floor(seed), other = (any * 7.13) % 1;
      const u = { map: { value: blank(page) }, size: { value: new Vector2(wide, PANEL) }, room: { value: new Vector2(wide + 18, PANEL) }, from: { value: new Vector2(0.5, 0.5) }, part: { value: new Vector2(0.5, 0.3) }, lean: { value: new Vector2(i ? slant : 0, last ? 0 : slant) }, tone: { value: new Vector3(0.2, 0.2, 0.23) }, edge: { value: new Vector3(edge.r, edge.g, edge.b) }, has: { value: 0 }, read: { value: item.read && !item.current ? 1 : 0 }, line: { value: item.current ? 3 : 1.8 }, lit: { value: 1 } };
      const sheet = new Mesh(new PlaneGeometry(wide + 18, PANEL), new ShaderMaterial({ uniforms: u, transparent: true, depthTest: false, depthWrite: false, vertexShader: "varying vec2 q; void main(){ q = uv; gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.); }", fragmentShader: FRAGMENT }));
      sheet.renderOrder = 1; own.add(sheet);
      if (poster) freed.push(borrow(page, poster, (picture) => {
        const { width, height } = picture.image, zoom = 0.42 + any * 0.22, high = zoom * (width / height) * (PANEL / wide);
        u.map.value = picture; u.part.value.set(zoom, high); u.from.value.set(zoom / 2 + (1 - zoom) * other, high / 2 + (1 - high) * (0.12 + any * 0.8)); u.has.value = 1;
      }));
      const inner = new Group(); inner.position.set(-wide / 2, PANEL / 2, 0); own.add(inner);
      const name = page.text(item.name, { size: 13.5, weight: 800, color: "#ffffff", width: wide - 26, lines: 2 });
      put(inner, name, 12, PANEL - 9 - name.userData.height, 3);
      own.position.set(left + wide / 2, -PANEL / 2, 0);
      group.add(own);
      page.onTap(sheet, () => { page.haptic(); page.open(item); }, { label: item.name });
      return { own, sheet, u, i };
    });
  }
  const free = () => { if (!cards) return; for (const one of freed.splice(0)) one(); for (const child of [...group.children]) discard(page, child); cards = null; };
  return {
    height: PANEL + GAP,
    free() { free(); group.removeFromParent(); },
    update(place, near, y, passed) {
      group.visible = near;
      if (!near) { free(); return false; }
      if (!cards) { if (budget.left <= -6) return true; budget.left--; build(); born = page.still || Math.abs(page.scroll.speed) > 1500 ? 1 : 0; }
      group.position.y = -y;
      let works = false;
      if (born < 1 && place < page.height) { born = Math.min(1, born + passed / 0.5); works = true; }
      // Pages come up from below as they are turned.
      const low = page.still ? 0 : clamp((place + PANEL * 0.4 - page.height * 0.8) / (page.height * 0.24));
      cards.forEach((card) => {
        if (!card) return;
        const k = smooth(clamp(born * 1.6 - card.i * 0.2));
        card.own.rotation.x = -low * 0.8 - (1 - k) * 0.5; card.own.position.z = -low * 40 - (1 - k) * 60; card.u.lit.value = (1 - low * 0.35) * (0.4 + 0.6 * k);
        const goal = page.pressed === card.sheet ? 0.95 : 1, now = card.own.scale.x, next = page.still ? goal : now + (goal - now) * Math.min(1, passed * 18);
        card.own.scale.setScalar(Math.abs(next - goal) < 0.002 ? goal : next); works ||= card.own.scale.x !== goal;
      });
      return works;
    },
  };
}
