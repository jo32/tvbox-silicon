import { BoxGeometry, Color, CylinderGeometry, DoubleSide, Group, Mesh, MeshBasicNodeMaterial, PlaneGeometry } from "three";
import { abs, clamp, cos, dot, float, Fn, frontFacing, max, mix, modelWorldMatrix, normalize, normalWorld, positionLocal, select, sin, smoothstep, texture, uniform, uv, vec2, vec3, vec4 } from "three/tsl";
import { borrow, filled } from "./draw.js";
import { palette, grey } from "./room.js";

// A book as it is bound: boards or a soft cover, a spine with its name, a block of pages, and leaves that bend as they turn. It is 2
// high and stands around 0. Its back is on the left.
export const HIGH = 2, WIDE = 1.4;
const SUN = [-0.45, 0.6, 0.9];

function drawn(page, width, height, draw) { const canvas = page.canvas(width, height); draw(canvas.getContext("2d"), width, height); return page.texture(canvas); }
const paper = (c, w, h, tone) => { c.fillStyle = tone; c.fillRect(0, 0, w, h); const g = c.createLinearGradient(0, 0, w * 0.16, 0); g.addColorStop(0, "#0000002e"); g.addColorStop(1, "#00000000"); c.fillStyle = g; c.fillRect(0, 0, w * 0.16, h); };

// A page of print: a head, paragraphs, a number.
const print = (page, seed) => drawn(page, 360, 512, (c, w, h) => {
  paper(c, w, h, "#f6f1e4");
  let n = seed * 7919 + 13;
  const any = () => (n = (n * 48271) % 2147483647) / 2147483647;
  c.fillStyle = "#4a443a";
  c.globalAlpha = 0.5; c.fillRect(w * 0.36, 34, w * 0.28, 3); c.fillRect(w * 0.47, h - 32, w * 0.06, 3);
  c.globalAlpha = 0.62;
  for (let y = 66; y < h - 56; y += 13) { const last = any() < 0.17, first = any() < 0.15; c.fillRect(44 + (first ? 18 : 0), y, (w - 88) * (last ? 0.3 + any() * 0.5 : 1) - (first ? 18 : 0), 4.4); }
});
// A page of a comic: panels cut out of the cover's own picture, some of them only in ink.
const panels = (page, seed, picture) => drawn(page, 360, 512, (c, w, h) => {
  paper(c, w, h, "#fbfaf6");
  let n = seed * 6151 + 29;
  const any = () => (n = (n * 48271) % 2147483647) / 2147483647, rows = 3, gap = 8, edge = 22, high = (h - edge * 2 - gap * (rows - 1)) / rows;
  for (let r = 0; r < rows; r++) {
    const cut = any() < 0.3 ? 1 : 0.36 + any() * 0.28, spans = cut === 1 ? [[0, 1]] : [[0, cut], [cut, 1]];
    for (const [a, b] of spans) {
      const x = edge + (w - edge * 2) * a + (a ? gap / 2 : 0), width = (w - edge * 2) * (b - a) - (spans.length > 1 ? gap / 2 : 0), y = edge + r * (high + gap);
      c.fillStyle = ["#d9d6cd", "#bdb9ae", "#efece4"][Math.floor(any() * 3)]; c.fillRect(x, y, width, high);
      if (picture) {
        const { width: pw, height: ph } = picture.image, zoom = 0.3 + any() * 0.35, sw = pw * zoom, sh = Math.min(ph * 0.9, sw * high / width);
        c.drawImage(picture.image, (pw - sw) * any(), (ph - sh) * any(), sw, sh, x, y, width, high);
      }
      c.strokeStyle = "#17150f"; c.lineWidth = 2.5; c.strokeRect(x, y, width, high);
      if (any() < 0.55) { c.fillStyle = "#fff"; c.beginPath(); c.ellipse(x + width * (0.25 + any() * 0.5), y + 24, Math.min(width * 0.3, 38), 15, 0, 0, 7); c.fill(); c.lineWidth = 1.5; c.stroke(); }
    }
  }
});

