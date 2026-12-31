import { Color, Group, Mesh, PlaneGeometry, ShaderMaterial, Vector2, Vector3 } from "three";
import { blank, borrow, filled } from "./draw.js";
import { grey, palette } from "./room.js";
import { volume } from "./volume.js";

// A record in points, for pages of many: flat, its light stays where it is while it turns.
const FRAGMENT = `varying vec2 q; uniform sampler2D map; uniform vec2 fit; uniform vec3 main, deep; uniform float has, turn, clear;
void main(){ vec2 p = (q - .5) * 2.02; float r = length(p), alpha = (1. - smoothstep(.985, 1., r)) * clear; if (alpha < .01) discard;
  float s = sin(turn), c = cos(turn); vec2 o = vec2(p.x * c - p.y * s, p.x * s + p.y * c); float a = atan(p.y, p.x);
  float swirl = sin(o.x * 5. + sin(o.y * 4.3) * 1.7) * sin(o.y * 3.7 + sin(o.x * 3.1) * 2.1); vec3 v = mix(deep * .7, main * .8, .5 + .5 * smoothstep(-.6, .6, swirl));
  float groove = .9 + .1 * sin(r * 210.), fan = pow(abs(cos(a - 2.2)), 22.) * .5 + pow(abs(cos(a - .75)), 60.) * .3; for (int i = 0; i < 3; i++) groove -= .25 * (1. - smoothstep(0., .008, abs(r - .52 - float(i) * .15)));
  v = v * (.55 + .5 * groove) + mix(main, vec3(1.), .55) * fan * groove * .8 + smoothstep(.965, .985, r) * .16;
  vec3 label = mix(main * .7, texture2D(map, o / .74 * .5 * fit + .5).rgb, has); v = mix(label, v, smoothstep(.36, .372, r)); v *= smoothstep(.026, .036, r); gl_FragColor = vec4(v, alpha); }`;
export function vinyl(page, address, size, dress = () => {}) {
  const u = { map: { value: blank(page) }, fit: { value: new Vector2(1, 1) }, main: { value: new Vector3() }, deep: { value: new Vector3() }, has: { value: 0 }, turn: { value: 0 }, clear: { value: 1 } };
  const paint = ({ main, deep, light }) => { u.main.value.set(main.r, main.g, main.b); u.deep.value.set(deep.r, deep.g, deep.b); dress({ main, deep, light }); };
  paint(grey());
  const disc = new Mesh(new PlaneGeometry(size, size), new ShaderMaterial({ uniforms: u, transparent: true, depthWrite: false, vertexShader: "varying vec2 q; void main(){ q = uv; gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.); }", fragmentShader: FRAGMENT }));
  if (address) disc.userData.free = borrow(page, address, (picture) => { u.map.value = picture; u.fit.value.set(...filled(picture, 1, 1)); u.has.value = 1; try { paint(palette(page, address, picture)); } catch { /* Plain. */ } });
  disc.userData.u = u;
  return disc;
}

// A cardboard sleeve, with the picture upside down in the floor before it when `mirror`.
export function sleeve(page, item, size, { mirror = 0, dress } = {}) {
  const own = new Group(), card = volume(page, { ...item, author: "", count: 1 }, size, { height: size, thick: Math.max(3, size * 0.022), dress });
  own.add(card); own.userData.card = card;
  if (mirror && item.poster) {
    const u = { map: { value: blank(page) }, fit: { value: new Vector2(1, 1) }, has: { value: 0 }, power: { value: mirror } };
    const face = new Mesh(new PlaneGeometry(size, size * 0.5), new ShaderMaterial({ uniforms: u, transparent: true, depthWrite: false, vertexShader: "varying vec2 q; void main(){ q = uv; gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.); }", fragmentShader: "varying vec2 q; uniform sampler2D map; uniform vec2 fit; uniform float has, power; void main(){ vec3 c = texture2D(map, (vec2(q.x, (1. - q.y) * .5) - .5) * fit + .5).rgb; gl_FragColor = vec4(c, pow(q.y, 4.) * power * has); }" }));
    face.position.y = -size * 0.75 - 3; face.userData.free = borrow(page, item.poster, (picture) => { u.map.value = picture; u.fit.value.set(...filled(picture, 1, 1)); u.has.value = 1; });
    own.add(face); own.userData.mirror = u;
  }
  return own;
}
