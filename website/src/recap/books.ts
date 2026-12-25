// The novels and comics read, hung on a spiral that turns as the page moves: one at a time comes round to the front,
// and a tap opens it.
import {
  BoxGeometry, type BufferGeometry, CanvasTexture, Color, DoubleSide, ExtrudeGeometry, Fog, Group, type Material, Mesh, MeshBasicMaterial, PerspectiveCamera, PlaneGeometry, Raycaster, Scene, Shape,
  SRGBColorSpace, Vector2,
} from "three";
import { type Caption, type Film, Spring, type View, clamp, mix, picture, smooth } from "./util";

// Cover, lettering, and two colours for the picture.
const PALETTES: [string, string, string, string][] = [
  ["#f37ae8", "#5e0b1d", "#5e0b1d", "#ff6a13"], ["#0f4ea8", "#cdbcff", "#8fd6ff", "#f37ae8"], ["#fdeea0", "#7d0f25", "#ff6a13", "#7d0f25"], ["#235c4b", "#b9ff9a", "#ffefae", "#ff6a2b"],
  ["#8fd6fb", "#0c3f96", "#ff5e14", "#0c3f96"], ["#c9b5f7", "#33096b", "#8a1230", "#f2570f"], ["#f2570f", "#2a0606", "#fbe9a8", "#2a0606"], ["#f3ede0", "#1c0508", "#0f4ea8", "#f2570f"],
];
const SANS = `Inter, "PingFang SC", "Hiragino Sans", "Apple SD Gothic Neo", "Noto Sans CJK SC", sans-serif`;
const cjk = (text: string) => /[\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]/.test(text);
const BOARD = 0.035, WIDTH = 1.52, HIGH = 2.16, STEP = 0.98, LEAVES = 5;

// Sinks a whole book into the dark by its `veil` (0-1), in place of fog by depth, which would shade a cover
// unevenly.
function veiled<T extends Material>(material: T, veil: { value: number }) {
  material.onBeforeCompile = (shader) => {
    shader.uniforms.veil = veil;
    shader.fragmentShader = shader.fragmentShader.replace("void main", "uniform float veil;\nvoid main").replace("#include <fog_fragment>", "gl_FragColor.rgb = mix(gl_FragColor.rgb, fogColor, veil);");
  };
  return material;
}

interface Volume { group: Group; cover: Group; leaves: Mesh[]; face: MeshBasicMaterial; open: Spring; veil: { value: number } }

export class Books {
  readonly scene = new Scene();
  readonly camera = new PerspectiveCamera(30, 1, 0.1, 60);
  private books: Volume[] = [];
  private slide = new Spring(70, 12.5);
  private clock = 0;
  private opened = -1;
  private still = 0;
  beyond = 0;
  // Thrown by a finger: runs on as far as that carries it, but at least one for a flick, and slows down onto an item.
  free = false;
  private goal = 0;
  throw(from: number) {
    const { slide } = this, flick = Math.abs(slide.speed) > 1.2 ? Math.sign(slide.speed) : 0, goal = Math.round(slide.thrown(3.4, 14)), least = Math.round(from) + flick;
    this.goal = clamp(flick > 0 ? Math.max(goal, least) : flick < 0 ? Math.min(goal, least) : goal, 0, this.books.length - 1);
    slide.throwTo(this.goal);
    this.free = true;
  }
  private ray = new Raycaster();
  private phone = false;
  private round = 2; // of the spiral
  private drop = 0.9; // from one book to the next
  private far = 9;

