// Sews the store's T-shirt from two flat pieces, hangs it on a hanger, lets it settle, and keeps the shape it has then:
// website/src/store/shirt-mesh.json, which shirt.ts draws. Run it after changing the cut: node Scripts/sew-shirt.mjs
import { writeFileSync } from "node:fs";
import { resolve } from "node:path";

// MARK: The cut, half of each piece, from the middle of the neck round to the middle of the hem
// The kinds of edge: 0 neck, 1 sewn, 2 hem or cuff.
const HEM = -0.88, ARMPIT = [0.56, 0.235], SHOULDER = [0.53, 0.742], CELL = 0.0225;
const curve = (a, b, c, n) => Array.from({ length: n }, (_, i) => { const t = i / n, s = 1 - t; return [s * s * a[0] + 2 * s * t * b[0] + t * t * c[0], s * s * a[1] + 2 * s * t * b[1] + t * t * c[1]]; });
function pattern(back) {
  const dip = back ? 0.785 : 0.665, side = [
    [curve([0, dip], [0.155, dip], [0.19, 0.838], 12), 0],
    [curve([0.19, 0.838], [0.36, 0.8], SHOULDER, 8), 1],
    [curve(SHOULDER, [0.74, 0.605], [0.94, 0.35], 16), 1],
    [curve([0.94, 0.35], [0.812, 0.222], [0.685, 0.095], 12), 2],
    [curve([0.685, 0.095], [0.612, 0.175], ARMPIT, 10), 1],
    [curve(ARMPIT, [0.562, -0.3], [0.565, HEM], 18), 1],
    [curve([0.565, HEM], [0.27, HEM - 0.012], [0, HEM - 0.012], 14), 2],
  ];
  const points = [], kinds = [], edge = [];
  for (const [list, kind] of side) for (const p of list) { points.push(p); kinds.push(kind); }
  points.push([0, HEM - 0.012]);
  for (let i = 0; i + 1 < points.length; i++) {
    const a = points[i], b = points[i + 1];
    edge.push({ a, b, kind: kinds[i] }, { a: [-b[0], b[1]], b: [-a[0], a[1]], kind: kinds[i] });
  }
  return { edge, corners: [[0.19, 0.838], [0.94, 0.35], [0.685, 0.095], [0.565, HEM]].flatMap(([x, y]) => [[x, y], [-x, y]]) };
}

