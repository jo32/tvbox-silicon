import { AdditiveBlending, BoxGeometry, CircleGeometry, Color, CylinderGeometry, DoubleSide, ExtrudeGeometry, Group, Mesh, MeshBasicNodeMaterial, PlaneGeometry, RingGeometry, Shape, Vector2 } from "three";
import { abs, cameraPosition, Discard, dot, exp, float, Fn, fwidth, If, length, max, mix, modelWorldMatrix, mx_fractal_noise_float, mx_noise_float, normalize, normalLocal, normalWorld, positionLocal, positionWorld, pow, sign, sin, smoothstep, sqrt, texture, uniform, uv, vec2, vec3, vec4 } from "three/tsl";
import { borrow } from "./draw.js";
import { palette, grey } from "./room.js";

// Records of coloured, marbled vinyl, the blocks of wood they wait in, and bars of light. A record is 2 wide and faces the camera.
const THICK = 0.028, LABEL = 0.35;
let shapes = null, seeds = 0;
const shape = () => shapes ??= {
  face: new RingGeometry(LABEL - 0.01, 1, 128, 1), side: new CylinderGeometry(1, 1, THICK, 128, 1, true).rotateX(Math.PI / 2), label: new CircleGeometry(LABEL, 64), hole: new CircleGeometry(0.022, 24),
};

// A shape that lives on when a record goes: freed with the page.
function keep(mesh) { mesh.geometry.dispose = () => {}; return mesh; }

// `dress(palette)` colours what stands with it. `picture`: the cover is on all of the record, not only on its label.
export function record(page, song, { whole = false, dress = () => {} } = {}) {
  const group = new Group(), turning = new Group(), seed = uniform(0), own = { group, turning, ready: false };
  const main = uniform(new Color()), deep = uniform(new Color()), light = uniform(new Color()), dim = uniform(1), under = uniform(0), floor = uniform(-99), has = uniform(0), warm = uniform(0);
  const lamps = [uniform(vec3(-2.4, 4.2, 5)), uniform(vec3(4.5, 2.4, -2))];
  const blank = page.texture(page.canvas(2, 2)), art = texture(blank);
  const paint = (made) => { main.value.copy(made.main); deep.value.copy(made.deep); light.value.copy(made.light); dress(made); };

  const vinyl = new MeshBasicNodeMaterial({ side: DoubleSide });
  vinyl.colorNode = Fn(() => {
    If(positionWorld.y.lessThan(floor), () => { Discard(); });
    const p = positionLocal.xy, r = length(p), q = p.mul(1.15).add(seed);
    // Colour poured into colour.
    const bend = vec2(mx_noise_float(vec3(q, 1)), mx_noise_float(vec3(q, 9))), cloud = mx_fractal_noise_float(vec3(q.mul(1.25).add(bend.mul(0.9)), 4), 3), wisp = mx_noise_float(vec3(q.mul(2.1).sub(bend), 15));
    const poured = mix(mix(main, deep, smoothstep(0.02, 0.5, cloud).mul(0.85)), light, smoothstep(0.2, 0.75, wisp).mul(0.45));
    const base = whole ? mix(poured, art.sample(p.mul(0.5).add(0.5)).rgb, has) : poured;
    // The groove throws light along itself: fans of light, as on every record.
    const along = normalize(modelWorldMatrix.mul(vec4(p.y.negate(), p.x, 0, 0)).xyz), eye = normalize(cameraPosition.sub(positionWorld)), te = dot(along, eye);
    const fan = (lamp, sharp) => { const tl = dot(along, normalize(lamp.sub(positionWorld))); return pow(max(sqrt(max(float(1).sub(tl.mul(tl)), 0)).mul(sqrt(max(float(1).sub(te.mul(te)), 0))).sub(tl.mul(te)), 0), sharp); };
    const fine = sin(r.mul(520)).mul(float(1).sub(smoothstep(0.5, 1.6, fwidth(r).mul(520)))), uneven = mx_noise_float(vec3(r.mul(46), 0.5, seed)).mul(0.5).add(0.62).add(fine.mul(0.22));
    const gap = (at) => float(1).sub(smoothstep(0.003, 0.009, abs(r.sub(at)))), gaps = gap(0.53).add(gap(0.66)).add(gap(0.8)).add(gap(0.965)), cut = smoothstep(0.4, 0.43, r).mul(float(1).sub(smoothstep(0.965, 0.985, r)));
    const shine = fan(lamps[0], 70).mul(0.62).add(fan(lamps[1], 130).mul(0.34)).mul(mix(float(0.35), uneven, cut));
    const facing = abs(dot(normalWorld, normalize(lamps[0].sub(positionWorld)))).mul(0.42).add(0.24);
    // What the bar under it sends through.
    const lit = exp(positionWorld.y.sub(0.27).max(0).mul(-2.4)).mul(under);
    const body = base.mul(facing.add(lit.mul(0.95))).mul(mix(float(1), float(0.86), gaps.min(1))).add(mix(base, vec3(1), 0.5).mul(shine)).add(gaps.min(1).mul(shine).mul(0.3));
    return body.add(mix(base, vec3(1), 0.55).mul(smoothstep(0.984, 0.994, r)).mul(0.5)).mul(dim);
  })();
  const edge = new MeshBasicNodeMaterial({ side: DoubleSide });
  edge.colorNode = Fn(() => { If(positionWorld.y.lessThan(floor), () => { Discard(); }); return mix(main, vec3(1), 0.35).mul(normalWorld.y.mul(0.35).add(0.75)).mul(dim); })();
  const paper = new MeshBasicNodeMaterial();
  paper.colorNode = Fn(() => {
    If(positionWorld.y.lessThan(floor), () => { Discard(); });
    const p = positionLocal.xy, r = length(p).div(LABEL), printed = mix(mix(vec3(0.02), deep, 0.6), art.sample(p.div(LABEL * 2).add(0.5)).rgb, has);
    const ring = float(1).sub(smoothstep(0.004, 0.02, abs(r.sub(0.94)))).mul(0.35);
    return mix(printed, vec3(0.9), ring).mul(0.82).mul(dim);
  })();
  const dark = new MeshBasicNodeMaterial({ color: 0x050505 });
  for (const back of [0, 1]) {
    const face = new Group();
    face.rotation.y = back * Math.PI;
    const ring = keep(new Mesh(shape().face, vinyl)), middle = keep(new Mesh(shape().label, paper)), hole = keep(new Mesh(shape().hole, dark));
    ring.position.z = THICK / 2; middle.position.z = THICK / 2 + 0.003; hole.position.z = THICK / 2 + 0.006;
    face.add(ring, middle, hole); turning.add(face);
  }
  turning.add(keep(new Mesh(shape().side, edge)));
  group.add(turning);
  // Another song on the same record. `ready`: its picture is there, or it has none.
  own.take = (next) => {
    group.userData.free?.();
    seed.value = (seeds++ * 3.7) % 40; has.value = 0; art.value = blank; own.ready = !next.poster; group.userData.free = null;
    paint(grey());
    if (next.poster) group.userData.free = borrow(page, next.poster, (picture) => {
      art.value = picture; has.value = 1; own.ready = true;
      try { paint(palette(page, next.poster, picture)); } catch { /* A picture that can't be read keeps the plain colours. */ }
    });
  };
  own.take(song);
  return Object.assign(own, { dim, under, floor, lamps });
}

