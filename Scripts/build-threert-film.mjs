// Bundles 3D scenes for ThreeRT (Scripts/build-apple-threert.sh): node build-threert-film.mjs <ThreeRT> <out.js> [store]
// The yearly recap's, or with `store` the store's.
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";

const [threert, outfile] = process.argv.slice(2, 4).map((path) => resolve(path)), film = resolve(import.meta.dirname, "../website/src", process.argv[4] ?? "recap");
const { build } = await import(pathToFileURL(resolve(threert, "node_modules/esbuild/lib/main.js")));
const { threeGlobals } = await import(pathToFileURL(resolve(threert, "cli/src/bundle.ts")));
await build({
  entryPoints: [resolve(film, "native.ts")], outfile, bundle: true, minify: true, keepNames: true, format: "iife", target: "es2022", logLevel: "warning", legalComments: "none", loader: { ".webp": "dataurl" },
  plugins: [{
    name: "recap",
    setup(b) {
      b.onResolve({ filter: /^\.\/veil$/ }, () => ({ path: resolve(film, "veil.native.ts") }));
      b.onResolve({ filter: /^threert\/materials$/ }, () => ({ path: resolve(threert, "android/runtime/materials.ts") }));
    },
  }, threeGlobals()],
});
