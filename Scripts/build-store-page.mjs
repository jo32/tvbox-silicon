// The store's stage for the Mac app as one page (Config/macOS/StoreStage.html), after a change in website/src/store. Needs
// the website's packages (npm ci in website): node Scripts/build-store-page.mjs
import { writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { join, resolve } from "node:path";

const root = resolve(import.meta.dirname, ".."), site = process.env.WEBSITE_MODULES ?? resolve(root, "website/node_modules");
const { build } = createRequire(import.meta.url)(join(site, "esbuild"));
const made = await build({ entryPoints: [resolve(root, "website/src/store/page.ts")], write: false, bundle: true, minify: true, format: "iife", target: "safari18", nodePaths: [site], loader: { ".webp": "dataurl" }, charset: "utf8", legalComments: "none", logLevel: "warning" });
// The script stands inside the page, so nothing in it may end the page's script.
const script = made.outputFiles[0].text.replaceAll("</script", "<\\/script");
const style = "html,body{margin:0;height:100%;overflow:hidden;background:transparent}canvas{display:block;cursor:grab;touch-action:none;-webkit-user-select:none}";
const page = `<!doctype html><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; connect-src data: blob:"><style>${style}</style><body><!-- three.js, MIT, https://threejs.org --><script>${script}</script>`;
writeFileSync(resolve(root, "Config/macOS/StoreStage.html"), page);
console.log(`${(page.length / 1e6).toFixed(1)} MB`);