// MARK: A net of triangles in each piece
function piece(back) {
  const { edge, corners } = pattern(back), w = Math.ceil(2.04 / CELL), h = Math.ceil(1.92 / CELL), across = w + 1;
  const near = (x, y, kind) => {
    let best = Infinity, bx = 0, by = 0;
    for (const e of edge) {
      if (kind !== undefined && e.kind !== kind) continue;
      const ex = e.b[0] - e.a[0], ey = e.b[1] - e.a[1], t = Math.min(1, Math.max(0, ((x - e.a[0]) * ex + (y - e.a[1]) * ey) / (ex * ex + ey * ey))), px = e.a[0] + ex * t, py = e.a[1] + ey * t, d = (x - px) ** 2 + (y - py) ** 2;
      if (d < best) { best = d; bx = px; by = py; }
    }
    return { d: Math.sqrt(best), x: bx, y: by };
  };
  const within = (x, y) => { let inside = false; for (const e of edge) if (e.a[1] > y !== e.b[1] > y && x < ((e.b[0] - e.a[0]) * (y - e.a[1])) / (e.b[1] - e.a[1]) + e.a[0]) inside = !inside; return inside; };
  const xs = [], ys = [], inner = [], keys = [], flat = [], trim = [], faces = [], place = new Map();
  for (let r = 0; r <= h; r++) for (let c = 0; c <= w; c++) { const x = (c - w / 2) * CELL, y = 0.92 - r * CELL; xs.push(x); ys.push(y); inner.push(within(x, y)); }
  // A point too near the edge goes onto it, so that no sliver is left between; a corner is a point of the net.
  const snapped = new Set();
  for (let i = 0; i < xs.length; i++) { const n = near(xs[i], ys[i]); if (n.d < CELL * 0.3) { xs[i] = n.x; ys[i] = n.y; inner[i] = true; snapped.add(i); } }
  for (const [x, y] of corners) { let best = Infinity, at = 0; for (let i = 0; i < xs.length; i++) { const d = (xs[i] - x) ** 2 + (ys[i] - y) ** 2; if (d < best) { best = d; at = i; } } xs[at] = x; ys[at] = y; inner[at] = true; snapped.add(at); }
  const add = (key, x, y) => { let at = place.get(key); if (at === undefined) { place.set(key, (at = flat.length)); flat.push([x, y]); keys.push(key); trim.push([near(x, y, 0).d, near(x, y, 2).d, near(x, y, 1).d]); } return at; };
  const point = (i) => add(`${i}`, xs[i], ys[i]);
  const cut = (i, o) => { if (snapped.has(i)) return point(i); const a = near(xs[i], ys[i]).d, b = near(xs[o], ys[o]).d, t = a / (a + b || 1), n = near(xs[i] + (xs[o] - xs[i]) * t, ys[i] + (ys[o] - ys[i]) * t); return add(`${i}>${o}`, n.x, n.y); };
  const face = (a, b, c) => { if (a !== b && b !== c && a !== c) faces.push([a, b, c]); };
  for (let r = 0; r < h; r++) for (let c = 0; c < w; c++) {
    const a = r * across + c, b = a + 1, d = a + across, e = d + 1;
    for (const t of (r + c) % 2 ? [[a, d, b], [b, d, e]] : [[a, d, e], [a, e, b]]) {
      const n = t.filter((i) => inner[i]).length;
      if (!n) continue;
      if (n === 3) { if (t.every((i) => snapped.has(i)) && !within((xs[t[0]] + xs[t[1]] + xs[t[2]]) / 3, (ys[t[0]] + ys[t[1]] + ys[t[2]]) / 3)) continue; face(...t.map(point)); continue; }
      const k = t.findIndex((i) => inner[i] === (n === 1)), [p, q, s] = [t[k], t[(k + 1) % 3], t[(k + 2) % 3]];
      if (n === 1) face(point(p), cut(p, q), cut(p, s));
      else { face(cut(q, p), point(q), point(s)); face(cut(q, p), point(s), cut(s, p)); }
    }
  }
  return { flat, trim, faces, keys };
}
// Only the points that some triangle has.
const tidy = ({ flat, trim, faces, keys }) => { const now = new Map(); const pick = (i) => now.get(i) ?? (now.set(i, now.size), now.size - 1), used = faces.map((f) => f.map(pick)), from = [...now.keys()]; return { flat: from.map((i) => flat[i]), trim: from.map((i) => trim[i]), keys: from.map((i) => keys[i]), faces: used }; };
const front = tidy(piece(false)), rear = tidy(piece(true)), split = front.flat.length, flat = [...front.flat, ...rear.flat], trim = [...front.trim, ...rear.trim];
const faces = [...front.faces, ...rear.faces.map(([a, b, c]) => [a + split, c + split, b + split])], count = flat.length;
// Sewn: points of both pieces in the same place on a seam are one.
const one = Array.from({ length: count }, (_, i) => i), at = new Map(front.keys.map((k, i) => [k, i])), facing = new Int32Array(count).fill(-1);
rear.keys.forEach((key, i) => { const f = at.get(key); if (f === undefined) return; if (trim[f][2] < 1e-3 && trim[i + split][2] < 1e-3) one[i + split] = f; else { facing[f] = i + split; facing[i + split] = f; } });

