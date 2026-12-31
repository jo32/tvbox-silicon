import { BoxGeometry, Color, Mesh, PlaneGeometry, ShaderMaterial, Vector2, Vector3 } from "three";
import { blank, borrow, filled } from "./draw.js";
import { grey, palette } from "./room.js";

// A book small enough for a shelf of hundreds: one box, one shader. The cover, the back with its name, and the pages between them.
const VERTEX = `varying vec2 q; varying vec3 n, w, p; void main(){ q = uv; n = normal; p = position; w = normalize((modelMatrix * vec4(normal, 0.)).xyz); gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.); }`;
const FRAGMENT = `varying vec2 q; varying vec3 n, w, p; uniform sampler2D map, words; uniform vec2 fit; uniform vec3 cloth, size; uniform float has, light, shine, soft;
void main(){ vec3 c; float lit = clamp(dot(normalize(w), normalize(vec3(-.42, .5, .9))) * .5 + .56, .3, 1.1), board = max(size.z * .06, 1.2);
  if (n.z > .5) { vec2 d = vec2(p.x, abs(p.y)) - size.xy * .5 + 3.; if (d.x > 0. && d.y > 0. && length(d) > 3.) discard;
    c = mix(cloth * (1. - .25 * q.y), texture2D(map, (q - .5) * fit + .5).rgb, has); float fold = q.x * size.x;
    c *= 1. - .34 * (1. - smoothstep(0., 1.6, abs(fold - size.x * .055))) - .16 * (1. - smoothstep(0., size.x * .05, fold));
    float band = 1. - smoothstep(0., .3, abs(q.x + q.y * .4 - shine)); c += band * .1 + (1. - smoothstep(0., 1.2, size.x - fold)) * .12; }
  else if (n.x < -.5) { float round = 1. - pow(abs(q.x * 2. - 1.), 3.) * .42; c = cloth * round; c = mix(c, vec3(.98, .95, .87) * round, texture2D(words, q).a * .92); }
  else if (n.z < -.5) c = cloth * .8;
  else { float at = p.z + size.z * .5; bool cover = at < board || at > size.z - board;
    c = cover ? cloth * .9 : vec3(.95, .915, .84) * (.84 + .1 * sin(at * 5.2) + .06 * sin(at * 1.7)); }
  gl_FragColor = vec4(c * lit * light, 1.); }`;

const far = /[\u2e80-\u9fff\uac00-\ud7af\uf900-\ufaff\uff00-\uffef]/;
const FACE = `-apple-system, "PingFang SC", "Hiragino Sans", "Apple SD Gothic Neo", sans-serif`;
// The name along a book's back: letters one under the other in Chinese, Japanese and Korean, lying on their side in others.
export function lettered(page, name, author, width = 64, height = 512) {
  const canvas = page.canvas(width, height), c = canvas.getContext("2d"), own = [...String(name)];
  c.fillStyle = "#fff"; c.textBaseline = "middle"; c.textAlign = "center";
  const top = height * 0.075, room = height * 0.62;
  if (own.filter((one) => far.test(one)).length > own.length / 2) {
    const letters = own.filter((one) => one.trim()), size = Math.min(width * 0.62, Math.max(width * 0.36, room / letters.length / 1.08)), most = Math.floor(room / size / 1.08), shown = letters.length > most ? [...letters.slice(0, most - 1), "\u22ee"] : letters;
    c.font = `700 ${size}px ${FACE}`;
    shown.forEach((one, i) => {
      const y = top + size * 1.08 * (i + 0.5);
      if (/[a-z0-9]/i.test(one) || !/[\u30fc\uff08\uff09\uff5e\u2014()\-~]/.test(one)) c.fillText(one, width / 2, y);
      else { c.save(); c.translate(width / 2, y); c.rotate(Math.PI / 2); c.fillText(one, 0, 0); c.restore(); }
    });
  } else {
    let size = width * 0.52;
    c.save(); c.translate(width / 2, top); c.rotate(Math.PI / 2); c.textAlign = "left";
    c.font = `700 ${size}px ${FACE}`;
    while (size > width * 0.3 && c.measureText(name).width > room) c.font = `700 ${size -= 2}px ${FACE}`;
    c.fillText(name, 0, 0, room); c.restore();
  }
  const by = [...String(author ?? "")].filter((one) => one.trim()).slice(0, 12);
  if (by.length) {
    c.globalAlpha = 0.75;
    c.save(); c.translate(width / 2, height * 0.95); c.rotate(Math.PI / 2); c.textAlign = "right"; c.font = `600 ${width * 0.3}px ${FACE}`; c.fillText(String(author).slice(0, 20), 0, 0, height * 0.21); c.restore();
  }
  c.globalAlpha = 0.5; for (const y of [0.03, 0.968]) c.fillRect(width * 0.12, height * y, width * 0.76, 2.5);
  return page.texture(canvas);
}

