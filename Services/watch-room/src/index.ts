// Watch Together (App/WatchTogether*.swift): people in one room see who is there, talk, and press Play once for everyone.
//   POST /v1/rooms                a new room for a title; the app has to be signed in to a Yingxia account
//   GET  /v1/rooms/<code>         what the invitation shows: the title, who is there
//   GET  /v1/rooms/<code>/socket  the room itself, a WebSocket
//   GET  /<code>                  the page a copied link opens (page.ts)
// One Durable Object holds each room and sleeps while nobody says anything. Half an hour after the last person left, the
// room and everything said in it are deleted. Nothing is logged.

import { guard, type GuardEnv } from "../../agent-relay/src/guard.ts";
import { page } from "./page.ts";
import { act, create, drop, GRACE, join, leave, present, prune, readTitle, rest, snapshot, text, type Out, type Room, type Title } from "./room.ts";

interface Env extends GuardEnv {
  ROOMS: DurableObjectNamespace;
  /// yingxia-accounts, which knows whose session a token is.
  ACCOUNTS: Fetcher;
  CREATE_LIMITER: RateLimit;
  JOIN_LIMITER: RateLimit;
}

/// No 0, O, 1, I or L: a code can be read out over the phone.
const LETTERS = "23456789ABCDEFGHJKMNPQRSTUVWXYZ";
const CODE = /^[2-9A-HJKMNP-Z]{8}$/;
/// How long a session that was good is taken for good without asking again, in seconds.
const TRUST = 300;
/// How long an empty room waits for someone to come back.
const EMPTY = 30 * 60_000;
/// Nothing plays for a day.
const AGE = 24 * 3600_000;
const MESSAGE_LIMIT = 4096;
/// Messages one person may send in a burst, and how fast that fills up again.
const BURST = 20, REFILL = 500;

const json = (body: unknown, status = 200) => Response.json(body, { status, headers: { "cache-control": "no-store" } });
const fail = (status: number, error: string) => json({ error }, status);

async function hash(value: string, length: number): Promise<string> {
  const bytes = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value)));
  return [...bytes].map((byte) => byte.toString(16).padStart(2, "0")).join("").slice(0, length);
}
function random(length: number): string {
  // 248 is the largest multiple of the alphabet's 31: every letter is as likely as the others.
  let code = "";
  while (code.length < length) for (const byte of crypto.getRandomValues(new Uint8Array(length))) if (byte < 248 && code.length < length) code += LETTERS[byte % 31];
  return code;
}

interface Who { id: string; name: string; avatar?: string }

/// Who a session belongs to, as others may see them. Their account's own ID and email never reach a room.
async function person(token: string, env: Env, ctx: ExecutionContext): Promise<Who | 401 | 503> {
  const known = new Request(`https://sessions/${await hash("session " + token, 64)}`);
  const kept = await caches.default.match(known);
  if (kept) return kept.json();
  let answer: Response;
  try { answer = await env.ACCOUNTS.fetch("https://yingxia-accounts.getmegaportal.com/v1/me", { headers: { authorization: `Bearer ${token}`, "user-agent": "yingxia-watch" } }); }
  catch { return 503; }
  if (answer.status === 401) return 401;
  const account = answer.ok ? ((await answer.json().catch(() => null)) as { id?: unknown; name?: unknown; social?: { avatar?: unknown } } | null) : null;
  if (typeof account?.id !== "string" || !account.id) return 503;
  const avatar = account.social?.avatar;
  const who: Who = { id: await hash("room " + account.id, 16), name: text(account.name, 40) ?? "", avatar: typeof avatar === "string" && avatar.startsWith("https://") && avatar.length < 300 ? avatar : undefined };
  ctx.waitUntil(caches.default.put(known, Response.json(who, { headers: { "cache-control": `max-age=${TRUST}` } })));
  return who;
}

const tokenOf = (request: Request) => /^Bearer (\S{16,256})$/.exec(request.headers.get("authorization") ?? "")?.[1];
const room = (env: Env, code: string) => env.ROOMS.get(env.ROOMS.idFromName(code));

