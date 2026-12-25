import { CanvasTexture, CatmullRomCurve3, Color, CylinderGeometry, DoubleSide, ExtrudeGeometry, Group, LinearFilter, LinearMipmapLinearFilter, Mesh, MeshBasicNodeMaterial, PerspectiveCamera, PlaneGeometry, Raycaster, SRGBColorSpace, Scene, Shape, type Texture, TorusGeometry, TubeGeometry, Vector2, Vector3, Vector4 } from "three/webgpu";
import { Fn, abs, cameraPosition, cameraProjectionMatrix, cameraViewMatrix, dot, exp, float, floor, fract, int, max, mix, normalView, normalWorld, normalize, positionGeometry, positionWorld, pow, reflect, screenUV, sin, smoothstep, step, texture, uniform, uniformArray, uv, varying, vec2, vec3, vec4 } from "three/tsl";
import { Cloth, HOOK } from "./cloth";
import { FIRST, GAP, POINTS, Rope } from "./rope";
import { type Art, Shirt, light, OVER, shoulder, stands } from "./shirt";

// The store's stage: a line with everything for sale hung on it. One thing is in front; the others wait along the line,
// edge on. A finger going sideways brings the next thing; any other way it takes the thing along, hanger and line and
// all, or pulls the line.

export type Kind = "shirt" | "pro" | "bundle";
export const KINDS: Kind[] = ["shirt", "pro", "bundle"];
// Behind each: the wall, the floor, the line and the light on it.
const ROOMS: Record<Kind, { wall: string; floor: string; line: string; sky: string; ground: string }> = {
  shirt: { wall: "#c9d8e8", floor: "#e9eef3", line: "#ff4a1c", sky: "#f3f8ff", ground: "#dbe1ea" },
  pro: { wall: "#070709", floor: "#33260f", line: "#d9a94e", sky: "#fff3dc", ground: "#3a2f1c" },
  bundle: { wall: "#ff4a1c", floor: "#ff7a45", line: "#1a0f0a", sky: "#fff4ea", ground: "#ffc4a8" },
};
const colours = Object.fromEntries(KINDS.map((k) => [k, Object.fromEntries(Object.entries(ROOMS[k]).map(([n, v]) => [n, new Color(v)]))])) as Record<Kind, Record<keyof (typeof ROOMS)[Kind], Color>>;

class Swing {
  speed = 0;
  constructor(public at: number, private pull: number, private drag: number) {}
  step(goal: number, dt: number, push = 0) { this.speed += ((goal - this.at) * this.pull - this.speed * this.drag + push) * dt; this.at += this.speed * dt; }
}

const LINE = 1.4, SLOPE = 0.6, BEND = 0.07;
// A place along the line, `d` things from the front.
const line = (d: number, to: Vector3) => to.set(1.3 * d + 0.06 * d * d, LINE + SLOPE * d + BEND * d * d, -2.5 * d);

interface Item { kind: Kind; hook: Vector3; yaw: Swing; roll: Swing; tag: Swing; speed: number; shirt?: Shirt; card?: Group; still: boolean }

export class Shop {
  readonly scene = new Scene();
  readonly camera = new PerspectiveCamera(30, 1, 0.1, 60);
  /// Which thing is in front, and whether its back shows.
  index = 0;
  turned = false;
  close = 0;
  private at = new Swing(0, 90, 18.5);
  private zoom = new Swing(0, 70, 15);
  private items: Item[] = [];
  private wall = uniform(new Color());
  private floor = uniform(new Color());
  private dye = uniform(new Color());
  private rope = new Rope();
  private strap = Array.from({ length: 15 }, () => new Vector4());
  private side = uniform(new Vector3(1, 0, 0)); // across the strap
  private laid = uniformArray(this.strap, "vec4");
  private strung = uniformArray(this.rope.points, "vec4");
  private slide = uniform(0);
  private shades: { mesh: Mesh; dark: { value: number }; item: Item }[] = [];
  private finger: { mode: "wait" | "pull" | "line" | "slide"; would: "pull" | "line" | "slide"; place: number; from: Vector2; start: number; last: number; time: number; speed: number; began: number; to: Vector3; first: Vector3; plane: number; rest: Vector2; now: Vector2; moved: number } | null = null;
  private aspect = 0.5;
  private far = 9;
  private clock = 0;

