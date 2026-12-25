import { BufferAttribute, BufferGeometry, CatmullRomCurve3, Color, DoubleSide, Group, LinearFilter, LinearMipmapLinearFilter, Mesh, MeshBasicNodeMaterial, SRGBColorSpace, type Texture, TubeGeometry, Vector3 } from "three/webgpu";
import { Fn, abs, attribute, cameraPosition, cross, dot, exp, float, floor, fract, frontFacing, int, max, mix, normalWorld, normalize, positionWorld, pow, select, sin, smoothstep, step, texture, uniform, uniformArray, varying, vec2, vec3 } from "three/tsl";
import { CELL, COLS, Cloth, HOOK, LEFT, TOP } from "./cloth";
import mesh from "./shirt-mesh.json";

// The T-shirt. Its shape, folds and all, is that of a sewn one that was hung up and left to settle (shirt-mesh.json, made
// by Scripts/sew-shirt.mjs); the GPU bends it along the cloth (cloth.ts).
function bytes(text: string) {
  const map = new Uint8Array(128), out = new Uint8Array((text.length / 4) * 3);
  for (let i = 0; i < 64; i++) map["ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".charCodeAt(i)] = i;
  for (let i = 0, o = 0; i < text.length; i += 4) {
    const n = (map[text.charCodeAt(i)] << 18) | (map[text.charCodeAt(i + 1)] << 12) | (map[text.charCodeAt(i + 2)] << 6) | map[text.charCodeAt(i + 3)];
    out[o++] = n >> 16; out[o++] = (n >> 8) & 255; out[o++] = n & 255;
  }
  return out.buffer;
}
function pieces(): [BufferGeometry, BufferGeometry] {
  const all = new Int16Array(bytes(mesh.points), 0, mesh.count * 12), index = new Uint16Array(bytes(mesh.index)), k = mesh.scale / 32767;
  const place = new Float32Array(mesh.count * 3), turn = new Float32Array(mesh.count * 4), cut = new Float32Array(mesh.count * 4);
  for (let i = 0; i < mesh.count; i++) {
    const o = i * 12, a = i * 3, b = i * 4;
    cut[b] = all[o] * k; cut[b + 1] = all[o + 1] * k; cut[b + 2] = all[o + 8] * k; cut[b + 3] = all[o + 9] * k;
    for (let n = 0; n < 3; n++) { place[a + n] = all[o + 2 + n] * k; turn[b + n] = all[o + 5 + n] * k; }
    turn[b + 3] = all[o + 10] * k;
  }
  const attributes = { position: new BufferAttribute(place, 3), turn: new BufferAttribute(turn, 4), cut: new BufferAttribute(cut, 4) }, faces = (mesh.index.replace(/=+$/, "").length * 3) >> 3;
  return [[0, mesh.split], [mesh.split, faces]].map(([from, to]) => {
    const g = new BufferGeometry();
    for (const [name, values] of Object.entries(attributes)) g.setAttribute(name, values);
    g.setIndex(new BufferAttribute(index.slice(from, to), 1));
    return g;
  }) as [BufferGeometry, BufferGeometry];
}
// How far the hung shirt's front stands out from its middle, in squares, to lay things on it.
const SQUARE = 0.05, WIDE = 40, TALL = 40;
let relief: Float32Array | null = null, ridge = 0;
function measure(g: BufferGeometry, over: number) {
  const at = g.getAttribute("position"), index = g.getIndex()!, high = new Float32Array(WIDE * TALL), seen = new Set<number>(index.array as Uint16Array);
  for (const i of seen) {
    const x = at.getX(i), y = at.getY(i), c = Math.round(x / SQUARE) + WIDE / 2, r = Math.round((1 - y) / SQUARE);
    if (Math.abs(x - over) < 0.03) ridge = Math.max(ridge, y);
    if (c >= 0 && c < WIDE && r >= 0 && r < TALL) high[r * WIDE + c] = Math.max(high[r * WIDE + c], at.getZ(i));
  }
  relief = high;
}
/// Both in the shirt's own terms, for a shirt that has been made.
export function stands(x: number, y: number) {
  const u = Math.min(WIDE - 1.01, Math.max(0, x / SQUARE + WIDE / 2)), v = Math.min(TALL - 1.01, Math.max(0, (1 - y) / SQUARE)), c = Math.floor(u), r = Math.floor(v), s = u - c, t = v - r, h = relief!, i = r * WIDE + c;
  return (h[i] * (1 - s) + h[i + 1] * s) * (1 - t) + (h[i + WIDE] * (1 - s) + h[i + WIDE + 1] * s) * t;
}
export const OVER = -0.255; // where on the shoulder a lanyard lies
export const shoulder = () => ridge;
let sheets: [BufferGeometry, BufferGeometry] | null = null;

