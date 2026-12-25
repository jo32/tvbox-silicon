// Most watched, in a cinema: straight down on the rows like a seat plan, down into your own seat, the five titles counting
// down to the first, then on into the screen. Dragging looks around.
import {
  AmbientLight, BoxGeometry, BufferGeometry, CanvasTexture, Color, DirectionalLight, Float32BufferAttribute, InstancedMesh, Matrix4, Mesh, MeshBasicMaterial, MeshPhysicalMaterial, MeshStandardMaterial,
  CatmullRomCurve3, PerspectiveCamera, PlaneGeometry, PointLight, RepeatWrapping, Scene, ShaderMaterial, SphereGeometry, SpotLight, Texture, Vector3,
} from "three";
import { RoundedBoxGeometry } from "three/addons/geometries/RoundedBoxGeometry.js";
import { mergeGeometries } from "three/addons/utils/BufferGeometryUtils.js";
import { Trailers } from "./trailer";
import { type Caption, type Film, type View, clamp, label, mix, picture, smooth } from "./util";

const WIDE = 18, HIGH = 9.6, FRONT = -16, BACK = 12, ROWS = 9, PITCH = 1.75, SEATS = 7, GAP = 0.98;
const OWN = new Color(0x4d8dff);
const rowAt = (row: number) => -5 + row * PITCH, floorAt = (z: number) => Math.max(0, (z + 5) * 0.12 + 0.12);
const seatX = (i: number, side: number) => side * (1.2 + i * GAP);

export class Hall {
  readonly scene = new Scene();
  readonly camera = new PerspectiveCamera(46, 1, 0.1, 80);
  private screen: ShaderMaterial;
  private glow = new PointLight(0xffffff, 0, 30, 1.6);
  private house = { value: 1 };
  private lamps: InstancedMesh;
  private mine: Mesh;
  private stops: [number, Vector3, Vector3][] = [];
  private way = new CatmullRomCurve3();
  private gaze = new CatmullRomCurve3();
  // Coming down to the seat takes this much of the scene, however many titles follow. The timeline below was set with it at
  // 0.24; `when` stretches that beginning.
  readonly screens: number;
  private down: number;
  private textures: (Texture | null)[];
  private tints: Color[];
  private look = new Vector3();
  readonly trailers: Trailers;
  readonly turn = { x: 0, y: 0, sx: 0, sy: 0 };

