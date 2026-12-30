// The words over the scenes: the list's title, the name of what is in front, and the dial under the discs.
import { Color, Group, InstancedMesh, Matrix4, MeshBasicMaterial, PlaneGeometry, Quaternion, Vector3 } from "three";
import { clamp, smooth } from "./tools.js";

export class Words {
  clock = 1;
  written = "";
  constructor(page) {
    this.page = page;
    this.caption = new Group();
    this.dialled = new Group();
    page.scene.add(this.caption, this.dialled);
    // The dial's marks: one long and four short ones for each title, brighter near the middle.
    this.marks = new InstancedMesh(new PlaneGeometry(1, 1), new MeshBasicMaterial({ transparent: true, depthTest: false, depthWrite: false }), 160);
    this.marks.frustumCulled = false;
    for (let i = 0; i < 160; i++) this.marks.setColorAt(i, new Color(0));
    this.numbers = Array.from({ length: 20 }, (_, i) => page.text(String(i + 1).padStart(2, "0"), { size: 11 }));
    this.dialled.add(this.marks, ...this.numbers);
  }
  // Where the lowest line of words may stand.
  get foot() { const { page } = this; return page.height - page.safe.bottom - 30; }

  heading(text, light) {
    const { page } = this;
    if (text !== this.headed) {
      if (this.head) page.remove(this.head);
      this.headed = text;
      this.head = page.text(text || " ", { size: 24, weight: 800, width: page.width - 40 });
      this.head.position.set(20 + this.head.userData.width / 2, -(page.safe.top + 18), 0);
      page.scene.add(this.head);
    }
    this.head.material.opacity = light;
  }

  // `big` over `small`; with `count` a large figure over both. Each new one rises in.
  write(big, small = "", count = "") {
    const key = `${big}|${small}|${count}`, { page, caption } = this;
    if (key === this.written) return;
    this.written = key;
    for (const one of [...caption.children]) page.remove(one);
    this.clock = 0;
    if (!big) return;
    const width = page.width - 56, name = page.text(big, { size: 27, weight: 800, width, lines: 2, align: "center" }), facts = page.text(small || " ", { size: 14, weight: 500, color: "#ffffffa6", width, align: "center" });
    facts.position.y = 0;
    name.position.y = 14 + name.userData.height / 2;
    caption.add(name, facts);
    if (count) { const figure = page.text(count, { size: 92, weight: 900, color: "#ff4a1c" }); figure.position.y = name.position.y + name.userData.height / 2 + 44; caption.add(figure); }
  }

  // `on`: how much of the dial is there, `at`: which title is up, in fractions, of `count`.
  dial(on, at, count) {
    this.dialled.visible = on > 0;
    if (on <= 0) return;
    const { page, marks } = this, { width } = page, R = Math.max(width * 1.5, 1300), cx = width / 2, cy = this.foot - 112 - R, gap = 62 / R, first = Math.round(at * 5) - 80;
    const matrix = new Matrix4(), place = new Vector3(), turn = new Quaternion(), size = new Vector3(), axis = new Vector3(0, 0, 1), color = new Color();
    this.numbers.forEach((number) => { number.visible = false; });
    for (let n = 0; n < 160; n++) {
      const i = first + n, a = (i / 5 - at) * gap, whole = i % 5 === 0, item = i / 5, shown = on * Math.pow(clamp(1 - Math.abs(a * R) / (width * 0.5), 0, 1), 0.8);
      const inside = whole && item >= 0 && item < count, near = inside && Math.abs(item - at) < 0.5, long = near ? 15 : inside ? 10 : 5, light = shown * (near ? 1 : inside ? 0.75 : 0.35);
      const r = R - long / 2;
      marks.setMatrixAt(n, matrix.compose(place.set(cx + Math.sin(a) * r, -(cy + Math.cos(a) * r), 0), turn.setFromAxisAngle(axis, a), size.set(1, shown > 0.01 ? long : 0, 1)));
      marks.setColorAt(n, color.setScalar(light * light));
      if (inside && item < 20 && shown > 0.01) { const number = this.numbers[item]; number.visible = true; number.material.opacity = light; number.position.set(cx + Math.sin(a) * R, -(cy + Math.cos(a) * R - 28), 0); }
    }
    marks.instanceMatrix.needsUpdate = marks.instanceColor.needsUpdate = true;
  }

  // True while words still rise.
  update(passed, light) {
    const { page, caption } = this;
    this.clock = Math.min(1, this.clock + passed * 2.2);
    const k = page.still ? 1 : 1 - Math.pow(1 - this.clock, 3);
    caption.position.set(page.width / 2, -this.foot - (1 - k) * 18, 0);
    for (const one of caption.children) one.material.opacity = k * light;
    return this.clock < 1;
  }
}
