import { Color, Mesh, MeshBasicMaterial, PlaneGeometry, ShaderMaterial, Vector2, Vector3 } from "three";
import { look } from "./look.js";

// Covers, plain cards, bars and buttons are all this one shape: rounded, with a picture or a colour, a thin rim of light and
// a sheen that wanders over it as it moves across the screen.
const VERTEX = "varying vec2 q; void main(){ q = uv; gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.); }";
const FRAGMENT = `varying vec2 q; uniform sampler2D map; uniform vec2 size, fit; uniform vec3 tone; uniform float has, clear, radius, sheen, gloss, blur;
void main(){ vec2 p = (q - .5) * size, d = abs(p) - size * .5 + radius; float away = length(max(d, 0.)) + min(max(d.x, d.y), 0.) - radius;
  float alpha = (1. - smoothstep(-.6, .4, away)) * clear; if (alpha < .003) discard;
  vec2 u = (q - .5) * fit + .5; vec3 c = vec3(0.);
  if (blur > 0.) { for (int i = 0; i < 25; i++) { vec2 o = (vec2(mod(float(i), 5.), floor(float(i) / 5.)) - 2.) * .07; c += textureLod(map, clamp(u + o, 0.02, .98), blur).rgb / 25.; } }
  else c = texture2D(map, u).rgb;
  c = mix(tone, c, has);
  float band = 1. - smoothstep(0., .34, abs(q.x + q.y * .35 - sheen)), rim = 1. - smoothstep(0., 1.4, abs(away + .7));
  gl_FragColor = vec4(c + gloss * (band * .07 + rim * .16), alpha); }`;

let plain = null;
const used = new Map(), there = new Map(), moving = new Set();
export function blank(page) {
  if (!plain) { const canvas = page.canvas(4, 4), c = canvas.getContext("2d"); c.fillStyle = "#22242b"; c.fillRect(0, 0, 4, 4); plain = page.texture(canvas); }
  return plain;
}
// A picture can be on several cards; it is let go of with the last. One that another card has is there at once: `ready(picture, true)`.
export function borrow(page, address, ready) {
  let here = true;
  used.set(address, (used.get(address) ?? 0) + 1);
  if (there.has(address)) ready(there.get(address), true);
  else page.image(address).then((picture) => { if (here) { there.set(address, picture); ready(picture); page.wake(); } }, () => {});
  return () => {
    if (!here) return;
    here = false;
    const left = used.get(address) - 1;
    if (left) used.set(address, left); else { used.delete(address); there.delete(address); page.drop(address); }
  };
}

// `change(k)` from 0 to 1 within `seconds`. `run` goes on with all of them and says whether any is left.
export function animate(page, seconds, change) {
  if (page.still) return change(1);
  change(0);
  moving.add({ at: 0, seconds, change });
  page.wake();
}
export function run(passed) {
  for (const one of moving) {
    one.at = Math.min(1, one.at + passed / one.seconds);
    one.change(1 - (1 - one.at) ** 3);
    if (one.at === 1) moving.delete(one);
  }
  return moving.size > 0;
}

// How much of a picture a box shows, filled as a cover is.
export const filled = (picture, width, height) => { const wide = picture.image.width / picture.image.height, own = width / height; return wide > own ? [own / wide, 1] : [1, wide / own]; };

export function box(page, width, height, { radius = look.radius, color = "#23252d", clear = 1, gloss = 0, picture = null, blur = 0 } = {}) {
  const uniforms = {
    map: { value: blank(page) }, size: { value: new Vector2(width, height) }, fit: { value: new Vector2(1, 1) }, tone: { value: new Vector3().setFromColor(new Color(color)) },
    has: { value: 0 }, clear: { value: clear }, radius: { value: Math.min(radius, width / 2, height / 2) }, sheen: { value: -9 }, gloss: { value: gloss }, blur: { value: blur },
  };
  const shape = new Mesh(new PlaneGeometry(width, height), new ShaderMaterial({ uniforms, vertexShader: VERTEX, fragmentShader: FRAGMENT, transparent: true, depthTest: false, depthWrite: false }));
  if (picture) shape.userData.free = borrow(page, picture, (texture, known) => {
    uniforms.map.value = texture;
    uniforms.fit.value.set(...filled(texture, width, height));
    if (known) uniforms.has.value = 1; else animate(page, 0.35, (k) => { uniforms.has.value = k; });
  });
  return shape;
}
// A cover, with the name on it when there is no picture.
export function cover(page, address, name, width, height, options) {
  const shape = box(page, width, height, { gloss: 1, picture: address, ...options });
  if (!address && name) { const label = page.text(name, { size: 15, weight: 700, color: "#ffffffcc", width: width - 20, lines: 4, align: "center" }); label.position.z = 0.5; label.renderOrder = 2; label.material.depthTest = false; shape.add(label); }
  return shape;
}
// Puts a shape's top left corner there, in points from its parent's.
export function put(parent, shape, left, top, z = 1) {
  const { width = shape.geometry.parameters.width, height = shape.geometry.parameters.height } = shape.userData;
  shape.position.set(left + width / 2, -top - height / 2, z);
  shape.material.depthTest = false;
  // In this order also when the card they are on is turned.
  shape.renderOrder = z;
  parent.add(shape);
  return shape;
}
// "★ 7.4  2026 · Movie · Drama"
export function rated(page, parent, item, rest, left, top, width, color, size = 13) {
  let used = 0;
  if (item.rating) used = put(parent, page.text(`★ ${item.rating.toFixed(1)}`, { size, weight: 700, color: look.star }), left, top).userData.width + 7;
  if (rest && width - used > 30) put(parent, page.text(rest, { size, weight: 500, color, width: width - used }), left + used, top);
}
// Takes a shape away with all it holds, its pictures too.
export function discard(page, shape) {
  shape.traverse((one) => one.userData.free?.());
  page.remove(shape);
}
// How see-through everything in a group is.
export function fade(group, light) {
  group.traverse(({ material }) => { if (!material) return; if (material.uniforms?.clear) material.uniforms.clear.value = light * (material.userData.clear ??= material.uniforms.clear.value); else material.opacity = light; });
}
// From nothing to a colour, downward or, with `up`, upward.
export function shade(page, width, height, color, up = false) {
  const canvas = page.canvas(4, 128), c = canvas.getContext("2d"), fill = c.createLinearGradient(0, up ? 128 : 0, 0, up ? 0 : 128);
  fill.addColorStop(0, `${color}00`); fill.addColorStop(up ? 0.26 : 0.9, color);
  c.fillStyle = fill; c.fillRect(0, 0, 4, 128);
  const shape = new Mesh(new PlaneGeometry(width, height), new MeshBasicMaterial({ map: page.texture(canvas), transparent: true, depthTest: false, depthWrite: false }));
  return shape;
}
// A longer or a wider lens: with a long one what stands at the sides leans less.
export function lens(page, fov) {
  const { camera } = page;
  camera.fov = fov; camera.position.z = page.height / 2 / Math.tan((fov * Math.PI) / 360); camera.updateProjectionMatrix();
}