  constructor(private film: Film) {
    const { scene } = this;
    scene.background = new Color(0x0b0b0d); // the page's own
    scene.fog = new Fog(0x0b0b0d, 1, 2);
    const side = edges(), empty = sheet();
    const page = new PlaneGeometry(WIDTH - 0.07, HIGH - 0.1).translate((WIDTH - 0.07) / 2, 0, 0), board = cover();
    film.books.forEach((book, i) => {
      const [cloth, ink] = PALETTES[i % PALETTES.length], thick = clamp(0.17 + Math.log10(Math.max(1, book.chapters)) * 0.075, 0.2, 0.38);
      const veil = { value: 0 }, plain = (color: string, shade = 1) => veiled(new MeshBasicMaterial({ color: new Color(color).multiplyScalar(shade) }), veil), print = (map: CanvasTexture) => veiled(new MeshBasicMaterial({ map }), veil);
      const paper = plain("#f6f2e8"), fore = print(side), leaf = print(empty);
      leaf.side = DoubleSide;
      const group = new Group(), front = new Group(), face = veiled(new MeshBasicMaterial(), veil), rim = plain(cloth, 0.8), inside = plain(cloth, 0.72);
      const put = (into: Group, geometry: BufferGeometry, material: Material | Material[], x: number, z: number) => { const mesh = new Mesh(geometry, material); mesh.position.set(x, 0, z); mesh.userData.book = i; into.add(mesh); return mesh; };
      picture(book.cover, () => jacket(book.title, book.facts, i), (texture) => { face.map = texture; face.needsUpdate = true; });
      // The front board swings on the spine; the leaves behind it follow.
      front.position.set(-WIDTH / 2, 0, thick / 2 - BOARD);
      put(front, board, [face, rim], 0, 0);
      const lining = put(front, new PlaneGeometry(WIDTH - 0.02, HIGH - 0.02), inside, WIDTH / 2, -0.002);
      lining.rotation.y = Math.PI;
      put(group, board, [plain(cloth, 0.94), rim], -WIDTH / 2, -thick / 2);
      put(group, new BoxGeometry(BOARD, HIGH, thick), [rim, print(printed(spine(book.title, i, thick / HIGH))), rim, rim, rim, rim], -WIDTH / 2 - BOARD / 2, 0);
      put(group, new BoxGeometry(WIDTH - 0.06, HIGH - 0.09, thick - BOARD * 2), [fore, paper, paper, paper, paper, paper], -0.03, 0);
      put(group, page, print(printed(title(book.title, book.author, book.chapters, book.facts, cloth, ink))), -WIDTH / 2, thick / 2 - BOARD + 0.001);
      const leaves = Array.from({ length: LEAVES }, (_, n) => { const mesh = put(group, page, leaf, -WIDTH / 2, thick / 2 - BOARD + 0.003 + (LEAVES - n) * 0.0012); mesh.visible = false; return mesh; });
      group.add(front);
      group.rotation.order = "YXZ";
      scene.add(group);
      this.books.push({ group, cover: front, leaves, face, open: new Spring(46, 11), veil });
    });
  }

  resize(view: View) {
    this.phone = view.width < view.height;
    this.camera.aspect = view.width / view.height;
    this.camera.updateProjectionMatrix();
    // Any tighter and neighbouring books cut through each other as they turn.
    this.round = this.phone ? 1.76 : 2.05;
    this.drop = this.phone ? 0.84 : 0.8;
    this.far = this.phone ? Math.max(8.6, 3.95 / this.camera.aspect) : 7.1;
  }

  private get at() { return this.slide.at; }
  // The book a drag comes to rest on, by where it is and how fast it was going when let go.
  get resting() { return clamp(this.slide.at, 0, this.books.length - 1); }
  // At an item at once, without passing the others.
  put(item: number) { this.slide.rest(item); }
  landing() { return clamp(Math.round(this.slide.at + clamp(this.slide.speed * 0.2, -3, 3)), 0, this.books.length - 1); }

  // Which book a place in the scene (0-1) is at, in fractions, and back.
  item(t: number) { return clamp((t - 0.12) / 0.78, 0, 1) * (this.books.length - 1); }
  place(item: number) { return 0.12 + (0.78 * clamp(item, 0, this.books.length - 1)) / Math.max(1, this.books.length - 1); }

  // The book under a point (-1 to 1 each way), or -1.
  pick(x: number, y: number) {
    this.ray.setFromCamera(new Vector2(x, y), this.camera);
    const hit = this.ray.intersectObjects(this.books.map(({ group }) => group), true).find(({ object }) => object.visible);
    return hit ? (hit.object.userData.book as number) : -1;
  }

  // Opens the book in front, or closes it. False if `item` isn't the one in front.
  toggle(item = Math.round(this.at)) {
    if (Math.abs(item - this.at) > 0.3) return false;
    this.opened = this.opened === item ? -1 : item;
    return true;
  }

