// Every poster on a ring of cards. First from inside it, the side cards bending under a rim of glass; then the ring
// turns inside out, and focus falls off to the sides. After the ring cards at vibedesign.tips/021-ring-cards.
import { Camera, Color, DoubleSide, LinearFilter, Mesh, NoToneMapping, PlaneGeometry, Scene, ShaderMaterial, type Texture, Vector2, type WebGLRenderer, WebGLRenderTarget } from "three";
import { Spring, type Caption, type Film, type View, clamp, label, mix, picture, smooth, wrap } from "./util";

const W = 200, H = 300, STEP = W + 18, FRAME = 660, RIM = 160, BLUR = 13;
const CARD_VERTEX = `uniform vec3 at; uniform float P, margin; uniform vec2 view; varying vec2 p;
void main(){ p = position.xy * (vec2(${W}., ${H}.) + margin * 2.); float x = at.x + p.x * cos(at.z), z = at.y + p.x * sin(at.z), w = (P - z) / P;
  gl_Position = vec4(x * 2. / view.x, p.y * 2. / view.y, 0., w); }`;
const CARD_FRAGMENT = `uniform sampler2D map; uniform float blur, scale, fade, has; uniform vec2 size; varying vec2 p;
void main(){ vec2 half_ = vec2(${W}., ${H}.) * .5, d = abs(p) - half_ + 26., m = max(d, 0.);
  float edge = (pow(pow(m.x, 4.) + pow(m.y, 4.), .25) + min(max(d.x, d.y), 0.) - 26.) * scale, soft = max(blur, .75);
  float alpha = 1. - smoothstep(-soft, soft, edge); if (alpha < .004) discard;
  vec2 u = vec2(.5 + (gl_FrontFacing ? p.x : -p.x) / ${W}., p.y / ${H}. + .5); vec3 c = has > .5 ? textureLod(map, clamp(u, 0., 1.), log2(max(1., blur / scale * size.x / ${W}. * .8))).rgb : vec3(.012); c = pow(c, vec3(1. / 2.2));
  gl_FragColor = vec4(c * (1. - fade), alpha); }`;

// The glass at both sides: pictures from further in, squeezed toward the edge, red bent most and blue least.
const GLASS = `uniform sampler2D map; uniform vec2 view; uniform float rim; varying vec2 v;
void main(){ vec2 q = (v - .5) * view; float d = view.x * .5 - abs(q.x), k = d < rim ? pow(1. - d / rim, 2.4) : 0.;
  vec3 sum = vec3(0.), all = vec3(0.); vec2 eye = -q / max(abs(q.x), 1.);
  for (int i = 0; i < 7; i++) { float t = float(i) / 6., far = .3 * rim * k * (1. + .02 * k * (1. - 2. * t)); vec3 w = clamp(vec3(1.5 - 3. * t, 1. - 1.5 * abs(2. * t - 1.), 3. * t - 1.5), 0., 1.);
    sum += w * texture2D(map, (q + eye * far) / view + .5).rgb; all += w; }
  gl_FragColor = vec4(sum / all, 1.); }`;

export class Ring {
  private scene = new Scene();
  private lens = new Scene();
  private camera = new Camera();
  private target = new WebGLRenderTarget(4, 4, { samples: 4, minFilter: LinearFilter });
  private glass = new ShaderMaterial({
    uniforms: { map: { value: null }, view: { value: new Vector2(1, 1) }, rim: { value: RIM } }, depthTest: false,
    vertexShader: "varying vec2 v; void main(){ v = uv; gl_Position = vec4(position.xy, 0., 1.); }", fragmentShader: GLASS,
  });
  private cards: Mesh<PlaneGeometry, ShaderMaterial>[];
  private view = new Vector2(1, 1);
  private frame = 1;
  private spin = new Spring(70, 12);
  private goal: number | null = null;
  private pulled = 0;
  private held = false;
  private free = false;
  private from = 0;
  private drift = 0;
  private clock = 0;

  constructor(private film: Film) {
    const wall = film.wall, times = Math.ceil(14 / wall.length), plane = new PlaneGeometry(1, 1);
    this.scene.background = new Color(0x000000);
    this.cards = Array.from({ length: wall.length * times }, () => {
      const material = new ShaderMaterial({
        uniforms: {
          at: { value: { x: 0, y: 0, z: 0 } }, P: { value: 860 }, margin: { value: 0 }, view: { value: this.view }, map: { value: null }, has: { value: 0 }, size: { value: new Vector2(342, 513) },
          blur: { value: 0 }, scale: { value: 1 }, fade: { value: 0 },
        },
        vertexShader: CARD_VERTEX, fragmentShader: CARD_FRAGMENT, side: DoubleSide, transparent: true, depthTest: false, depthWrite: false,
      });
      const mesh = new Mesh(plane, material);
      mesh.frustumCulled = false;
      this.scene.add(mesh);
      return mesh;
    });
    wall.forEach((item, i) => picture(item.poster, () => label(item.name, i, 342, 513), (texture: Texture) => {
      for (let n = i; n < this.cards.length; n += wall.length) {
        this.cards[n].material.uniforms.map.value = texture;
        this.cards[n].material.uniforms.has.value = 1;
      }
    }));
    const sheet = new Mesh(new PlaneGeometry(2, 2), this.glass);
    sheet.frustumCulled = false;
    this.lens.add(sheet);
  }

