// The store's wishes, end to end: this Worker in `wrangler dev`. One wish per install and thing; taking it back removes it;
// anything else is refused.
//   node Services/error-reports/test/wishes.mjs      (from the repo root)
//   WRANGLER=<path>
import { spawn, execFileSync } from "node:child_process";
import { existsSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

const ER = resolve(import.meta.dirname, ".."), ROOT = resolve(ER, "../.."), PORT = 19970;
const W = [process.env.WRANGLER, `${ROOT}/website/node_modules/.bin/wrangler`, `${ROOT}/../../website/node_modules/.bin/wrangler`].find((path) => path && existsSync(path));
const STATE = mkdtempSync(join(tmpdir(), "wishes-"));
let failed = 0;
const check = (ok, what, extra = "") => { console.log(`${ok ? "ok  " : "FAIL"} ${what} ${ok ? "" : extra}`); if (!ok) failed++; };
const d1 = (args) => execFileSync(W, ["d1", "execute", "yingxia-reports", "-c", `${ER}/wrangler.jsonc`, "--local", "--persist-to", STATE, ...args], { stdio: "pipe" }).toString();
const rows = () => JSON.parse(d1(["--json", "--command", "SELECT item, install, platform FROM wishes ORDER BY item, install"]))[0].results;
// As the live database gets it: the migration, on a schema without it.
d1(["--file", `${ER}/migrations/0006-wishes.sql`]);
d1(["--file", `${ER}/schema.sql`]);

const dev = spawn(W, ["dev", "--local", "-c", `${ER}/wrangler.jsonc`, "--port", String(PORT), "--ip", "127.0.0.1", "--persist-to", STATE], { stdio: "ignore" });
for (let i = 0; i < 80; i++) { try { await fetch(`http://127.0.0.1:${PORT}/`); break; } catch {} await new Promise((r) => setTimeout(r, 500)); }
const ME = "AAAAAAAA-0000-0000-0000-00000000000A", OTHER = "AAAAAAAA-0000-0000-0000-00000000000B";
let ip = 0;
const post = async (body) => (await fetch(`http://127.0.0.1:${PORT}/v1/wishes`, { method: "POST", headers: { "content-type": "application/json", "cf-connecting-ip": `10.0.0.${++ip}` }, body: JSON.stringify(body) })).status;
try {
  check(await post({ install: ME, platform: "ios", item: "shirt", wanted: true }) === 204, "a wish is taken");
  check(await post({ install: ME, platform: "ios", item: "shirt", wanted: true }) === 204, "and again");
  check(await post({ install: ME, platform: "ios", item: "bundle", wanted: true }) === 204, "another thing");
  check(await post({ install: OTHER, platform: "tvos", item: "shirt", wanted: true }) === 204, "another install");
  check(rows().length === 3, "each install counts once a thing", JSON.stringify(rows()));
  check(await post({ install: ME, platform: "ios", item: "shirt", wanted: false }) === 204, "a wish is taken back");
  check(JSON.stringify(rows().map((r) => `${r.item} ${r.install.at(-1)}`)) === '["bundle A","shirt B"]', "only that one", JSON.stringify(rows()));
  for (const [bad, why] of [[{ item: "pro" }, "something that is on sale"], [{ install: "me" }, "no install"], [{ platform: "web" }, "another platform"], [{ wanted: "yes" }, "no answer"]])
    check(await post({ install: ME, platform: "ios", item: "shirt", wanted: true, ...bad }) === 400, `${why} is refused`);
  check(rows().length === 2, "nothing of that was kept");
} finally { dev.kill(); rmSync(STATE, { recursive: true, force: true }); }
console.log(failed ? `${failed} FAILED` : "ALL OK");
process.exit(failed ? 1 : 0);