  update(t: number, time: number, x: number, y: number, held: boolean): Caption | null {
    const { slide, phone } = this, pos = this.item(t), passed = Math.min(0.05, time - this.clock), goal = Math.floor(pos) + smooth(0.22, 0.78, pos % 1), away = time - this.clock > 0.25;
    if (held) slide.follow(pos + this.beyond, passed);
    else if (away) slide.rest(goal);
    else if (this.free) slide.glide(this.goal, passed);
    else slide.settle(goal, passed);
    this.clock = time;
    if (away) this.opened = -1;
    if (this.opened >= 0 && Math.abs(this.opened - slide.at) > 0.35) this.opened = -1;
    this.still = Math.abs(slide.speed) < 0.05 && !held ? this.still + passed : 0;

    // The spiral winds itself in as the scene opens.
    const wound = 1 - Math.pow(1 - clamp(t / 0.115, 0, 1), 2.6), at = slide.at - (1 - wound) * 3.4, last = this.books.length - 1;
    this.camera.position.set(x * 0.28, (phone ? 0.02 : 0) - y * 0.16, this.far);
    this.camera.lookAt(0, phone ? -0.1 : -0.14, 0);

    const parted = clamp(Math.max(...this.books.map(({ open }) => open.at)), 0, 1);
    this.books.forEach(({ group, cover: front, leaves, face, open, veil }, i) => {
      const off = i - at, turn = off * STEP, near = clamp(1 - Math.abs(off), 0, 1);
      veil.value = Math.max(smooth(1.05, 1.8, Math.abs(off)), (1 - near) * parted * 0.55);
      group.visible = Math.abs(off) < 1.8;
      if (!group.visible) { open.rest(0); return; }
      open.settle(this.opened === i ? 1 : 0, passed || 0.016);
      const wide = clamp(open.at, 0, 1.1), size = mix(1, phone ? 0.63 : 1.06, wide);
      group.position.set(Math.sin(turn) * this.round + wide * (WIDTH / 2) * size, -off * this.drop + Math.sin(time * 1.1 + i) * 0.012, (Math.cos(turn) - 1) * this.round + near * 0.12 + wide * 0.35 - (1 - near) * parted * 1.3);
      group.scale.setScalar(size);
      group.rotation.set(-0.2 * wide + y * 0.05 * near, turn + (x * 0.16 + Math.sin(time * 0.7) * 0.02) * near * (1 - wide * 0.6), 0);
      // Left alone, the cover lifts a little: it can be opened.
      const breath = this.opened < 0 && near > 0.97 ? smooth(1.2, 2, this.still) * (0.5 - 0.5 * Math.cos((this.still - 1.2) * 1.7)) * 0.16 : 0;
      front.rotation.y = -Math.max(0, open.at * 2.86 + breath);
      leaves.forEach((leaf, n) => {
        const lag = clamp((open.at - 0.12 - n * 0.055) / 0.62, 0, 1);
        leaf.visible = open.at > 0.02;
        leaf.rotation.y = -smooth(0, 1, lag) * (2.78 - n * 0.055);
      });
      // Covers darken a touch as they turn from the light.
      face.color.setScalar(mix(0.86, 1, Math.max(0, Math.cos(turn))));
    });
    const book = this.film.books[clamp(Math.round(slide.at), 0, last)];
    return t > 0.09 ? { big: book.title, small: book.facts } : null;
  }
}

// A board with its two outer corners rounded, from the hinge at x = 0; the picture covers its whole face.
function cover() {
  const r = 0.07, shape = new Shape(), half = HIGH / 2;
  shape.moveTo(0, -half);
  shape.lineTo(WIDTH - r, -half);
  shape.absarc(WIDTH - r, -half + r, r, -Math.PI / 2, 0, false);
  shape.lineTo(WIDTH, half - r);
  shape.absarc(WIDTH - r, half - r, r, 0, Math.PI / 2, false);
  shape.lineTo(0, half);
  shape.closePath();
  const geometry = new ExtrudeGeometry(shape, { depth: BOARD, bevelEnabled: false, curveSegments: 10 }), at = geometry.getAttribute("position"), uv = geometry.getAttribute("uv");
  for (let i = 0; i < at.count; i++) uv.setXY(i, at.getX(i) / WIDTH, at.getY(i) / HIGH + 0.5);
  return geometry;
}

function printed(canvas: HTMLCanvasElement) {
  const texture = new CanvasTexture(canvas);
  texture.colorSpace = SRGBColorSpace;
  texture.anisotropy = 8;
  return texture;
}

function blank(width: number, height: number, color: string) {
  const c = document.createElement("canvas").getContext("2d")!;
  c.canvas.width = Math.round(width);
  c.canvas.height = Math.round(height);
  c.fillStyle = color;
  c.fillRect(0, 0, width, height);
  return c;
}

// `text` in lines no wider than `width`: at spaces, or anywhere in Chinese and Japanese.
function lines(c: CanvasRenderingContext2D, text: string, width: number) {
  const joiner = cjk(text) && !/\s/.test(text.trim()) ? "" : " ", out: string[] = [];
  let line = "";
  for (const word of joiner ? text.split(/\s+/) : [...text]) {
    const longer = line ? line + joiner + word : word;
    if (line && c.measureText(longer).width > width && !/^[ー、。，：！？》」）ゃゅょャュョッっ]/.test(word)) { out.push(line); line = word; } else line = longer;
  }
  return line ? [...out, line] : out;
}

