import { Color, Mesh, MeshBasicMaterial, MeshBasicNodeMaterial, PlaneGeometry, Vector3 } from "three";
import { exp, fract, mix as blend, screenUV, sin, uniform, uv, vec2, vec3 } from "three/tsl";
import { book, HIGH, WIDE } from "../shared/book.js";
import { discard } from "../shared/draw.js";
import { clamp, ease, mix, room, smooth } from "../shared/room.js";

// A novel's or a comic's page: the book itself in the air over paper in its cover's colour. A finger turns it round; a tap opens it,
// its pages run by, and the reader takes over.
const REST = 0.52, OPENING = 1.15;

export default (page) => {
  const view = room(page, { plain: true }), { scene } = view;
  const paper = uniform(new Color()), wash = uniform(new Color()), strong = uniform(0.4), ink = uniform(0.3);
  // Paper, washed in the cover's colour from the top.
  const down = screenUV.y, side = screenUV.x.sub(0.5);
  scene.backgroundNode = blend(vec3(paper), vec3(wash), exp(down.mul(down).mul(-5).sub(side.mul(side).mul(1.2))).mul(strong)).add(fract(sin(screenUV.dot(vec2(12.9898, 78.233)).mul(43758.5453))).sub(0.5).div(200));
  const shadow = new MeshBasicNodeMaterial({ transparent: true, depthWrite: false });
  shadow.colorNode = vec3(0);
  shadow.opacityNode = exp(uv().sub(0.5).mul(vec2(1, 1)).length().mul(5.2).pow(2).negate()).mul(ink);
  const under = new Mesh(new PlaneGeometry(1, 1), shadow);
  under.rotation.x = -Math.PI / 2; under.position.y = -HIGH / 2 - 0.2;
  scene.add(under);
  const plate = new Mesh(new PlaneGeometry(1, 1), new MeshBasicMaterial({ transparent: true, opacity: 0, depthWrite: false }));
  page.scene.add(plate);
  page.onTap(plate, () => { if (opening < 0) { opening = 0; page.haptic(); } }, { label: () => page.data.title?.name ?? "" });

  let mine = null, key = "", came = page.saved.came ? 1 : 0, turn = page.saved.came ? REST : REST + 5.2, speed = 0, held = null, opening = -1, open = 0, asked = false;
  const want = new Color(), look = new Vector3();
  function data({ title, items = [] }) {
    const dark = page.dark;
    paper.value.set(dark ? "#101013" : "#f8f4ea"); strong.value = dark ? 0.5 : 0.62; ink.value = dark ? 0.75 : 0.34;
    if (!title?.name) return;
    const now = `${title.name}|${title.poster}|${title.author}`;
    if (now !== key) {
      key = now;
      if (mine) discard(page, mine.group);
      const soft = title.kind === "comic";
      mine = book(page, title, { soft, thick: soft ? 0.17 : 0.34, dress: (made) => { want.copy(made.main); wash.value.copy(made.main).lerp(dark ? made.deep : made.light, 0.5); page.wake(); } });
      scene.add(mine.group);
    }
    page.wake();
  }
  data(page.data);
  view.stage.warm().then(page.wake);

  return {
    data,
    update(seconds) {
      if (!mine) return false;
      const { place, finger, still } = page, goal = REST + Math.round((turn - REST) / (Math.PI * 2)) * Math.PI * 2;
      if (finger) { if (held !== null) { speed = (finger.x - held) * 0.011 / Math.max(seconds, 0.004); turn += (finger.x - held) * 0.011; } held = finger.x; }
      else {
        held = null;
        if (still) { turn = goal; speed = 0; }
        else { speed += ((goal - turn) * 26 - speed * 6.4) * seconds; turn += speed * seconds; }
      }
      const settled = !finger && Math.abs(goal - turn) < 0.002 && Math.abs(speed) < 0.01;
      if (settled) { turn = goal; speed = 0; page.saved.came = true; }
      came = ease(came, 1, 5, seconds);
      if (opening >= 0) {
        opening += seconds / (still ? 0.2 : OPENING);
        open = clamp(opening);
        if (opening >= 0.86 && !asked) { asked = true; page.run("read"); }
        // Shut again when the reader has gone.
        if (opening > 1.9) { opening = -1; asked = false; }
      } else open = still ? 0 : clamp(open - seconds * 1.3);
      const o = smooth(open), up = clamp((page.safe.top - place.y) / Math.max(1, place.height), 0, 1);
      mine.open(open);
      mine.group.rotation.set(mix(0.1 + up * 0.5, 0.42, o), mix(turn, goal - REST, o), 0);
      mine.group.position.set(o * WIDE * 0.5, (1 - came) * -0.5, 0);
      mine.light.value = came;
      const wide = Math.abs(Math.cos(turn)) * WIDE + 0.5;
      under.scale.set(mix(wide, WIDE * 2, o) * 2, 1.7, 1); under.position.x = 0;
      look.set(0, -0.06, 0);
      view.at(look, 0, mix(0.1, 0.16, o), mix(2.2, 3.5, o), mix(2.62, 2.95, o));
      page.show(view.stage);
      plate.position.set(place.x + place.width / 2, -place.y - place.height / 2, 0); plate.scale.set(Math.max(1, place.width), Math.max(1, place.height), 1);
      return !settled || came < 1 || opening >= 0 || open > 0;
    },
  };
};
