// Pro members' feedback, end to end: this Worker and the accounts Worker in one `wrangler dev` (the ACCOUNTS service
// binding), with a stand-in for GitHub. Needs a checkout of the private accounts repo with its npm packages.
//   node Services/error-reports/test/pro-feedback.mjs      (from the repo root)
//   ACCOUNTS_DIR=<accounts checkout, default build/yingxia-accounts>  WRANGLER=<path>  NO_ACCOUNTS=1 (without it)
import { createServer } from "node:http";
import { spawn, execFileSync } from "node:child_process";
import { existsSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

const ER = resolve(import.meta.dirname, "..");
const ROOT = resolve(ER, "../..");
// A worktree under build/ has no website/node_modules of its own: the main checkout's then.
const W = [process.env.WRANGLER, `${ROOT}/website/node_modules/.bin/wrangler`, `${ROOT}/../../website/node_modules/.bin/wrangler`]
  .find((path) => path && existsSync(path));
const AC = resolve(ROOT, process.env.ACCOUNTS_DIR ?? "build/yingxia-accounts");
const STATE = mkdtempSync(join(tmpdir(), "pro-feedback-"));
const [PORT, GH] = [19950, 19951];
let failed = 0;
const check = (ok, what, extra = "") => { console.log(`${ok ? "ok  " : "FAIL"} ${what} ${ok ? "" : extra}`); if (!ok) failed++; };

const posted = [];
// Issues the stand-in knows: number -> labels.
const known = new Map([[501, ["feedback"]], [502, ["feedback", "pro"]], [503, ["feedback"]]]);
const labeled = [];
const gh = createServer((req, res) => {
  let data = ""; req.on("data", (c) => (data += c)); req.on("end", () => {
    const path = req.url.split("?")[0];
    if (req.method === "POST" && path.endsWith("/issues")) {
      const body = JSON.parse(data); posted.push(body);
      const number = 9000 + posted.length;
      known.set(number, body.labels);
      res.statusCode = 201; return res.end(JSON.stringify({ number, html_url: `https://example/${number}` }));
    }
    let match = /\/issues\/(\d+)\/labels$/.exec(path);
    if (req.method === "POST" && match) {
      const number = Number(match[1]);
      labeled.push(number);
      known.set(number, [...new Set([...(known.get(number) ?? []), ...JSON.parse(data).labels])]);
      return res.end("[]");
    }
    match = /\/issues\/(\d+)$/.exec(path);
    if (match) {
      const labels = known.get(Number(match[1]));
      if (!labels) { res.statusCode = 404; return res.end("{}"); }
      return res.end(JSON.stringify({ number: Number(match[1]), state: "open", labels: labels.map((name) => ({ name })) }));
    }
    res.end("[]");
  });
}).listen(GH);

if (existsSync(`${ER}/.dev.vars`)) throw new Error(`${ER}/.dev.vars exists: this test writes its own and deletes it after`);
writeFileSync(`${ER}/.dev.vars`, `GITHUB_TOKEN=t\nGITHUB_API=http://127.0.0.1:${GH}\n`);
const d1 = (cfg, db, args) => execFileSync(W, ["d1", "execute", db, "-c", cfg, "--local", "--persist-to", STATE, ...args], { stdio: "pipe" });
d1(`${AC}/wrangler.jsonc`, "yingxia-accounts", ["--file", `${AC}/schema.sql`]);
d1(`${ER}/wrangler.jsonc`, "yingxia-reports", ["--file", `${ER}/schema.sql`]);
const t = Math.floor(Date.now() / 1000);
const PRO = "AAAAAAAA-0000-0000-0000-000000000001", LAPSED = "AAAAAAAA-0000-0000-0000-000000000002", FREE = "AAAAAAAA-0000-0000-0000-000000000003", ANON = "AAAAAAAA-0000-0000-0000-000000000004";
d1(`${AC}/wrangler.jsonc`, "yingxia-accounts", ["--command", `INSERT INTO users (id, created, name, pro_until) VALUES ('u_pro', ${t}, 'P', ${t + 86400}), ('u_lapsed', ${t}, 'L', ${t - 60}), ('u_free', ${t}, 'F', NULL);
INSERT INTO feedback_issues (issue, user_id, install, sent, status, pro) VALUES (501, 'u_pro', 'telegram', ${t - 9000}, 'open', 0), (502, 'u_pro', '${PRO}', ${t - 8000}, 'open', 1), (503, 'u_free', '${FREE}', ${t - 7000}, 'open', 0), (504, 'u_lapsed', '${LAPSED}', ${t - 6000}, 'open', 0);
INSERT INTO installs (install, user_id, platform, linked) VALUES ('${PRO}', 'u_pro', 'ios', ${t}), ('${LAPSED}', 'u_lapsed', 'ios', ${t}), ('${FREE}', 'u_free', 'ios', ${t});`]);
// Five messages and 30 uploads in the last day for each, so free installs are at their caps.
const rows = [PRO, LAPSED, FREE].flatMap((install) => [0, 1, 2, 3, 4].map((i) => `(${t - 3600 - i}, '${install}', 'ios', '1.8', ${100 + i})`));
const ups = [PRO, FREE].flatMap((install) => Array.from({ length: 30 }, (_, i) => `('${install.slice(-1)}-${i}', ${t - 3600}, '${install}', 'image', 'image/png', 10, 'k', 1)`));
d1(`${ER}/wrangler.jsonc`, "yingxia-reports", ["--command", `INSERT INTO feedback (received, install, platform, app, issue) VALUES ${rows.join(", ")}; INSERT INTO uploads (id, received, install, kind, type, size, key, issue) VALUES ${ups.join(", ")};`]);

const dev = spawn(W, ["dev", "--local", "-c", `${ER}/wrangler.jsonc`, ...(process.env.NO_ACCOUNTS ? [] : ["-c", `${AC}/wrangler.jsonc`]), "--port", String(PORT), "--ip", "127.0.0.1", "--persist-to", STATE, "--test-scheduled"], { stdio: ["ignore", "pipe", "pipe"] });
let log = ""; dev.stdout.on("data", (c) => (log += c)); dev.stderr.on("data", (c) => (log += c));
const stop = () => { dev.kill(); gh.close(); rmSync(`${ER}/.dev.vars`, { force: true }); rmSync(STATE, { recursive: true, force: true }); };
for (let i = 0; i < 80; i++) { try { await fetch(`http://127.0.0.1:${PORT}/`); break; } catch {} await new Promise((r) => setTimeout(r, 500)); }

let ip = 0;
const send = (install, message) => fetch(`http://127.0.0.1:${PORT}/v1/feedback`, {
  method: "POST", headers: { "content-type": "application/json", "cf-connecting-ip": `10.0.0.${++ip}` },
  body: JSON.stringify({ install, platform: "ios", kind: "bug", message, app: "1.8", build: "80", os: "26", model: "iPhone", lang: "en" }),
});
const upload = (install) => fetch(`http://127.0.0.1:${PORT}/v1/feedback/uploads?install=${install}&kind=image`, {
  method: "POST", headers: { "content-type": "image/png", "content-length": "4", "cf-connecting-ip": `10.0.1.${++ip}` }, body: new Uint8Array([1, 2, 3, 4]),
});

try {
  if (process.env.NO_ACCOUNTS) {
    // The accounts Worker isn't there: everyone is free, nothing breaks.
    let r = await send(PRO, "pro sixth, no accounts");
    check(r.status === 429, "no accounts Worker: Pro install falls back to free limits", r.status);
    r = await send(ANON, "anon, no accounts");
    check(r.status === 201 && !posted.at(-1)?.labels.includes("pro"), "no accounts Worker: feedback still posts", r.status);
    throw null;
  }
  let r = await send(PRO, "pro sixth message");
  check(r.status === 201, "Pro install: 6th message in a day is taken", r.status);
  check((await r.json()).pro === true, "the answer says pro, so the app tags it at once");
  check(JSON.stringify(posted.at(-1)?.labels) === '["feedback","bug","pro"]', "Pro issue has the pro label", JSON.stringify(posted.at(-1)?.labels));
  r = await send(FREE, "free sixth");
  check(r.status === 429 && (await r.json()).max === 5, "free install: 6th message refused (max 5)", r.status);
  r = await send(LAPSED, "lapsed sixth");
  check(r.status === 429, "lapsed Pro: treated as free", r.status);
  const before = posted.length;
  r = await send(ANON, "anon first");
  check(r.status === 201 && JSON.stringify(posted.at(-1)?.labels) === '["feedback","bug"]' && posted.length === before + 1, "signed-out install: no pro label", r.status);
  r = await upload(PRO);
  check(r.status === 201, "Pro install: 31st upload taken", r.status);
  r = await upload(FREE);
  check(r.status === 429, "free install: 31st upload refused", r.status);
  // Everyone cap: 300 messages today from others.
  d1(`${ER}/wrangler.jsonc`, "yingxia-reports", ["--command", `INSERT INTO feedback (received, install, platform, app, issue) VALUES ${Array.from({ length: 300 }, (_, i) => `(${t - 60}, 'BBBBBBBB-0000-0000-0000-${String(i).padStart(12, "0")}', 'ios', '1.8', ${1000 + i})`).join(", ")}`]);
  r = await send("CCCCCCCC-0000-0000-0000-000000000000", "someone over everyone cap");
  check(r.status === 429 && (await r.json()).limit === "everyone", "free install over the everyone cap: refused", r.status);
  r = await send(PRO, "pro over everyone cap");
  check(r.status === 201, "Pro install over the everyone cap: taken", r.status);
  // Your Feedback: the statuses carry the label.
  r = await fetch(`http://127.0.0.1:${PORT}/v1/feedback/replies?issues=9001,503`, { headers: { "cf-connecting-ip": "10.0.2.1" } });
  const replies = (await r.json()).issues;
  check(replies.find((issue) => issue.number === 9001)?.pro === true && replies.find((issue) => issue.number === 503)?.pro === false,
    "replies: pro for the labeled issue, false for the other", JSON.stringify(replies));
  // Every 15 minutes: the Pro member's earlier issues get the label; others' don't.
  r = await fetch(`http://127.0.0.1:${PORT}/cdn-cgi/handler/scheduled?cron=${encodeURIComponent("*/15 * * * *")}`);
  if (r.status === 404) r = await fetch(`http://127.0.0.1:${PORT}/__scheduled?cron=${encodeURIComponent("*/15 * * * *")}`);
  check(JSON.stringify(labeled) === "[501]", "cron labels the Pro member's unlabeled issue only (501, not 502/503/504)", JSON.stringify(labeled));
  const marked = JSON.parse(d1(`${AC}/wrangler.jsonc`, "yingxia-accounts", ["--json", "--command", "SELECT issue FROM feedback_issues WHERE pro = 1 ORDER BY issue"]).toString())[0].results.map((row) => row.issue);
  check(JSON.stringify(marked) === "[501,502]", "accounts marks it labeled", JSON.stringify(marked));
  labeled.length = 0;
  await fetch(`http://127.0.0.1:${PORT}/cdn-cgi/handler/scheduled?cron=${encodeURIComponent("*/15 * * * *")}`);
  check(labeled.length === 0, "next run: nothing left to label", JSON.stringify(labeled));
  r = await send(PRO.toLowerCase(), "pro lowercase id");
  check(r.status === 201 && posted.at(-1)?.labels.includes("pro"), "lowercase install ID still Pro", r.status);
} catch (problem) {
  if (problem !== null) throw problem;
} finally {
  stop();
  if (failed) console.log(log.slice(-3000));
  console.log(failed ? `${failed} FAILED` : "all passed");
  process.exit(failed ? 1 : 0);
}
