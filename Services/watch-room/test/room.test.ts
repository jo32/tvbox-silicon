import assert from "node:assert/strict";
import { after, before, test } from "node:test";
import { act, COUNTDOWN, create, drop, GRACE, join, KEPT_MESSAGES, leave, prune, readTitle, SEATS, snapshot, type Room } from "../src/room.ts";
import { serve } from "./serve.mjs";

const TITLE = { name: "The Grand Budapest Hotel", year: 2014, tmdb: 120467, kind: "movie", backdrop: "https://image.tmdb.org/t/p/w1280/abc.jpg" };
const who = (id: string) => ({ id, name: id.toUpperCase() });
function filled(...ids: string[]): Room {
  const room = create("ABCD2345", "P", readTitle(TITLE)!, ids[0], 0);
  ids.forEach((id, index) => join(room, who(id), index));
  return room;
}

test("a title carries nothing about where anyone plays it from", () => {
  const title = readTitle({ ...TITLE, url: "https://source.example/a.m3u8", poster: "https://source.example/cover.jpg", source: "x" })!;
  assert.deepEqual(Object.keys(title).sort(), ["backdrop", "kind", "name", "tmdb", "year"]);
  assert.equal(readTitle({ name: "  " }), undefined);
  assert.equal(readTitle({ name: "a\u202eb\nc" })!.name, "a b c");
});

test("the host's Play starts everyone at one moment", () => {
  const room = filled("a", "b");
  assert.deepEqual(act(room, "b", { type: "start" }, 1000), []);
  const [out] = act(room, "a", { type: "start", position: 12 }, 1000);
  assert.equal(out.to, "all");
  assert.deepEqual(room.play, { playing: true, position: 12, at: 1000 + COUNTDOWN, by: "a" });
});

test("everyone may pause until the host keeps the controls", () => {
  const room = filled("a", "b");
  act(room, "a", { type: "start" }, 0);
  assert.equal(act(room, "b", { type: "play", playing: false, position: 40 }, 50_000)[0].to, "all");
  assert.deepEqual(act(room, "b", { type: "lock", locked: true }, 50_000), []);
  act(room, "a", { type: "lock", locked: true }, 50_000);
  const [refused] = act(room, "b", { type: "play", playing: true, position: 99 }, 60_000);
  assert.equal(refused.to, "me");
  assert.equal(room.play.position, 40);
  for (const position of [-1, NaN, Infinity, "4"]) assert.deepEqual(act(room, "a", { type: "play", playing: true, position }, 0), []);
});

test("the next episode changes once, though every player goes on by itself", () => {
  const room = filled("a", "b"), episode = (number: number) => ({ type: "title", title: { ...TITLE, kind: "tv", season: 1, episode: number } });
  act(room, "a", { type: "start" }, 0);
  assert.equal(act(room, "a", episode(2), 10).length, 2);
  assert.deepEqual(act(room, "b", episode(2), 11), []);
  assert.equal(room.play.position, 0);
  assert.equal(room.people[1].status, "finding");
});

test("a dropped connection keeps its seat for a moment, and the host's place goes on", () => {
  const room = filled("a", "b");
  drop(room, "a", 1000);
  assert.deepEqual(prune(room, 1000 + GRACE - 1), []);
  join(room, who("a"), 2000);
  assert.equal(room.host, "a");
  drop(room, "a", 3000);
  assert.equal(prune(room, 3000 + GRACE).length, 1);
  assert.equal(room.host, "b");
  leave(room, "b");
  assert.equal(room.host, "b", "the last host stays on record until someone joins");
});

test("only the host sets track hints for the current episode, including late arrivals", () => {
  const room = filled("a", "b");
  act(room, "a", { type: "start" }, 1);
  const message = { type: "tracks", title: TITLE, tracks: { audio: "ja:0", subtitles: "zh-hans:2", filename: "private" } };
  assert.deepEqual(act(room, "b", message, 2), []);
  assert.deepEqual(act(room, "a", { ...message, tracks: { audio: "private" } }, 2), []);
  act(room, "a", message, 3);
  join(room, who("c"), 4);
  assert.deepEqual(room.tracks, { audio: "ja:0", subtitles: "zh-hans:2" });
  act(room, "a", { type: "title", title: { ...TITLE, episode: 2 } }, 5);
  assert.equal(room.tracks, undefined);
  assert.deepEqual(act(room, "a", message, 6), []);
  act(room, "a", { ...message, title: room.title }, 7);
  act(room, "a", { type: "host", person: "c" }, 8);
  assert.equal(room.tracks, undefined);
});

