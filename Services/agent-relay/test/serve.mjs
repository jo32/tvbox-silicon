// The Worker in Miniflare with a stand-in for yingxia-accounts, which knows the sessions "good-session-aaaaaaaa" and
// "good-session-bbbbbbbb". Run by itself it stays up, for AgentRelayTests: node test/serve.mjs 8796
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";
import { existsSync } from "node:fs";
import { dirname, join } from "node:path";

// The nearest folder above with website/node_modules (a git worktree under build/ has none of its own).
const here = dirname(fileURLToPath(import.meta.url));
let root = here;
while (!existsSync(join(root, "website/node_modules/miniflare")) && dirname(root) !== root) root = dirname(root);
const require = createRequire(join(root, "website/package.json"));
const { Miniflare, convertV4MiniflareOptions } = require("miniflare"), { build } = require("esbuild");

export async function serve(port = 0) {
  const { outputFiles } = await build({ entryPoints: [join(here, "../src/index.ts")], bundle: true, format: "esm", write: false });
  const mf = new Miniflare(convertV4MiniflareOptions({
    host: "127.0.0.1", port,
    workers: [
      { name: "agents", modules: [{ type: "ESModule", path: "agents.mjs", contents: outputFiles[0].text }], compatibilityDate: "2026-01-01",
        durableObjects: { HUB: { className: "AgentHub", useSQLite: true } },
        ratelimits: { ASK_LIMITER: { namespace_id: "1", simple: { limit: 240, period: 60 } }, CONNECT_LIMITER: { namespace_id: "2", simple: { limit: 30, period: 60 } } },
        serviceBindings: { ACCOUNTS: "accounts" } },
      { name: "accounts", compatibilityDate: "2026-01-01", modules: [{ type: "ESModule", path: "accounts.mjs", contents: `export default { fetch(request) {
          const token = request.headers.get("authorization");
          if (token === "Bearer broken-accounts-server") return new Response("", { status: 500 });
          const id = { "Bearer good-session-aaaaaaaa": "u_a", "Bearer good-session-bbbbbbbb": "u_b" }[token];
          return id ? Response.json({ id }) : Response.json({ error: "signed_out" }, { status: 401 });
        } }` }] },
    ],
  }));
  return { mf, url: await mf.ready };
}

if (process.argv[1] === fileURLToPath(import.meta.url)) console.log(String((await serve(Number(process.argv[2] ?? 8796))).url));
