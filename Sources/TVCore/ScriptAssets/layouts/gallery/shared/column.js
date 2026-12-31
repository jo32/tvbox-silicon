import { Group } from "three";
import { animate, discard, fade, put, run, shade } from "./draw.js";
import { icon } from "./icons.js";
import { colors, look } from "./look.js";

// A page that scrolls: blocks under each other. A block is { height, update(top, near) }, `top` being where it is on the screen;
// it makes its shapes when `near` and lets go of them when not, so that a long page costs no more than a short one.
// `back()`: the colour things fade into under the bar.
export function column(page, { back = () => page.scene.background ? `#${page.scene.background.getHexString()}` : colors(page).back } = {}) {
  const body = new Group();
  let blocks = [], gone = [], edge = null, drawn = "";
  page.scene.add(body);
  const own = {
    // Moves all of it down, out of the way.
    shift: 0,
    // [{ key, make(body) }]: a block whose key was there before stays as it is.
    set(list, foot = 24) {
      const before = new Map(blocks.map((block) => [block.key, block]));
      blocks = list.map(({ key, make }) => { const known = before.get(key); before.delete(key); return known ?? { key, ...make(body) }; });
      // What gives way is let go of once the new is there: a picture on both stays, and nothing blinks.
      gone.push(...before.values());
      const height = blocks.reduce((sum, block) => sum + block.height, 0);
      page.scroll.max = Math.max(0, height + page.safe.bottom + foot - page.height);
    },
    update(passed) {
      const { at } = page.scroll, { height } = page, tone = back(), look = `${tone}|${page.width}|${page.safe.top}`;
      // Under the clock and the buttons what scrolls by fades away.
      if (look !== drawn) {
        drawn = look;
        if (edge) discard(page, edge);
        edge = put(page.scene, shade(page, page.width, page.safe.top + 20, tone, true), 0, 0, 60);
      }
      edge.material.opacity = Math.max(0, Math.min(1, (at - 60) / 120));
      let y = 0, works = false;
      body.position.y = at - own.shift;
      const swaps = gone.length > 0;
      budget.left = swaps ? 40 : 2; budget.swaps = swaps;
      for (const block of blocks) {
        const top = y - at;
        works = block.update(top, top < height * 1.5 && top + block.height > -height * 0.5, y, passed) || works;
        y += block.height;
      }
      for (const block of gone.splice(0)) block.free();
      return run(passed) || works || swaps;
    },
  };
  return own;
}
// Cards made in one frame, those not seen yet: a fast throw stays smooth.
export const budget = { left: 2, swaps: false };

// A finger on it presses a card in.
export function press(page, card, passed) {
  const goal = page.pressed === card ? 0.95 : 1, now = card.userData.press ?? 1, next = page.still ? goal : now + (goal - now) * Math.min(1, passed * 16);
  card.userData.press = Math.abs(goal - next) < 0.002 ? goal : next;
  card.scale.setScalar(card.userData.press);
  return card.userData.press !== goal;
}

