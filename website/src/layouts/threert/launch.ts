// @ts-nocheck
// ThreeRT 61c9f4232a, android/runtime/launch.ts, as it is there (MIT, see LICENSE). Scripts/build-apple-threert.sh has the same version.
// Each host bundle captures this before the first publisher module runs.
// Keep asynchronous callbacks independent of the page's own window.__boot.
export const sessionBoot = (globalThis as any).__boot;
