import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { after, before, test } from "node:test";
import { serve } from "./serve.mjs";

let mf: any, base: URL;
before(async () => { ({ mf, url: base } = await serve()); });
after(() => mf.dispose());

const SECRET = "s".repeat(43);
const addressOf = (secret: string) => createHash("sha256").update(secret).digest().subarray(0, 16).toString("base64url");
const connect = (secret = SECRET, token: string | null = "good-session-aaaaaaaa") =>
  mf.dispatchFetch(new URL("/v1/connect", base), { headers: { upgrade: "websocket", "x-relay-secret": secret, ...(token ? { authorization: `Bearer ${token}` } : {}) } });
const ask = (body = "{}", { secret = SECRET, headers = { authorization: "Bearer k" } as Record<string, string> } = {}) =>
  mf.dispatchFetch(new URL(`/${addressOf(secret)}/mcp`, base), { method: "POST", headers, body });

/// The app's end: answers each question with `answer`.
async function app(answer: (asked: any) => object | undefined, secret = SECRET) {
  const { status, webSocket } = await connect(secret);
  assert.equal(status, 101);
  webSocket.accept();
  webSocket.addEventListener("message", ({ data }: { data: string }) => {
    if (data === "pong") return;
    const asked = JSON.parse(data), back = answer(asked);
    if (back) webSocket.send(JSON.stringify({ id: asked.id, status: 200, headers: {}, body: "", ...back }));
  });
  return webSocket;
}

test("an app has to be signed in", async () => {
  assert.equal((await connect(SECRET, null)).status, 401);
  assert.equal((await connect(SECRET, "someone-elses-session")).status, 401);
  // Not the same as signed out: the app tries again.
  assert.equal((await connect(SECRET, "broken-accounts-server")).status, 503);
  assert.equal((await connect("short")).status, 400);
  assert.equal((await mf.dispatchFetch(new URL("/v1/connect", base))).status, 426);
});

test("questions go down and answers come back", async () => {
  const socket = await app(({ headers, body }) => ({
    headers: { "Content-Type": "application/json", "X-Signed": "mark", "Set-Cookie": "no=1" }, body: JSON.stringify({ headers, body }) }));
  const answer = await ask('{"q":"庆余年"}', { headers: { authorization: "Bearer k", "mcp-method": "tools/list", cookie: "a=b", "x-other": "1" } });
  assert.equal(answer.status, 200);
  assert.equal(answer.headers.get("x-signed"), "mark");
  assert.equal(answer.headers.get("set-cookie"), null);
  const { headers, body } = await answer.json() as any;
  assert.equal(body, '{"q":"庆余年"}');
  assert.equal(headers.authorization, "Bearer k");
  assert.equal(headers["mcp-method"], "tools/list");
  assert.ok(!("cookie" in headers) && !("x-other" in headers));
  socket.close();
});

test("answers find their own questions, in any order", async () => {
  const held: any[] = [];
  const socket = await app((asked) => { held.push(asked); if (held.length === 2) for (const one of held.reverse()) socket.send(JSON.stringify({ id: one.id, status: 200, headers: {}, body: one.body })); return undefined; });
  const [first, second] = await Promise.all([ask('"one"'), ask('"two"')]);
  assert.equal(await first.text(), '"one"');
  assert.equal(await second.text(), '"two"');
  socket.close();
});

test("without the app there is an answer at once", async () => {
  const nobody = await ask("{}", { secret: "n".repeat(43) });
  assert.equal(nobody.status, 503);
  assert.match((await nobody.json() as any).error.message, /isn't connected/);
  const socket = await app(() => { socket.close(); return undefined; });
  assert.equal((await ask()).status, 502);
  assert.equal((await ask()).status, 503);
});

test("a new connection takes the old one's place", async () => {
  await app(() => ({ body: "old" }));
  const socket = await app(() => ({ body: "new" }));
  assert.equal(await (await ask()).text(), "new");
  socket.close();
});

test("what never reaches the app", async () => {
  let asked = 0;
  const socket = await app(() => { asked += 1; return {}; });
  assert.equal((await ask("{}", { headers: {} })).status, 401);
  assert.equal((await mf.dispatchFetch(new URL(`/${addressOf(SECRET)}/mcp`, base), { headers: { authorization: "Bearer k" } })).status, 405);
  assert.equal((await mf.dispatchFetch(new URL(`/${addressOf(SECRET)}/other`, base), { method: "POST" })).status, 404);
  assert.equal((await ask("x".repeat((1 << 20) + 1))).status, 413);
  assert.equal(asked, 0);
  // The app's keep-alive is answered.
  const pong = new Promise((resolve) => socket.addEventListener("message", ({ data }: { data: string }) => resolve(data)));
  socket.send("ping");
  assert.equal(await pong, "pong");
  socket.close();
});
