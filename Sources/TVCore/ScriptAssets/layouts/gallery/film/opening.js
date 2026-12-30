// The opening: a spark in the dark, then the year slams in as sharp pieces. Scrolling throws the pieces apart, and the cinema
// (hall.js) shows behind them. After the yearly recap's own.
import { Color, DoubleSide, Group, Mesh, MeshBasicMaterial, Path, ShaderMaterial, Shape, ShapeGeometry, Vector2, Vector4 } from "three";
import { clamp, ease, mix, seeded, smooth } from "./tools.js";

const INK = new Color("#ff4a1c"), LIGHT = new Color("#fff3dc");
// Cut figures on a 100 x 140 field: heavy, with bevelled corners and tails drawn out to a point. The second outline, and
// any after it, are holes.
const FIGURES = {
  "0": [[[20, 0], [100, 0], [100, 116], [80, 140], [0, 140], [0, 24]], [[38, 42], [62, 31], [62, 98], [38, 109]]],
  "1": [[[0, 34], [38, 0], [76, 0], [76, 140], [38, 140], [38, 44], [8, 62]]],
  "2": [[[0, 44], [16, 0], [100, 0], [100, 66], [46, 105], [116, 105], [96, 140], [-10, 140], [0, 92], [62, 50], [62, 34], [38, 34], [34, 54]]],
  "3": [[[-6, 0], [100, 0], [100, 118], [82, 140], [-12, 140], [6, 106], [62, 106], [62, 86], [22, 86], [38, 54], [62, 54], [62, 34], [8, 34]]],
  "4": [[[0, 0], [38, 0], [38, 58], [62, 58], [62, 14], [100, 0], [100, 140], [62, 140], [62, 92], [0, 92]]],
  "5": [[[0, 0], [112, 0], [94, 34], [38, 34], [38, 52], [100, 52], [100, 118], [82, 140], [-12, 140], [6, 106], [62, 106], [62, 86], [0, 86]]],
  "6": [[[22, 0], [116, 0], [96, 34], [38, 34], [38, 53], [100, 53], [112, 140], [0, 140], [0, 26]], [[38, 87], [62, 80], [64, 102], [38, 109]]],
  "7": [[[-8, 0], [100, 0], [100, 40], [56, 140], [6, 140], [58, 35], [30, 35], [2, 58]]],
  "8": [[[20, 0], [100, 0], [100, 116], [80, 140], [0, 140], [0, 24]], [[38, 37], [62, 30], [62, 49], [38, 56]], [[38, 87], [62, 80], [62, 101], [38, 109]]],
  "9": [[[20, 0], [100, 0], [100, 114], [80, 140], [-16, 140], [4, 106], [62, 106], [62, 87], [0, 87], [0, 24]], [[38, 38], [62, 31], [62, 53], [38, 60]]],
};
// One piece: only what lies between its two slanted sides and its two ends is drawn. `sheen`: a light that passes over.
const FRAGMENT = `varying vec2 v; uniform vec4 sides, ends; uniform vec3 ink, light; uniform float flash, alpha, sheen; uniform vec2 over;
void main(){ float left = mix(sides.x, sides.y, v.y) - over.x, right = mix(sides.z, sides.w, v.y) + over.x, k = clamp((v.x - left) / (right - left), 0., 1.);
  if (v.x < left || v.x > right || v.y < mix(ends.x, ends.y, k) - over.y || v.y > mix(ends.z, ends.w, k) + over.y) discard;
  float band = 1. - smoothstep(0., .1, abs(v.x + v.y * .12 - sheen));
  gl_FragColor = vec4(mix(ink, light, max(flash, band * .85)), alpha); }`;

export class Opening {
  group = new Group();
  shards = [];

  constructor(text) {
    this.text = text;
    const star = new Shape();
    for (let i = 0; i < 4; i++) {
      const a = (i * Math.PI) / 2, b = a + Math.PI / 4, long = i % 2 ? 0.72 : 1, next = i % 2 ? 1 : 0.72;
      if (!i) star.moveTo(Math.cos(a) * long, Math.sin(a) * long);
      star.quadraticCurveTo(Math.cos(b) * 0.09, Math.sin(b) * 0.09, Math.cos(a + Math.PI / 2) * next, Math.sin(a + Math.PI / 2) * next);
    }
    this.spark = new Mesh(new ShapeGeometry(star), new MeshBasicMaterial({ color: LIGHT, transparent: true, side: DoubleSide, depthTest: false, depthWrite: false }));
    this.spark.renderOrder = 2;
    this.group.add(this.spark);
  }

  resize(view) {
    const w = Math.min(view.width * 0.94, view.height * 1.45, 1250), h = w * 0.42;
    this.box = { w, h, y: view.height * 0.42 };
    this.group.position.set(view.width / 2, -this.box.y, 0);
    this.shards.forEach(({ outer, mesh }) => { outer.removeFromParent(); mesh.material.dispose(); });
    this.shards[0]?.mesh.geometry.dispose();
    this.cut(this.letters(w, h), w, h);
  }