  /// `bare`: without the room, to cut the things out of (Scripts/store-stills.mjs).
  constructor(art: Art, face: Texture, private changed: () => void, bare = false) {
    if (!bare) this.scene.backgroundNode = Fn(() => {
      const y = screenUV.y, glow = exp(vec2(screenUV.x.sub(0.5).mul(1.1), y.sub(0.42)).length().mul(-3.2)).mul(0.24);
      return mix(this.wall, this.floor, smoothstep(0.35, 0.95, y)).add(glow.mul(this.floor));
    })() as never;
    KINDS.forEach((kind, i) => {
      const item: Item = { kind, hook: new Vector3(), yaw: new Swing(1.25, 40, 9.5), roll: new Swing(0, 46, 7.5), tag: new Swing(0, 46, 5.5), speed: 0, still: false };
      if (kind !== "pro") { item.shirt = new Shirt(art); this.scene.add(item.shirt.group); }
      if (kind !== "shirt") { item.card = card(face, kind === "pro"); this.scene.add(item.card); if (item.shirt) item.card.add(this.ribbon()); }
      line(i, item.hook);
      item.shirt?.cloth.place(item.hook, item.yaw.at, 0);
      this.items.push(item);
      const dark = uniform(0), m = new MeshBasicNodeMaterial({ transparent: true, depthWrite: false });
      m.colorNode = vec3(0);
      m.opacityNode = Fn(() => { const p = uv().sub(0.5).mul(2), r = p.length(); return smoothstep(1, 0, r).pow(1.5).mul(dark); })();
      const mesh = new Mesh(new PlaneGeometry(1, 1).rotateX(-Math.PI / 2), m);
      mesh.renderOrder = -1;
      if (!bare) this.scene.add(mesh);
      this.shades.push({ mesh, dark: dark as unknown as { value: number }, item });
    });
    if (!bare) this.scene.add(this.line());
    this.room(0, true);
  }

  only(index: number) { this.items.forEach((item, i) => { for (const part of [item.shirt?.group, item.card]) if (part) part.visible = i === index; }); }

  // The lanyard's ribbon, laid through `strap`, which is in the world already.
  private ribbon() {
    const m = new MeshBasicNodeMaterial({ side: DoubleSide }), count = this.strap.length, points = this.laid;
    m.vertexNode = Fn(() => {
      const u = float(1).sub(uv().y).mul(count - 1.001), i = floor(u), at = (n: number) => (points.element(int(i).add(n)) as unknown as ReturnType<typeof vec3>).xyz, across = this.side;
      return cameraProjectionMatrix.mul(cameraViewMatrix).mul(vec4(mix(at(0), at(1), u.sub(i)).add(across.mul(uv().x.sub(0.5).mul(0.046))), 1));
    })();
    m.colorNode = Fn(() => { const p = uv(), edge = smoothstep(0.1, 0.06, p.x.min(float(1).sub(p.x))); return mix(vec3(0.02, 0.018, 0.02), vec3(0.62, 0.42, 0.17), edge).mul(sin(p.y.mul(370)).mul(0.1).add(0.95)); })();
    const mesh = new Mesh(new PlaneGeometry(1, 1, 1, 56), m);
    mesh.frustumCulled = false;
    return mesh;
  }

