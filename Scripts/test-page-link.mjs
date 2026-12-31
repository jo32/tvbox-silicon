// Tests how a layout project's files are joined for ThreeRT (website/src/pages/link.ts) and how its pages scroll (scroll.ts): node Scripts/test-page-link.mjs
import assert from "node:assert/strict";
import { allow, budget, link, resolve, translate } from "../website/src/pages/link.ts";
import { Scroll } from "../website/src/pages/scroll.ts";

const THREE = { Mesh: class Mesh {} }, own = { three: THREE };
const run = (files, entry = "main.js") => { allow(true); return link(files, entry, own, console); };
const fails = (files, words) => assert.throws(() => run(files), (problem) => { assert.match(problem.message, words); return true; });

// Every way to bring in and give out.
const all = run({
  "main.js": `import * as THREE from "three"; import look, { gap as space, size } from "./shared/look.js";
import facts from "./facts.json";
export { size as large } from "./shared/look.js";
export * from "./shared/more.js";
export * as more from "./shared/more.js";
export const [a, { b, ...rest }] = [1, { b: 2, c: 3 }], name = "x";
export let count = 0;
export function add() { count++; }
export default ({ n }) => n + space + size + look() + facts.three
const mesh = new THREE.Mesh();
export { mesh as "a mesh" };`,
  "shared/look.js": `import { one } from "../one.js"; export const gap = 10, size = one * 100; export default function () { return 1000; }`,
  "shared/more.js": `export class Card {} export const later = () => soon; const soon = 5; export default 1;`,
  "one.js": `export const one = 1;`, "facts.json": `{"three": 3}`,
});
assert.equal(all.default({ n: 1 }), 1 + 10 + 100 + 1000 + 3);
assert.deepEqual([all.a, all.b, all.rest, all.name, all.large, all.later(), all.more.default], [1, 2, { c: 3 }, "x", 100, 5, 1]);
all.add(); assert.equal(all.count, 1, "what a module gives out follows it");
assert.ok(all["a mesh"] instanceof THREE.Mesh && new all.Card());
// An anonymous class, a call and a named function as the default.
assert.equal(run({ "main.js": `export default class { x = 4 }` }).default.prototype.constructor.length, 0);
assert.equal(run({ "main.js": `const f = () => 7; export default f();` }).default, 7);
assert.equal(run({ "main.js": `export default function page() { return page.name; }` }).default(), "page");
// A file is run once, however many ask for it.
globalThis.runs = 0;
assert.equal(run({ "main.js": `import { n } from "./a.js"; import { m } from "./b.js"; export default n === m;`, "a.js": `export { n } from "./c.js";`, "b.js": `export { n as m } from "./c.js";`, "c.js": `export const n = {};` }).default, true);

// Loops: counted, whatever their shape, and still right.
assert.equal(run({ "main.js": `let n = 0; for (let i = 0; i < 5; i++) for (const k of [1, 2]) if (k) n += k; else n = 0; do n++; while (n < 20); outer: for (;;) { while (true) break outer; } export default n;` }).default, 20);
fails({ "main.js": `for (;;);` }, /Too many loop steps while starting/);
fails({ "main.js": `while (true) {}` }, /Too many loop steps/);
allow(); const page = run({ "main.js": `export default () => { while (true) {} };` }).default; allow();
assert.throws(page, /in one frame/); assert.equal(budget.n, 0, "the next frame starts anew");

// What isn't there, said so that it can be mended.
fails({ "main.js": `import { x } from "./no.js";` }, /main\.js: there is no file no\.js/);
fails({ "main.js": `import { x } from "./a.js";`, "a.js": `` }, /"\.\/a\.js" has no export x/);
fails({ "main.js": `import x from "lodash";` }, /isn't there/);
fails({ "main.js": `import "../up.js";` }, /outside the project/);
fails({ "main.js": `import "./a.js";`, "a.js": `import "./main.js";` }, /circle/);
fails({ "main.js": `import("./a.js");` }, /import\(\) isn't there/);
fails({ "main.js": `const = 1;` }, /main\.js: Unexpected token \(1:6\)/);
fails({ "main.js": `import "./__proto__";` }, /there is no file/);
// Hidden names.
for (const name of ["fetch", "globalThis", "window", "Function", "__androidPost"]) assert.equal(run({ "main.js": `export default typeof ${name};` }).default, "undefined", name);
assert.equal(run({ "main.js": `export default (function () { return this; })();` }).default, undefined);

assert.equal(resolve("./b.js", "pages/a.js"), "pages/b.js"); assert.equal(resolve("../b.js", "pages/a.js"), "b.js");
// A mistake is on the line it was written on.
assert.equal(translate("x.js", `import {\n a,\n b\n} from "three";\nboom();`).body.split("\n")[4], "boom();");

// A flick of `speed` points a second, let go at `at`: how far past the ends the page then goes, and where it comes to rest.
function flick(speed, at, more = {}) {
  const page = Object.assign(new Scroll({ still: () => false, height: () => 900, wake() {} }), { max: 3000, at }, more);
  page.hold(1000);
  for (let i = 1; i <= 8; i++) page.drag((-speed * 8) / 1000, 1000 + i * 8);
  page.let();
  let past = 0, steps = 0;
  while (page.run(1 / 120)) { past = Math.max(past, -page.at, page.at - page.max); assert.ok(++steps < 1200, "never rests"); }
  return { past, at: page.at };
}
for (const speed of [2500, 5000, 9000]) {
  // The end shows a short bounce, never an empty page.
  for (const [way, at, end] of [[1, 2200, 3000], [-1, 800, 0]]) { const { past, at: rest } = flick(speed * way, at); assert.ok(past > 5 && past < 130, `${speed}: ${past}`); assert.equal(Math.round(rest), end); }
  // Nor does a row leave the screen.
  const row = flick(speed, 2200, { step: 142, far: 12 }); assert.ok(row.past < 130, `row ${speed}: ${row.past}`); assert.equal(Math.round(row.at), 3000);
}
{ const { at } = flick(2000, 0); assert.ok(at > 700 && at < 1300, `${at}`); }
console.log("page link and scroll: all right");
