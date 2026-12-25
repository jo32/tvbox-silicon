// The songs played most, as discs in clear cases on a long diagonal: each comes up to the light as you scroll, over a
// curved dial. After DISC (discarchive.art).
import {
  AdditiveBlending, Color, DirectionalLight, DoubleSide, EdgesGeometry, BoxGeometry, Group, LineBasicMaterial, LineSegments, Mesh, MeshPhysicalMaterial, MeshStandardMaterial,
  PerspectiveCamera, PMREMGenerator, Raycaster, RingGeometry, Scene, ShaderMaterial, SpotLight, Vector2, type WebGLRenderer,
} from "three";
import { RoomEnvironment } from "three/addons/environments/RoomEnvironment.js";
import { RoundedBoxGeometry } from "three/addons/geometries/RoundedBoxGeometry.js";
import { Spring, type Caption, type Film, type View, clamp, label, mix, picture, smooth } from "./util";

export class Discs {
  readonly scene = new Scene();
  readonly camera = new PerspectiveCamera(32, 1, 0.1, 60);
  private cases: { group: Group; disc: Group; sheen: ShaderMaterial; face: MeshPhysicalMaterial; angle: number }[] = [];
  // Which song is up, in fractions, and how far a finger has pulled past the first or last one.
  private slide = new Spring(110, 14.5);
  private clock = 0;
  beyond = 0;
  // Thrown by a finger: runs on as far as that carries it, but at least one for a flick, and slows down onto an item.
  free = false;
  private goal = 0;
  throw(from: number) {
    const { slide } = this, flick = Math.abs(slide.speed) > 1.2 ? Math.sign(slide.speed) : 0, goal = Math.round(slide.thrown(3.4, 14)), least = Math.round(from) + flick;
    this.goal = clamp(flick > 0 ? Math.max(goal, least) : flick < 0 ? Math.min(goal, least) : goal, 0, this.cases.length - 1);
    slide.throwTo(this.goal);
    this.free = true;
  }
  private ray = new Raycaster();
  private phone = false;

  constructor(private film: Film, renderer: WebGLRenderer | null) {
    const { scene } = this;
    scene.background = new Color(0x000000);
    if (renderer) {
      const maker = new PMREMGenerator(renderer);
      scene.environment = maker.fromScene(new RoomEnvironment(), 0.03).texture;
      scene.environmentIntensity = 0.42;
      maker.dispose();
    }
    const key = new SpotLight(0xffffff, 38, 30, 0.6, 0.8), side = new DirectionalLight(0x9db8ff, 0.7);
    key.position.set(-2, 6, 7);
    side.position.set(6, 2, 2);
    scene.add(key, key.target, side);

    const shell = new RoundedBoxGeometry(2.84, 2.5, 0.2, 3, 0.05), spine = new BoxGeometry(0.17, 2.48, 0.205), rim = new EdgesGeometry(new BoxGeometry(2.8, 2.46, 0.19));
    const plate = new RingGeometry(0.17, 1.17, 96), hub = new RingGeometry(0.075, 0.33, 48), tray = new RingGeometry(1.2, 1.235, 96);
    const glass = new MeshPhysicalMaterial({ color: 0xdfe8f0, transparent: true, opacity: 0.13, roughness: 0.06, metalness: 0, clearcoat: 1, clearcoatRoughness: 0.04, envMapIntensity: 2.4, depthWrite: false });
    const bar = new MeshPhysicalMaterial({ color: 0xe8edf2, transparent: true, opacity: 0.34, roughness: 0.18, clearcoat: 1, depthWrite: false });
    const line = new LineBasicMaterial({ color: 0xffffff, transparent: true, opacity: 0.32 });
    const clear = new MeshStandardMaterial({ color: 0x23262b, roughness: 0.25, metalness: 0.6, side: DoubleSide });
    film.songs.forEach((song, i) => {
      const group = new Group(), disc = new Group();
      const face = new MeshPhysicalMaterial({ color: 0xd4d4d4, roughness: 0.32, metalness: 0.25, clearcoat: 0.8, clearcoatRoughness: 0.12, side: DoubleSide });
      // A ring's texture coordinates are its flat position, so square art lies on it as printed.
      picture(song.art, () => label(song.title, i, 512, 512), (texture) => { face.map = texture; face.needsUpdate = true; });
      const sheen = new ShaderMaterial({
        transparent: true, depthWrite: false, blending: AdditiveBlending, uniforms: { turn: { value: 0 }, on: { value: 1 } },
        vertexShader: "varying vec2 q; void main(){ q = position.xy; gl_Position = projectionMatrix * modelViewMatrix * vec4(position.xy, .004, 1.); }",
        fragmentShader: `varying vec2 q; uniform float turn, on; void main(){ float a = atan(q.y, q.x) + turn, r = length(q);
          float ray = pow(abs(cos(a)), 26.) + .6 * pow(abs(cos(a * 1. + 1.1)), 40.); vec3 c = .5 + .5 * cos(6.283 * (r * 1.5 + a * .35 + vec3(0., .33, .67)));
          gl_FragColor = vec4(mix(vec3(1.), c, .75) * ray * .34 * on, 1.); }`,
      });
      const hubFace = new Mesh(hub, clear);
      hubFace.position.z = 0.006;
      disc.add(new Mesh(plate, face), hubFace);
      disc.position.set(0.1, 0, 0.01);
      const shine = new Mesh(plate, sheen), trayLine = new Mesh(tray, clear);
      shine.position.set(0.1, 0, 0.014);
      trayLine.position.set(0.1, 0, 0.008);
      const back = new Mesh(spine, bar);
      back.position.x = -1.33;
      const box = new Mesh(shell, glass);
      [box, back].forEach((mesh) => { mesh.renderOrder = 2; });
      group.add(disc, shine, trayLine, back, new LineSegments(rim, line), box);
      scene.add(group);
      this.cases.push({ group, disc, sheen, face, angle: -i });
    });
  }