// The title as large as fits; returns where it ends.
function heading(c: CanvasRenderingContext2D, text: string, x: number, y: number, width: number, most: number, high: number) {
  let size = most + 6, set: string[] = [];
  c.textAlign = "left";
  c.textBaseline = "top";
  do { size -= 6; c.font = `800 ${size}px ${SANS}`; c.letterSpacing = `${(-size * 0.035).toFixed(1)}px`; set = lines(c, text, width); } while (size > 40 && (set.length * size > high || set.some((line) => c.measureText(line).width > width)));
  set.slice(0, 4).forEach((line, i) => c.fillText(line, x, y + i * size * 1.02));
  c.letterSpacing = "0px";
  return y + Math.min(4, set.length) * size * 1.02;
}

// A cover for a book that has none: the title, a flat picture made of plain shapes, and how much was read.
function jacket(name: string, facts: string, index: number) {
  const height = 1080, width = Math.round((height * WIDTH) / HIGH), [cloth, ink, one, two] = PALETTES[index % PALETTES.length], c = blank(width, height, cloth), x = width / 2 + 14, y = 640;
  const disc = (cx: number, cy: number, r: number, color: string, from = 0, to = Math.PI * 2) => { c.fillStyle = color; c.beginPath(); c.arc(cx, cy, r, from, to); c.fill(); };
  c.fillStyle = ink;
  heading(c, name, 84, 74, width - 150, 124, 300);
  switch ((index + Math.floor(index / 8) * 3) % 8) {
    case 0: // three suns
      [196, 132, 66].forEach((r, i) => disc(x, y, r, [one, two, cloth][i]));
      break;
    case 1: // moon over water
      disc(x + 66, y - 96, 104, two);
      for (let i = 0; i < 4; i++) { c.fillStyle = one; c.beginPath(); c.roundRect(x - 200 + i * 34, y + 34 + i * 48, 400 - i * 68, 26, 13); c.fill(); }
      break;
    case 2: // arches
      [200, 148, 96, 44].forEach((r, i) => { disc(x, y + 40, r, i % 2 ? cloth : i ? two : one, Math.PI, 0); c.fillRect(x - r, y + 39, r * 2, 130); });
      break;
    case 3: // flower
      for (let i = 0; i < 8; i++) { c.save(); c.translate(x, y); c.rotate((i * Math.PI) / 4); c.fillStyle = one; c.beginPath(); c.ellipse(0, -124, 48, 86, 0, 0, 7); c.fill(); c.restore(); }
      disc(x, y, 62, two);
      break;
    case 4: // hills
      disc(x + 92, y - 104, 74, one);
      for (const [at, tall, color] of [[-84, 250, two], [92, 178, ink]] as const) { c.globalAlpha = at > 0 ? 0.55 : 1; c.fillStyle = color; c.beginPath(); c.moveTo(x + at - 156, y + 172); c.lineTo(x + at, y + 172 - tall); c.lineTo(x + at + 156, y + 172); c.fill(); }
      c.globalAlpha = 1;
      break;
    case 5: // quarter rounds
      for (let i = 0; i < 9; i++) { const px = x - 189 + (i % 3) * 126, py = y - 180 + Math.floor(i / 3) * 126, k = (i * 5 + 1) % 4; c.fillStyle = i % 2 ? two : one; c.beginPath(); const ox = px + (k % 3 ? 126 : 0), oy = py + (k > 1 ? 126 : 0), start = [0, Math.PI / 2, Math.PI, -Math.PI / 2][k]; c.moveTo(ox, oy); c.arc(ox, oy, 120, start, start + Math.PI / 2); c.fill(); }
      break;
    case 6: // steps
      for (let i = 0; i < 5; i++) { c.fillStyle = i % 2 ? two : one; c.fillRect(x - 200 + i * 80, y + 160 - (i + 1) * 62, 80, (i + 1) * 62); }
      disc(x - 116, y - 72, 62, one);
      break;
    default: // orbits
      c.strokeStyle = one;
      c.lineWidth = 16;
      [190, 124].forEach((r) => { c.beginPath(); c.arc(x, y, r, 0, 7); c.stroke(); });
      disc(x, y, 58, two); disc(x + 134, y - 134, 34, two); disc(x - 124, y, 26, one);
  }
  c.fillStyle = ink;
  c.font = `600 34px ${SANS}`;
  c.textBaseline = "alphabetic";
  c.fillText(facts.split(" · ").pop()!, 84, height - 66, width - 150);
  // The groove by the spine.
  const groove = c.createLinearGradient(0, 0, 52, 0);
  groove.addColorStop(0, "rgba(0,0,0,.10)"); groove.addColorStop(0.55, "rgba(0,0,0,.13)"); groove.addColorStop(0.8, "rgba(0,0,0,.24)"); groove.addColorStop(0.86, "rgba(255,255,255,.16)"); groove.addColorStop(1, "rgba(255,255,255,0)");
  c.fillStyle = groove;
  c.fillRect(0, 0, 52, height);
  return c.canvas;
}