// `soft`: a comic's cover, thin and as large as its pages; else boards that stand over them.
export function book(page, { name, author, poster, overview }, { soft = false, thick = 0.3, dress = () => {} } = {}) {
  const group = new Group(), hinge = new Group(), light = uniform(1), cloth = uniform(new Color()), deep = uniform(new Color()), has = uniform(0), fit = uniform(vec2(1, 1)), sun = vec3(...SUN).normalize();
  const board = soft ? 0.014 : 0.036, over = soft ? 0 : 0.045, w = WIDE - over, h = HIGH - over * 2, d = thick - board * 2;
  const blank = page.texture(page.canvas(2, 2)), art = texture(blank), shade = (n) => dot(n, sun).mul(0.42).add(0.62).max(0.3);
  const colours = (made) => { cloth.value.copy(made.main).lerp(made.deep, 0.45); deep.value.copy(made.deep); dress(made); };
  const lit = (color, options) => { const m = new MeshBasicNodeMaterial(options); m.colorNode = color.mul(shade(normalWorld)).mul(light); return m; };

  const cover = lit(cloth), cream = lit(vec3(0.86, 0.82, 0.73));
  // The picture on the front, with the groove a cover folds along and a sheen that moves as it turns.
  const front = new MeshBasicNodeMaterial();
  front.colorNode = Fn(() => {
    const at = uv(), picture = mix(cloth, art.sample(at.sub(0.5).mul(fit).add(0.5)).rgb, has), x = at.x.mul(WIDE), fold = soft ? 0.05 : 0.1;
    const groove = smoothstep(0, 0.028, abs(x.sub(fold))).mul(0.3).add(0.7), n = normalWorld, sheen = smoothstep(0.3, 0, abs(at.x.add(at.y.mul(0.35)).sub(n.x.mul(2.4)).sub(0.75))).mul(soft ? 0.13 : 0.08);
    return picture.mul(groove).mul(shade(n)).add(sheen).mul(light);
  })();
  const add = (parent, geometry, material, x, y, z) => { const mesh = new Mesh(geometry, material); mesh.position.set(x, y, z); parent.add(mesh); return mesh; };
  const lid = new BoxGeometry(WIDE, HIGH, board);
  add(group, lid, cover, 0, 0, -thick / 2 + board / 2);
  hinge.position.set(-WIDE / 2, 0, thick / 2 - board / 2);
  add(hinge, lid, cover, WIDE / 2, 0, 0);
  add(hinge, new PlaneGeometry(WIDE, HIGH), front, WIDE / 2, 0, board / 2 + 0.001);
  const inside = add(hinge, new PlaneGeometry(WIDE - 0.04, HIGH - 0.04), cream, WIDE / 2, 0, -board / 2 - 0.001); inside.rotation.y = Math.PI;
  group.add(hinge);

  // Its back, rounded, with the name along it.
  const back = drawn(page, 128, 1024, (c, bw, bh) => {
    c.clearRect(0, 0, bw, bh); c.fillStyle = "#fff"; c.textBaseline = "middle";
    c.save(); c.translate(bw / 2, bh * 0.1); c.rotate(Math.PI / 2);
    let size = 58;
    const face = (s) => `700 ${s}px -apple-system, "PingFang SC", "Hiragino Sans", "Apple SD Gothic Neo", sans-serif`;
    c.font = face(size);
    while (size > 24 && c.measureText(name).width > bh * 0.56) c.font = face(size -= 4);
    c.fillText(name, 0, 0, bh * 0.6);
    c.globalAlpha = 0.75; c.font = face(30); c.textAlign = "right"; c.fillText((author ?? "").slice(0, 24), bh * 0.8, 0, bh * 0.2);
    c.restore();
    if (!soft) { c.globalAlpha = 0.6; for (const y of [0.055, 0.07, 0.93, 0.945]) c.fillRect(bw * 0.1, bh * y, bw * 0.8, 4); }
  });
  const spine = new MeshBasicNodeMaterial({ side: DoubleSide }), letters = texture(back, vec2(float(1).sub(uv().x), uv().y)).a;
  spine.colorNode = mix(cloth, vec3(0.97, 0.93, 0.82), letters.mul(0.9)).mul(shade(normalWorld)).mul(light);
  const bent = add(group, new CylinderGeometry(1, 1, HIGH, 32, 1, true, Math.PI, Math.PI), spine, -WIDE / 2, 0, 0); bent.scale.set(soft ? 0.006 : thick * 0.2, 1, thick / 2);

  // The pages between them: seen from the side, many thin lines.
  const block = new MeshBasicNodeMaterial(), first = texture(blank), there = uniform(0);
  block.colorNode = Fn(() => {
    const n = normalWorld, sheets = sin(positionLocal.z.mul(520)).mul(0.07).add(sin(positionLocal.z.mul(147)).mul(0.05)).add(0.88);
    return vec3(0.93, 0.89, 0.8).mul(sheets).mul(shade(n)).mul(light);
  })();
  add(group, new BoxGeometry(w, h, d), block, -over / 2, 0, 0);
  const top = new MeshBasicNodeMaterial(); top.colorNode = mix(vec3(0.93, 0.89, 0.8), first.sample(uv()).rgb, there).mul(shade(normalWorld)).mul(light);
  add(group, new PlaneGeometry(w, h), top, -over / 2, 0, d / 2 + 0.002);

  // Leaves, turned about the back: each bends as far as it is late.
  const faces = Array.from({ length: 4 }, () => texture(blank)), leaves = [];
  const sheet = new PlaneGeometry(w, h, 18, 1).translate(w / 2, 0, 0);
  for (let i = 0; i < 9; i++) {
    const turn = uniform(0), bend = uniform(0.001), m = new MeshBasicNodeMaterial({ side: DoubleSide });
    const s = positionLocal.x.div(w), a = turn.add(bend.mul(s)), n = normalize(modelWorldMatrix.mul(vec4(sin(a).negate(), 0, cos(a), 0)).xyz);
    m.positionNode = vec3(sin(a).sub(sin(turn)).div(bend).mul(w), positionLocal.y, cos(turn).sub(cos(a)).div(bend).mul(w));
    const right = faces[(i * 2) % 4].sample(uv()).rgb, left = faces[(i * 2 + 1) % 4].sample(vec2(float(1).sub(uv().x), uv().y)).rgb;
    m.colorNode = mix(vec3(0.93, 0.89, 0.8), select(frontFacing, right, left), there).mul(shade(select(frontFacing, n, n.negate()))).mul(light);
    const leaf = add(group, sheet, m, -WIDE / 2, 0, d / 2 + 0.004); leaf.frustumCulled = false; leaf.visible = false;
    leaves.push({ leaf, turn, bend });
  }
  let made = false;
  const fill = (picture) => { made = true; first.value = soft ? panels(page, 1, picture) : print(page, 1); faces.forEach((face, i) => { face.value = soft ? panels(page, i + 2, picture) : print(page, i + 2); }); there.value = 1; };
  let picture = null;
  colours(grey());
  group.userData.free = poster ? borrow(page, poster, (found) => {
    picture = found; art.value = found; has.value = 1; fit.value.set(...filled(found, WIDE, HIGH));
    try { colours(palette(page, poster, found)); } catch { /* Keeps the plain cloth. */ }
    if (made) fill(found);
  }) : null;
  return {
    group, light,
    // 0 shut, 1 open in the middle, its leaves on the way one after the other.
    open(k) {
      if (k > 0 && !made) fill(picture);
      const ease = (v) => { const x = Math.min(1, Math.max(0, v)); return x * x * (3 - 2 * x); }, lid = ease(k / 0.55);
      hinge.rotation.y = -lid * 3.02;
      leaves.forEach(({ leaf, turn, bend }, i) => {
        const from = 0.1 + i * 0.07, t = ease((k - from) / 0.36);
        leaf.visible = k > 0.03;
        leaf.position.z = d / 2 + 0.004 + (leaves.length - i) * 0.002;
        turn.value = t * (3.0 - i * 0.022); bend.value = Math.sin(t * Math.PI) * (i % 2 ? 0.95 : 0.7) + 0.02;
      });
    },
  };
}