  constructor(private film: Film, over: HTMLElement, laid = false) {
    const { scene } = this, rest = 2.2 + film.top.length * 0.85;
    this.screens = rest + 1.7;
    this.down = (rest * 0.24 + 1.7) / this.screens;
    scene.background = new Color(0x000000);
    scene.add(new AmbientLight(0xfff0e0, 0.42));
    this.glow.position.set(0, 4.6, FRONT + 3.4);
    scene.add(this.glow);
    // One soft light from the ceiling. Nothing here moves, so its shadows are drawn once.
    const above = new DirectionalLight(0xffe9d2, 1.9);
    above.position.set(-2, 22, -7);
    above.castShadow = true;
    above.shadow.mapSize.set(2048, 2048);
    Object.assign(above.shadow.camera, { left: -11, right: 11, top: 15, bottom: -15, near: 4, far: 34 });
    above.shadow.radius = 5;
    above.shadow.bias = -0.0006;
    above.shadow.normalBias = 0.03;
    above.shadow.autoUpdate = false;
    above.shadow.needsUpdate = true;
    scene.add(above);
    // Three pools of light on the stage.
    for (const x of [-5, 0, 5]) {
      const spot = new SpotLight(0xffd9ae, 130, 14, 0.36, 0.9, 1.7);
      spot.position.set(x, 8.8, FRONT + 4.6);
      spot.target.position.set(x, 0, FRONT + 2);
      scene.add(spot, spot.target);
    }

    const carpet = new MeshStandardMaterial({ color: 0x37332f, roughness: 1, map: worn() }), wood = new MeshStandardMaterial({ color: 0x675d53, roughness: 0.82, map: worn() }), black = new MeshStandardMaterial({ color: 0x050505, roughness: 1 });
    const place = (geometry: BufferGeometry, material: MeshStandardMaterial | MeshBasicMaterial | ShaderMaterial, at: [number, number, number][]) => {
      const mesh = new InstancedMesh(geometry, material, at.length), matrix = new Matrix4();
      at.forEach((p, i) => mesh.setMatrixAt(i, matrix.makeTranslation(...p)));
      mesh.frustumCulled = false;
      scene.add(mesh);
      return mesh;
    };
    const block = (w: number, h: number, d: number, x: number, y: number, z: number, material: MeshStandardMaterial) => {
      const mesh = new Mesh(new BoxGeometry(w, h, d), material);
      mesh.position.set(x, y, z);
      mesh.receiveShadow = true;
      scene.add(mesh);
    };

    // Walls: dark fins, a thin line of light between each pair. The light on the fins is worked out from how far each
    // point is from its line, so it stays crisp from any angle.
    const fins: [number, number, number][] = [], lines: [number, number, number][] = [], step = 0.94;
    for (let z = FRONT + 0.5; z < BACK; z += step) for (const side of [-1, 1]) {
      fins.push([side * (WIDE / 2 + 0.2), HIGH / 2, z]);
      lines.push([side * (WIDE / 2 - 0.07), HIGH / 2, z + step / 2]);
    }
    const wash = `varying vec3 p; varying vec3 n; uniform float house;
      float reach(){ return (1. - smoothstep(${BACK - 7}., ${BACK}., p.z)) * mix(.5, 1., (1. - smoothstep(1., ${HIGH.toFixed(1)}, p.y))); }`;
    const vertex = "varying vec3 p; varying vec3 n; void main(){ vec4 w = modelMatrix * instanceMatrix * vec4(position, 1.); p = w.xyz; n = normal; gl_Position = projectionMatrix * viewMatrix * w; }";
    place(new BoxGeometry(0.5, HIGH, 0.72), new ShaderMaterial({
      uniforms: { house: this.house }, vertexShader: vertex,
      fragmentShader: `${wash} void main(){
        float z = mod(p.z - (${(FRONT + 0.5).toFixed(2)}), ${step}), far = min(abs(z - ${step / 2}), ${step} - abs(z - ${step / 2})), side = abs(n.z), deep = abs(p.x) - ${(WIDE / 2 - 0.05).toFixed(2)};
        float light = side > .5 ? .34 * exp(-abs(deep - .17) * 7.) + .03 : .016 + .05 * exp(-far * 9.);
        gl_FragColor = vec4(vec3(1., .78, .54) * light * reach() * house, 1.); }`,
    }), fins);
    place(new BoxGeometry(0.045, HIGH * 0.97, 0.045), new ShaderMaterial({
      uniforms: { house: this.house }, vertexShader: vertex,
      fragmentShader: `${wash} void main(){ gl_FragColor = vec4(vec3(1.75, 1.32, .86) * reach() * house, 1.); }`,
    }), lines);
    for (const side of [-1, 1]) block(0.1, HIGH, BACK - FRONT, side * (WIDE / 2 + 0.42), HIGH / 2, (BACK + FRONT) / 2, black);
    block(WIDE + 1, HIGH, 0.2, 0, HIGH / 2, FRONT - 0.8, black);

    // A stage of two steps, the floor, and the rows.
    block(WIDE, 0.62, 3, 0, 0.31, FRONT + 1, wood);
    block(WIDE, 0.3, 1.3, 0, 0.15, FRONT + 3.1, wood);
    block(WIDE, 0.1, 14, 0, -0.05, FRONT + 6, carpet);
    const seats: [number, number, number][] = [], lights: [number, number, number][] = [];
    for (let row = 0; row < ROWS; row++) {
      const z = rowAt(row), y = floorAt(z);
      block(WIDE, y + 0.1, PITCH, 0, y / 2 - 0.05, z, carpet);
      for (let i = 0; i < SEATS; i++) for (const side of [-1, 1]) seats.push([seatX(i, side), y, z]);
      if (row) lights.push([-0.52, y - 0.05, z - PITCH / 2 - 0.01], [0.52, y - 0.05, z - PITCH / 2 - 0.01]);
    }
    // Plump cushions; the lower a point, the less light finds it.
    const arm = (x: number) => { const box = new RoundedBoxGeometry(0.11, 0.13, 0.6, 3, 0.05).translate(x, 0.66, -0.06); return box; };
    const leg = (x: number) => new RoundedBoxGeometry(0.07, 0.6, 0.42, 2, 0.03).translate(x, 0.32, 0);
    const bare = (geometry: BufferGeometry) => { const plain = geometry.index ? geometry.toNonIndexed() : geometry; plain.deleteAttribute("uv"); return plain; };
    const seat = mergeGeometries([
      cushion(0.44, 0.43, 0.13).rotateX(0.16).translate(0, 0.83, 0.3), cushion(0.39, 0.32, 0.12).rotateX(Math.PI / 2 - 0.08).translate(0, 0.47, -0.05),
      arm(-0.48), arm(0.48), leg(-0.48), leg(0.48),
    ].map(bare))!;
    const spots = seat.getAttribute("position"), shade = new Float32Array(spots.count * 3);
    for (let i = 0; i < spots.count; i++) shade.fill(mix(0.1, 1, smooth(0.3, 1.2, spots.getY(i))), i * 3, i * 3 + 3);
    seat.setAttribute("color", new Float32BufferAttribute(shade, 3));
    const cloth = new MeshPhysicalMaterial({ color: 0x4b4a4a, roughness: 0.86, sheen: 1, sheenRoughness: 0.45, sheenColor: new Color(0x8a8178), vertexColors: true });
    const all = place(seat, cloth, seats);
    all.castShadow = all.receiveShadow = true;
    // Your own seat, picked out in blue while the camera is still above.
    const own = cloth.clone();
    own.emissive.set(0x1450d8);
    this.mine = new Mesh(seat, own);
    this.mine.scale.setScalar(1.02);
    scene.add(this.mine);
    place(new BoxGeometry(0.2, 0.025, 0.02), new MeshBasicMaterial({ color: new Color(0.9, 0.62, 0.34) }), lights);
    const ceiling: [number, number, number][] = [];
    for (const [x, z] of [[-5.6, -14], [-5, -14], [-3, -14.6], [3.1, -14.6], [5.3, -14], [5.9, -14.2], [-6.4, -9.5], [-2.4, -7], [-1.8, -7], [3.1, -6.6], [6.2, -7], [-4, -2.5], [1.4, -2.5], [4.8, -2.5]]) ceiling.push([x, HIGH - 0.1, z]);
    this.lamps = place(new SphereGeometry(0.085, 12, 8), new MeshBasicMaterial({ color: new Color(1.7, 1.5, 1.2) }), ceiling);

    // The screen.
    const half = 7.7, sheet = new PlaneGeometry(half * 2, 6.7);
    this.screen = new ShaderMaterial({
      uniforms: { a: { value: null }, b: { value: null }, sa: { value: 1.78 }, sb: { value: 1.78 }, turn: { value: 0 }, on: { value: 0 }, zoom: { value: 1 }, va: { value: null }, vb: { value: null }, vsa: { value: 1.78 }, vsb: { value: 1.78 }, la: { value: 0 }, lb: { value: 0 } },
      vertexShader: "varying vec2 v; void main(){ v = uv; gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.); }",
      fragmentShader: `varying vec2 v; uniform sampler2D a, b, va, vb; uniform float sa, sb, vsa, vsb, la, lb, turn, on, zoom;
        vec3 show(sampler2D t, float shape){ vec2 q = (v - .5) / zoom; float f = shape / 2.3; if (f < 1.) q.y *= f; else q.x /= f; return texture2D(t, q + vec2(.5, .53)).rgb; }
        // A film frame arrives as stored, not as light. Its own black bars fall outside the screen.
        vec3 roll(sampler2D t, float shape){ vec2 q = v - .5; float f = shape / 2.3; if (f < 1.) q.y *= f; else q.x /= f; return pow(texture2D(t, q + .5).rgb, vec3(2.2)); }
        void main(){ float wipe = smoothstep(0., .25, turn * 1.25 - length(v - .5) * .35); vec3 c = mix(mix(show(a, sa), roll(va, vsa), la), mix(show(b, sb), roll(vb, vsb), lb), clamp(wipe, 0., 1.));
        vec2 e = smoothstep(vec2(0.), vec2(.004, .009), v) * smoothstep(vec2(0.), vec2(.004, .009), 1. - v);
        gl_FragColor = vec4((c * on * 1.45 + .006) * e.x * e.y, 1.); }`,
    });
    const screen = new Mesh(sheet, this.screen);
    screen.position.set(0, 4.75, FRONT);
    scene.add(screen);

    this.trailers = new Trailers(film.top.map((title) => title.trailer), Math.min(innerWidth, innerHeight) < 600, over, laid);
    this.textures = film.top.map(() => null);
    this.tints = film.top.map(() => new Color(0.6, 0.6, 0.6));
    film.top.forEach((title, i) => picture(title.picture, () => label(title.name, i, 1280, 720), (texture) => {
      this.textures[i] = texture;
      this.tints[i] = tintOf(texture);
    }));
  }