// MARK: Hanging it up
let seed = 7;
const random = () => { seed = (seed * 16807) % 2147483647; return seed / 2147483647 - 0.5; };
const p = new Float64Array(count * 3), v = new Float64Array(count * 3), was = new Float64Array(count * 3);
for (let i = 0; i < count; i++) {
  const [x, y] = flat[i], side = i < split ? 1 : -1, seam = trim[i][2];
  p.set([x, y, one[i] !== i || seam < 1e-3 ? 0 : side * 0.06 * (1 - Math.exp(-seam / 0.08)) + random() * 0.004], i * 3);
}
const links = new Map();
// The body is cut a little wider than it hangs: what is over becomes its folds.
const apart = (a, b) => { const [ax, ay] = flat[a], [bx, by] = flat[b], y = (ay + by) / 2, body = Math.abs(ax + bx) / 2 < 0.54 && y < 0.6, x = (ax + bx) / 2, over = 0.05 + 0.045 * Math.sin(x * 6 + y * 3 + (a < split ? 0.6 : 2.4)) + 0.03 * Math.sin(x * 15 - y * 5 + 1), ease = body ? 1 + over * Math.min(1, (0.6 - y) / 0.5) : 1.02 + 0.02 * Math.sin(y * 16 + ax * 9); return Math.hypot((ax - bx) * ease, ay - by); };
const link = (a, b, k) => { const [i, j] = [one[a], one[b]], key = i < j ? `${i},${j}` : `${j},${i}`; if (i !== j && !links.has(key)) links.set(key, [i, j, apart(a, b), k]); };
const wing = new Map();
for (const f of faces) for (let k = 0; k < 3; k++) {
  const a = f[k], b = f[(k + 1) % 3], c = f[(k + 2) % 3];
  link(a, b, 1);
  const [i, j] = [one[a], one[b]], key = i < j ? `${i},${j}` : `${j},${i}`;
  (wing.get(key) ?? wing.set(key, []).get(key)).push(c);
}
// Bending: the two corners across an edge, only within one piece.
const BEND = 0.035;
for (const pair of wing.values()) if (pair.length === 2 && pair[0] < split === pair[1] < split) link(pair[0], pair[1], BEND);
const list = [...links.values()], A = Int32Array.from(list, (l) => l[0] * 3), B = Int32Array.from(list, (l) => l[1] * 3), L = Float64Array.from(list, (l) => l[2]), K = Float64Array.from(list, (l) => l[3]);
// Not one way round, or the cloth creeps that way.
const order = Int32Array.from(list, (_, i) => i); for (let i = order.length - 1; i > 0; i--) { const j = Math.floor((random() + 0.5) * i); [order[i], order[j]] = [order[j], order[i]]; }
// The hanger's two arms (shirt.ts draws them), as thick as a hand is.
const ARM = [[0.06, 0.815], [0.5, 0.705]], THICK = 0.032;
const LIMB = [0.455, 0.6, 0.53, -0.848], ramp = (x) => { const t = Math.min(1, Math.max(0, x)); return t * t * (3 - 2 * t); };
const seconds = 6, rate = 1800, dt = 1 / rate, G = 14;
const real = []; for (let i = 0; i < count; i++) if (one[i] === i) real.push(i);
const rests = flat.map(([x, y], i) => trim[i][2] < 1e-3 && y > 0.75 && Math.abs(x) > 0.2 && Math.abs(x) < 0.47);
for (let step = 0; step < seconds * rate; step++) {
  const time = step * dt, grown = Math.max(1e-3, ramp(time / 1.5)), calm = time > 3.5 ? 0.995 : 0.9988;
  for (const i of real) {
    const o = i * 3;
    // A little wind at first, so that it doesn't hang like a drawing.
    const gust = time < 1.6 ? 5 * Math.sin(time * 9 + p[o] * 5 + p[o + 1] * 3) * Math.sin(time * 2) * (Math.abs(flat[i][0]) < 0.5 ? 1 : 0) : 0;
    v[o + 1] -= G * dt; v[o] += G * 0.03 * ramp((time - 1.6) / 1) * dt; v[o + 2] += gust * dt; v[o] += gust * 0.5 * dt;
    // The sleeves keep some of the roundness of an arm.
    const sleeve = Math.max(0, Math.abs(flat[i][0]) - 0.56) * 2.4;
    v[o] += Math.sign(flat[i][0]) * sleeve * (time < 1.6 ? 14 : 1.5) * dt; v[o + 2] += (i < split ? 1 : -1) * sleeve * 0.2 * dt;
    for (let a = 0; a < 3; a++) { v[o + a] *= calm; was[o + a] = p[o + a]; p[o + a] += v[o + a] * dt; }
  }
  for (let n = 0; n < order.length; n++) {
    const l = order[n], a = A[l], b = B[l], x = p[b] - p[a], y = p[b + 1] - p[a + 1], z = p[b + 2] - p[a + 2], d = Math.sqrt(x * x + y * y + z * z) || 1e-9;
    // Cloth is drawn out hard and pushed together easily.
    const s = ((d - L[l]) / d) * 0.5 * (K[l] < 1 ? K[l] : d > L[l] ? 0.95 : 0.35);
    p[a] += x * s; p[a + 1] += y * s; p[a + 2] += z * s; p[b] -= x * s; p[b + 1] -= y * s; p[b + 2] -= z * s;
  }
  for (const i of real) {
    const o = i * 3, side = p[o] < 0 ? -1 : 1, [[x0, y0], [x1, y1]] = ARM, x = p[o] * side, y = p[o + 1], z = p[o + 2];
    const t = Math.min(1, Math.max(0, ((x - x0) * (x1 - x0) + (y - y0) * (y1 - y0)) / ((x1 - x0) ** 2 + (y1 - y0) ** 2))), dx = x - x0 - (x1 - x0) * t, dy = y - y0 - (y1 - y0) * t, d = Math.hypot(dx, dy, z);
    if (d < THICK) { const s = THICK / (d || 1e-9); p[o] = side * (x0 + (x1 - x0) * t + dx * s); p[o + 1] = y0 + (y1 - y0) * t + dy * s; p[o + 2] = z * s; for (let a = 0; a < 3; a++) was[o + a] += (p[o + a] - was[o + a]) * 0.6; }
    // Under it a body that isn't drawn: a chest that fades out below, and two arms, which keep the sleeves open.
    {
      const mx = p[o] * side, my = p[o + 1], mz = p[o + 2], s = grown * Math.sqrt(ramp((0.72 - my) / 0.3) * ramp((my + 0.45) / 0.7)), before = [p[o], my, mz];
      if (s > 0.05) { const a = 0.43 * (0.55 + 0.45 * s), b = 0.135 * s; if (Math.hypot(mx / a, mz / b) < 1) p[o + 2] += ((i < split ? 1 : -1) * b * Math.sqrt(Math.max(0, 1 - (mx / a) ** 2)) - mz) * 0.2; }
      const t = Math.min(1, Math.max(0, ((mx - LIMB[0]) * LIMB[2] + (my - LIMB[1]) * LIMB[3]) / 0.7)), ax = mx - LIMB[0] - LIMB[2] * t * 0.7, ay = my - LIMB[1] - LIMB[3] * t * 0.7, d = Math.hypot(ax, ay, p[o + 2]), r = (0.1 - 0.012 * t) * Math.min(1, 0.3 + time * 1.4);
      if (d < r && flat[i][0] * side > 0.4) { const k = 1 + (r / (d || 1e-9) - 1) * 0.3; p[o] += side * ax * (k - 1); p[o + 1] += ay * (k - 1); p[o + 2] *= k; }
      for (let a = 0; a < 3; a++) was[o + a] += (p[o + a] - before[a]) * 0.8;
    }
    // On the shoulders it doesn't slip along the hanger.
    if (rests[i]) { was[o] += flat[i][0] - p[o]; p[o] = flat[i][0]; was[o + 2] -= p[o + 2]; p[o + 2] = 0; }
    // The front stays before the back.
    const f = i < split ? facing[i] : -1;
    if (f >= 0) { const gap = p[o + 2] - p[f * 3 + 2]; if (gap < 0.016) { const by = (0.016 - gap) / 2; p[o + 2] += by; p[f * 3 + 2] -= by; } }
  }
  for (const i of real) for (let a = i * 3; a < i * 3 + 3; a++) v[a] = (p[a] - was[a]) * rate;
}
for (let i = 0; i < count; i++) for (let a = 0; a < 3; a++) p[i * 3 + a] = p[one[i] * 3 + a];