export default {
  async fetch(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const { pathname } = new URL(request.url), ip = request.headers.get("cf-connecting-ip") ?? "";
    if (pathname === "/health") return new Response("Yingxia watch\n");
    if (pathname === "/") return Response.redirect("https://yingxia.getmegaportal.com/", 302);
    if (pathname === "/robots.txt") return new Response("User-agent: *\nDisallow: /\n");

    if (pathname === "/v1/rooms") {
      if (request.method !== "POST") return fail(405, "method");
      const refused = await guard(request, env, { worker: "watch", route: "create", appOnly: true });
      if (refused) return refused;
      if (!(await env.CREATE_LIMITER.limit({ key: ip })).success) return fail(429, "too_many");
      const token = tokenOf(request), who = token ? await person(token, env, ctx) : 401;
      if (typeof who === "number") return fail(who, who === 401 ? "signed_out" : "unavailable");
      if (!(await env.CREATE_LIMITER.limit({ key: who.id })).success) return fail(429, "too_many");
      const body = await request.text();
      let title: Title | undefined;
      try { title = body.length <= MESSAGE_LIMIT ? readTitle((JSON.parse(body) as { title?: unknown }).title) : undefined; } catch { /* below */ }
      const device = deviceOf(request);
      if (!title || !device) return fail(400, "title");
      const code = random(8), pass = random(24);
      const made = await room(env, code).fetch("https://room/create", { method: "POST", body: JSON.stringify({ code, pass, title, host: await seat(who.id, device) }) });
      return made.ok ? json({ code, pass }) : fail(503, "unavailable");
    }

    const [, api, given, socket] = /^\/(v1\/rooms\/)?([A-Za-z0-9]{8})(\/socket)?\/?$/.exec(pathname) ?? [];
    const code = given?.toUpperCase() ?? "";
    if (!CODE.test(code) || (socket && !api)) return fail(404, "no_room");
    if (!(await env.JOIN_LIMITER.limit({ key: ip })).success) return fail(429, "too_many");

    if (!socket) {
      const answer = await room(env, code).fetch("https://room/summary");
      if (api) return answer.ok ? json(await answer.json()) : fail(404, "no_room");
      return page(request, code, answer.ok ? await answer.json() : undefined);
    }

    if (request.headers.get("upgrade")?.toLowerCase() !== "websocket") return fail(426, "websocket");
    const refused = await guard(request, env, { worker: "watch", route: "join", appOnly: true });
    if (refused) return refused;
    const device = deviceOf(request), pass = request.headers.get("x-room-pass") ?? "", token = tokenOf(request);
    if (!device) return fail(400, "device");
    let who: Who;
    if (token) {
      const known = await person(token, env, ctx);
      if (typeof known === "number") return fail(known, known === 401 ? "signed_out" : "unavailable");
      who = { ...known, id: await seat(known.id, device) };
    } else if (pass) {
      // On a SharePlay call: the people there know each other, and the pass comes only over the call.
      let name = "";
      try { name = decodeURIComponent(request.headers.get("x-room-name") ?? ""); } catch { /* no name */ }
      who = { id: await seat("g" + (await hash("guest " + device, 15)), device), name: text(name, 40) ?? "" };
    } else return fail(401, "signed_out");
    return room(env, code).fetch(new Request("https://room/join", { headers: { upgrade: "websocket", "x-who": encodeURIComponent(JSON.stringify(who)), "x-pass": token ? "" : pass } }));
  },
};

const deviceOf = (request: Request) => /^[A-Za-z0-9-]{8,64}$/.exec(request.headers.get("x-room-device") ?? "")?.[0];
/// Someone's phone and their Apple TV are two seats.
const seat = async (id: string, device: string) => `${id}-${await hash("device " + device, 8)}`;

export class WatchRoom {
  private room: Room | undefined;
  private spent = new WeakMap<WebSocket, { left: number; at: number }>();
  private state: DurableObjectState;
  constructor(state: DurableObjectState) {
    this.state = state;
    // Answered without waking the object.
    state.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
    state.blockConcurrencyWhile(async () => { this.room = await state.storage.get<Room>("room"); });
  }

  async fetch(request: Request): Promise<Response> {
    const { pathname } = new URL(request.url), now = Date.now();
    if (pathname === "/create") {
      if (this.room) return new Response(null, { status: 409 });
      const { code, pass, title, host } = (await request.json()) as { code: string; pass: string; title: Title; host: string };
      this.room = create(code, pass, title, host, now);
      await this.state.storage.put("made", now);
      await this.keep();
      return new Response(null, { status: 201 });
    }
    const { room } = this;
    if (!room) return new Response(null, { status: 404 });
    if (pathname === "/summary") {
      const here = present(room), host = room.people.find((person) => person.id === room.host);
      return Response.json({ code: room.code, title: room.title, started: room.started, count: here.length,
        host: host && { name: host.name, avatar: host.avatar }, people: here.map(({ name, avatar }) => ({ name, avatar })) });
    }
    const who = JSON.parse(decodeURIComponent(request.headers.get("x-who") ?? "")) as Who, pass = request.headers.get("x-pass") ?? "";
    if (pass && pass !== room.pass) return fail(401, "pass");
    const joined = join(room, who, now);
    if (typeof joined === "string") return fail(joined === "full" ? 409 : 403, joined);
    // The same device again, perhaps on another network: the old connection is of no use.
    for (const old of this.state.getWebSockets(who.id)) close(old, 4000);
    const { 0: theirs, 1: ours } = new WebSocketPair();
    this.state.acceptWebSocket(ours, [who.id]);
    ours.serializeAttachment(who.id);
    send(ours, snapshot(room, who.id, now));
    this.tell(joined, ours);
    await this.keep();
    return new Response(null, { status: 101, webSocket: theirs });
  }