  resize(view: View) {
    const tall = view.width < view.height;
    this.camera.aspect = view.width / view.height;
    // Upright phones see a narrow slice: a wider lens, and a seat further back.
    this.camera.fov = tall ? 82 : 46;
    this.camera.updateProjectionMatrix();
    const row = tall ? 6 : 3, z = rowAt(row), x = seatX(0, -1), eye = floorAt(z) + 1.52;
    this.mine.position.set(x, floorAt(z), z);
    // Where in the scene (0-1), eye, looking at.
    this.stops = [
      [0.24, new Vector3(x, eye, z + 0.1), new Vector3(-0.25, 3.7, FRONT)],
      [0.8, new Vector3(x * 0.9, eye + 0.12, z - 0.5), new Vector3(-0.2, 3.85, FRONT)],
      [1, new Vector3(0, 4.75, FRONT + 6.4), new Vector3(0, 4.75, FRONT)],
    ];
    // One line from above, round behind the rows and down into the seat, each stretch shorter than the last.
    const top = tall ? 20 : 25, back = Math.min(z + 5.2, BACK - 1.4);
    this.way.points = [new Vector3(0, top, 4.5), new Vector3(0, top * 0.76, 6.4), new Vector3(x * 0.3, tall ? 9.5 : 10.5, back), new Vector3(x * 0.8, eye + 3.1, mix(z, back, 0.72)), new Vector3(x, eye + 0.85, z + 1.45), new Vector3(x, eye + 0.12, z + 0.3), new Vector3(x, eye, z + 0.1)];
    this.way.updateArcLengths();
    this.gaze.points = [new Vector3(0, 0, 0), new Vector3(0, 0, -1.4), new Vector3(-0.1, 0.4, -5.5), new Vector3(-0.2, 2, -12), new Vector3(-0.25, 3.35, FRONT), new Vector3(-0.25, 3.66, FRONT), new Vector3(-0.25, 3.7, FRONT)];
  }