  // The line itself: a thin tube laid along `line`, drawn down where something pulls at it.
  private line() {
    const g = new CylinderGeometry(1, 1, 1, 8, 260, true), m = new MeshBasicNodeMaterial(), { slide, strung } = this;
    m.positionNode = Fn(() => {
      const p = positionGeometry, u = p.y.add(0.5).mul(POINTS - 1.01), i = floor(u), t = u.sub(i), d = u.mul(GAP).add(FIRST).sub(slide);
      const at = vec3(d.mul(1.3).add(d.mul(d).mul(0.06)), d.mul(SLOPE).add(d.mul(d).mul(BEND)).add(LINE), d.mul(-2.5)).toVar();
      const by = (n: number) => (strung.element(int(i).add(n)) as unknown as ReturnType<typeof vec3>).xyz;
      at.addAssign(mix(by(0), by(1), t));
      return at.add(vec3(p.x.mul(0.35), p.z, p.x).mul(0.0105));
    })();
    const round = varying(positionGeometry.z);
    m.colorNode = Fn(() => vec3(this.dye).mul(round.mul(0.25).add(0.85)).mul(sin(varying(positionGeometry.y).mul(2600).add(round.mul(3))).mul(0.08).add(0.96)))();
    const mesh = new Mesh(g, m);
    mesh.frustumCulled = false;
    return mesh;
  }

  private room(at: number, now = false) {
    const i = Math.min(KINDS.length - 1, Math.max(0, at)), a = Math.floor(i), b = Math.min(KINDS.length - 1, a + 1), t = i - a, s = t * t * (3 - 2 * t);
    const blend = (name: keyof (typeof ROOMS)[Kind], to: { value: unknown }) => (to.value as Color).lerpColors(colours[KINDS[a]][name], colours[KINDS[b]][name], s);
    blend("wall", this.wall); blend("floor", this.floor); blend("line", this.dye); blend("sky", light.sky as never); blend("ground", light.ground as never);
    if (now) this.at.at = at;
  }

  resize(width: number, height: number) {
    this.aspect = width / height;
    // The shirt fits between the edges of a phone, and between the words above and below it anywhere.
    this.far = Math.max(1.16 / (Math.tan(Math.PI / 12) * this.aspect), 2.15 / Math.tan(Math.PI / 12));
    this.camera.aspect = this.aspect;
    this.camera.updateProjectionMatrix();
    this.look();
  }
  private look() {
    const z = this.zoom.at, item = this.items[this.index];
    this.camera.position.set(0, 0.62 * (1 - z) + 0.12 * z, this.far * (1 - 0.52 * z));
    this.camera.lookAt(0, -0.06 * (1 - z) + 0.12 * z, 0);
    this.camera.updateMatrixWorld();
    return item;
  }

  go(index: number) {
    const next = Math.min(KINDS.length - 1, Math.max(0, index));
    if (next !== this.index) { this.index = next; this.turned = false; this.close = 0; this.changed(); }
  }

  // MARK: A finger. `x` and `y` are from the middle, -1 to 1, y up.