/// A picture and its middle and size on the pattern.
export interface Print { print: Texture; x: number; y: number; width: number; height: number }
export interface Art { front: Print; back: Print; colour: string }
export function crisp(t: Texture, colour = true) {
  if (colour) t.colorSpace = SRGBColorSpace;
  t.generateMipmaps = true; t.minFilter = LinearMipmapLinearFilter; t.magFilter = LinearFilter; t.anisotropy = 8;
  return t;
}
export const light = { key: uniform(new Vector3(-0.66, 0.42, 0.62).normalize()), sky: uniform(new Color(1, 1, 1)), ground: uniform(new Color(0.8, 0.8, 0.85)) };

export class Shirt {
  readonly group = new Group();
  readonly cloth = new Cloth();
  readonly hanger = new Group();
  private net = uniformArray(this.cloth.points, "vec4");
  private tug = uniform(new Vector3(0, 0, 0)); // where on the pattern it is held, and how hard

  constructor(art: Art) {
    if (!sheets) { sheets = pieces(); measure(sheets[0], OVER); }
    for (const back of [false, true]) {
      const sheet = new Mesh(sheets[back ? 1 : 0], this.material(back, back ? art.back : art.front, art.colour));
      sheet.frustumCulled = false;
      this.group.add(sheet);
    }
    const metal = new MeshBasicNodeMaterial();
    metal.colorNode = Fn(() => { const n = normalize(normalWorld); return mix(vec3(0.012), vec3(0.09), n.y.mul(0.5).add(0.5)).add(pow(max(dot(n, light.key), 0), 24).mul(0.55)); })();
    const wire = (points: number[][], r: number) => new Mesh(new TubeGeometry(new CatmullRomCurve3(points.map(([x, y]) => new Vector3(x, y - HOOK, 0))), 48, r, 10), metal);
    // Only as far as the neck shows it: inside the shirt it would come through when the shoulders bend.
    this.hanger.add(wire([[-0.215, 0.772], [-0.1, 0.815], [0, 0.872], [0.1, 0.815], [0.215, 0.772]], 0.0125));
    this.hanger.add(wire([[0, 0.87], [0, 0.95], [0.012, 0.99], [0.055, 1.045], [0.07, 1.108], [0.047, 1.168], [0, 1.191], [-0.047, 1.17], [-0.064, 1.125]], 0.0105)); // its inside lies on the line
    this.group.add(this.hanger);
  }

  pull(x: number, y: number, much: number) { (this.tug.value as Vector3).set(x, y, much); }