  // Look around from the seat: `pixels` of a drag, on a view this wide.
  drag(across: number, along: number, width: number) {
    this.turn.x = clamp(this.turn.x - (across / width) * 1.5, -1.15, 1.15);
    this.turn.y = clamp(this.turn.y + (along / width) * 1.1, -0.3, 0.45);
  }

  private when(t: number) { return t < this.down ? (t / this.down) * 0.24 : 0.24 + ((t - this.down) / (1 - this.down)) * 0.76; }
  // Which title a place in the scene (0-1) is at, and back.
  item(t: number) { return Math.floor(clamp((this.when(t) - 0.2) / 0.62, 0, 0.9999) * this.film.top.length); }
  place(item: number) {
    const at = 0.2 + (0.62 * (item + 0.6)) / this.film.top.length;
    return at < 0.24 ? (at / 0.24) * this.down : this.down + ((at - 0.24) / 0.76) * (1 - this.down);
  }

  // `t`: 0-1 through the scene. `x`, `y`: where the pointer is, -1 to 1.
  update(t: number, time: number, x: number, y: number, held: boolean): Caption | null {
    t = this.when(t);
    const { stops, turn: head } = this, next = stops.findIndex(([at]) => at >= t), to = stops[Math.max(1, next === -1 ? stops.length - 1 : next)], from = stops[stops.indexOf(to) - 1];
    const k = smooth(from[0], to[0], t), seated = smooth(0.17, 0.24, t) * (1 - smooth(0.82, 0.95, t));
    if (t < 0.24) {
      // By length along the line, not by its points: a soft start, then slowing all the way into the seat.
      const k = t / 0.24, eased = (k < 0.3 ? (k * k) / 0.6 : k - 0.15) / 0.85, along = this.way.getUtoTmapping(1 - Math.pow(1 - eased, 1.7), 0);
      this.way.getPoint(along, this.camera.position);
      this.gaze.getPoint(along, this.look);
    } else {
      this.camera.position.lerpVectors(from[1], to[1], k);
      this.look.lerpVectors(from[2], to[2], k);
    }
    this.camera.position.x += Math.sin(time * 0.4) * 0.03;
    this.camera.lookAt(this.look);
    // Let go, and the eyes drift back to the screen.
    if (!held) { head.x *= 0.985; head.y *= 0.985; }
    head.sx += (head.x - head.sx) * 0.14;
    head.sy += (head.y - head.sy) * 0.14;
    this.camera.rotation.order = "YXZ";
    this.camera.rotation.y += (head.sx - x * 0.07) * seated;
    this.camera.rotation.x += (head.sy - y * 0.03) * seated;
    const lit = smooth(0.03, 0.08, t), own = this.mine.material as MeshPhysicalMaterial;
    this.mine.visible = this.camera.position.distanceTo(this.mine.position) > 2.1;
    own.color.set(0x4b4a4a).lerp(OWN, lit);
    own.emissiveIntensity = lit * 0.25;
    this.lamps.visible = this.camera.position.y < HIGH - 1;

    const count = this.film.top.length, turns = clamp((t - 0.2) / 0.62, 0, 0.9999) * count;
    const step = Math.floor(turns), rank = count - 1 - step, before = Math.min(count - 1, rank + 1);
    const turn = step === 0 ? 1 : smooth(0, 0.3, turns - step), u = this.screen.uniforms, shown = smooth(0.12, 0.26, t);
    const shape = (texture: Texture | null) => { const image = texture?.image as { width: number; height: number } | undefined; return image ? image.width / image.height : 1.78; };
    u.a.value = this.textures[before] ?? this.textures[rank];
    u.b.value = this.textures[rank];
    u.sa.value = shape(u.a.value);
    u.sb.value = shape(u.b.value);
    u.turn.value = turn;
    u.on.value = this.textures[rank] ? shown : 0;
    u.zoom.value = 1.04 + (turns - step) * 0.05;
    const { trailers } = this;
    if (t > 0.17 && t < 0.99) trailers.show(rank, this.tints); else trailers.rest();
    const last = trailers.picture(before), now = trailers.picture(rank);
    u.va.value = last.texture;
    u.vb.value = now.texture;
    u.vsa.value = last.shape;
    u.vsb.value = now.shape;
    u.la.value = last.texture ? last.live : 0;
    u.lb.value = now.texture ? now.live : 0;
    trailers.lay(this.camera, { width: 15.4, height: 6.7, y: 4.75, z: FRONT }, (i) => (i === rank ? shown * smooth(0.5, 1, turn) * (1 - smooth(0.965, 1, t)) : 0));
    // The seats take the light of whatever is on the screen.
    this.glow.color.copy(trailers.tint);
    this.glow.intensity = shown * 60 * trailers.bright;
    // House lights go down as the show starts.
    this.house.value = mix(1.1, 0.8, smooth(0.14, 0.32, t));
    const title = this.film.top[rank];
    return t > 0.23 && t < 0.965 ? { big: title.name, small: title.facts, count: String(rank + 1) } : null;
  }
}

