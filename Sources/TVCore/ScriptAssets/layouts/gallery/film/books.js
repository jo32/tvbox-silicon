// A list as books, hung on a spiral that turns as you swipe: one at a time comes round to the front, and a tap opens it at
// what the title is about. After the yearly recap's own.
import { BoxGeometry, Color, DoubleSide, ExtrudeGeometry, Group, Mesh, MeshBasicMaterial, PerspectiveCamera, PlaneGeometry, Scene, Shape } from "three";
import { mix as blend, output, reference, uniform, vec4 } from "three/tsl";
import { Spring, blank as empty, canvas, clamp, mix, picture, printed, smooth } from "./tools.js";

// Those behind sink into the dark.
const dark = uniform(new Color(0x0b0b0d));
const veiled = (material, veil) => Object.assign(material, { fog: false, outputNode: vec4(blend(output.rgb, dark, reference("value", "float", veil)), output.a) });

// Cover, lettering, and two colours for the picture.
const PALETTES = [
  ["#f37ae8", "#5e0b1d", "#5e0b1d", "#ff6a13"], ["#0f4ea8", "#cdbcff", "#8fd6ff", "#f37ae8"], ["#fdeea0", "#7d0f25", "#ff6a13", "#7d0f25"], ["#235c4b", "#b9ff9a", "#ffefae", "#ff6a2b"],
  ["#8fd6fb", "#0c3f96", "#ff5e14", "#0c3f96"], ["#c9b5f7", "#33096b", "#8a1230", "#f2570f"], ["#f2570f", "#2a0606", "#fbe9a8", "#2a0606"], ["#f3ede0", "#1c0508", "#0f4ea8", "#f2570f"],
];
const SANS = `-apple-system, "PingFang SC", "Hiragino Sans", "Apple SD Gothic Neo", "Noto Sans CJK SC", sans-serif`;
const cjk = (text) => /[\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]/.test(text);
const BOARD = 0.035, WIDTH = 1.52, HIGH = 2.16, STEP = 0.98, LEAVES = 5;

                                                                                                                               

export class Books {
  scene = new Scene();
  camera = new PerspectiveCamera(30, 1, 0.1, 60);
  books = [];
  opened = -1;
  still = 0;
  phone = false;
  round = 2; // of the spiral
  drop = 0.9; // from one book to the next
  far = 9;

  constructor() {
    const { scene } = this;
    scene.background = new Color(0x0b0b0d); // the page's own
    const side = edges(), inner = sheet();
    const page = new PlaneGeometry(WIDTH - 0.07, HIGH - 0.1).translate((WIDTH - 0.07) / 2, 0, 0), board = cover();
    // As many as a list has; `fill` puts another list between the same boards.
    for (let i = 0; i < 20; i++) {
      const [cloth] = PALETTES[i % PALETTES.length], thick = 0.2 + ((i * 7) % 5) * 0.035;
      const veil = { value: 0 }, plain = (color, shade = 1) => veiled(new MeshBasicMaterial({ color: new Color(color).multiplyScalar(shade) }), veil), print = (map) => veiled(new MeshBasicMaterial({ map }), veil);
      const paper = plain("#f6f2e8"), fore = print(side), leaf = print(inner);
      leaf.side = DoubleSide;
      const group = new Group(), front = new Group(), face = print(empty()), back = print(empty()), first = print(empty()), rim = plain(cloth, 0.8), inside = plain(cloth, 0.72);
      const put = (into, geometry, material, x, z) => { const mesh = new Mesh(geometry, material); mesh.position.set(x, 0, z); into.add(mesh); return mesh; };
      // The front board swings on the spine; the leaves behind it follow.
      front.position.set(-WIDTH / 2, 0, thick / 2 - BOARD);
      put(front, board, [face, rim], 0, 0);
      const lining = put(front, new PlaneGeometry(WIDTH - 0.02, HIGH - 0.02), inside, WIDTH / 2, -0.002);
      lining.rotation.y = Math.PI;
      put(group, board, [plain(cloth, 0.94), rim], -WIDTH / 2, -thick / 2);
      put(group, new BoxGeometry(BOARD, HIGH, thick), [rim, back, rim, rim, rim, rim], -WIDTH / 2 - BOARD / 2, 0);
      put(group, new BoxGeometry(WIDTH - 0.06, HIGH - 0.09, thick - BOARD * 2), [fore, paper, paper, paper, paper, paper], -0.03, 0);
      put(group, page, first, -WIDTH / 2, thick / 2 - BOARD + 0.001);
      const leaves = Array.from({ length: LEAVES }, (_, n) => { const mesh = put(group, page, leaf, -WIDTH / 2, thick / 2 - BOARD + 0.003 + (LEAVES - n) * 0.0012); mesh.visible = false; return mesh; });
      group.add(front);
      group.rotation.order = "YXZ";
      scene.add(group);
      this.books.push({ group, cover: front, leaves, face, back, first, thick, open: new Spring(46, 11), veil });
    }
    this.fill([]);
  }

