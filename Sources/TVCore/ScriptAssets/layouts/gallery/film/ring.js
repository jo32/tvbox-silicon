// Every poster of a list on a ring of cards. First from inside it, the side cards bending under a rim of glass; then the ring
// turns inside out and is seen whole, from a little above, and focus falls off to the sides. After the yearly recap's own, and the ring cards at
// vibedesign.tips/021-ring-cards.
import { Camera, Color, DoubleSide, Mesh, PlaneGeometry, Scene, ShaderMaterial, Vector2 } from "three";
import { Fn, float, max, pow, screenUV, select, uniform, vec2, vec3 } from "three/tsl";
import { blank, clamp, label, mix, picture, smooth, wrap } from "./tools.js";

const W = 200, H = 300, STEP = W + 18, FRAME = 660, RIM = 160, BLUR = 13;
const VERTEX = `uniform vec3 at; uniform float P, margin, lift; uniform vec2 view; varying vec2 p;
void main(){ p = position.xy * (vec2(${W}., ${H}.) + margin * 2.); float x = at.x + p.x * cos(at.z), z = at.y + p.x * sin(at.z), w = (P - z) / P;
  gl_Position = vec4(x * 2. / view.x, (p.y - z * lift - lift * 330.) * 2. / view.y, 0., w); }`;
const FRAGMENT = `uniform sampler2D map; uniform float blur, scale, fade, has; uniform vec2 size; varying vec2 p;
void main(){ vec2 half_ = vec2(${W}., ${H}.) * .5, d = abs(p) - half_ + 26., m = max(d, 0.);
  float edge = (pow(pow(m.x, 4.) + pow(m.y, 4.), .25) + min(max(d.x, d.y), 0.) - 26.) * scale, soft = max(blur, .75);
  float alpha = 1. - smoothstep(-soft, soft, edge); if (alpha < .004) discard;
  vec2 u = vec2(.5 + (gl_FrontFacing ? p.x : -p.x) / ${W}., p.y / ${H}. + .5); vec3 c = has > .5 ? textureLod(map, clamp(u, 0., 1.), log2(max(1., blur / scale * size.x / ${W}. * .8))).rgb : vec3(.012); c = pow(c, vec3(1. / 2.2));
  gl_FragColor = vec4(c * (1. - fade), alpha); }`;

export class Ring {
  scene = new Scene();
  // The cards place themselves.
  camera = Object.assign(new Camera(), { updateProjectionMatrix() {} });
  view = new Vector2(1, 1);
  rim = RIM;
  frame = 1;
  count = 0;
  items = [];

  constructor() {
    const plane = new PlaneGeometry(1, 1);
    this.scene.background = new Color(0x000000);
    this.cards = Array.from({ length: 28 }, () => {
      const mesh = new Mesh(plane, new ShaderMaterial({
        uniforms: {
          at: { value: { x: 0, y: 0, z: 0 } }, P: { value: 860 }, margin: { value: 0 }, lift: { value: 0 }, view: { value: this.view }, map: { value: blank() }, has: { value: 0 }, size: { value: new Vector2(342, 513) },
          blur: { value: 0 }, scale: { value: 1 }, fade: { value: 0 },
        },
        vertexShader: VERTEX, fragmentShader: FRAGMENT, side: DoubleSide, transparent: true, depthTest: false, depthWrite: false,
      }));
      mesh.frustumCulled = false;
      this.scene.add(mesh);
      return mesh;
    });
  }

  // Few titles go round more than once.
  fill(items) {
    this.items = items;
    this.count = items.length * Math.ceil(14 / Math.max(1, items.length));
    this.cards.forEach(({ material: { uniforms } }) => { uniforms.map.value = blank(); uniforms.has.value = 0; });
    items.forEach((item, i) => picture(item.poster, () => label(item.name, i, 342, 513), (texture) => {
      if (this.items !== items) return;
      for (let n = i; n < this.count; n += items.length) { const { uniforms } = this.cards[n].material; uniforms.map.value = texture; uniforms.has.value = 1; }
    }));
  }

  // The glass at both sides: pictures from further in, squeezed toward the edge, red bent most and blue least.
  finish = (map) => Fn(() => {
    const w = uniform(0).onRenderUpdate(() => this.view.x), r = uniform(0).onRenderUpdate(() => this.rim), across = screenUV.x.sub(0.5).mul(w), d = w.mul(0.5).sub(across.abs());
    const k = select(d.lessThan(r), pow(max(float(1).sub(d.div(r)), 0), 2.4), 0), eye = across.negate().div(max(across.abs(), 1));
    let sum = vec3(0), all = [0, 0, 0];
    for (let i = 0; i < 7; i++) {
      const t = i / 6, weight = [1.5 - 3 * t, 1 - 1.5 * Math.abs(2 * t - 1), 3 * t - 1.5].map((value) => clamp(value, 0, 1));
      const far = r.mul(0.3).mul(k).mul(k.mul(0.02 * (1 - 2 * t)).add(1));
      sum = sum.add(map.sample(vec2(screenUV.x.add(eye.mul(far).div(w)), screenUV.y)).rgb.mul(vec3(...weight)));
      all = all.map((value, n) => value + weight[n]);
    }
    return sum.div(vec3(...all));
  })();

  resize(view) {
    // Drawn for a frame 660 high; upright phones get bigger cards than their height would give.
    this.frame = Math.min(view.height / FRAME, Math.max(view.width / 520, 0.8));
    this.whole = [view.width / this.frame, view.height / this.frame];
    this.tall = view.height > view.width;
  }
  // How far a finger goes from one card to the next.
  get step() { return STEP * this.frame; }

  // `turned`: 0 from inside, 1 inside out. `at`: which card is in the middle, in fractions.
  update(turned, at) {
    // Upright, the cards come nearer from inside, and go further away to show the ring.
    const zoom = this.tall ? mix(1.4, 0.92, turned) : mix(1, 0.8, turned);
    this.view.set(this.whole[0] / zoom, this.whole[1] / zoom);
    const long = this.count * STEP, R = long / (2 * Math.PI), bend = mix(1, -1, turned), offset = at * STEP;
    // Never exactly flat, so one formula places every card.
    const c = (Math.abs(bend) < 0.0004 ? 0.0004 : bend) / R, P = mix(860, 1500, turned);
    this.cards.forEach((card, i) => {
      if (i >= this.count) { card.visible = false; return; }
      const s = wrap(i * STEP - offset, long), a = s * c, x = Math.sin(a) / c, z = (1 - Math.cos(a)) / c, u = card.material.uniforms;
      const scale = P / Math.max(P - z, 1), across = Math.abs(x * scale), back = clamp(-z / (2 * R), 0, 1);
      card.visible = P - z - W / 2 > 140 && across - W * scale < this.view.x / 2;
      if (!card.visible) return;
      const side = Math.pow(smooth(110, Math.max(this.view.x / 2, 420), across), 1.4), depth = Math.pow(smooth(0.25, 0.8, back), 1.2);
      const blur = BLUR * Math.max(side, depth) * smooth(0.5, 1, turned);
      u.at.value.x = x;
      u.at.value.y = z;
      u.at.value.z = a;
      u.P.value = P;
      u.lift.value = 0.34 * turned;
      u.scale.value = scale;
      u.blur.value = blur;
      u.margin.value = (blur + 3) / Math.min(scale, 1);
      u.fade.value = smooth(0.15, 1, back) * 0.72;
      card.renderOrder = z;
    });
    this.rim = Math.max(0.001, Math.min(RIM, this.view.x * 0.2) * smooth(0, 1, bend));
  }
}