test("with nobody at the picture it waits where it is", () => {
  const room = filled("a", "b");
  act(room, "a", { type: "start" }, 0);
  act(room, "a", { type: "status", status: "watching" }, 7000);
  const outs = act(room, "a", { type: "status", status: "ready" }, COUNTDOWN + 60_000);
  assert.equal(outs.length, 2);
  assert.deepEqual([room.play.playing, room.play.position], [false, 60]);
});

test("live TV: nobody pauses it, and a new channel takes everyone along", () => {
  const room = filled("a", "b");
  const news = readTitle({ name: "CCTV-1", kind: "live", room: "https://secret.example/key" })!;
  assert.equal(news.room, undefined);
  assert.equal(readTitle({ name: "Ann plays", kind: "live", room: "huya-live://room/123" })!.room, "huya-live://room/123");
  act(room, "a", { type: "title", title: news }, 0);
  act(room, "a", { type: "start" }, 0);
  assert.deepEqual(act(room, "b", { type: "play", playing: false, position: 5 }, 9000), []);
  assert.equal(room.play.playing, true);
  act(room, "b", { type: "title", title: { name: "CCTV-5", kind: "live" } }, 9000);
  assert.equal(room.title.name, "CCTV-5");
});

const LENT = { address: "https://source.example/sub.json?key=1", site: "a", video: "42" };
test("the first person into a room that emptied becomes host, but a new room waits for its creator", () => {
  const fresh = create("ABCD2345", "P", readTitle(TITLE)!, "a", 0);
  join(fresh, who("b"), 1);
  assert.equal(fresh.host, "a");

  const room = filled("a", "b");
  act(room, "a", { type: "start" }, 2);
  act(room, "a", { type: "tracks", title: TITLE, tracks: { audio: "ja:0" } }, 3);
  act(room, "a", { type: "grant", person: "b", shared: LENT }, 4);
  leave(room, "b");
  leave(room, "a");
  join(room, who("b"), 5);
  assert.equal(room.host, "b");
  assert.deepEqual([room.tracks, room.grants, room.shared], [undefined, [], undefined]);
  assert.equal(act(room, "b", { type: "start" }, 6)[0].message.type, "start");

  drop(room, "b", 7);
  join(room, who("a"), 7 + GRACE);
  assert.equal(room.host, "a");
  leave(room, "a");
  join(room, who("a"), 8 + GRACE);
  join(room, who("b"), 9 + GRACE);
  assert.equal(room.host, "a");
});

test("the host's source is lent while the host is there", () => {
  const room = filled("a", "b");
  assert.deepEqual(act(room, "b", { type: "share", shared: LENT }, 0), [], "only the host lends");
  for (const address of ["file:///x", "https://me:secret@source.example/", "", 4, "https://x.example/" + "a".repeat(1600)]) assert.deepEqual(act(room, "a", { type: "share", shared: { address } }, 0), []);
  assert.deepEqual(act(room, "a", { type: "share", shared: { ...LENT, cookie: "x" } }, 0)[0].message, { type: "shared", shared: { ...LENT, by: "a" } });
  act(room, "a", { type: "title", title: { ...TITLE, episode: 2 } }, 0);
  assert.ok(room.shared, "the next episode is in the same place");
  assert.equal(act(room, "a", { type: "title", title: { name: "Other", kind: "movie" } }, 0).at(-1)!.message.type, "shared");
  assert.equal(room.shared, undefined);
  act(room, "a", { type: "share", shared: LENT }, 0);
  assert.deepEqual(act(room, "a", { type: "share" }, 0)[0].message, { type: "shared", off: true });
  act(room, "a", { type: "share", shared: LENT }, 0);
  assert.deepEqual(leave(room, "a").map((out) => out.message.type), ["people", "shared"]);
  assert.equal(room.shared, undefined);
});

