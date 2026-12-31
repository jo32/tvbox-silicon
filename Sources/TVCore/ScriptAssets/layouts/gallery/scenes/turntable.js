import { Color, Mesh, MeshBasicMaterial, PlaneGeometry, Quaternion, Vector3 } from "three";
import { deck } from "../shared/deck.js";
import { clamp, ease, mix, near, part, room, smooth } from "../shared/room.js";
import { record, stand } from "../shared/vinyl.js";

// The music player. While it is quiet the record waits in its stand over a white light; for playing it flies onto the turntable, the arm
// comes over and the warm light goes on. Another song pushes the record aside. Tap: play or pause. Sideways: next, previous.
// One thing at a time: a record flies only when none is being changed, and is changed only where it rests.
const FLIGHT = 1.5, CHANGE = 0.8, SPEED = 3.49, APART = 4.6;   // seconds, seconds, 33 turns a minute in radians, and how far apart two records pass
const UP = new Vector3(0, 1, 0), ACROSS = new Vector3(1, 0, 0);
const same = (a, b) => a.name === b.name && a.artist === b.artist, alike = (a, b) => same(a, b) && a.poster === b.poster;

export default (page) => {
  const view = room(page, { halo: 0.07 }), table = deck(page, view.scene), { scene } = view;
  const plate = new Mesh(new PlaneGeometry(1, 1), new MeshBasicMaterial({ transparent: true, opacity: 0, depthWrite: false }));
  const turn = new Quaternion(), lean = new Quaternion(), look = new Vector3(), middle = new Vector3(), tint = new Color();
  let now = null, spare = null, next = null, wanted = null, before = null, after = null, way = 1, change = 0, waited = 0, quiet = 0;
  let flight = 0, arm = 0, glow = 0, spin = 0, at = 0, told = -1, open = 0, pull = 0, held = null;

  // A record with its stand. There are two, and they take turns.
  function make(song) {
    const own = { song, tint: new Color(0) };
    own.stand = stand(page, song.name);
    own.record = record(page, song, { dress: ({ main }) => { own.stand?.main.value.copy(main); own.tint.copy(main); } });
    scene.add(own.stand.group, own.record.group);
    return own;
  }
  function take(own, song) {
    if (own.song.name !== song.name) own.stand.write(song.name);
    own.song = song; own.record.take(song); own.record.turning.rotation.z = -0.5;
    return own;
  }

  function data({ song, upNext = [], playing, busy }) {
    if (song?.name) {
      if (!now) {
        now = make(song); spare = make({ name: " " });
        // Opened while it plays, the record already lies there.
        flight = playing || busy ? 1 : 0;
        wanted = song;
      } else if (!alike(song, wanted)) {
        // While they are moving, the way stays.
        if (!same(song, wanted)) { if (!change) way = before === song.name && after !== song.name ? -1 : 1; before = wanted.name; }
        wanted = song;
      }
      after = upNext[0]?.name;
    }
    page.wake();
  }
  data(page.data);
  page.onTap(plate, () => { page.haptic(); page.run("playPause"); }, { label: () => page.data.song?.name ?? "" });
  page.scene.add(plate);
  view.stage.warm().then(page.wake);

  // Puts a record where it is: `flight` from the stand (0) to the turntable (1), `aside` from its place (0) to out of sight (1 or -1).
  function put(own, aside, seen) {
    const { group, dim, under } = own.record, stands = 1 - part(flight, 0.04, 0.3), shown = seen && Math.abs(aside) < 0.98;
    own.stand.group.visible = shown && stands > 0.001;
    own.stand.group.position.x = aside * APART + pull * stands;
    own.stand.lit = 1; own.stand.light = stands * (1 - part(Math.abs(aside), 0.3, 0.9));
    // Up out of the slot first, then a low arc with one turn: it stays under the words. Aside from the turntable it is lifted over the edge.
    const go = smooth(part(flight, 0.1, 1)), out = smooth(part(flight, 0, 0.16)) * (1 - smooth(part(flight, 0.3, 0.8))) * 0.3, air = Math.sin(Math.PI * flight), lifted = flight > 0.5 ? Math.min(1, Math.abs(aside) * 5) * 0.5 : 0;
    group.visible = shown;
    group.position.set(aside * APART + pull * mix(1, 0.6, go), mix(1.1, 0.052, go) + air * 0.14 + out + lifted, -Math.sin(Math.PI * go) * 0.5);
    turn.setFromAxisAngle(UP, go * Math.PI * 2 - pull * 0.12 * (1 - go)); lean.setFromAxisAngle(ACROSS, (-Math.PI / 2) * go + (lifted ? 0.3 * Math.abs(aside) : 0));
    group.quaternion.copy(turn).multiply(lean);
    under.value = stands * 0.75;
    dim.value = 1 - 0.9 * part(Math.abs(aside), 0.5, 0.95);
  }

  return {
    data,
    update(seconds) {
      if (!now) return false;
      const { playing, busy, panel } = page.data, { still, place, finger } = page, sounds = playing && !busy;
      // Between two songs it is quiet for a moment: that is no pause.
      quiet = playing || busy ? 0 : quiet + seconds;
      const active = quiet < 0.3, past = [flight, arm, glow, spin, open, pull, change];

      // The song that is wanted, on the other record. What is still out of sight can be changed again: skipping fast shows only the last.
      if (next && !alike(next.song, wanted) && change < 0.35) next = alike(now.song, wanted) ? null : (waited = 0, take(spare, wanted));
      else if (!next && !change && !alike(now.song, wanted)) { next = take(spare, wanted); waited = 0; }
      if (next) waited += seconds;
      const here = next?.record.ready || waited > 1, swaps = next && (still || same(next.song, now.song) || (flight > 0 && flight < 1));
      const turned = () => { [now, spare, next, change] = [next, now, null, 0]; };
      if (swaps) { if (here) turned(); }
      else if (next) { if (here && arm < 0.35) change = near(change, 1, seconds / CHANGE); if (change === 1) turned(); }
      else change = near(change, 0, seconds / CHANGE);
      const changing = !!next || change > 0;

      // The record lands, the arm comes over once there is something to hear, the light goes on and stays on from song to song.
      if (still) { flight = active ? 1 : 0; arm = glow = active && sounds ? 1 : 0; spin = 0; }
      else {
        if ((!changing || swaps) && (active || arm < 0.3)) flight = near(flight, active ? 1 : 0, seconds / FLIGHT);
        const plays = sounds && flight === 1 && !changing;
        arm = near(arm, plays ? 1 : 0, seconds * (plays ? 1.3 : 3));
        if (!active || flight < 1) glow = near(glow, 0, seconds * 2.5); else if (arm > 0.8 || glow > 0) glow = near(glow, 1, seconds * 1.7);
        spin = near(spin, sounds && flight === 1 ? 1 : 0, seconds * 1.6);
      }

      // A finger takes the record along.
      if (finger) { held ??= { x: finger.x, y: finger.y }; pull = clamp((finger.x - held.x) / view.unit * 0.8, -2.2, 2.2); }
      else {
        if (held) { const far = pull * view.unit; if (Math.abs(far) > 56) { page.haptic(); page.run(far < 0 ? "next" : "previous"); } held = null; }
        pull = ease(pull, 0, 9, seconds);
      }
      const e = smooth(change);
      put(now, -way * e, true); put(spare, way * (1 - e), !!next && change > 0);
      now.record.turning.rotation.z -= seconds * SPEED * spin; if (next) spare.record.turning.rotation.z -= seconds * SPEED * spin;

      // The arm follows the song; between two reports by itself.
      const { position, duration } = page.moment;
      if (told !== position) { told = position; at = Math.abs(at - position) < 3 ? at : position; }
      if (sounds) at += seconds;
      const seen = part(flight, 0.32, 0.8);
      table.group.position.y = (1 - seen) * -0.7;
      table.turning.rotation.y -= seconds * SPEED * spin;
      table.set({ light: seen, on: arm, at: duration ? clamp(at / duration) : 0, glow: smooth(glow) * (1 - smooth(open)) });
      // Behind lyrics and the queue the record is large and dark.
      open = still ? (panel ? 1 : 0) : near(open, panel ? 1 : 0, seconds * 1.8);
      const k = smooth(open), f = smooth(flight);
      const spot = k ? { x: mix(place.x, 0, k), y: mix(place.y, 0, k), width: mix(place.width, page.width, k), height: mix(place.height, page.height, k) } : place;
      look.set(mix(0, 0.28, f), mix(0.88, -0.02, f), mix(0, 0.12, f)).lerp(middle.set(0, mix(1, 0, f), 0), k);
      view.at(look, mix(0.07, 0.0, f) - pull * 0.02, mix(mix(0.15, 0.74, f), mix(0.15, 1.45, f), k), mix(mix(2.95, 3.5, f), 1.8, k), mix(mix(2.7, 2.85, f), 2, k), spot);
      const goal = next && change > 0.4 ? next.tint : now.tint;
      view.tint.value.copy(tint.lerp(goal, still ? 1 : 1 - Math.exp(-5 * seconds)));
      view.glow.value = 1 - 0.45 * f;
      page.show(view.stage, mix(1, 0.34, k));
      plate.position.set(place.x + place.width / 2, -place.y - place.height / 2, 0); plate.scale.set(Math.max(1, place.width), Math.max(1, place.height), 1); plate.visible = !panel;
      const moved = [flight, arm, glow, spin, open, pull, change].some((value, i) => value !== past[i]);
      return moved || !!next || spin > 0 || !!finger || (quiet > 0 && quiet < 0.4) || Math.abs(tint.r - goal.r) + Math.abs(tint.g - goal.g) + Math.abs(tint.b - goal.b) > 0.004;
    },
  };
};