  resize(view: View) {
    // Drawn for a frame 660 high; upright phones get bigger cards than their height would give.
    this.frame = Math.min(view.height / FRAME, Math.max(view.width / 520, 0.8));
    this.view.set(view.width / this.frame, view.height / this.frame);
    this.target.setSize(Math.round(view.width * view.ratio), Math.round(view.height * view.ratio));
    this.glass.uniforms.view.value.copy(this.view);
    this.glass.uniforms.rim.value = Math.min(RIM, this.view.x * 0.2);
  }

  // How far round it is, for the app's own drawing (native.ts).
  get at() { return this.spin.at; }

  // The finger turned out to be moving the page.
  still() { this.spin.speed = 0; this.free = true; }

  // On to the next card (or back), from wherever the ring is already heading.
  step(way: number) { this.free = false; this.goal = this.card((this.goal ?? this.spin.at) + way * STEP); }

  drag(pixels: number, finger: boolean) { this.pulled -= pixels / this.frame; this.free = finger; }

  // The turn that puts the card nearest to `spin` in the middle.
  private card(spin: number) { return Math.round((spin + this.drift) / STEP) * STEP - this.drift; }

  update(t: number, time: number, held: boolean): Caption | null {
    const { spin } = this, passed = clamp(time - this.clock, 0, 0.05);
    this.clock = time;
    this.drift = time * 9 + t * STEP * 9;
    if (held) {
      if (!this.held) this.from = spin.at;
      this.goal = null;
      spin.follow(spin.at + this.pulled, passed);
      this.pulled = 0;
    } else {
      if (this.held && !this.free) this.goal = this.card(spin.at + clamp(spin.speed * 0.3, -6 * STEP, 6 * STEP));
      if (this.held && this.free) {
        // As far as the throw carries it, but at least one card for a flick.
        const flick = Math.abs(spin.speed) > STEP ? Math.sign(spin.speed) : 0, goal = this.card(spin.thrown(2.1, 26 * STEP)), least = this.card(this.from) + flick * STEP;
        spin.throwTo((this.goal = flick > 0 ? Math.max(goal, least) : flick < 0 ? Math.min(goal, least) : goal));
      }
      if (this.goal !== null) this.free ? spin.glide(this.goal, passed) : spin.settle(this.goal, passed);
    }
    this.held = held;
    const count = this.cards.length, long = count * STEP, R = long / (2 * Math.PI);
    const offset = spin.at + this.drift, turned = smooth(0.34, 0.54, t), bend = mix(1, -1, turned);
    // Never exactly flat, so one formula places every card.
    const c = (Math.abs(bend) < 0.0004 ? 0.0004 : bend) / R, P = mix(860, 1500, turned);
    let front = 0, nearest = Infinity;
    this.cards.forEach((card, i) => {
      const s = wrap(i * STEP - offset, long), a = s * c, x = Math.sin(a) / c, z = (1 - Math.cos(a)) / c, u = card.material.uniforms;
      if (Math.abs(s) < nearest) { nearest = Math.abs(s); front = i; }
      const scale = P / Math.max(P - z, 1), across = Math.abs(x * scale), back = clamp(-z / (2 * R), 0, 1);
      card.visible = P - z - W / 2 > 140 && across - W * scale < this.view.x / 2;
      if (!card.visible) return;
      const side = Math.pow(smooth(110, Math.max(this.view.x / 2, 420), across), 1.4), depth = Math.pow(smooth(0.25, 0.8, back), 1.2);
      const blur = BLUR * Math.max(side, depth) * smooth(0.5, 1, turned);
      u.at.value.x = x;
      u.at.value.y = z;
      u.at.value.z = a;
      u.P.value = P;
      u.scale.value = scale;
      u.blur.value = blur;
      u.margin.value = (blur + 3) / Math.min(scale, 1);
      u.fade.value = smooth(0.15, 1, back) * 0.72;
      card.renderOrder = z;
    });
    this.glass.uniforms.rim.value = Math.max(0.001, Math.min(RIM, this.view.x * 0.2) * smooth(0, 1, bend));
    const n = front % this.film.wall.length, pad = (value: number) => String(value).padStart(2, "0");
    return { big: this.film.wall[n].name, small: `${pad(n + 1)} / ${pad(this.film.wall.length)}` };
  }

  render(renderer: WebGLRenderer) {
    const mapping = renderer.toneMapping;
    renderer.toneMapping = NoToneMapping;
    renderer.setRenderTarget(this.target);
    renderer.render(this.scene, this.camera);
    this.glass.uniforms.map.value = this.target.texture;
    renderer.setRenderTarget(null);
    renderer.render(this.lens, this.camera);
    renderer.toneMapping = mapping;
  }
}