  private material(back: boolean, art: Print, colour: string) {
    const name = back ? "Back" : "Front", dye = uniform(new Color(colour)), hung = attribute<"vec3">("position", "vec3"), rest = hung.xy, turn = attribute<"vec4">("turn", "vec4"), cut = attribute<"vec4">("cut", "vec4"), net = this.net, tug = this.tug;
    const facing = varying(vec3(0, 0, 1), "vFacing" + name);
    const place = Fn(() => {
      const u = rest.x.sub(LEFT).div(CELL), v = float(TOP).sub(rest.y).div(CELL), cu = floor(u), cv = floor(v), s = u.sub(cu), t = v.sub(cv);
      const weights = (k: ReturnType<typeof float>) => { const k2 = k.mul(k), k3 = k2.mul(k), o = float(1).sub(k); return [o.mul(o).mul(o).div(6), k3.mul(3).sub(k2.mul(6)).add(4).div(6), k3.mul(-3).add(k2.mul(3)).add(k.mul(3)).add(1).div(6), k3.div(6)]; };
      const slopes = (k: ReturnType<typeof float>) => { const k2 = k.mul(k), o = float(1).sub(k); return [o.mul(o).mul(-0.5), k2.mul(1.5).sub(k.mul(2)), k2.mul(-1.5).add(k).add(0.5), k2.mul(0.5)]; };
      const wu = weights(s as never), wv = weights(t as never), du = slopes(s as never), dv = slopes(t as never), first = int(cv).sub(1).mul(COLS).add(int(cu).sub(1)).toVar();
      const p = vec3(0).toVar(), pu = vec3(0).toVar(), pv = vec3(0).toVar();
      for (let r = 0; r < 4; r++) {
        const row = vec3(0).toVar(), slope = vec3(0).toVar();
        for (let c = 0; c < 4; c++) { const point = (net.element(first.add(r * COLS + c)) as unknown as ReturnType<typeof vec3>).xyz.toVar(); row.addAssign(point.mul(wu[c])); slope.addAssign(point.mul(du[c])); }
        p.addAssign(row.mul(wv[r])); pu.addAssign(slope.mul(wv[r])); pv.addAssign(row.mul(dv[r]));
      }
      pu.divAssign(CELL); pv.divAssign(-CELL);
      const n = normalize(cross(pu, pv));
      // Held and pulled, the cloth draws up in folds that run to the fingers.
      const away = rest.sub(tug.xy), far = away.length().add(0.02), angle = away.y.atan(away.x);
      const wave = tug.z.mul(0.013).mul(exp(far.mul(-2.6))).mul(smoothstep(0.02, 0.2, far)), crease = sin(angle.mul(7)).mul(wave), tilt = angle.mul(7).cos().mul(7).mul(wave).div(far), across = vec2(away.y.negate(), away.x).div(far).mul(tilt);
      const out = pu.mul(turn.x.sub(across.x.mul(abs(turn.z)))).add(pv.mul(turn.y.sub(across.y.mul(abs(turn.z))))).add(n.mul(turn.z));
      facing.assign(normalize(out));
      return p.add(n.mul(hung.z)).add(normalize(out).mul(crease));
    })();

    const uv = varying(cut.xy, "vCut" + name), trim = varying(cut.zw, "vTrim" + name), depth = varying(turn.w, "vDepth" + name);
    const m = new MeshBasicNodeMaterial({ side: DoubleSide });
    m.positionNode = place;
    m.colorNode = Fn(() => {
      const eye = normalize(cameraPosition.sub(positionWorld)), raw = normalize(facing), within = select(frontFacing, float(0), float(1));
      const n = raw.mul(mix(1, -1, within)).toVar();
      // Ribs around the neck, stitches along hems, a fine knit up close.
      const neck = smoothstep(0.052, 0.046, trim.x), rib = sin(uv.x.atan(uv.y.sub(1.02)).mul(210)).mul(0.5).add(0.5);
      const seam = (d: ReturnType<typeof float>, at: number, w: number) => smoothstep(w, w * 0.3, abs(d.sub(at)));
      const dash = smoothstep(0.25, 0.4, abs(fract(uv.x.add(uv.y.mul(0.6)).mul(58)).sub(0.5)));
      const hem = max(seam(trim.y as never, 0.04, 0.004), seam(trim.y as never, 0.05, 0.004)).mul(dash);
      const arm = abs(abs(uv.x).sub(float(0.742).sub(uv.y).mul(0.06).add(0.53).sub(sin(uv.y.sub(0.742).div(-0.507).clamp(0, 1).mul(Math.PI)).mul(0.04)))), sleeve = smoothstep(0.0045, 0.001, arm).mul(step(0.235, uv.y)).mul(step(uv.y, 0.742));
      const groove = max(sleeve, max(seam(trim.x as never, 0.052, 0.006), seam(trim.y as never, 0.056, 0.005).mul(0.5)));
      const near = smoothstep(5.5, 3, cameraPosition.sub(positionWorld).length()), knit = sin(uv.x.mul(620)).mul(sin(uv.y.mul(620).add(sin(uv.x.mul(310)).mul(1.4)))).mul(0.5).add(0.5);
      const c = vec3(dye as never).toVar();
      const across = back ? uv.x.negate() : uv.x, spot = vec2(across.sub(art.x).div(art.width).add(0.5), uv.y.sub(art.y).div(art.height).add(0.5)), print = texture(art.print, spot);
      const inside = smoothstep(0, 0.002, spot.x).mul(smoothstep(1, 0.998, spot.x)).mul(smoothstep(0, 0.002, spot.y)).mul(smoothstep(1, 0.998, spot.y));
      c.assign(mix(c, print.rgb, print.a.mul(inside).mul(float(1).sub(within))));
      c.mulAssign(float(1).sub(neck.mul(rib).mul(0.13)).sub(hem.mul(0.16)).sub(groove.mul(0.14)).sub(knit.mul(near).mul(0.09)));
      // Soft light from a window, the sky and the floor, and what comes through the cloth.
      const key = dot(n, light.key), wrap = max(key.add(0.12).div(1.12), 0), up = n.y.mul(0.5).add(0.5);
      const valley = smoothstep(-0.4, 0.2, depth).mul(0.58).add(0.42), rim = pow(float(1).sub(max(dot(n, eye), 0)), 3).mul(0.1);
      const shine = mix(light.ground, light.sky, up).mul(0.56).mul(valley).add(vec3(1.0, 0.98, 0.95).mul(wrap.mul(0.72)).mul(valley.mul(0.35).add(0.65))).add(rim);
      // Dark cloth shows its folds by the light that skims its nap.
      const nap = pow(float(1).sub(max(dot(n, eye), 0)), 2).mul(0.07).add(wrap.pow(2).mul(0.042)).mul(valley.sub(0.3).max(0).mul(1.4)).mul(knit.mul(near).mul(-0.3).add(1)).add(groove.mul(0.03)).add(hem.mul(0.035)).add(neck.mul(rib.mul(0.014).add(0.006))).mul(float(1).sub(print.a.mul(inside).mul(0.8)));
      return c.mul(shine).add(light.sky.mul(nap)).mul(mix(1, 0.42, within));
    })();
    return m;
  }
}