test("the host's source reaches only the people they said yes to", () => {
  const room = filled("a", "b", "c"), shown = (id: string) => (snapshot(room, id, 0).room as any).shared?.address;
  const grant = (person: string, shared?: object) => act(room, "a", { type: "grant", person, shared }, 0);
  assert.deepEqual(act(room, "b", { type: "grant", person: "c", shared: LENT }, 0), [], "only the host lends");
  assert.deepEqual(grant("b", LENT).map((out) => out.only), ["a", "b"], "c hears nothing of it");
  assert.deepEqual([shown("a"), shown("b"), shown("c")], [LENT.address, LENT.address, undefined]);
  assert.equal((snapshot(room, "b", 0).room as any).grants, undefined);
  // Another title: the yes stays with the room, and the host's app says where the new one is.
  act(room, "a", { type: "title", title: { name: "Other", kind: "movie" } }, 0);
  act(room, "a", { type: "share", shared: { ...LENT, video: "43" }, granted: true }, 0);
  assert.deepEqual([shown("b"), shown("c")], [LENT.address, undefined]);
  // Another subscription needs its own.
  grant("c", { ...LENT, address: "https://other.example/sub.json" });
  assert.deepEqual([shown("b"), shown("c")], [undefined, "https://other.example/sub.json"]);
  assert.equal(grant("c").find((out) => out.only === "c")!.message.off, true);
  assert.equal(room.shared, undefined);
  // Someone who left asks again, and it doesn't go to the next host.
  grant("b", LENT); leave(room, "b"); join(room, who("b"), 1);
  assert.equal(shown("b"), undefined);
  grant("b", LENT);
  assert.equal(act(room, "a", { type: "host", person: "c" }, 2).at(-1)!.message.off, true);
  assert.deepEqual([shown("b"), room.shared, room.grants], [undefined, undefined, []]);
});

test("which Bilibili title it is, everyone hears; the subscription, only who may", () => {
  const room = filled("a", "b", "c"), shown = (id: string) => (snapshot(room, id, 0).room as any).shared?.address;
  const at = "https://www.bilibili.com/video/BV1xx411c7mD", video = "BV1xx411c7mD", site = "builtin.bilibili";
  act(room, "a", { type: "share", shared: { address: at, site, video }, granted: true }, 0);
  act(room, "a", { type: "grant", person: "b", shared: { address: LENT.address, site, video } }, 0);
  assert.deepEqual([shown("b"), shown("c")], [LENT.address, at]);
  act(room, "a", { type: "grant", person: "b" }, 0);
  assert.deepEqual([shown("b"), shown("c")], [at, at]);
});

test("ten seats, and someone removed stays out", () => {
  const room = filled(...Array.from({ length: SEATS }, (_, index) => `p${index}`));
  assert.equal(join(room, who("late"), 100), "full");
  assert.deepEqual(act(room, "p1", { type: "remove", person: "p2" }, 0), []);
  act(room, "p0", { type: "remove", person: "p2" }, 0);
  assert.equal(join(room, who("p2"), 100), "removed");
  assert.ok(Array.isArray(join(room, who("late"), 100)));
});

test("only the host can mute someone, and leaving does not let them speak again", () => {
  const room = filled("a", "b", "c"), mute = { type: "mute", person: "b", on: true };
  const chat = { type: "chat", text: "hi" }, react = { type: "react", reaction: "heart" };
  assert.deepEqual(act(room, "c", mute, 3), []);
  for (const change of [{ person: "a" }, { person: "d" }, { on: "true" }]) assert.deepEqual(act(room, "a", { ...mute, ...change }, 3), []);
  const [out] = act(room, "a", mute, 4);
  assert.equal(out.message.type, "people");
  assert.equal((out.message.people as any[])[1].muted, true);
  assert.deepEqual(act(room, "b", chat, 5), []);
  assert.deepEqual(act(room, "b", react, 5), []);
  assert.equal(room.messages.length, 0);
  assert.equal(act(room, "c", chat, 5)[0].to, "all");
  drop(room, "b", 6); join(room, who("b"), 7);
  const back = snapshot(room, "b", 7).room as any;
  assert.ok(back.canMute && back.people[1].muted);
  assert.deepEqual(act(room, "b", react, 8), []);
  leave(room, "b"); join(room, who("b"), 9);
  act(room, "a", { type: "host", person: "c" }, 10);
  assert.deepEqual(act(room, "b", chat, 11), []);
  act(room, "c", { ...mute, on: false }, 12);
  assert.equal(act(room, "b", react, 13)[0].to, "others");
  act(room, "c", mute, 14);
  act(room, "c", { type: "host", person: "b" }, 15);
  assert.equal(room.host, "b");
  assert.equal(act(room, "b", react, 16)[0].to, "others");
  act(room, "b", { ...mute, person: "a" }, 17);
  leave(room, "b");
  assert.equal(room.host, "a");
  assert.equal(act(room, "a", chat, 18)[0].to, "all");
});