// As thick as it is long.
export const thickness = (item, width) => width * Math.min(0.34, 0.1 + Math.sqrt(Math.max(1, item.count ?? 30)) * 0.009);
export function volume(page, item, width, { height = width * 1.44, thick = thickness(item, width), dress = () => {} } = {}) {
  const u = { map: { value: blank(page) }, words: { value: lettered(page, item.name, item.author) }, fit: { value: new Vector2(1, 1) }, cloth: { value: new Vector3() }, size: { value: new Vector3(width, height, thick) }, has: { value: 0 }, light: { value: 1 }, shine: { value: -9 }, soft: { value: 0 } };
  const paint = (made) => { const own = new Color().copy(made.main).lerp(made.deep, 0.35); u.cloth.value.set(own.r, own.g, own.b); book.userData.hues = made; dress(made); };
  const book = new Mesh(new BoxGeometry(width, height, thick), new ShaderMaterial({ uniforms: u, vertexShader: VERTEX, fragmentShader: FRAGMENT }));
  // Without a picture each has a cloth of its own.
  const plain = grey(); let sum = 0; for (const one of String(item.name)) sum = (sum * 31 + one.codePointAt(0)) % 997;
  plain.main.setHSL(sum / 997, 0.42, 0.4); plain.deep.setHSL(sum / 997, 0.5, 0.16); plain.light.setHSL(sum / 997, 0.5, 0.66);
  paint(item.poster ? grey() : plain);
  let title = null;
  const named = () => { if (title) return; title = page.text(item.name, { size: Math.max(10, width * 0.125), weight: 700, color: "#fbf3e0", width: width * 0.74, lines: 5, align: "center" }); title.position.set(width * 0.03, height * 0.12, thick / 2 + 0.6); book.add(title); };
  if (!item.poster) named();
  const release = item.poster ? borrow(page, item.poster, (picture) => {
    u.map.value = picture; u.fit.value.set(...filled(picture, width, height)); u.has.value = 1;
    try { paint(palette(page, item.poster, picture)); } catch { /* Keeps the plain cloth. */ }
  }) : null;
  book.userData.free = () => { release?.(); u.words.value.dispose(); };
  book.userData.u = u; book.userData.thick = thick; book.userData.width = width; book.userData.height = height;
  return book;
}

// A soft dark or coloured spot behind or under something.
export function spot(width, height, color, opacity) {
  const tone = new Color(color), u = { tone: { value: new Vector3(tone.r, tone.g, tone.b) }, clear: { value: opacity } };
  const shape = new Mesh(new PlaneGeometry(width, height), new ShaderMaterial({ uniforms: u, transparent: true, depthWrite: false, vertexShader: "varying vec2 q; void main(){ q = uv; gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.); }",
    fragmentShader: "varying vec2 q; uniform vec3 tone; uniform float clear; void main(){ float d = length(q - .5) * 2.; gl_FragColor = vec4(tone, max(0., exp(-d * d * 4.) - .018) * clear); }" }));
  shape.userData.u = u;
  return shape;
}