// A cushion: a box so rounded it has no edges, `x`, `y`, `z` from its middle.
function cushion(x: number, y: number, z: number) {
  const shape = new PlaneGeometry(1, 1, 36, 14), uv = shape.getAttribute("uv"), at = shape.getAttribute("position"), bend = (value: number, by: number) => Math.sign(value) * Math.pow(Math.abs(value), by);
  for (let i = 0; i < at.count; i++) {
    const around = uv.getX(i) * Math.PI * 2, over = (uv.getY(i) - 0.5) * Math.PI, wide = bend(Math.cos(over), 0.42);
    at.setXYZ(i, x * wide * bend(Math.cos(around), 0.52), y * wide * bend(Math.sin(around), 0.52), z * bend(Math.sin(over), 0.8));
  }
  shape.computeVertexNormals();
  return shape;
}

// Worn cloth and wood: soft uneven patches.
function worn() {
  const c = document.createElement("canvas").getContext("2d")!, size = (c.canvas.width = c.canvas.height = 256);
  c.fillStyle = "#b4b4b4";
  c.fillRect(0, 0, size, size);
  for (let i = 0; i < 260; i++) {
    const x = Math.random() * size, y = Math.random() * size, r = 10 + Math.random() * 46, tone = Math.random() < 0.5 ? "0,0,0" : "255,255,255";
    const patch = c.createRadialGradient(x, y, 0, x, y, r);
    patch.addColorStop(0, `rgba(${tone},.09)`);
    patch.addColorStop(1, `rgba(${tone},0)`);
    c.fillStyle = patch;
    c.fillRect(x - r, y - r, r * 2, r * 2);
  }
  const texture = new CanvasTexture(c.canvas);
  texture.wrapS = texture.wrapT = RepeatWrapping;
  return texture;
}

// The picture's average colour, for the light the screen throws on the seats.
function tintOf(texture: Texture) {
  const c = document.createElement("canvas").getContext("2d", { willReadFrequently: true })!;
  c.canvas.width = c.canvas.height = 8;
  try {
    c.drawImage(texture.image as CanvasImageSource, 0, 0, 8, 8);
    const d = c.getImageData(0, 0, 8, 8).data;
    let r = 0, g = 0, b = 0;
    for (let i = 0; i < d.length; i += 4) { r += d[i]; g += d[i + 1]; b += d[i + 2]; }
    const most = Math.max(r, g, b, 1);
    return new Color((r / most) * 0.9 + 0.1, (g / most) * 0.9 + 0.1, (b / most) * 0.9 + 0.1);
  } catch {
    return new Color(0.8, 0.8, 0.8);
  }
}