  private ray(x: number, y: number, z: number, to: Vector3) {
    RAY.setFromCamera(SPOT.set(x, y), this.camera);
    return to.copy(RAY.ray.origin).addScaledVector(RAY.ray.direction, (z - RAY.ray.origin.z) / RAY.ray.direction.z);
  }
  down(x: number, y: number) {
    const item = this.items[this.index], to = this.ray(x, y, item.hook.z, new Vector3()), side = Math.cos(item.yaw.at) < 0 ? -1 : 1;
    const lx = (to.x - item.hook.x) * side, ly = to.y - item.hook.y + HOOK, pro = item.kind === "pro", half = pro ? 0.66 : ly > 0.78 ? 0.3 : ly > -0.1 ? 0.95 - Math.max(0, ly - 0.2) * 0.75 : 0.58;
    const on = Math.abs(lx) < half && ly < HOOK + 0.06 && ly > (pro ? -1.1 : -1);
    // The line, where it passes the finger; its nearest place, on the screen.
    let place = 0, near = 0.075;
    for (let i = 1; i < POINTS - 1; i++) {
      const n = FIRST + i * GAP, p = this.rope.find(n, OFF).add(line(n - this.at.at, BASE)).project(this.camera), d = Math.hypot((p.x - x) * this.aspect, p.y - y);
      if (p.z < 1 && d < near) { near = d; place = n; }
    }
    const would = near < 0.075 && !(on && ly < HOOK - 0.12) ? "line" : on ? "pull" : "slide", plane = would === "line" ? line(place - this.at.at, BASE).z : item.hook.z;
    this.ray(x, y, plane, to);
    this.finger = { mode: would === "slide" ? would : "wait", would, place, from: new Vector2(x, y), start: this.at.at, last: x, time: this.clock, speed: 0, began: this.clock, to: to.clone(), first: to.clone(), plane, rest: new Vector2(lx, ly), now: new Vector2(x, y), moved: 0 };
  }
  // Sideways a finger always goes to the next thing, wherever it starts; any other way, or after resting a moment, it
  // takes hold of what is under it.
  private settle(x: number, y: number) {
    const f = this.finger!, dx = Math.abs(x - f.from.x) * this.aspect, dy = Math.abs(y - f.from.y), rested = this.clock - f.began > 0.22;
    if (Math.hypot(dx, dy) < 0.02 && !rested) return;
    f.mode = dx > dy * 1.2 && !rested ? "slide" : f.would;
    f.from.x = f.last = x; f.start = this.at.at;
    this.ray(x, y, f.plane, f.first); f.to.copy(f.first);
    const item = this.items[this.index];
    if (f.mode === "pull" && item.shirt && f.rest.y < 0.8) {
      const index = Cloth.index(f.rest.x, f.rest.y);
      item.shirt.cloth.grab = { index, to: item.shirt.cloth.point(index, new Vector3()) };
    }
    item.still = false;
  }
  // How many things go by while a finger crosses half the screen: what it holds stays under it.
  private get reach() { return (this.far * Math.tan(Math.PI / 12) * this.aspect) / 1.3; }
  move(x: number, y: number) {
    const f = this.finger;
    if (!f) return;
    const passed = Math.max(0.004, this.clock - f.time);
    if (this.clock > f.time) { f.speed += ((x - f.last) / passed - f.speed) * 0.4; f.last = x; f.time = this.clock; }
    f.moved = Math.max(f.moved, Math.hypot(x - f.from.x, (y - f.from.y) / this.aspect));
    this.ray(x, y, f.plane, f.to);
    if (f.mode === "wait") { f.now.set(x, y); this.settle(x, y); }
  }
  up() {
    const f = this.finger, item = this.items[this.index];
    this.finger = this.rope.held = null;
    if (item.shirt) item.shirt.cloth.grab = null;
    if (!f) return;
    // Beside it the line moves along with the finger; on it, a quick flick does the same.
    const gone = f.last - f.from.x, on = (gone + (this.clock - f.time < 0.08 ? f.speed * 0.18 : 0)) * this.reach;
    if (f.mode === "slide" && Math.abs(on) > 0.35 && on * gone > 0) {
      this.go(this.index + (gone < 0 ? 1 : -1));
    } else if (f.moved < 0.03) {
      // A tap sets it swinging.
      if (f.would === "line") this.rope.pluck(f.place, 0, -3);
      else { item.yaw.speed += f.rest.x * 5; this.rope.pluck(this.index, 0.6, -1.4); }
    }
  }

  // MARK: Time