// MARK: What is drawn
const n = new Float64Array(count * 3), beside = Array.from({ length: count }, () => new Set());
for (const [a, b, c] of faces) {
  const [i, j, k] = [a * 3, b * 3, c * 3], ux = p[j] - p[i], uy = p[j + 1] - p[i + 1], uz = p[j + 2] - p[i + 2], wx = p[k] - p[i], wy = p[k + 1] - p[i + 1], wz = p[k + 2] - p[i + 2], x = uy * wz - uz * wy, y = uz * wx - ux * wz, z = ux * wy - uy * wx;
  for (const m of [a, b, c]) { const o = one[m] * 3; n[o] += x; n[o + 1] += y; n[o + 2] += z; }
  for (const [q, r] of [[a, b], [b, c], [c, a]]) { beside[one[q]].add(one[r]); beside[one[r]].add(one[q]); }
}
const soften = (values, size, times) => { let now = values; for (let t = 0; t < times; t++) { const next = now.slice(); for (const i of real) for (let a = 0; a < size; a++) { let sum = now[i * size + a] * 2; for (const j of beside[i]) sum += now[j * size + a]; next[i * size + a] = sum / (2 + beside[i].size); } now = next; } return now; };
for (let i = 0; i < count; i++) { const o = i * 3, d = Math.hypot(n[o], n[o + 1], n[o + 2]) || 1; for (let a = 0; a < 3; a++) n[o + a] /= d; }
// Along an edge or a seam only with its own, so that it stays a clean line.
const line = (i) => (trim[i][0] < 2e-3 ? 1 : 0) | (trim[i][1] < 2e-3 ? 2 : 0) | (trim[i][2] < 2e-3 ? 4 : 0);
for (const i of real) if (line(i)) { const own = [...beside[i]].filter((j) => line(j) & line(i)); beside[i] = new Set(own.length >= 2 ? own : []); }
const smooth = soften(p, 3, 4), round = soften(n, 3, 2);
// How deep in a fold a point is: how far under the cloth around it.
const wide = soften(smooth, 3, 14), shade = new Float64Array(count);
for (const i of real) { const o = i * 3; shade[i] = (smooth[o] - wide[o]) * round[o] + (smooth[o + 1] - wide[o + 1]) * round[o + 1] + (smooth[o + 2] - wide[o + 2]) * round[o + 2]; }
const row = [];
for (let i = 0; i < count; i++) {
  const s = one[i], o = s * 3, d = Math.hypot(round[o], round[o + 1], round[o + 2]) || 1;
  row.push(flat[i][0], flat[i][1], smooth[o], smooth[o + 1], smooth[o + 2], round[o] / d, round[o + 1] / d, round[o + 2] / d, Math.min(1, trim[i][0]), Math.min(1, trim[i][1]), Math.max(-1, Math.min(1, shade[s] * 12)), 0);
}
const most = row.reduce((m, x) => Math.max(m, Math.abs(x)), 0), scale = Math.max(1.3, most), packed = Int16Array.from(row, (x) => Math.round((x / scale) * 32767)), index = Uint16Array.from(faces.flat());
if (count > 65535) throw new Error("Too many points");
const text = (array) => Buffer.from(array.buffer).toString("base64");
const out = resolve(import.meta.dirname, "../website/src/store/shirt-mesh.json");
writeFileSync(out, JSON.stringify({ about: "Made by Scripts/sew-shirt.mjs", count, split: front.faces.length * 3, scale, points: text(packed), index: text(index) }) + "\n");
let low = [9, 9, 9], high = [-9, -9, -9], fast = 0; for (const i of real) for (let a = 0; a < 3; a++) { low[a] = Math.min(low[a], p[i * 3 + a]); high[a] = Math.max(high[a], p[i * 3 + a]); fast = Math.max(fast, Math.abs(v[i * 3 + a])); }
console.log(count, "points,", faces.length, "faces, from", low.map((x) => x.toFixed(2)).join(" "), "to", high.map((x) => x.toFixed(2)).join(" "), "still moving", fast.toFixed(3));