// A heading over a row of cards that goes sideways. `make(item, i)` gives a card of `width` by `height`, its middle at 0,
// `more(page)` promises the next items.
export function row(page, body, { key, title, items: given, width, height, gap = 14, make, more, onTitle, still = false, label = (item) => item.name }) {
  const group = new Group(), cards = new Map(), HEAD = title ? 44 : 0, paint = colors(page);
  let items = given, top = 0, heading = null, turn = 1, asking = false, kept;
  const rail = page.rail(key, (x, y) => y >= top && y < top + HEAD + height + look.space);
  kept = rail.at;
  body.add(group);
  const measure = () => {
    const own = Math.max(0, items.length * (width + gap) - gap + look.side * 2 - page.width);
    rail.step = width + gap; rail.far = 12; rail.max = Math.max(own, kept);
    return own;
  };
  measure();
  // Near its end, a list goes on.
  function grow() {
    if (asking || !more || rail.at < measure() - page.width * 1.5) return;
    asking = true;
    more(turn + 1).then((next) => {
      const known = new Set(items.map(({ id }) => id)), fresh = next.filter(({ id }) => !known.has(id));
      items = [...items, ...fresh]; turn++; asking = !fresh.length || turn >= 10;
      if (asking) kept = 0;
      measure(); page.wake();
    }, () => { kept = 0; measure(); page.wake(); });
  }
  const drop = (i) => { discard(page, cards.get(i)); cards.delete(i); };
  const clear = () => { for (const i of [...cards.keys()]) drop(i); if (heading) { discard(page, heading); heading = null; } };
  return {
    height: HEAD + height + look.space,
    free() { clear(); group.removeFromParent(); },
    update(place, near, y, passed) {
      top = place; group.visible = near;
      if (!near) { if (cards.size) clear(); return false; }
      if (title && !heading && onTitle) {
        const name = page.text(title, { size: 21, weight: 800, color: paint.ink });
        heading = new Group(); group.add(heading); put(heading, name, look.side, 2); put(heading, icon(page, "more", 17, paint.soft), look.side + name.userData.width + 5, 7);
        page.onTap(heading, onTitle, { label: title });
      }
      if (title && !heading) heading = put(group, page.text(title, { size: 21, weight: 800, color: paint.ink, width: page.width - look.side * 2 - 20 }), look.side, 2);
      group.position.y = -y;
      let works = false;
      const first = Math.floor((rail.at - look.side - page.width * 0.5) / (width + gap)), last = Math.ceil((rail.at + page.width * 1.5) / (width + gap));
      for (const i of [...cards.keys()]) if (i < first - 1 || i > last + 1) drop(i);
      for (let i = Math.max(0, first); i <= Math.min(items.length - 1, last); i++) {
        let card = cards.get(i);
        if (!card) {
          const middle = look.side + i * (width + gap) + width / 2 - rail.at, seen = place < page.height && place + HEAD + height > 0 && Math.abs(middle - page.width / 2) < (page.width + width) / 2;
          if (budget.left <= (seen ? -3 : 0)) { works = true; continue; }
          budget.left--;
          card = make(items[i], i);
          const item = items[i], made = card;
          // `still`: a card that is a list by itself.
          if (!still) page.onTap(card, () => { page.haptic(); page.open(item); }, { label: label(item) });
          group.add(card); cards.set(i, card);
          // They rise in when the page opens, not while it is thrown.
          if (Math.abs(page.scroll.speed) + Math.abs(rail.speed) < 200 && seen && !budget.swaps) animate(page, 0.4, (k) => { made.userData.rise = (1 - k) * 22; fade(made, k); });
        }
        // Toward the sides a card turns in and steps back a little; the light on it goes the other way.
        const x = look.side + i * (width + gap) + width / 2 - rail.at, side = Math.max(-1, Math.min(1, (x - page.width / 2) / (page.width / 2))), bent = page.still ? 0 : side ** 3;
        card.position.set(x, -HEAD - height / 2 - (card.userData.rise ?? 0), -Math.abs(bent) * 26);
        card.rotation.y = -bent * 0.12 + (page.still ? 0 : Math.max(-0.12, Math.min(0.12, rail.speed / 14000)));
        for (const shape of card.userData.shiny ?? []) shape.material.uniforms.sheen.value = 0.65 - side * 0.9;
        works = press(page, card, passed) || works;
      }
      grow();
      return works;
    },
  };
}

// A block that stands still: `draw(group)` once it comes near.
export function fixed(page, body, height, draw, tell = () => {}) {
  let group = null;
  const buttons = [];
  const free = () => { if (group) discard(page, group); group = null; buttons.length = 0; };
  return {
    height, free,
    update(place, near, y, passed) {
      tell(place);
      if (!near) { free(); return false; }
      if (!group) { group = new Group(); body.add(group); draw(group, buttons); const made = group; if (!budget.swaps) animate(page, 0.4, (k) => fade(made, k)); }
      group.position.y = -y;
      return buttons.map((button) => press(page, button, passed)).some(Boolean);
    },
  };
}
