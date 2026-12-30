// A list as discs in clear cases on a long diagonal: each comes up to the light as you swipe, over a curved dial (words.js).
// After the yearly recap's own, and DISC (discarchive.art).
import {
  AdditiveBlending, BoxGeometry, Color, DirectionalLight, DoubleSide, EdgesGeometry, Group, LineBasicMaterial, LineSegments, Mesh, MeshPhysicalMaterial, MeshStandardMaterial,
  PerspectiveCamera, RingGeometry, Scene, ShaderMaterial, SpotLight,
} from "three";
import { RoundedBoxGeometry } from "three/addons/geometries/RoundedBoxGeometry.js";
import { blank, label, mix, picture, smooth } from "./tools.js";

export class Discs {
  scene = new Scene();
  camera = new PerspectiveCamera(32, 1, 0.1, 60);
  cases = [];
  phone = false;

  constructor(room) {
    const { scene } = this;
    scene.background = new Color(0x000000);
    scene.environment = room;
    scene.environmentIntensity = 0.42;
    const key = new SpotLight(0xffffff, 38, 30, 0.6, 0.8), side = new DirectionalLight(0x9db8ff, 0.7);
    key.position.set(-2, 6, 7);
    side.position.set(6, 2, 2);
    scene.add(key, key.target, side);

    const shell = new RoundedBoxGeometry(2.84, 2.5, 0.2, 3, 0.05), spine = new BoxGeometry(0.17, 2.48, 0.205), rim = new EdgesGeometry(new BoxGeometry(2.8, 2.46, 0.19));
    const plate = new RingGeometry(0.17, 1.17, 96), sheet = plate.clone(), hub = new RingGeometry(0.075, 0.33, 48), tray = new RingGeometry(1.2, 1.235, 96);
    const glass = new MeshPhysicalMaterial({ color: 0xdfe8f0, transparent: true, opacity: 0.13, roughness: 0.06, metalness: 0, clearcoat: 1, clearcoatRoughness: 0.04, envMapIntensity: 2.4, depthWrite: false });
    const bar = new MeshPhysicalMaterial({ color: 0xe8edf2, transparent: true, opacity: 0.34, roughness: 0.18, clearcoat: 1, depthWrite: false });
    const line = new LineBasicMaterial({ color: 0xffffff, transparent: true, opacity: 0.32 });
    const clear = new MeshStandardMaterial({ color: 0x23262b, roughness: 0.25, metalness: 0.6, side: DoubleSide });
    // A cover is taller than wide: the disc shows its upper part.
    const uv = sheet.getAttribute("uv");
    for (let i = 0; i < uv.count; i++) uv.setY(i, uv.getY(i) * 0.6667 + 0.26);
    // As many as a list has; `fill` puts another list on the same ones.
    for (let i = 0; i < 20; i++) {
      const group = new Group(), disc = new Group();
      const face = new MeshPhysicalMaterial({ color: 0xd4d4d4, roughness: 0.32, metalness: 0.25, clearcoat: 0.8, clearcoatRoughness: 0.12, side: DoubleSide, map: blank() });
      const sheen = new ShaderMaterial({
        transparent: true, depthWrite: false, blending: AdditiveBlending, uniforms: { turn: { value: 0 }, on: { value: 1 } },
        vertexShader: "varying vec2 q; void main(){ q = position.xy; gl_Position = projectionMatrix * modelViewMatrix * vec4(position.xy, .004, 1.); }",
        fragmentShader: `varying vec2 q; uniform float turn, on; void main(){ float a = atan(q.y, q.x) + turn, r = length(q);
          float ray = pow(abs(cos(a)), 26.) + .6 * pow(abs(cos(a * 1. + 1.1)), 40.); vec3 c = .5 + .5 * cos(6.283 * (r * 1.5 + a * .35 + vec3(0., .33, .67)));
          gl_FragColor = vec4(mix(vec3(1.), c, .75) * ray * .34 * on, 1.); }`,
      });
      const hubFace = new Mesh(hub, clear);
      hubFace.position.z = 0.006;
      disc.add(new Mesh(sheet, face), hubFace);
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
    }
    this.fill([]);
  }

  fill(items) {
    this.items = items;
    this.cases.forEach(({ face }) => { face.map = blank(); });
    this.asked = new Set();
  }
  // Only those that come near: a list needs no more memory than what is seen of it.
  ask(i) {
    if (this.asked.has(i)) return;
    this.asked.add(i);
    const { items } = this, item = items[i];
    picture(item.poster, () => label(item.name, i, 342, 513), (texture) => { if (this.items === items) this.cases[i].face.map = texture; });
  }

  resize(view) {
    this.phone = view.width < view.height;
    this.camera.aspect = view.width / view.height;
    this.camera.fov = this.phone ? 46 : 32;
    this.camera.position.set(0, 0.25, this.phone ? 9.4 : 11);
    this.camera.updateProjectionMatrix();
  }

  // `at`: which disc is up, in fractions. `passed`: seconds, for their turning.
  update(t, passed, at) {
    const shift = this.phone ? 0.05 : 0.8, arrive = 1 - smooth(0, 0.1, t);
    this.cases.forEach((one, i) => {
      const { group, disc, sheen } = one;
      const d = i - at, up = Math.exp(-d * d * 2.2), past = d < 0;
      group.visible = i < this.items.length && d > -4.5 && d < 9;
      if (!group.visible) return;
      this.ask(i);
      group.position.set(shift + (past ? d * 2.35 : d * 1.22) - up * 0.15, 0.55 - d * (past ? 0.28 : 0.62) + up * 0.22 - arrive * (3 + i * 0.6), (past ? -d * 0.9 : -d * 1.25) + up * 0.7);
      group.rotation.set(mix(0.05, 0.02, up), mix(-0.95, -0.42, up), mix(-0.24, -0.07, up));
      // Turned a little further each frame: a speed that changes must not reach back over the time gone by.
      disc.rotation.z = one.angle -= passed * (0.1 + up * 0.35);
      sheen.uniforms.turn.value = group.rotation.y * 5 + at * 0.8;
      sheen.uniforms.on.value = 0.45 + up * 0.75;
    });
  }
}
