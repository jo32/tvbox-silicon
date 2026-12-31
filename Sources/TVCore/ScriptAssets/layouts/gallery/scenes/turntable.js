import { Color, Mesh, MeshBasicMaterial, PlaneGeometry, Quaternion, Vector3 } from "three";
import { deck } from "../shared/deck.js";
import { discard } from "../shared/draw.js";
import { clamp, ease, mix, near, part, room, smooth } from "../shared/room.js";
import { record, stand } from "../shared/vinyl.js";

// The music player. While it is quiet the record waits in its stand over a white light; playing, it flies onto the turntable, the arm
// comes over and the warm light goes on. The next song slides in with a stand of its own. Tap: play or pause. Sideways: next, previous.
const FLIGHT = 1.9, CHANGE = 1.5, SPEED = 3.49;   // seconds, seconds, and 33 turns a minute in radians
const UP = new Vector3(0, 1, 0), ACROSS = new Vector3(1, 0, 0);

export default (page) => {
  const view = room(page, { halo: 0.07 }), table = deck(page, view.scene), { scene } = view;
  const plate = new Mesh(new PlaneGeometry(1, 1), new MeshBasicMaterial({ transparent: true, opacity: 0, depthWrite: false }));
  const turn = new Quaternion(), lean = new Quaternion(), look = new Vector3(), tint = new Color();
  let sets = [], now = null, last = null, flight = 0, arm = 0, glow = 0, spin = 0, at = 0, told = -1, open = 0, pull = 0, held = null, first = true;

  // A song's record with its stand. `t` runs from 0 to 1 as it comes (`way` 1: from the right) and on to 2 as it goes.
  function make(song, way) {
    const own = { song, way, t: 0, goes: false, tint: new Color(0) };
    own.stand = stand(page, song.name);
    own.record = record(page, song, { dress: ({ main }) => { own.stand.main.value.copy(main); own.tint.copy(main); } });
    own.record.turning.rotation.z = -0.5;
    scene.add(own.stand.group, own.record.group);
    return own;
  }
  const free = (own) => { discard(page, own.stand.group); discard(page, own.record.group); };

  function data({ song, upNext = [], playing, busy }) {
    const active = !!(playing || busy);
    if (song?.name && (!now || now.song.name !== song.name || now.song.artist !== song.artist)) {
      const back = last?.before === song.name && last?.next !== song.name, way = back ? -1 : 1;
      if (now) { now.goes = true; now.way = way; }
      for (const old of sets.filter((one) => one.goes && one !== now)) { free(old); sets.splice(sets.indexOf(old), 1); }
      const before = now?.song.name;
      now = make(song, way);
      sets.push(now);
      last = { before };
      if (first) { now.t = active ? 1 : 0.35; flight = active ? 0.3 : 0; first = false; }
    } else if (now && song && song.poster !== now.song.poster) { const fresh = make(song, 1); fresh.t = now.t; free(now); sets[sets.indexOf(now)] = now = fresh; }
    if (last) last.next = upNext[0]?.name;
    page.wake();
  }
  data(page.data);
  page.onTap(plate, () => { page.haptic(); page.run("playPause"); }, { label: () => page.data.song?.name ?? "" });
  page.scene.add(plate);
  view.stage.warm().then(page.wake);

  // Where a record is, by how far it flew (0 the stand, 1 the turntable) and how far along it is.
  function put(own, seconds) {
    const { group, turning, dim, under, floor } = own.record, f = own.goes ? own.flight ?? flight : flight, still = page.still, quiet = f < 0.5;
    const comes = own.goes ? 1 : own.t, goes = own.goes ? own.t - 1 : 0;
    // The stand slides in dark, its light comes on, the record rises; and back.
    const slide = own.way * ((1 - part(comes, 0, 0.55)) - part(goes, 0.25, 0.85)) * (still ? 0 : 4.6), risen = part(comes, 0.6, 1) * (1 - part(goes, 0, 0.35)), lit = part(comes, 0.45, 0.8);
    const seen = 1 - part(f, 0.05, 0.34);
    own.stand.group.visible = seen > 0.001 && Math.abs(slide) < 4.5;
    own.stand.group.position.x = slide + pull * seen;
    own.stand.lit = lit; own.stand.light = seen * (still ? risen : 1);
    const go = smooth(f), air = Math.sin(Math.PI * clamp(f * 1.02)), tip = smooth(clamp((f - 0.12) / 0.8));
    // On the turntable it is taken off to one side, and the next one comes from the other.
    const off = quiet ? 0 : own.way * ((1 - part(comes, 0.25, 1)) - part(goes, 0, 0.75)), high = quiet ? 0 : Math.sin(Math.PI * clamp(Math.abs(off) * 1.4)) * 0.3 + Math.min(1, Math.abs(off) * 5) * 0.55;
    group.position.set(quiet ? slide + pull : off * 4.4 + pull * 0.6, mix(mix(-1.05, 1.1, risen), 0.052, quiet ? go : 1) * (quiet ? 1 : 1) + air * 1.15 + high, mix(0, air * 0.5, 1));
    if (!quiet) group.position.y = mix(1.1, 0.052, go) + air * 1.15 + high;
    turn.setFromAxisAngle(UP, tip * Math.PI * 2 - pull * 0.12 * (1 - go)); lean.setFromAxisAngle(ACROSS, (-Math.PI / 2) * tip + 0.35 * Math.abs(off));
    group.quaternion.copy(turn).multiply(lean);
    floor.value = quiet && f < 0.02 ? 0.3 : -99;
    under.value = lit * seen * 0.75;
    dim.value = still ? risen : quiet ? 1 : 1 - 0.9 * part(Math.abs(off), 0.55, 1);
    group.visible = Math.abs(off) < 0.995 && (quiet ? risen > 0.001 && Math.abs(slide) < 4.5 : true);
    turning.rotation.z -= seconds * SPEED * spin;
  }

  return {
    data,
    update(seconds) {
      if (!now) return false;
      const { playing, busy, panel, song } = page.data, active = !!(playing || busy), { still, place, finger } = page;
      let works = false;
      // One after the other: the record lands, the arm comes over, the light goes on.
      const changing = sets.length > 1 || now.t < 1;
      const before = [flight, arm, glow, spin, open, pull];
      if (still) { flight = active ? 1 : 0; arm = active && !changing ? 1 : 0; glow = arm; spin = 0; }
      else {
        if (active || arm < 0.3) flight = near(flight, active ? 1 : 0, seconds / FLIGHT);
        arm = near(arm, active && flight === 1 && !changing ? 1 : 0, seconds * (active && !changing ? 0.95 : 2.4));
        glow = near(glow, active && flight === 1 && (arm > 0.85 || changing && glow > 0.2) ? 1 : 0, seconds * 1.7);
        spin = near(spin, playing && flight > 0.9 ? 1 : 0, seconds * 1.4);
      }
      for (const own of [...sets]) {
        const goal = own.goes ? 2 : 1;
        if (own.goes) own.flight ??= flight;
        own.t = near(own.t, goal, seconds / (still ? 0.4 : CHANGE) * (own.goes && own.t < 1 ? 3 : 1));
        if (own.goes && own.t >= 2) { free(own); sets.splice(sets.indexOf(own), 1); works = true; }
        else if (own.t !== goal) works = true;
      }
      // A finger takes the record along.
      if (finger) { held ??= { x: finger.x, y: finger.y }; pull = clamp((finger.x - held.x) / view.unit * 0.8, -2.2, 2.2); }
      else {
        if (held) { const far = pull * view.unit; if (Math.abs(far) > 56) { page.haptic(); page.run(far < 0 ? "next" : "previous"); } held = null; }
        pull = ease(pull, 0, 9, seconds);
      }
      for (const own of sets) put(own, seconds);
      // The arm follows the song; between two reports by itself.
      const { position, duration } = page.moment;
      if (told !== position) { told = position; at = Math.abs(at - position) < 3 ? at : position; }
      if (playing) at += seconds;
      const seen = part(flight, 0.32, 0.8);
      table.group.position.y = (1 - seen) * -0.7;
      table.turning.rotation.y -= seconds * SPEED * spin;
      table.set({ light: seen, on: arm, at: duration ? clamp(at / duration) : 0, glow: smooth(glow) * (1 - smooth(open)) });
      // Behind lyrics and the queue the record is large and dark.
      open = still ? (panel ? 1 : 0) : near(open, panel ? 1 : 0, seconds * 1.8);
      const k = smooth(open), f = smooth(flight), all = { x: 0, y: 0, width: page.width, height: page.height };
      const spot = k ? { x: mix(place.x, all.x, k), y: mix(place.y, all.y, k), width: mix(place.width, all.width, k), height: mix(place.height, all.height, k) } : place;
      look.set(mix(0, 0.28, f), mix(0.88, -0.02, f), mix(0, 0.12, f)).lerp(new Vector3(0, mix(1, 0, f), 0), k);
      view.at(look, mix(0.07, 0.0, f) - pull * 0.02, mix(mix(0.15, 0.74, f), mix(0.15, 1.45, f), k), mix(mix(2.95, 3.5, f), 1.8, k), mix(mix(2.7, 2.85, f), 2, k), spot);
      view.tint.value.copy(tint.lerp(now.tint, still ? 1 : 1 - Math.exp(-4 * seconds)));
      view.glow.value = 1 - 0.45 * f;
      page.show(view.stage, mix(1, 0.34, k));
      plate.position.set(place.x + place.width / 2, -place.y - place.height / 2, 0); plate.scale.set(Math.max(1, place.width), Math.max(1, place.height), 1); plate.visible = !panel;
      const moved = before.some((value, i) => value !== [flight, arm, glow, spin, open, pull][i]);
      return works || moved || spin > 0 || !!finger || Math.abs(tint.r - now.tint.r) + Math.abs(tint.g - now.tint.g) + Math.abs(tint.b - now.tint.b) > 0.004;
    },
  };
};