// A spine: the title runs down it, upright where the script is written that way, over a dot.
function spine(name: string, index: number, shape: number) {
  const height = 1024, width = Math.max(72, Math.round(height * shape)), [cloth, ink, one] = PALETTES[index % PALETTES.length], c = blank(width, height, cloth), room = height - 220;
  c.fillStyle = "rgba(0,0,0,.12)";
  c.fillRect(0, 0, width, height);
  c.fillStyle = one;
  c.beginPath(); c.arc(width / 2, height - 72, width * 0.2, 0, 7); c.fill();
  c.fillStyle = ink;
  c.textBaseline = "middle";
  if (cjk(name)) {
    const letters = [...name].slice(0, 16), size = Math.min(width * 0.6, room / letters.length / 1.08);
    c.textAlign = "center";
    c.font = `700 ${size}px ${SANS}`;
    letters.forEach((letter, i) => {
      const y = 56 + size * (0.55 + i * 1.08);
      if (letter === "\u30fc" || letter === "\u2014") { c.save(); c.translate(width / 2, y); c.rotate(Math.PI / 2); c.fillText(letter, 0, 0); c.restore(); } else c.fillText(letter, width / 2, y);
    });
  } else {
    let size = width * 0.62;
    do { size -= 2; c.font = `700 ${size}px ${SANS}`; } while (size > 18 && c.measureText(name).width > room);
    c.translate(width / 2, 56);
    c.rotate(Math.PI / 2);
    c.fillText(name, 0, 0, room);
  }
  return c.canvas;
}

// The page a book opens at: what was read of it, large.
function title(name: string, author: string, chapters: number, facts: string, cloth: string, ink: string) {
  const height = 1080, width = Math.round((height * (WIDTH - 0.07)) / (HIGH - 0.1)), c = blank(width, height, "#fffdf8"), dark = ["#cdbcff", "#b9ff9a"].includes(ink) ? cloth : ink;
  c.fillStyle = dark;
  const end = heading(c, name, 100, 92, width - 170, 78, 240);
  c.font = `500 34px ${SANS}`;
  c.globalAlpha = 0.6;
  c.fillText(author, 100, end + 16, width - 170);
  c.globalAlpha = 1;
  gutter(c, width, height);
  if (!chapters) return c.canvas;
  let size = 380;
  c.fillStyle = dark;
  c.textBaseline = "alphabetic";
  do { size -= 10; c.font = `900 ${size}px ${SANS}`; c.letterSpacing = `${-size * 0.05}px`; } while (c.measureText(String(chapters)).width > width - 170);
  c.fillText(String(chapters), 88, height - 150);
  c.letterSpacing = "0px";
  c.font = `600 40px ${SANS}`;
  c.fillText(facts.split(" · ").pop()!.replace(String(chapters), "").trim(), 100, height - 84, width - 170);
  return c.canvas;
}

function gutter(c: CanvasRenderingContext2D, width: number, height: number) {
  const shade = c.createLinearGradient(0, 0, width * 0.24, 0);
  shade.addColorStop(0, "rgba(92,70,40,.36)"); shade.addColorStop(0.3, "rgba(92,70,40,.12)"); shade.addColorStop(1, "rgba(92,70,40,0)");
  c.fillStyle = shade;
  c.fillRect(0, 0, width * 0.24, height);
}

// An empty leaf, darker by the spine.
function sheet() {
  const c = blank(256, 256, "#fffdf8");
  gutter(c, 256, 256);
  return printed(c.canvas);
}

// The edges of the pages.
function edges() {
  const c = blank(64, 8, "#f4efe3");
  for (let x = 0; x < 64; x += 3) { c.fillStyle = `rgba(120,96,60,${x % 2 ? 0.16 : 0.08})`; c.fillRect(x, 0, 1, 8); }
  return printed(c.canvas);
}