  /// Moves everything on. False once nothing moves any more.
  update(passed: number) {
    const dt = Math.min(passed, 1 / 20), f = this.finger;
    this.clock += passed;
    let goal = this.index;
    if (f?.mode === "wait") this.settle(f.now.x, f.now.y);
    if (f?.mode === "slide") {
      // Past either end it gives only a little.
      const to = f.start - (f.last - f.from.x) * this.reach, end = Math.min(KINDS.length - 1, Math.max(0, to));
      goal = end + 0.22 * Math.tanh((to - end) / 0.5);
    }
    const steps = Math.max(1, Math.round(dt * 240)), part = dt / steps;
    for (let i = 0; i < steps; i++) { if (f?.mode === "slide") { this.at.speed = (goal - this.at.at) * 30; this.at.at += this.at.speed * part; } else this.at.step(goal, part); this.zoom.step(this.close, part); }
    this.slide.value = this.at.at;
    this.room(this.at.at);
    let moving = !!f || Math.abs(this.at.speed) > 0.002 || Math.abs(this.at.at - goal) > 0.001 || Math.abs(this.zoom.speed) > 0.002;
    // What a finger takes along: all of it, but for how far the cloth gives where it is held; less near the hanger.
    const give = GIVE.set(0, 0, 0);
    if (f && (f.mode === "pull" || f.mode === "line")) {
      const pull = PULL.copy(f.to).sub(f.first), much = pull.length(), most = f.mode === "line" ? 1.5 : 1.7;
      // The further, the harder.
      if (much > 1e-4) pull.multiplyScalar((most * Math.tanh(much / most)) / much);
      if (f.mode === "pull") {
        const slack = this.items[this.index].shirt ? 0.05 + 0.3 * Math.min(1, Math.max(0, (0.7 - f.rest.y) / 1.5)) : 0.1, far = pull.length();
        if (far > 1e-4) give.copy(pull).multiplyScalar((slack * Math.tanh(far / slack / 1.6)) / far);
        pull.sub(give);
      }
      this.rope.held = { place: f.mode === "line" ? f.place : this.index, to: pull };
    }
    if (this.rope.step(dt)) moving = true;
    this.items.forEach((item, i) => {
      const d = i - this.at.at, front = i === this.index, seen = d > -1.6 && d < 3;
      for (const part of [item.shirt?.group, item.card]) if (part) part.visible = seen;
      const shade = this.shades[i];
      shade.mesh.visible = seen;
      if (!seen) return;
      const before = PLACE.copy(item.hook), base = line(d, BASE), held = front && f?.mode === "pull";
      item.hook.copy(this.rope.find(i, OFF)).add(base);
      const dx = (item.hook.x - before.x) / Math.max(1e-3, dt), dy = (item.hook.y - before.y) / Math.max(1e-3, dt);
      const face = Math.min(1.32, Math.max(0, Math.abs(d)) * 1.5) + (front && this.turned ? Math.PI : 0);
      // What hangs lags behind its hook, and turns a little towards the finger.
      for (let n = 0; n < steps; n++) {
        item.yaw.step(face, part, held ? give.x * f.rest.x * -14 : 0);
        item.roll.step(held ? give.x * (item.shirt ? 0.3 : 0.9) : 0, part, Math.max(-5, Math.min(5, dx * -1.4)));
      }
      const quick = Math.abs(dx) + Math.abs(dy) + Math.abs(item.yaw.speed) + Math.abs(item.roll.speed);
      let busy = quick > 0.01 || held;
      if (held && item.shirt?.cloth.grab) item.shirt.cloth.grab.to.copy(item.hook).add(HELD.set(f.rest.x * (Math.cos(item.yaw.at) < 0 ? -1 : 1) + give.x, f.rest.y - HOOK + give.y, 0.04 + give.length() * 0.35));
      if (item.shirt) {
        const { shirt } = item;
        if (busy || !item.still) {
          const fast = shirt.cloth.step(dt, item.hook, item.yaw.at, item.roll.at);
          item.still = !busy && fast < 0.02;
          busy = !item.still;
        }
        shirt.hanger.position.copy(item.hook);
        shirt.hanger.rotation.set(0, item.yaw.at, 0); shirt.hanger.rotateZ(item.roll.at);
        // The folds are the pattern's own, so the back's run the other way.
        shirt.pull(held ? f.rest.x : 0, held ? f.rest.y : 0, give.length() * 2.6);
      }
      if (item.card) {
        if (item.shirt) {
          // A lanyard over the hanger, beside the neck: it hangs straight down whatever the shirt does, lies on the cloth
          // and swings by itself.
          const push = Math.max(-30, Math.min(30, (dx - item.speed) / Math.max(1e-3, dt)));
          item.speed = dx;
          for (let n = 0; n < steps; n++) item.tag.step(0, part, -push * 0.9);
          if (Math.abs(item.tag.speed) > 0.01 || Math.abs(item.tag.at) > 0.004) { busy = true; item.still = false; }
          const lean = item.tag.at - item.roll.at, ex = Math.sin(lean), ey = Math.cos(lean), { cloth } = item.shirt, { card } = item, top = shoulder();
          const on = (down: number, aside: number, gap: number, to: Vector3) => { const x = OVER + ex * down + ey * aside, y = top - ey * down + ex * aside; return cloth.find(x, y, to, WAY).addScaledVector(WAY, stands(x, y) + gap); };
          // The card lies flat on whatever stands out most under it.
          on(STRAP + 0.42, 0, 0, AT);
          card.rotation.set(0, Math.atan2(WAY.x, WAY.z), 0);
          card.rotateZ(item.tag.at); card.rotateX(-WAY.y);
          const out = OUT.set(0, 0, 1).applyQuaternion(card.quaternion);
          on(STRAP, 0, 0.02, card.position);
          let far = 0;
          for (const down of [0.08, 0.42, 0.76]) for (const aside of [-0.2, 0, 0.2]) far = Math.max(far, on(STRAP + down, aside, 0.045, AT).sub(card.position).dot(out));
          card.position.addScaledVector(out, far);
          // The strap comes over the shoulder from behind and follows the chest down.
          cloth.find(OVER, 0.3, AT, WAY);
          (this.side.value as Vector3).set(WAY.z, 0, -WAY.x).normalize();
          this.strap.forEach((at, k) => {
            const t = (k - 3) / (this.strap.length - 4), down = STRAP * Math.max(0, t);
            if (k < 3) { const [y, z] = [[-0.07, 0], [-0.002, -0.022], [0.014, 0]][k]; cloth.find(OVER, top + y, LOW, WAY).addScaledVector(WAY, z); }
            else if (k === 3) on(0.03, 0, 0.014, LOW);
            else on(down, 0, 0.014, LOW).addScaledVector(out, far * t * t * t);
            at.set(LOW.x, LOW.y, LOW.z, 0);
          });
        } else {
          item.card.position.copy(item.hook);
          item.card.rotation.set(0, item.yaw.at, 0);
          item.card.rotateZ(item.roll.at); item.card.rotateX(held ? give.y * 0.8 : 0);
        }
      }
      const wide = Math.abs(Math.cos(item.yaw.at)), size = item.kind === "pro" ? 1.15 : 1.75;
      shade.mesh.position.set(item.hook.x + item.roll.at * 1.2, base.y - 2.62, item.hook.z);
      shade.mesh.scale.set(size * (0.42 + 0.58 * wide), 1, 0.95 + 0.3 * (1 - wide));
      shade.dark.value = item.kind === "pro" ? 0.75 : 0.36;
      moving ||= busy;
    });
    this.look();
    return moving;
  }

