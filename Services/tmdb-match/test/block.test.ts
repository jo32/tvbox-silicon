import assert from "node:assert/strict";
import test from "node:test";
import { blockClient, blockedAgent } from "../src/block.ts";

const LIST = " Relay/, %E5%BD%B1, *MiniApp ";

test("an entry matches the start of the User-Agent, or anywhere with *; case doesn't matter", () => {
  assert.equal(blockedAgent("Relay/1.0 (iOS)", LIST), true);
  assert.equal(blockedAgent("relay/2.3", LIST), true);
  assert.equal(blockedAgent("%e5%bd%b1%e5%8c%a3/97 CFNetwork", LIST), true);
  assert.equal(blockedAgent("Mozilla/5.0 (Windows) MiniAppEnv/Windows", LIST), true);
  assert.equal(blockedAgent("MyRelay/1.0", LIST), false);
  assert.equal(blockedAgent("TVBox-iOS/98 CFNetwork/3860 Darwin/27.0", LIST), false);
  assert.equal(blockedAgent("%E6%98%A0%E5%8C%A3%20Beta/98 CFNetwork", LIST), false);
  assert.equal(blockedAgent(null, LIST), false);
  assert.equal(blockedAgent("Relay/1.0", undefined), false);
  assert.equal(blockedAgent("Relay/1.0", " , *, "), false);
});

test("a banned client gets a bare 404 that says nothing", async () => {
  const refused = blockClient(new Request("https://w.example/v1/catalog", { headers: { "user-agent": "Relay/1.0" } }), { BLOCKED_AGENTS: LIST });
  assert.equal(refused?.status, 404);
  assert.equal(await refused!.text(), "");
  assert.deepEqual([...refused!.headers.keys()].filter((name) => name.startsWith("x-")), []);
  assert.equal(blockClient(new Request("https://w.example/v1/catalog", { headers: { "user-agent": "TVBox-tvOS/98" } }), { BLOCKED_AGENTS: LIST }), undefined);
});
