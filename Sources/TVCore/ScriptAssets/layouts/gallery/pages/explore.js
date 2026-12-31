import { Color } from "three";
import { poster, ranked, story, wide } from "../shared/cards.js";
import { column, row } from "../shared/column.js";
import { rated } from "../shared/draw.js";
import { hero } from "../shared/hero.js";
import { colors } from "../shared/look.js";
import { facts, words as translate } from "../shared/words.js";

// Explore: the featured titles large on top, then a row for every list. How the rows look, in turn:
const ROWS = [ranked, poster, wide, poster, story];

export default (page) => {
  const list = column(page);
  let paint;

  function data() {
    const { lists = [] } = page.data, style = `${page.dark}|${page.width}|${page.height}|${page.safe.top}`;
    paint = colors(page);
    page.scene.background = new Color(paint.back);
    const [top, ...rest] = lists[0]?.id === "featured" ? lists : [null, ...lists];
    list.set([
      { key: `hero|${style}|${top?.items.map(({ id }) => id)}`, make: (body) => hero(page, body, (top?.items ?? []).slice(0, 10), { write: (item, words, at) => featured(page, item, words, at) }) },
      ...rest.map(({ id, title, items }, i) => ({
        key: `${id}|${style}|${i}|${items.map((item) => item.id)}`,
        make: (body) => row(page, body, {
          key: id, title, items, ...ROWS[i % ROWS.length](page), label: (item) => [item.name, facts(item, translate(page)), item.rating?.toFixed(1)].filter(Boolean).join(", "),
          more: (turn) => page.fetch("explore.list", { list: id, page: turn }).then((answer) => answer.items),
        }),
      })),
    ]);
  }
  data();
  return { data, resize: data, update: list.update };
};

// A title's name, what it is and what it is about, over its picture.
function featured(page, item, words, at) {
  const paint = colors(page), say = translate(page), rest = facts(item, say);
  at.button(say.details, () => page.open(item));
  if (item.overview) at.over(page.text(item.overview, { size: 14, weight: 400, color: paint.soft, width: at.room, lines: 3 }));
  at.y -= 18; rated(page, words, item, rest, at.left, at.y, at.room, paint.ink, 14); at.y -= 8;
  at.over(page.text(item.name, { size: 34, weight: 800, color: paint.ink, width: at.room, lines: 2 }));
}
