// Add Details and Your Feedback, end to end: this Worker in `wrangler dev` with a stand-in for GitHub (no accounts Worker:
// everyone is free). An issue's key is given only to the app that sent it; only that key adds a comment; the comment
// is cleaned and marked; replies and details come back apart; the caps hold.
//   node Services/error-reports/test/feedback-details.mjs      (from the repo root)
//   WRANGLER=<path>
import { createServer } from "node:http";
import { spawn, execFileSync } from "node:child_process";
import { existsSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

const ER = resolve(import.meta.dirname, "..");
const ROOT = resolve(ER, "../..");
const W = [process.env.WRANGLER, `${ROOT}/website/node_modules/.bin/wrangler`, `${ROOT}/../../website/node_modules/.bin/wrangler`]
  .find((path) => path && existsSync(path));
const STATE = mkdtempSync(join(tmpdir(), "feedback-details-"));
const [PORT, GH] = [19960, 19961];
let failed = 0;
const check = (ok, what, extra = "") => { console.log(`${ok ? "ok  " : "FAIL"} ${what} ${ok ? "" : extra}`); if (!ok) failed++; };

// The stand-in: issues (number -> labels, state) and their comments.
const issues = new Map([[700, { labels: ["feedback"], state: "open" }]]);
let posted = null;
const comments = new Map();
let commentID = 1;
const gh = createServer((req, res) => {
  let data = ""; req.on("data", (c) => (data += c)); req.on("end", () => {
    const path = req.url.split("?")[0];
    if (req.method === "POST" && path.endsWith("/issues")) {
      const body = posted = JSON.parse(data);
      const number = 9000 + issues.size;
      issues.set(number, { labels: body.labels, state: "open" });
      res.statusCode = 201; return res.end(JSON.stringify({ number, html_url: `https://example/${number}` }));
    }
    let match = /\/issues\/(\d+)\/comments$/.exec(path);
    if (match) {
      const number = Number(match[1]);
      if (!issues.has(number)) { res.statusCode = 404; return res.end("{}"); }
      const list = comments.get(number) ?? [];
      if (req.method === "POST") {
        const comment = { id: commentID++, body: JSON.parse(data).body, author_association: "OWNER", created_at: new Date().toISOString(), html_url: `https://example/${number}#c` };
        comments.set(number, [...list, comment]);
        res.statusCode = 201; return res.end(JSON.stringify(comment));
      }
      return res.end(JSON.stringify(list));
    }
    match = /\/issues\/(\d+)$/.exec(path);
    if (match) {
      const found = issues.get(Number(match[1]));
      if (!found) { res.statusCode = 404; return res.end("{}"); }
      return res.end(JSON.stringify({ number: Number(match[1]), state: found.state, labels: found.labels.map((name) => ({ name })) }));
    }
    res.end("[]");
  });
}).listen(GH);

if (existsSync(`${ER}/.dev.vars`)) throw new Error(`${ER}/.dev.vars exists: this test writes its own and deletes it after`);
writeFileSync(`${ER}/.dev.vars`, `GITHUB_TOKEN=t\nGITHUB_API=http://127.0.0.1:${GH}\n`);
process.on("exit", () => rmSync(`${ER}/.dev.vars`, { force: true }));
const d1 = (args) => execFileSync(W, ["d1", "execute", "yingxia-reports", "-c", `${ER}/wrangler.jsonc`, "--local", "--persist-to", STATE, ...args], { stdio: "pipe" });
d1(["--file", `${ER}/schema.sql`]);
const t = Math.floor(Date.now() / 1000);
const ME = "AAAAAAAA-0000-0000-0000-00000000000A", OTHER = "AAAAAAAA-0000-0000-0000-00000000000B";
// An upload of mine and one of someone else's, neither sent yet.
const [PIC, THEIRS] = ["11111111-1111-4111-8111-111111111111", "22222222-2222-4222-8222-222222222222"];
d1(["--command", `INSERT INTO uploads (id, received, install, kind, type, size, key) VALUES ('${PIC}', ${t}, '${ME}', 'image', 'image/png', 10, 'yingxia/feedback/${PIC}.png'), ('${THEIRS}', ${t}, '${OTHER}', 'image', 'image/png', 10, 'yingxia/feedback/${THEIRS}.png');`]);

const dev = spawn(W, ["dev", "--local", "-c", `${ER}/wrangler.jsonc`, "--port", String(PORT), "--ip", "127.0.0.1", "--persist-to", STATE], { stdio: ["ignore", "pipe", "pipe"] });
let log = ""; dev.stdout.on("data", (c) => (log += c)); dev.stderr.on("data", (c) => (log += c));
const stop = () => { dev.kill(); gh.close(); rmSync(`${ER}/.dev.vars`, { force: true }); rmSync(STATE, { recursive: true, force: true }); };
for (let i = 0; i < 80; i++) { try { await fetch(`http://127.0.0.1:${PORT}/`); break; } catch {} await new Promise((r) => setTimeout(r, 500)); }

let ip = 0;
const post = (path, body) => fetch(`http://127.0.0.1:${PORT}${path}`, {
  method: "POST", headers: { "content-type": "application/json", "cf-connecting-ip": `10.0.${Math.floor(ip / 250)}.${(ip++ % 250) + 1}` }, body: JSON.stringify(body),
});
const send = (install, message) => post("/v1/feedback", { install, platform: "ios", kind: "idea", message, app: "1.8", build: "95", os: "26", model: "iPhone", lang: "en" });
const add = (issue, key, message, extra = {}) => post("/v1/feedback/details", { install: ME, issue, key, message, ...extra });
const status = async (numbers) => (await (await fetch(`http://127.0.0.1:${PORT}/v1/feedback/replies?issues=${numbers}`, { headers: { "cf-connecting-ip": `10.9.0.${++ip % 250}` } })).json()).issues;

try {
  let r = await send(ME, "An idea\nwith details");
  check(r.status === 201, "feedback still posts", r.status);
  const mine = await r.json();
  check(/^[0-9a-f]{64}$/.test(mine.key ?? "") && mine.number === 9001, "the sender gets the issue's key", JSON.stringify(mine));
  r = await send(OTHER, "Someone else's idea\n\nSubscriptions:\n- Mine: https://sub.example\n  - failed: HTTP 401\n\nat line 2\n- https://two.example (off)\n- and 3 more\n\nRecently played:\n- A film");
  check(posted.body.startsWith("Someone else's idea\n\nSubscriptions: 5 links\n\nRecently played:\n- A film\n") && !/example|401|line 2/.test(posted.body), "the public issue only counts the subscriptions", posted.body);
  const list = d1(["--json", "--command", "SELECT issue, list FROM feedback_subscriptions"]).toString();
  check(list.includes("9002") && list.includes("https://sub.example") && list.includes("HTTP 401") && !list.includes("A film"), "the developer's copy has the list", list);
  const theirs = await r.json();
  check(theirs.key && theirs.key !== mine.key, "each issue has its own key");
  const stored = d1(["--json", "--command", "SELECT hash FROM feedback_keys WHERE issue = 9001"]).toString();
  check(!stored.includes(mine.key) && /[0-9a-f]{64}/.test(stored), "only the key's hash is stored", stored);

  r = await add(9001, theirs.key, "not mine");
  check(r.status === 403, "another issue's key is refused", r.status);
  r = await add(9001, "0".repeat(64), "guessing");
  check(r.status === 403, "a wrong key is refused", r.status);
  r = await add(700, mine.key, "an issue from before keys");
  check(r.status === 403, "an issue with no key can't be added to", r.status);
  r = await add(9001, mine.key, "   ");
  check(r.status === 400, "an empty message is refused", r.status);
  r = await add(9001, mine.key.toUpperCase(), "upper");
  check(r.status === 400, "a malformed key is refused", r.status);
  check(!comments.has(9001), "nothing was posted so far");

  r = await add(9001, mine.key, "More: @jo32 see <!-- hidden --> this", { attachments: [THEIRS] });
  check(r.status === 400, "someone else's upload is refused", r.status);
  // The video goes up as the app sends one.
  r = await fetch(`http://127.0.0.1:${PORT}/v1/feedback/uploads?install=${ME}&kind=video`, { method: "POST", headers: { "content-type": "video/mp4", "cf-connecting-ip": "10.8.0.1" }, body: new Uint8Array(300 * 1024) });
  check(r.status === 201, "a video uploads", r.status);
  const VIDEO = (await r.json()).id;
  r = await add(9001, mine.key, "More", { attachments: [VIDEO] });
  check(r.status === 201, "a video is added too (#8800)", r.status);
  check((comments.get(9001)?.[0]?.body ?? "").includes(`🎬 [Video 1](https://download.getmegaportal.com/yingxia/feedback/${VIDEO}.mp4) (0.3 MB)`), "the video is linked", comments.get(9001)?.[0]?.body);
  r = await add(9001, mine.key, "More: @jo32 see <!-- hidden --> this", { attachments: [PIC] });
  check(r.status === 201, "the sender's key adds a comment", r.status);
  const body = comments.get(9001)?.[1]?.body ?? "";
  check(body.startsWith("<!-- yingxia:details -->\n"), "the comment is marked", body);
  check(body.includes("@\u200bjo32") && !body.includes(" @jo32"), "@names don't notify", body);
  check(body.includes("&lt;!-- hidden") && body.split("<!--").length === 2, "an HTML comment can't hide the rest", body);
  check(body.includes(`![Picture 1](https://download.getmegaportal.com/yingxia/feedback/${PIC}.png)`), "the picture shows", body);
  const taken = d1(["--json", "--command", `SELECT issue FROM uploads WHERE id = '${PIC}'`]).toString();
  check(taken.includes("9001"), "the upload now belongs to the issue", taken);
  r = await add(9001, mine.key, "again", { attachments: [PIC] });
  check(r.status === 400, "an upload can't go twice", r.status);

  // The developer replies and labels it fixed.
  comments.get(9001).push({ id: commentID++, body: "Thanks, fixed.\n\n---\n\n谢谢，已修复。", author_association: "OWNER", created_at: new Date().toISOString() });
  comments.get(9001).push({ id: commentID++, body: "me too", author_association: "NONE", created_at: new Date().toISOString() });
  issues.get(9001).labels.push("fixed");
  let found = (await status("9001,700")).find((issue) => issue.number === 9001);
  check(found?.replies?.length === 1 && found.replies[0].text.startsWith("Thanks, fixed.") && found.replies[0].text.includes("已修复"), "replies: only the developer's, bilingual as posted", JSON.stringify(found));
  check(found?.details?.length === 2 && found.details[1].text.startsWith("More: @\u200bjo32 see") && !found.details[1].text.includes("<sub>"), "details: what the sender added, without the mark and footnote", JSON.stringify(found?.details));
  check(found?.state === "open" && found?.resolution === "fixed", "state stays one of the old three; resolution says fixed", JSON.stringify(found));
  issues.get(700).labels.push("adopted"); issues.get(700).state = "closed";

  // Caps: 5 a day per issue (two went up above).
  let refused = null;
  for (let i = 0; i < 10 && !refused; i++) {
    r = await add(9001, mine.key, `detail ${i}`);
    if (r.status !== 201) refused = { i, status: r.status, body: await r.json().catch(() => null) };
  }
  check(refused?.i === 3 && refused.status === 429 && refused.body?.limit === "issue" && refused.body?.max === 5, "the 6th detail on one issue in a day is refused", JSON.stringify(refused));
  d1(["--command", `DELETE FROM feedback_details; INSERT INTO feedback_details (received, install, issue, comment) VALUES ${Array.from({ length: 10 }, (_, i) => `(${t - 60}, '${ME}', ${800 + i}, ${i})`).join(", ")};`]);
  r = await add(9001, mine.key, "over my own cap");
  check(r.status === 429 && (await r.json()).limit === "install", "the 11th detail from one install in a day is refused", r.status);
  // An issue that was deleted.
  d1(["--command", "DELETE FROM feedback_details"]);
  issues.delete(9002);
  r = await post("/v1/feedback/details", { install: OTHER, issue: 9002, key: theirs.key, message: "gone?" });
  check(r.status === 410, "a deleted issue answers 410", r.status);
  // A route old apps never call is all that's new: an old app's request shape still posts.
  r = await send(ME, "old app, no key field read");
  check(r.status === 201, "an old app's feedback still posts", r.status);
} catch (problem) {
  failed++;
  console.log(`FAIL threw ${problem?.stack ?? problem}`);
} finally {
  stop();
  if (failed) console.log(log.slice(-3000));
  console.log(failed ? `${failed} FAILED` : "all passed");
  process.exit(failed ? 1 : 0);
}
