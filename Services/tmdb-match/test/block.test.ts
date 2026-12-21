import assert from "node:assert/strict";
import test from "node:test";
import { blockClient, blockedAgent } from "../src/block.ts";

test("a listed User-Agent prefix is refused with 40301; others and an empty list go on", async () => {
  assert.equal(blockedAgent("CarAuto/1.0 (iOS)", "CarAuto/"), "CarAuto/");
  assert.equal(blockedAgent("carauto/2.3", " Foo/, CarAuto/ "), "CarAuto/");
  assert.equal(blockedAgent("TVBox-iOS/98 CFNetwork", "CarAuto/"), undefined);
  assert.equal(blockedAgent("MyCarAuto/1.0", "CarAuto/"), undefined);
  assert.equal(blockedAgent(null, "CarAuto/"), undefined);
  assert.equal(blockedAgent("CarAuto/1.0", ""), undefined);
  assert.equal(blockedAgent("CarAuto/1.0", " , "), undefined);
  const refused = blockClient(new Request("https://w.example/v1/catalog", { headers: { "user-agent": "CarAuto/1.0 (iOS)" } }), { BLOCKED_AGENTS: "CarAuto/" });
  assert.equal(refused?.status, 403);
  assert.equal((await refused!.json() as { code: number }).code, 40301);
  assert.equal(blockClient(new Request("https://w.example/v1/catalog", { headers: { "user-agent": "TVBox-tvOS/98" } }), { BLOCKED_AGENTS: "CarAuto/" }), undefined);
});
