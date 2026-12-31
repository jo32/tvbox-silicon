import { BoxGeometry, Color, Group, Mesh, MeshBasicMaterial, MeshBasicNodeMaterial, PlaneGeometry, Vector3 } from "three";
import { abs, cameraPosition, dot, exp, float, max, mix as blend, normalize, normalWorld, positionLocal, positionWorld, smoothstep, texture, uniform, uv, vec3 } from "three/tsl";
import { borrow, discard } from "../shared/draw.js";
import { clamp, ease, mix, near, palette, room, smooth } from "../shared/room.js";
import { bar, record } from "../shared/vinyl.js";

// An album's page: its sleeve in the light of a bar, the record looking out of it. It comes out and spins while a song of it plays;
// a tap plays or pauses, a finger turns the whole.
const SPEED = 3.49;

export default (page) => {
  const view = room(page, { halo: 0.09 }), { scene } = view, light = bar(3.1), all = new Group(), look = new Vector3(), tint = new Color(), want = new Color();
  light.group.position.set(0.1, 0, 0.62); light.group.rotation.y = -0.05;
  scene.add(light.group, all);
  const plate = new Mesh(new PlaneGeometry(1, 1), new MeshBasicMaterial({ transparent: true, opacity: 0, depthWrite: false }));
  page.scene.add(plate);
  const current = () => (page.data.items ?? []).find((song) => song.current);
  page.onTap(plate, () => { page.haptic(); if (current()) page.run("playPause"); else if (page.data.items?.[0]) page.open(page.data.items[0]); }, { label: () => page.data.title?.name ?? "" });

  let key = "", sleeve = null, disc = null, out = 0.25, spin = 0, lit = page.still ? 1 : 0, came = page.still ? 1 : 0, turn = 0, speed = 0, held = null;
  function make({ name, poster }) {
    if (disc) { discard(page, disc.group); discard(page, sleeve); }
    const has = uniform(0), cloth = uniform(new Color("#26282e")), art = texture(page.texture(page.canvas(2, 2)));
    disc = record(page, { name, poster }, { dress: (made) => { want.copy(made.main); page.wake(); } });
    // The sleeve: card with the cover on it, lit from below, with a sheen where it turns to the light.
    const front = new MeshBasicNodeMaterial(), card = new MeshBasicNodeMaterial(), glow = exp(positionWorld.y.mul(-2.6)).mul(light.lit);
    const eye = normalize(cameraPosition.sub(positionWorld)), sheen = smoothstep(0.55, 0, abs(uv().x.sub(uv().y.mul(0.4)).add(eye.x.mul(1.6)).add(normalWorld.x.mul(1.8)).sub(0.25))).mul(0.1);
    front.colorNode = blend(vec3(cloth), art.rgb, has).mul(glow.mul(0.9).add(0.6)).add(sheen).add(smoothstep(0.012, 0, uv().x.min(uv().y).min(float(1).sub(uv().x)).min(float(1).sub(uv().y))).mul(0.12));
    card.colorNode = blend(vec3(cloth), vec3(0.8), 0.25).mul(max(normalWorld.y, 0).mul(0.3).add(glow.mul(0.6)).add(0.16));
    sleeve = new Group();
    const face = new Mesh(new PlaneGeometry(2.08, 2.08), front);
    face.position.z = 0.046; sleeve.add(new Mesh(new BoxGeometry(2.08, 2.08, 0.09), card), face);
    sleeve.userData.free = poster ? borrow(page, poster, (picture) => { art.value = picture; has.value = 1; try { cloth.value.copy(palette(page, poster, picture).deep); } catch { /* Stays grey. */ } }) : null;
    all.add(sleeve, disc.group);
  }
  function data({ title }) {
    if (title?.name && `${title.name}|${title.poster}` !== key) { key = `${title.name}|${title.poster}`; make(title); }
    page.wake();
  }
  data(page.data);
  view.stage.warm().then(page.wake);

  return {
    data,
    update(seconds) {
      if (!disc) return false;
      const { place, finger, still } = page, own = !!current(), plays = own && page.data.playing;
      if (finger) { if (held !== null) { speed = 0; turn = clamp(turn + (finger.x - held) * 0.008, -1.5, 1.5); } held = finger.x; }
      else { held = null; if (still) turn = 0; else { speed += (-turn * 60 - speed * 9) * seconds; turn += speed * seconds; if (Math.abs(turn) < 0.001 && Math.abs(speed) < 0.01) turn = speed = 0; } }
      const goal = plays ? 1 : own ? 0.66 : 0.42, before = [out, spin, lit, came].join();
      out = still ? goal : ease(out, goal, 3.4, seconds); spin = still ? 0 : near(spin, plays ? 1 : 0, seconds * 1.2); lit = still ? 1 : near(lit, 1, seconds * 1.1); came = ease(came, 1, 3.6, seconds);
      // Scrolled up it leans back, and the light goes with it.
      const up = clamp((page.safe.top - place.y) / Math.max(1, place.height)), seen = 1 - smooth(up * 1.1);
      light.lit.value = smooth(lit); light.power.value = seen;
      const x = mix(-0.1, -0.62, out);
      sleeve.position.set(x, 1.09, 0); sleeve.rotation.z = 0;
      disc.group.position.set(x + out * 1.24 + 0.04, 1.1, -0.0);
      disc.group.position.z = -0.005; disc.group.scale.setScalar(0.985);
      disc.under.value = smooth(lit) * 0.7 * seen; disc.floor.value = -99;
      disc.turning.rotation.z -= seconds * SPEED * spin;
      all.rotation.set(-up * 0.7, mix(-0.9, 0.2, came) + turn, 0); all.position.y = (1 - came) * -0.4;
      look.set(0.12, 0.98, 0);
      view.at(look, 0, 0.13, 3.75, 2.75);
      view.tint.value.copy(tint.lerp(want, still ? 1 : 1 - Math.exp(-4 * seconds))); view.glow.value = came;
      page.show(view.stage, mix(1, 0.35, smooth(up)));
      plate.position.set(place.x + place.width / 2, -place.y - place.height / 2, 0); plate.scale.set(Math.max(1, place.width), Math.max(1, place.height), 1);
      const there = place.y + place.height > 0;
      return there && (spin > 0 || !!finger || turn !== 0 || before !== [out, spin, lit, came].join() || Math.abs(tint.r - want.r) + Math.abs(tint.g - want.g) + Math.abs(tint.b - want.b) > 0.004);
    },
  };
};
