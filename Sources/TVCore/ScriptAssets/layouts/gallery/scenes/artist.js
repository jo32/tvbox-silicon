import { Color, DoubleSide, Group, Mesh, MeshBasicMaterial, MeshBasicNodeMaterial, PlaneGeometry, Vector3 } from "three";
import { exp, float, frontFacing, mix as blend, positionWorld, select, smoothstep, texture, uniform, uv, vec2, vec3 } from "three/tsl";
import { borrow, discard } from "../shared/draw.js";
import { clamp, ease, mix, room, smooth } from "../shared/room.js";
import { bar, record } from "../shared/vinyl.js";

// An artist's page: their picture pressed on a record, and the sleeves of their songs in a ring around it. A finger spins the ring; a
// tap on a sleeve plays from its song.
const MOST = 9, FAR = 1.72;

export default (page) => {
  const view = room(page, { halo: 0.09 }), { scene } = view, ring = new Group(), light = bar(2.6), look = new Vector3(), tint = new Color(), want = new Color();
  light.group.position.set(0, -1.2, 0.3);
  scene.add(ring, light.group);
  let disc = null, key = "", list = "", cards = [], turn = page.still ? 0 : -2.6, speed = page.still ? 0 : 3.4, came = page.still ? 1 : 0, held = null;

  function card(song, i) {
    const has = uniform(0), dim = uniform(1), art = texture(page.texture(page.canvas(2, 2))), m = new MeshBasicNodeMaterial({ side: DoubleSide });
    const at = select(frontFacing, uv(), vec2(float(1).sub(uv().x), uv().y)), edge = smoothstep(0.02, 0, uv().x.min(uv().y).min(float(1).sub(uv().x)).min(float(1).sub(uv().y))).mul(0.16);
    m.colorNode = blend(vec3(0.12), art.sample(at).rgb, has).mul(exp(positionWorld.y.add(1.2).mul(-1.6)).mul(0.5).add(0.62)).add(edge).mul(dim);
    const mesh = new Mesh(new PlaneGeometry(0.62, 0.62), m), own = new Group();
    own.add(mesh);
    own.userData.free = song.poster ? borrow(page, song.poster, (picture) => { art.value = picture; has.value = 1; }) : null;
    ring.add(own);
    // In front of everything flat, a finger finds it here.
    const spot = new Mesh(new PlaneGeometry(1, 1), new MeshBasicMaterial({ transparent: true, opacity: 0, depthWrite: false }));
    page.scene.add(spot);
    page.onTap(spot, () => { page.haptic(); page.open(song); }, { label: song.name });
    return { own, spot, dim, i };
  }
  function data({ title: given, items = [] }) {
    // No photo of them (yet): the cover of their best song.
    const title = given && { ...given, poster: given.poster ?? items.find(({ poster }) => poster)?.poster };
    if (title?.name && `${title.name}|${title.poster}` !== key) {
      key = `${title.name}|${title.poster}`;
      if (disc) discard(page, disc.group);
      disc = record(page, title, { whole: true, dress: (made) => { want.copy(made.main); page.wake(); } });
      scene.add(disc.group);
    }
    // One sleeve for each cover.
    const covers = new Set(), songs = items.filter(({ poster }) => poster && !covers.has(poster) && covers.add(poster)).slice(0, MOST), now = songs.map(({ poster }) => poster).join();
    if (now !== list) { list = now; for (const { own, spot } of cards.splice(0)) { discard(page, own); page.remove(spot); } cards = songs.map(card); }
    page.wake();
  }
  data(page.data);
  view.stage.warm().then(page.wake);

  const point = new Vector3();
  return {
    data,
    update(seconds) {
      if (!disc) return false;
      const { place, finger, still } = page;
      if (finger) { if (held !== null) { speed = (finger.x - held) * 0.009 / Math.max(seconds, 0.004); turn += (finger.x - held) * 0.009; } held = finger.x; }
      else { held = null; turn += speed * seconds; speed *= Math.exp(-1.5 * seconds); if (Math.abs(speed) < 0.02) speed = 0; }
      came = ease(came, 1, 2.6, seconds);
      const up = clamp((page.safe.top - place.y) / Math.max(1, place.height)), seen = 1 - smooth(up * 1.1), k = smooth(came);
      light.lit.value = k; light.power.value = seen;
      disc.group.rotation.set(0.04 - up * 0.6, Math.sin(turn * 0.5) * 0.32, 0); disc.group.scale.setScalar(mix(0.8, 1.02, k));
      disc.under.value = 0.35 * k * seen; disc.floor.value = -99; disc.dim.value = k;
      look.set(0, -0.12, 0);
      view.at(look, 0, 0.16, 3.5, 2.8);
      const unit = view.unit;
      cards.forEach(({ own, spot, dim, i }) => {
        const a = turn + (i / cards.length) * Math.PI * 2, z = Math.cos(a);
        own.position.set(Math.sin(a) * FAR * k, -0.62 + z * -0.1 + (1 - k) * -0.6, z * FAR * k); own.rotation.y = a * 1 - Math.sin(a) * 0.25;
        own.rotation.y = Math.sin(a) * 0.9; dim.value = mix(0.28, 1, smooth((z + 1) / 2)) * k;
        point.copy(own.position).project(view.camera);
        spot.visible = z > 0.1 && k > 0.9;
        const s = 0.62 * unit * (1 + z * 0.22);
        spot.position.set(((point.x + 1) / 2) * page.width, -((1 - point.y) / 2) * page.height, z); spot.scale.set(s * Math.max(0.3, Math.cos(own.rotation.y)), s, 1);
      });
      view.tint.value.copy(tint.lerp(want, still ? 1 : 1 - Math.exp(-4 * seconds))); view.glow.value = k;
      page.show(view.stage, mix(1, 0.35, smooth(up)));
      return place.y + place.height > 0 && (speed !== 0 || !!finger || came < 1 || Math.abs(tint.r - want.r) + Math.abs(tint.g - want.g) + Math.abs(tint.b - want.b) > 0.004);
    },
  };
};