// A bar of light, lit from its middle outward, with what it sheds on the table before and behind it.
export function bar(length_, color = "#ffffff", { spill = 0.5, table = 3.2 } = {}) {
  const group = new Group(), lit = uniform(0), power = uniform(1), tone = uniform(new Color(color)), half = length_ / 2;
  const tube = new MeshBasicNodeMaterial();
  tube.colorNode = mix(vec3(0.012), vec3(tone).mul(3.2).add(0.6), float(1).sub(smoothstep(lit.mul(half).sub(0.05), lit.mul(half).add(0.001), abs(positionLocal.x))).mul(lit.greaterThan(0.001).select(1, 0)).mul(power));
  const ends = new MeshBasicNodeMaterial({ color: 0x0b0b0c });
  group.add(new Mesh(new BoxGeometry(length_, 0.034, 0.034), tube));
  for (const side of [-1, 1]) { const end = new Mesh(new BoxGeometry(0.16, 0.042, 0.05), ends); end.position.x = side * (half + 0.07); group.add(end); }
  const pool = new MeshBasicNodeMaterial({ transparent: true, depthWrite: false, blending: AdditiveBlending });
  const on = positionLocal.xy, away = length(vec2(max(abs(on.x).sub(lit.mul(half)), 0), on.y));
  pool.colorNode = vec3(tone).mul(spill).mul(lit).mul(power).mul(float(1).div(away.mul(away).mul(15).add(1)).sub(0.022).max(0)).mul(float(1).sub(smoothstep(table * 0.55, table, away)));
  const flat = new Mesh(new PlaneGeometry(length_ + table * 2, table * 2), pool);
  flat.rotation.x = -Math.PI / 2; flat.position.y = -0.03;
  group.add(flat);
  return { group, lit, power, tone };
}