  resize(view: View) {
    this.phone = view.width < view.height;
    this.camera.aspect = view.width / view.height;
    this.camera.fov = this.phone ? 46 : 32;
    this.camera.position.set(0, 0.25, this.phone ? 11.5 : 11);
    this.camera.updateProjectionMatrix();
  }

  get at() { return this.slide.at; }
  // The song a drag comes to rest on, by where it is and how fast it was going when let go.
  get resting() { return clamp(this.slide.at, 0, this.cases.length - 1); }
  // At an item at once, without passing the others.
  put(item: number) { this.slide.rest(item); }
  landing() { return clamp(Math.round(this.slide.at + clamp(this.slide.speed * 0.2, -3, 3)), 0, this.cases.length - 1); }

  // Which song a place in the scene (0-1) is at, in fractions, and back.
  item(t: number) { return clamp((t - 0.08) / 0.84, 0, 1) * (this.cases.length - 1); }
  place(song: number) { return 0.08 + (0.84 * clamp(song, 0, this.cases.length - 1)) / Math.max(1, this.cases.length - 1); }

  // The case under a point (-1 to 1 each way), or -1.
  pick(x: number, y: number) {
    this.ray.setFromCamera(new Vector2(x, y), this.camera);
    const hit = this.ray.intersectObjects(this.cases.filter(({ group }) => group.visible).map(({ group }) => group.children[group.children.length - 1]), false)[0];
    return hit ? this.cases.findIndex(({ group }) => group === hit.object.parent) : -1;
  }

  update(t: number, time: number, x: number, y: number, held: boolean): Caption | null {
    const pos = this.item(t);
    // Rests on each disc for a moment, then slides on.
    const { slide } = this, passed = Math.min(0.05, time - this.clock), goal = Math.floor(pos) + smooth(0.22, 0.78, pos % 1);
    if (held) slide.follow(pos + this.beyond, passed);
    else if (time - this.clock > 0.25) slide.rest(goal);
    else if (this.free) slide.glide(this.goal, passed);
    else slide.settle(goal, passed);
    this.clock = time;
    const shift = this.phone ? 0.35 : 0.8, arrive = 1 - smooth(0, 0.1, t);
    this.cases.forEach((one, i) => {
      const { group, disc, sheen } = one;
      const d = i - this.at, up = Math.exp(-d * d * 2.2), past = d < 0;
      group.visible = d > -4.5 && d < 9;
      if (!group.visible) return;
      group.position.set(shift + (past ? d * 2.35 : d * 1.22) - up * 0.15, 0.55 - d * (past ? 0.28 : 0.62) + up * 0.22 - arrive * (3 + i * 0.6), (past ? -d * 0.9 : -d * 1.25) + up * 0.7);
      group.rotation.set(mix(0.05, 0.02, up) - y * 0.1 * up, mix(-0.95, -0.42, up) + x * 0.22 * up, mix(-0.24, -0.07, up));
      // Turned a little further each frame: a speed that changes must not reach back over the time gone by.
      disc.rotation.z = one.angle -= passed * (0.1 + up * 0.35);
      sheen.uniforms.turn.value = group.rotation.y * 5 + this.at * 0.8;
      sheen.uniforms.on.value = 0.45 + up * 0.75;
    });
    const song = this.film.songs[clamp(Math.round(this.at), 0, this.cases.length - 1)];
    return t > 0.05 && t < 0.96 ? { big: song.title, small: [song.artists, song.plays].filter(Boolean).join(" \u00b7 ") } : null;
  }

  // The dial: ticks on a wide arc, one numbered for each song, turning under a pointer.
  dial(c: CanvasRenderingContext2D, view: View, alpha: number) {
    if (alpha <= 0) return;
    const { width, height, ratio } = view, R = Math.max(width * 1.5, 1300), cx = width / 2, cy = height * (this.phone ? 0.7 : 0.78) - R, gap = (this.phone ? 62 : 92) / R;
    c.save();
    c.setTransform(ratio, 0, 0, ratio, 0, 0);
    c.textAlign = "center";
    c.font = "600 11px Inter, sans-serif";
    for (let i = -10; i < (this.cases.length + 10) * 5; i++) {
      const a = (i / 5 - this.at) * gap, whole = i % 5 === 0, n = i / 5 + 1, shown = alpha * Math.pow(clamp(1 - Math.abs(a * R) / (width * 0.5), 0, 1), 0.8);
      if (shown <= 0.01) continue;
      const inside = whole && n >= 1 && n <= this.cases.length, near = inside && Math.abs(i / 5 - this.at) < 0.5;
      const sx = cx + Math.sin(a) * R, sy = cy + Math.cos(a) * R, long = near ? 15 : inside ? 10 : 5;
      c.globalAlpha = shown * (near ? 1 : inside ? 0.75 : 0.35);
      c.strokeStyle = c.fillStyle = "#fff";
      c.lineWidth = 1;
      c.beginPath();
      c.moveTo(sx, sy);
      c.lineTo(sx - Math.sin(a) * long, sy - Math.cos(a) * long);
      c.stroke();
      if (inside) c.fillText(String(n).padStart(2, "0"), sx, sy - 24);
    }
    c.globalAlpha = alpha;
    c.beginPath();
    c.moveTo(cx, cy + R + 7);
    c.lineTo(cx - 4, cy + R + 14);
    c.lineTo(cx + 4, cy + R + 14);
    c.fill();
    c.restore();
  }
}
