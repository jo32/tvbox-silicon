import { resolve } from "node:path";
import { defineConfig } from "vite";

// The live preview of a shared layout (src/layouts/preview.ts), as one classic script: the frame it runs in has an origin of its own,
// where a module would need to be allowed across origins. Goes into the site's build, after it.
export default defineConfig({
  publicDir: false,
  resolve: { alias: { "threert/materials": resolve(import.meta.dirname, "src/layouts/materials.ts") } },
  build: {
    outDir: "dist/client/share", emptyOutDir: false, target: "es2022",
    lib: { entry: resolve(import.meta.dirname, "src/layouts/preview.ts"), formats: ["iife"], name: "LayoutPreview", fileName: () => "layout.js" },
  },
});