test("only the last messages are kept", () => {
  const room = filled("a");
  for (let index = 0; index < KEPT_MESSAGES + 5; index++) act(room, "a", { type: "chat", text: `m${index}` }, index);
  assert.equal(room.messages.length, KEPT_MESSAGES);
  assert.equal(room.messages.at(-1)!.text, `m${KEPT_MESSAGES + 4}`);
  assert.deepEqual(act(room, "a", { type: "chat", text: " \n " }, 0), []);
});

// MARK: The Worker

let mf: any, base: URL;
before(async () => { ({ mf, url: base } = await serve()); });
after(() => mf.dispose());

const headers = (name: string) => ({ authorization: `Bearer viewer-${name}-0123456789`, "x-room-device": `device-${name.replace(/[^A-Za-z]/g, "")}` });
const open = async (name = "Ann") => (await mf.dispatchFetch(new URL("/v1/rooms", base), { method: "POST", headers: headers(name), body: JSON.stringify({ title: TITLE }) })).json();
async function enter(code: string, extra: Record<string, string>) {
  const answer = await mf.dispatchFetch(new URL(`/v1/rooms/${code}/socket`, base), { headers: { upgrade: "websocket", ...extra } });
  if (answer.status !== 101) return { status: answer.status };
  const socket = answer.webSocket, heard: any[] = [], waiting: (() => void)[] = [];
  let closed: number | undefined;
  socket.addEventListener("message", ({ data }: { data: string }) => { heard.push(data === "pong" ? { type: "pong" } : JSON.parse(data)); waiting.splice(0).forEach((go) => go()); });
  socket.addEventListener("close", ({ code }: { code: number }) => { closed = code; waiting.splice(0).forEach((go) => go()); });
  socket.accept();
  const next = async (type: string, fits: (message: any) => boolean = () => true) => {
    for (;;) {
      const index = heard.findIndex((message) => message.type === type && fits(message));
      if (index >= 0) return heard.splice(index, 1)[0];
      await new Promise<void>((go) => waiting.push(go));
    }
  };
  const over = async () => { while (closed === undefined) await new Promise<void>((go) => waiting.push(go)); return closed; };
  return { status: 101, socket, next, over, say: (message: object) => socket.send(JSON.stringify(message)) };
}

test("two people meet, talk, and start together", async () => {
  const { code } = await open();
  const ann: any = await enter(code, headers("Ann")), hello = await ann.next("hello");
  assert.equal(hello.room.host, hello.you);
  const bob: any = await enter(code, headers("Bob"));
  assert.equal((await ann.next("people", (message) => message.people.length === 2)).people[1].name, "Bob");
  bob.say({ type: "chat", text: "hi" });
  assert.equal((await ann.next("chat")).message.text, "hi");
  bob.say({ type: "react", reaction: "heart" });
  assert.equal((await ann.next("react")).reaction, "heart");
  ann.say({ type: "start" });
  assert.deepEqual((await ann.next("start")).play, (await bob.next("start")).play);
  // Someone who comes late finds everything as it is.
  const cat: any = await enter(code, headers("Cat")), late = await cat.next("hello");
  assert.equal(late.room.started, true);
  assert.equal(late.room.messages[0].text, "hi");
  const annID = hello.you, catID = late.you;
  ann.say({ type: "remove", person: catID });
  assert.equal(await cat.over(), 4003);
  assert.deepEqual(await enter(code, headers("Cat")), { status: 403 });
  ann.say({ type: "leave" });
  assert.notEqual((await bob.next("people", (message) => message.people.length === 1)).host, annID);
});