  fill(items) {
    this.items = items; this.opened = -1; this.asked = new Set();
    for (const { face, back, first } of this.books) for (const one of [face, back, first]) { if (one.map.isCanvasTexture && one.map !== empty()) one.map.dispose(); one.map = empty(); }
  }
  // Printed when it comes near.
  ask(i) {
    if (this.asked.has(i)) return;
    this.asked.add(i);
    const { items } = this, item = items[i], { face, back, first, thick } = this.books[i], [cloth, ink] = PALETTES[i % PALETTES.length];
    picture(item.poster, () => jacket(item.name, item.facts, i), (texture) => { if (this.items === items) face.map = texture; });
    back.map = printed(spine(item.name, i, thick / HIGH));
    first.map = printed(title(item, cloth, ink));
  }

  resize(view) {
    this.phone = view.width < view.height;
    this.camera.aspect = view.width / view.height;
    this.camera.updateProjectionMatrix();
    // Any tighter and neighbouring books cut through each other as they turn.
    this.round = this.phone ? 1.76 : 2.05;
    this.drop = this.phone ? 0.84 : 0.8;
    this.far = this.phone ? Math.max(8.6, 3.95 / this.camera.aspect) : 7.1;
  }

  // `slide`: which book is in front, in fractions; `steady`: nobody is moving it. True while something here still moves.
  update(t, time, passed, slide, steady) {
    const { phone } = this;
    if (this.opened >= 0 && Math.abs(this.opened - slide) > 0.35) this.opened = -1;
    this.still = steady ? this.still + passed : 0;

    // The spiral winds itself in as the scene opens.
    const wound = 1 - Math.pow(1 - clamp(t / 0.115, 0, 1), 2.6), at = slide - (1 - wound) * 3.4;
    this.camera.position.set(0, phone ? 0.02 : 0, this.far);
    this.camera.lookAt(0, phone ? -0.1 : -0.14, 0);

    const parted = clamp(Math.max(...this.books.map(({ open }) => open.at)), 0, 1);
    this.books.forEach(({ group, cover: front, leaves, face, open, veil }, i) => {
      const off = i - at, turn = off * STEP, near = clamp(1 - Math.abs(off), 0, 1);
      veil.value = Math.max(smooth(1.05, 1.8, Math.abs(off)), (1 - near) * parted * 0.55);
      group.visible = i < this.items.length && Math.abs(off) < 1.8;
      if (!group.visible) { open.rest(0); return; }
      this.ask(i);
      open.settle(this.opened === i ? 1 : 0, passed);
      const wide = clamp(open.at, 0, 1.1), size = mix(1, phone ? 0.63 : 1.06, wide);
      group.position.set(Math.sin(turn) * this.round + wide * (WIDTH / 2) * size, -off * this.drop + Math.sin(time * 1.1 + i) * 0.012, (Math.cos(turn) - 1) * this.round + near * 0.12 + wide * 0.35 - (1 - near) * parted * 1.3);
      group.scale.setScalar(size);
      group.rotation.set(-0.2 * wide, turn + Math.sin(time * 0.7) * 0.02 * near * (1 - wide * 0.6), 0);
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
    return this.books.some(({ open }, i) => Math.abs(open.speed) > 0.01 || Math.abs(open.at - (this.opened === i ? 1 : 0)) > 0.002);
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

function blank(width, height, color) {
  const c = canvas(width, height).getContext("2d");
  c.fillStyle = color;
  c.fillRect(0, 0, width, height);
  return c;
}

// `text` in lines no wider than `width`: at spaces, or anywhere in Chinese and Japanese.
function lines(c, text, width) {
  const joiner = cjk(text) && !/\s/.test(text.trim()) ? "" : " ", out = [];
  let line = "";
  for (const word of joiner ? text.split(/\s+/) : [...text]) {
    const longer = line ? line + joiner + word : word;
    if (line && c.measureText(longer).width > width && !/^[ー、。，：！？》」）ゃゅょャュョッっ]/.test(word)) { out.push(line); line = word; } else line = longer;
  }
  return line ? [...out, line] : out;
}

// The title as large as fits; returns where it ends.
function heading(c, text, x, y, width, most, high) {
  let size = most + 6, set = [];
  c.textAlign = "left";
  c.textBaseline = "top";
  do { size -= 6; c.font = `800 ${size}px ${SANS}`; c.letterSpacing = `${(-size * 0.035).toFixed(1)}px`; set = lines(c, text, width); } while (size > 40 && (set.length * size > high || set.some((line) => c.measureText(line).width > width)));
  set.slice(0, 4).forEach((line, i) => c.fillText(line, x, y + i * size * 1.02));
  c.letterSpacing = "0px";
  return y + Math.min(4, set.length) * size * 1.02;
}

// A cover for a book that has none: the title, a flat picture made of plain shapes, and how much was read.
function jacket(name, facts, index) {
  const height = 1080, width = Math.round((height * WIDTH) / HIGH), [cloth, ink, one, two] = PALETTES[index % PALETTES.length], c = blank(width, height, cloth), x = width / 2 + 14, y = 640;
  const disc = (cx, cy, r, color, from = 0, to = Math.PI * 2) => { c.fillStyle = color; c.beginPath(); c.arc(cx, cy, r, from, to); c.fill(); };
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
      for (const [at, tall, color] of [[-84, 250, two], [92, 178, ink]]) { c.globalAlpha = at > 0 ? 0.55 : 1; c.fillStyle = color; c.beginPath(); c.moveTo(x + at - 156, y + 172); c.lineTo(x + at, y + 172 - tall); c.lineTo(x + at + 156, y + 172); c.fill(); }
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
  c.fillText(facts.split(" · ").pop(), 84, height - 66, width - 150);
  // The groove by the spine.
  const groove = c.createLinearGradient(0, 0, 52, 0);
  groove.addColorStop(0, "rgba(0,0,0,.10)"); groove.addColorStop(0.55, "rgba(0,0,0,.13)"); groove.addColorStop(0.8, "rgba(0,0,0,.24)"); groove.addColorStop(0.86, "rgba(255,255,255,.16)"); groove.addColorStop(1, "rgba(255,255,255,0)");
  c.fillStyle = groove;
  c.fillRect(0, 0, 52, height);
  return c.canvas;
}

// A spine: the title runs down it, upright where the script is written that way, over a dot.
function spine(name, index, shape) {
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

// The page a book opens at: what it is about, and how good.
function title(item, cloth, ink) {
  const height = 1080, width = Math.round((height * (WIDTH - 0.07)) / (HIGH - 0.1)), c = blank(width, height, "#fffdf8"), dark = ["#cdbcff", "#b9ff9a"].includes(ink) ? cloth : ink;
  c.fillStyle = dark;
  const end = heading(c, item.name, 100, 92, width - 170, 78, 240);
  c.font = `500 34px ${SANS}`;
  c.globalAlpha = 0.6;
  c.fillText(item.facts, 100, end + 16, width - 170);
  c.globalAlpha = 0.85;
  c.font = `400 42px ${SANS}`;
  const room = Math.floor((height - (item.rating ? 330 : 90) - end - 90) / 58), about = lines(c, item.overview ?? "", width - 180);
  about.slice(0, room).forEach((line, i) => c.fillText(i === room - 1 && about.length > room ? line.slice(0, -2) + "\u2026" : line, 100, end + 90 + i * 58, width - 170));
  c.globalAlpha = 1;
  gutter(c, width, height);
  if (!item.rating) return c.canvas;
  c.textBaseline = "alphabetic";
  c.fillStyle = dark;
  c.font = `900 230px ${SANS}`;
  c.letterSpacing = "-11px";
  c.fillText(item.rating.toFixed(1), 88, height - 90);
  c.letterSpacing = "0px";
  return c.canvas;
}

function gutter(c, width, height) {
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