  /// Everything comes swinging in, or already hangs there.
  start(index: number, still: boolean) {
    this.index = Math.min(KINDS.length - 1, Math.max(0, index));
    this.at.at = this.index;
    if (still) { this.items.forEach((item, i) => { item.yaw.at = Math.min(1.32, Math.abs(i - this.index) * 1.5); line(i - this.index, item.hook); item.shirt?.cloth.place(item.hook, item.yaw.at, 0); }); return; }
    this.items.forEach((item, i) => { this.rope.pluck(i, 2.4, -2); item.yaw.at = i ? 1.3 : -1.5; item.roll.speed = 1.5; item.shirt?.cloth.place(item.hook, item.yaw.at, 0.25); item.still = false; });
  }
}
const RAY = new Raycaster(), SPOT = new Vector2(), PLACE = new Vector3(), BASE = new Vector3(), GIVE = new Vector3(), PULL = new Vector3(), HELD = new Vector3(), OFF = new Vector3(), AT = new Vector3(), WAY = new Vector3(), LOW = new Vector3(), OUT = new Vector3();
const STRAP = 0.84; // how long the lanyard is in front

// MARK: The Pro card

const CARD = { width: 1.18, height: 1.82, round: 0.1, deep: 0.03 };
// Black, with everything printed on it in gold foil: `face` is white where the foil is.
function card(face: Texture, whole: boolean) {
  const group = new Group(), { width: w, height: h, round: r } = CARD, s = new Shape();
  s.moveTo(-w / 2 + r, -h / 2); s.lineTo(w / 2 - r, -h / 2); s.absarc(w / 2 - r, -h / 2 + r, r, -Math.PI / 2, 0, false); s.lineTo(w / 2, h / 2 - r); s.absarc(w / 2 - r, h / 2 - r, r, 0, Math.PI / 2, false);
  s.lineTo(-w / 2 + r, h / 2); s.absarc(-w / 2 + r, h / 2 - r, r, Math.PI / 2, Math.PI, false); s.lineTo(-w / 2, -h / 2 + r); s.absarc(-w / 2 + r, -h / 2 + r, r, Math.PI, Math.PI * 1.5, false);
  const slot = new Shape(), sw = 0.11, sh = 0.02, sy = h / 2 - 0.09;
  slot.absarc(-sw, sy, sh, Math.PI / 2, Math.PI * 1.5, false); slot.absarc(sw, sy, sh, -Math.PI / 2, Math.PI / 2, false);
  s.holes.push(slot);
  const g = new ExtrudeGeometry(s, { depth: CARD.deep, bevelEnabled: true, bevelSize: 0.008, bevelThickness: 0.008, bevelSegments: 3, curveSegments: 14 });
  g.translate(0, 0, -CARD.deep / 2);
  const m = new MeshBasicNodeMaterial({ side: DoubleSide });
  m.colorNode = Fn(() => {
    const p = varying(positionGeometry), n = normalize(normalWorld), eye = normalize(cameraPosition.sub(positionWorld)), bounce = reflect(eye.negate(), n);
    const back = step(p.z, 0), at = vec2(mix(p.x, p.x.negate(), back).div(w).add(0.5), p.y.div(h).add(0.5)), flat = smoothstep(CARD.deep / 2 - 0.002, CARD.deep / 2 + 0.004, abs(p.z));
    // A studio in a line: two long lamps and a warm sky, seen in whatever shines.
    const sweep = bounce.x.mul(1.5).add(bounce.y.mul(0.8)).add(p.y.mul(0.28)).add(p.x.mul(0.2));
    const lamp = exp(abs(sweep.sub(0.35)).mul(-7)).add(exp(abs(sweep.add(0.62)).mul(-11)).mul(0.6)), up = bounce.y.mul(0.5).add(0.5);
    const gold = mix(vec3(0.42, 0.24, 0.07), vec3(1.0, 0.78, 0.42), smoothstep(0.1, 0.9, up.mul(0.6).add(lamp.mul(0.6)))).add(vec3(1, 0.93, 0.75).mul(lamp.pow(2).mul(0.75)));
    const black = vec3(0.008, 0.0075, 0.009).add(vec3(0.5, 0.42, 0.32).mul(lamp.pow(1.6)).mul(0.16)).add(pow(float(1).sub(max(dot(n, eye), 0)), 4).mul(0.16));
    const foil = texture(face, at).r.mul(flat), edge = float(1).sub(flat);
    return mix(black, gold, max(foil, edge.mul(0.9)));
  })();
  const slab = new Mesh(g, m);
  const metal = new MeshBasicNodeMaterial();
  metal.colorNode = Fn(() => { const n = normalize(normalView); return mix(vec3(0.2, 0.13, 0.05), vec3(1, 0.82, 0.5), smoothstep(-0.5, 1, n.y.add(n.x.mul(0.4)))).add(pow(max(n.y, 0), 9).mul(0.5)); })();
  if (whole) {
    // From the line: a hook, a strap through the slot.
    slab.position.y = -1.33;
    const hook = new Mesh(new TubeGeometry(new CatmullRomCurve3([[0, -0.2], [0.0, -0.12], [0.05, -0.08], [0.062, -0.03], [0.04, 0.012], [0, 0.026], [-0.042, 0.01], [-0.056, -0.03]].map(([x, y]) => new Vector3(x, y, 0))), 40, 0.011, 10), metal);
    const ring = new Mesh(new TorusGeometry(0.075, 0.012, 12, 40), metal);
    ring.position.y = -0.27;
    const strap = new Mesh(new PlaneGeometry(0.17, 0.2), new MeshBasicNodeMaterial({ color: 0x171310, side: DoubleSide }));
    strap.position.set(0, -0.42, 0.028);
    const behind = strap.clone(); behind.position.z = -0.028;
    group.add(hook, ring, strap, behind);
  } else {
    // On its lanyard, whose end is the group's middle: ribbon, clip, ring, card, and the shadow it casts on the cloth.
    slab.scale.setScalar(0.36);
    slab.position.y = -0.415;
    const clip = new Mesh(new CylinderGeometry(0.03, 0.02, 0.055, 20), metal); clip.scale.z = 0.5; clip.position.y = -0.015;
    const ring = new Mesh(new TorusGeometry(0.026, 0.005, 10, 30), metal); ring.position.y = -0.063;
    const cast = new MeshBasicNodeMaterial({ transparent: true, depthWrite: false });
    cast.colorNode = vec3(0.1, 0.04, 0.02);
    cast.opacityNode = Fn(() => { const q = uv().sub(0.5).abs().mul(vec2(0.62, 0.86)), d = q.sub(vec2(0.13, 0.25)).max(0).length(); return smoothstep(0.17, 0, d).pow(1.6).mul(0.42); })();
    const shadow = new Mesh(new PlaneGeometry(0.62, 0.86), cast); shadow.position.set(0.035, -0.45, -0.035);
    group.add(clip, ring, shadow);
  }
  group.add(slab);
  return group;
}

