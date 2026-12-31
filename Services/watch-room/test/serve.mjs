// The Worker in Miniflare with a stand-in for yingxia-accounts: any session "viewer-<name>-…" is signed in as <name>.
// Run by itself it stays up, for the app's tests and for trying rooms with several simulators:
//   node test/serve.mjs 8797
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
      { name: "watch", modules: [{ type: "ESModule", path: "watch.mjs", contents: outputFiles[0].text }], compatibilityDate: "2026-01-01",
        durableObjects: { ROOMS: { className: "WatchRoom", useSQLite: true } },
        ratelimits: { CREATE_LIMITER: { namespace_id: "1", simple: { limit: 200, period: 60 } }, JOIN_LIMITER: { namespace_id: "2", simple: { limit: 600, period: 60 } } },
        serviceBindings: { ACCOUNTS: "accounts" } },
      { name: "accounts", compatibilityDate: "2026-01-01", modules: [{ type: "ESModule", path: "accounts.mjs", contents: `export default { fetch(request) {
          const name = /^Bearer viewer-([^-]+)-/.exec(request.headers.get("authorization") ?? "")?.[1];
          return name ? Response.json({ id: "u_" + name, name: decodeURIComponent(name), social: {} }) : Response.json({ error: "signed_out" }, { status: 401 });
        } }` }] },
    ],
  }));
  return { mf, url: await mf.ready };
}

if (process.argv[1] === fileURLToPath(import.meta.url)) console.log(String((await serve(Number(process.argv[2] ?? 8797))).url));
