import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

// src/client-auth.ts is copied into each Worker that checks the app's signature; they must stay the same.
test("every Worker's copy of client-auth.ts is the same", () => {
  const here = readFileSync(new URL("../src/client-auth.ts", import.meta.url), "utf8");
  for (const other of ["../../error-reports/src/client-auth.ts", "../../apple-music/src/client-auth.ts"]) {
    assert.equal(readFileSync(new URL(other, import.meta.url), "utf8"), here, other);
  }
});