// A block of walnut with a slot sawn into it, 0.1 above the table's 0 at its deepest: a record stands in it. A bar of light lies before it,
// the table mirrors it, and a name is cut into its front.
const WIDE = 2.16, FRONT = 0.27, BACK = 0.36, TABLE = -0.03, LIGHT = 0.47;
let block = null;
function sawn() {
  if (block) return block;
  // Seen from its end: z to the right, y up.
  const end = new Shape([[-0.34, TABLE + 0.012], [0.34, TABLE + 0.012], [0.3, FRONT - 0.02], [0.28, FRONT], [0.036, FRONT], [0.036, 0.084], [-0.036, 0.084], [-0.036, BACK], [-0.26, BACK], [-0.28, BACK - 0.02]].map(([z, y]) => new Vector2(z, y)));
  block = new ExtrudeGeometry(end, { depth: WIDE - 0.024, bevelEnabled: true, bevelThickness: 0.012, bevelSize: 0.012, bevelSegments: 3, curveSegments: 1 }).rotateY(-Math.PI / 2).translate(WIDE / 2 - 0.012, 0, 0);
  return block;
}
export function stand(page, name) {
  const group = new Group(), main = uniform(new Color("#777")), dim = uniform(1), light = bar(WIDE - 0.2), planks = new Group();
  const wood = (mirrored) => {
    const made = new MeshBasicNodeMaterial();
    made.colorNode = Fn(() => {
      const p = positionLocal, n = normalLocal;
      // The grain runs along the block, through it: rings that bend a little.
      const bend = mx_noise_float(vec3(p.x.mul(0.9), p.y.mul(3), p.z.mul(3))).mul(0.12), ring = length(vec2(p.y.add(0.55).add(bend), p.z.sub(0.12).add(bend.mul(0.6)))).mul(120);
      const rings = sin(ring).mul(0.5).add(0.5), pores = smoothstep(0.25, 0.7, mx_noise_float(vec3(p.x.mul(7), p.y.mul(150), p.z.mul(150))));
      const tone = mix(vec3(0.2, 0.098, 0.048), vec3(0.42, 0.235, 0.125), rings.mul(0.55).add(bend.mul(2.4)).add(0.25)).mul(float(1).sub(pores.mul(0.35)));
      const body = mix(tone, main.mul(0.6), 0.1);
      // The bar is a line of light: what faces it is bright, and less so with every step away.
      const over = max(abs(p.x).sub((WIDE - 0.2) / 2), 0), to = vec3(over.negate().mul(sign(p.x)), p.y.negate(), float(LIGHT).sub(p.z)), far = dot(to, to);
      const lit = max(dot(n, to), 0).div(far.add(0.012)).mul(0.24).mul(light.lit);
      // A little from above; hardly any gets into the slot, or under the record beside it.
      const near = abs(p.z), slot = smoothstep(0.03, 0.16, near).mul(0.7).add(0.3), chord = float(1).sub(smoothstep(0.5, 0.75, abs(p.x))), shade = mix(float(1), slot, chord.mul(max(n.y, 0))).mul(near.lessThan(0.05).select(smoothstep(0.02, FRONT, p.y).mul(0.4), 1));
      const above = max(dot(n, normalize(vec3(-0.35, 0.8, 0.5))), 0).mul(0.62).add(0.07);
      // Oil on the wood: its edges catch the light. The record's colour falls on the top.
      const rim = smoothstep(0.25, 0.7, n.y).mul(smoothstep(0.25, 0.7, n.z)).mul(0.3), fall = main.mul(max(n.y, 0)).mul(chord).mul(0.1);
      const all = body.mul(above.mul(shade).add(lit)).add(vec3(1, 0.93, 0.84).mul(rim).mul(0.4)).add(fall.mul(shade)).add(vec3(1).mul(lit.mul(lit)).mul(0.012)).mul(dim);
      return mirrored ? all.mul(exp(p.y.sub(TABLE).mul(-7))).mul(0.3) : all;
    })();
    return made;
  };
  const real = keep(new Mesh(sawn(), wood(false))), mirror = keep(new Mesh(sawn(), wood(true)));
  mirror.scale.y = -1; mirror.position.y = TABLE * 2;
  planks.add(real, mirror);
  light.group.position.set(0, 0, LIGHT);
  group.add(planks, light.group);
  // Cut into the front, which leans back a little.
  const words = new Group();
  words.position.set(0, 0.135, 0.336); words.rotation.x = -0.15;
  group.add(words);
  const write = (name) => {
    for (const old of [...words.children]) { words.remove(old); old.material.map?.dispose(); old.material.dispose(); old.geometry.dispose(); }
    if (!name?.trim()) return;
    const size = 0.0031, face = page.text(name, { size: 40, weight: 650, color: "#ffffff", width: 590, align: "center" });
    // The far edge of the cut catches the light, the rest is dark.
    for (const [i, [tone, y]] of [["#e8b98a", -0.0045], ["#050201", 0]].entries()) {
      const letter = i ? face : new Mesh(face.geometry.clone(), face.material.clone());
      letter.material.color.set(tone); letter.material.depthWrite = false; letter.scale.setScalar(size); letter.position.set(0, y, i * 0.001); letter.renderOrder = i + 1;
      words.add(letter);
    }
  };
  write(name);
  return {
    group, planks, main, dim, write,
    set lit(value) { light.lit.value = value; },
    set light(value) { dim.value = value; light.power.value = value; for (const [i, one] of words.children.entries()) one.material.opacity = value * (i ? 1 : 0.45); },
  };
}