  // The year in heavy type, bent into an arch whose outer figures grow and lean away.
  letters(w, h) {
    const step = 125, wide = this.text.length * step + 4, shapes = [];
    const bend = (px, py) => {
      const flat = (px / wide) * 2 - 1, u = Math.sign(flat) * Math.pow(Math.abs(flat), 1 / 0.86), far = Math.abs(u);
      return new Vector2(((u + 1) / 2) * w, h * (0.02 + 0.2 * u * u) + (py / 140) * h * (0.56 + 0.22 * Math.pow(far, 2.4)));
    };
    [...this.text].forEach((figure, i) => {
      const [outside, ...holes] = (FIGURES[figure] ?? FIGURES["0"]).map((outline) => outline.flatMap(([ax, ay], n) => {
        const [bx, by] = outline[(n + 1) % outline.length];
        return Array.from({ length: 24 }, (_, k) => bend(12 + i * step + ax + ((bx - ax) * k) / 24, ay + ((by - ay) * k) / 24));
      }));
      const shape = new Shape(outside);
      shape.holes = holes.map((hole) => new Path(hole));
      shapes.push(shape);
    });
    return new ShapeGeometry(shapes);
  }

  // Slanted strips that fan out from the middle, each split once.
  cut(letters, w, h) {
    const random = seeded(3), count = 11;
    const edge = Array.from({ length: count + 1 }, (_, i) => {
      const u = i / count + (i && i < count ? (random() - 0.5) * 0.045 : 0), lean = (u - 0.5) * 0.24;
      return i === 0 ? [-0.1, -0.1] : i === count ? [1.1, 1.1] : [u - lean * 0.6, u + lean * 0.6];
    });
    this.shards = [];
    for (let i = 0; i < count; i++) {
      const [a, b] = edge[i], [c, d] = edge[i + 1], split = 0.26 + random() * 0.3, tilt = (random() - 0.5) * 0.16;
      for (const ends of [[-1, -1, split - tilt, split + tilt], [split - tilt, split + tilt, 2, 2]]) {
        const mesh = new Mesh(letters, new ShaderMaterial({
          uniforms: { sides: { value: new Vector4(a, b, c, d) }, ends: { value: new Vector4(...ends) }, ink: { value: INK }, light: { value: LIGHT }, flash: { value: 0 }, alpha: { value: 1 }, sheen: { value: -1 }, over: { value: new Vector2(0.75 / w, 0.75 / h) } },
          vertexShader: `varying vec2 v; void main(){ v = position.xy / vec2(${w.toFixed(1)}, ${h.toFixed(1)}); gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.); }`,
          fragmentShader: FRAGMENT, transparent: true, side: DoubleSide, depthTest: false, depthWrite: false,
        }));
        const outer = new Group(), cx = (mix(a, b, 0.5) + mix(c, d, 0.5)) / 2, cy = clamp((ends[0] + ends[3]) / 2, 0.15, 0.8), side = cx - 0.5;
        mesh.frustumCulled = false; mesh.renderOrder = 1;
        mesh.position.set(-cx * w, -cy * h, 0);
        outer.add(mesh);
        this.group.add(outer);
        this.shards.push({ outer, mesh, x: (cx - 0.5) * w, y: (cy - 0.5) * h, dx: side * 2.4 + (random() - 0.5) * 0.3, dy: (cy < 0.4 ? -1 : 1) * (0.35 + random() * 0.6), delay: Math.abs(side) * 0.5 + random() * 0.12, spin: (random() - 0.5) * 1.1 });
      }
    }
  }

  // `time`: seconds since the page opened. `out`: 0 whole, 1 flown apart.
  update(time, out) {
    this.group.visible = out < 1;
    if (out >= 1) return;
    const { w, h } = this.box, born = smooth(0.1, 0.55, time), settled = smooth(0.7, 1.15, time), passing = ((time - 2) % 5) / 1.3;
    for (const { outer, mesh, x, y, dx, dy, delay, spin } of this.shards) {
      const p = ease((time - 0.62 - delay * 0.55) / 0.62), away = 1 - p, o = Math.pow(clamp(out * 1.35 - delay * 0.35, 0, 1), 1.7), u = mesh.material.uniforms, grow = 1 + o * 1.5;
      outer.visible = p > 0;
      // The letters are drawn with y down, the page counts it up.
      outer.position.set(x + dx * (away * w * 0.5 + o * w * 1.1), -(y + dy * (away * h * 0.55 + o * h * 1.5)), 0);
      outer.rotation.z = -spin * (away * 0.7 + o * 1.3);
      outer.scale.set(grow * (1 + away * 0.5), -grow * Math.max(0.05, 1 - away * 0.75), 1);
      u.alpha.value = 1 - smooth(0.62, 1, o);
      u.flash.value = 1 - smooth(0.86, 1, p);
      u.sheen.value = time > 2 && passing < 1 && out < 0.02 ? passing * 1.5 - 0.25 : -1;
    }
    const burst = born * (1 - settled) + settled * (0.34 + 0.05 * Math.sin(time * 2.2)), { spark } = this;
    spark.position.y = h * 0.6 - (1 - settled) * h * 0.35;
    spark.scale.setScalar(Math.max(0.001, h * 0.26 * burst * (1 + out * 9)));
    spark.rotation.z = -(settled * Math.PI + out * 1.5);
    spark.material.opacity = born * (1 - smooth(0.1, 0.5, out));
  }
}