test("a replacement connection inherits its seat and the latest paused position", async () => {
  const { code } = await open();
  const ann: any = await enter(code, headers("Ann"));
  const first = await ann.next("hello");
  ann.say({ type: "start" });
  await ann.next("start");
  ann.say({ type: "play", playing: false, position: 72 });
  await ann.next("play");
  const again: any = await enter(code, headers("Ann"));
  const fresh = await again.next("hello");
  assert.equal(await ann.over(), 4000);
  assert.equal(fresh.you, first.you);
  assert.equal(fresh.room.people.length, 1);
  assert.equal(fresh.room.play.position, 72);
  assert.equal(fresh.room.play.playing, false);
  again.say({ type: "leave" });
  assert.equal(await again.over(), 1000);
});

test("who may come in", async () => {
  const { code, pass } = await open();
  assert.equal((await enter(code, { "x-room-device": "device-none" })).status, 401);
  assert.equal((await enter("ZZZZ2222", headers("Ann"))).status, 404);
  assert.deepEqual(await enter(code, { "x-room-device": "device-dan", "x-room-pass": "wrong" }), { status: 401 });
  const guest: any = await enter(code, { "x-room-device": "device-dan", "x-room-pass": pass, "x-room-name": encodeURIComponent("阿丹") });
  assert.equal((await guest.next("hello")).room.people[0].name, "阿丹");
  assert.equal((await mf.dispatchFetch(new URL("/v1/rooms", base), { method: "POST", body: "{}" })).status, 401);
});

test("what the link shows", async () => {
  const { code, pass } = await open("%3Cb%3EAnn");
  const ann: any = await enter(code, headers("%3Cb%3EAnn"));
  await ann.next("hello");
  const page = await mf.dispatchFetch(new URL(`/${code.toLowerCase()}`, base), { headers: { "accept-language": "zh-CN" } }), html = await page.text();
  assert.equal(page.status, 200);
  assert.ok(html.includes(`yingxia://watch/${code}`) && html.includes("在映匣中加入") && html.includes("&lt;b&gt;Ann"));
  assert.ok(!html.includes("<b>Ann") && !html.includes(pass));
  const summary = await (await mf.dispatchFetch(new URL(`/v1/rooms/${code}`, base))).text();
  assert.ok(!summary.includes(pass));
  assert.equal((await mf.dispatchFetch(new URL("/ZZZZ2222", base))).status, 404);
});

test("only the people in the room hear of the host's source", async () => {
  const { code } = await open();
  const ann: any = await enter(code, headers("Ann"));
  await ann.next("hello");
  ann.say({ type: "share", shared: LENT });
  await ann.next("shared");
  const bob: any = await enter(code, headers("Bob"));
  assert.equal((await bob.next("hello")).room.shared.address, LENT.address);
  for (const path of [`/v1/rooms/${code}`, `/${code}`]) assert.ok(!(await (await mf.dispatchFetch(new URL(path, base))).text()).includes("source.example"));
  ann.say({ type: "leave" });
  await bob.next("shared");
  const { code: asked } = await open("Dee");
  const dee: any = await enter(asked, headers("Dee")), eve: any = await enter(asked, headers("Eve")), fay: any = await enter(asked, headers("Fay"));
  await dee.next("hello"); await fay.next("hello");
  dee.say({ type: "grant", person: (await eve.next("hello")).you, shared: LENT });
  assert.equal((await eve.next("shared")).shared.address, LENT.address);
  dee.say({ type: "share" });
  assert.equal((await fay.next("shared")).shared, undefined);
  const cy: any = await enter(code, headers("Cy"));
  assert.equal((await cy.next("hello")).room.shared, undefined);
});

test("a vacant host seat follows the first return, without stealing a reconnecting host's seat", () => {
  const room = filled("a", "b", "c");
  drop(room, "b", 1);
  act(room, "a", { type: "host", person: "b" }, 2);
  assert.equal(room.host, "a");
  drop(room, "c", 3);
  leave(room, "a");
  join(room, who("c"), 4);
  join(room, who("b"), 5);
  join(room, who("a"), 6);
  assert.equal(room.host, "c");
  act(room, "a", { type: "lock", locked: true }, 7);
  assert.equal(room.locked, false);
});