  async webSocketMessage(socket: WebSocket, data: string | ArrayBuffer): Promise<void> {
    const { room } = this, id = socket.deserializeAttachment() as string;
    // A replaced socket can still have a goodbye queued for the same seat.
    if (socket.readyState !== WebSocket.OPEN) return;
    if (!room || typeof data !== "string" || data.length > MESSAGE_LIMIT || !this.afford(socket)) return;
    let message: Record<string, unknown>;
    try { message = JSON.parse(data); } catch { return; }
    if (typeof message !== "object" || message === null) return;
    const now = Date.now(), outs = message.type === "leave" ? [...leave(room, id), ...rest(room, now)] : act(room, id, message, now);
    this.tell(outs, socket);
    if (message.type === "leave") close(socket, 1000);
    if (message.type === "remove") for (const theirs of this.state.getWebSockets(String(message.person))) if (outs.length) close(theirs, 4003);
    // Asking the time or waving changes nothing worth writing down.
    if (outs.length && message.type !== "time" && message.type !== "react") await this.keep();
  }

  async webSocketClose(socket: WebSocket): Promise<void> { await this.gone(socket); }
  async webSocketError(socket: WebSocket): Promise<void> { await this.gone(socket); }

  private async gone(socket: WebSocket): Promise<void> {
    close(socket, 1000);
    const id = socket.deserializeAttachment() as string;
    if (!this.room || this.state.getWebSockets(id).some((other) => other !== socket && other.readyState === WebSocket.OPEN)) return;
    this.tell(drop(this.room, id, Date.now()), socket);
    await this.keep();
  }

  /// A seat kept too long is given up; a room left empty too long goes.
  async alarm(): Promise<void> {
    const { room } = this, now = Date.now(), made = (await this.state.storage.get<number>("made")) ?? 0;
    if (!room) return;
    const outs = prune(room, now);
    if (outs.length) this.tell([...outs, ...rest(room, now)]);
    if ((room.people.length === 0 && now >= ((await this.state.storage.get<number>("empty")) ?? 0) + EMPTY) || now - made > AGE) {
      for (const socket of this.state.getWebSockets()) close(socket, 4004);
      this.room = undefined;
      await this.state.storage.deleteAll();
      return;
    }
    await this.keep();
  }

  /// Writes the room down and sets the one alarm it needs next.
  private async keep(): Promise<void> {
    const { room } = this, { storage } = this.state;
    if (!room) return;
    await storage.put("room", room);
    const now = Date.now(), away = room.people.flatMap((person) => (person.away === undefined ? [] : [person.away]));
    if (room.people.length === 0) {
      let empty = await storage.get<number>("empty");
      if (empty === undefined) { empty = now; await storage.put("empty", empty); }
      await storage.setAlarm(empty + EMPTY);
    } else {
      await storage.delete("empty");
      await storage.setAlarm(away.length ? Math.min(...away) + GRACE : ((await storage.get<number>("made")) ?? now) + AGE + 1000);
    }
  }

  private tell(outs: Out[], sender?: WebSocket): void {
    for (const { to, message, only } of outs) {
      if (only !== undefined) { for (const socket of this.state.getWebSockets(only)) send(socket, message); continue; }
      if (to === "me") { if (sender) send(sender, message); continue; }
      const data = JSON.stringify(message);
      for (const socket of this.state.getWebSockets()) if (to === "all" || socket !== sender) send(socket, data);
    }
  }

  private afford(socket: WebSocket): boolean {
    const now = Date.now(), purse = this.spent.get(socket) ?? { left: BURST, at: now };
    purse.left = Math.min(BURST, purse.left + (now - purse.at) / REFILL); purse.at = now;
    this.spent.set(socket, purse);
    if (purse.left < 1) return false;
    purse.left -= 1;
    return true;
  }
}

function send(socket: WebSocket, message: string | Record<string, unknown>): void {
  try { socket.send(typeof message === "string" ? message : JSON.stringify(message)); } catch { /* closed already */ }
}
function close(socket: WebSocket, code: number): void {
  try { socket.close(code); } catch { /* closed already */ }
}