/// What is printed on the card, white on black.
export function cardFace() {
  const canvas = document.createElement("canvas"), c = canvas.getContext("2d")!, w = (canvas.width = 826), h = (canvas.height = 1274);
  c.fillStyle = "#000"; c.fillRect(0, 0, w, h);
  c.fillStyle = c.strokeStyle = "#fff";
  c.lineWidth = 3; c.beginPath(); c.roundRect(34, 34, w - 68, h - 68, 48); c.stroke();
  c.textAlign = "left"; c.textBaseline = "alphabetic";
  c.font = '900 330px "SF Pro Display", "Helvetica Neue", Helvetica, Arial, sans-serif';
  c.fillText("PRO", 76, h - 118, w - 152);
  c.font = '600 92px "PingFang SC", "Hiragino Sans GB", sans-serif'; c.fillText("\u6620\u5323", 82, 292);
  c.font = '500 40px "SF Pro Display", "Helvetica Neue", Helvetica, Arial, sans-serif'; c.fillText("Yingxia", 86, 352);
  // Light from a projector, across the middle.
  for (let i = 0; i < 17; i++) { const t = i / 16; c.globalAlpha = 0.3 + 0.6 * t; c.lineWidth = 5; c.beginPath(); c.moveTo(86, 660); c.lineTo(w - 82, 420 + t * 420); c.stroke(); }
  c.globalAlpha = 1; c.beginPath(); c.arc(86, 660, 13, 0, 7); c.fill();
  return canvas;
}
export function printed(canvas: HTMLCanvasElement, colour = true) {
  const t = new CanvasTexture(canvas);
  if (colour) t.colorSpace = SRGBColorSpace;
  t.minFilter = LinearMipmapLinearFilter; t.magFilter = LinearFilter; t.anisotropy = 8;
  return t;
}
