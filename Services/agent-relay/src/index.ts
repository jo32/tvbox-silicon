// Connect Agents from any network. An app with it turned on keeps one WebSocket open to its own AgentHub; an agent's
// requests to https://<here>/<address>/mcp go down that socket and the app's answers come back. Whether an agent may
// come in is the app's to say: it checks the key (AgentServer.swift). The app has to be signed in to a Yingxia account.
// No message is stored or logged.

import { guard, type GuardEnv } from "./guard.ts";

interface Env extends GuardEnv {
  HUB: DurableObjectNamespace;
  /// yingxia-accounts, which knows whose session a token is.
  ACCOUNTS: Fetcher;
  ASK_LIMITER: RateLimit;
  CONNECT_LIMITER: RateLimit;
}

const BODY_LIMIT = 1 << 20;
/// The app asks its viewer for up to two minutes, and a call may wait for the one before it.
const PATIENCE = 290_000;
/// The app says "ping" every 25 s; one not heard from for this long is gone, though its socket may not know yet.
const SILENCE = 70_000;
/// How long a session that was good is taken for good without asking again, in seconds.
const TRUST = 600;
const PASSED_ON = ["authorization", "content-type", "origin", "mcp-protocol-version", "mcp-method", "mcp-name"];
const PASSED_BACK = ["content-type", "www-authenticate", "x-signed", "allow"];
const ADDRESS = /^\/([A-Za-z0-9_-]{22})\/mcp\/?$/;

export interface Ask { headers: Record<string, string>; body: string }
export interface Answer { status: number; headers: Record<string, string>; body: string }

/// Where an app is found: made from its secret, so only the app that has the secret can be there.
export async function addressFor(secret: string): Promise<string> {
  const hash = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(secret))).subarray(0, 16);
  return btoa(String.fromCharCode(...hash)).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
}

/// What the agent reads when the app can't answer, as MCP clients expect it.
function trouble(status: number, words: string): Response {
  return Response.json({ jsonrpc: "2.0", id: null, error: { code: -32000, message: words } }, { status, headers: { "cache-control": "no-store" } });
}
const away = () => trouble(503, "Yingxia isn't connected. It has to be open, with Assistant > Connect Agents and Connect from Anywhere turned on.");

/// The body as text, or undefined when it is too large or isn't UTF-8.
async function text(request: Request): Promise<string | undefined> {
  const parts: Uint8Array[] = [];
  let size = 0;
  if (request.body) {
    const reader = request.body.getReader();
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.length;
      if (size > BODY_LIMIT) { await reader.cancel(); return undefined; }
      parts.push(value);
    }
  }
  const whole = new Uint8Array(size);
  let at = 0;
  for (const part of parts) { whole.set(part, at); at += part.length; }
  try { return new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(whole); } catch { return undefined; }
}

/// The account a session belongs to: 401 when it is nobody's, 503 when the accounts server doesn't say.
async function person(token: string, env: Env, ctx: ExecutionContext): Promise<string | 401 | 503> {
  const known = new Request(`https://sessions/${await addressFor("session " + token)}`);
  const kept = await caches.default.match(known);
  if (kept) return kept.text();
  let answer: Response;
  try { answer = await env.ACCOUNTS.fetch("https://yingxia-accounts.getmegaportal.com/v1/me", { headers: { authorization: `Bearer ${token}`, "user-agent": "yingxia-agents" } }); }
  catch { return 503; }
  if (answer.status === 401) return 401;
  const id = answer.ok ? ((await answer.json().catch(() => null)) as { id?: unknown } | null)?.id : undefined;
  if (typeof id !== "string" || !id) return 503;
  ctx.waitUntil(caches.default.put(known, new Response(id, { headers: { "cache-control": `max-age=${TRUST}` } })));
  return id;
}

export default {
  async fetch(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const { pathname } = new URL(request.url), ip = request.headers.get("cf-connecting-ip") ?? "";
    if (pathname === "/" || pathname === "/health") return new Response("Yingxia agents\n");
    if (pathname === "/v1/connect") {
      if (request.headers.get("upgrade")?.toLowerCase() !== "websocket") return new Response(null, { status: 426 });
      const refused = await guard(request, env, { worker: "agents", route: "connect", appOnly: true });
      if (refused) return refused;
      if (!(await env.CONNECT_LIMITER.limit({ key: ip })).success) return new Response(null, { status: 429 });
      const secret = /^[A-Za-z0-9_-]{32,128}$/.exec(request.headers.get("x-relay-secret") ?? "")?.[0];
      if (!secret) return new Response(null, { status: 400 });
      const token = /^Bearer (\S{16,256})$/.exec(request.headers.get("authorization") ?? "")?.[1];
      const who = token ? await person(token, env, ctx) : 401;
      if (typeof who === "number") return new Response(null, { status: who });
      if (!(await env.CONNECT_LIMITER.limit({ key: who })).success) return new Response(null, { status: 429 });
      return hub(env, await addressFor(secret)).fetch(new Request("https://hub/connect", { headers: { upgrade: "websocket" } }));
    }
    const address = ADDRESS.exec(pathname)?.[1];
    if (!address) return new Response(null, { status: 404 });
    // No stream of its own is offered, and there are no sessions to end.
    if (request.method !== "POST") return new Response(null, { status: 405, headers: { allow: "POST" } });
    if (!(await env.ASK_LIMITER.limit({ key: ip })).success) return trouble(429, "Too many requests. Wait a minute.");
    if (!request.headers.has("authorization")) return new Response(null, { status: 401, headers: { "www-authenticate": "Bearer" } });
    const body = await text(request);
    if (body === undefined) return trouble(413, "The message is too large (1 MB at most) or isn't UTF-8.");
    const headers: Record<string, string> = {};
    for (const name of PASSED_ON) { const value = request.headers.get(name); if (value !== null) headers[name] = value; }
    return hub(env, address).fetch("https://hub/ask", { method: "POST", body: JSON.stringify({ headers, body } satisfies Ask) });
  },
};

const hub = (env: Env, address: string) => env.HUB.get(env.HUB.idFromName(address));

interface Waiting { socket: WebSocket; done: (answer: Response) => void; timer: ReturnType<typeof setTimeout> }

export class AgentHub {
  private waiting = new Map<string, Waiting>();
  private state: DurableObjectState;
  constructor(state: DurableObjectState) {
    this.state = state;
    // Answered without waking the object.
    state.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  async fetch(request: Request): Promise<Response> {
    if (new URL(request.url).pathname === "/connect") return this.connect();
    const socket = this.socket();
    if (!socket) return away();
    const { headers, body } = (await request.json()) as Ask, id = crypto.randomUUID();
    return new Promise((resolve) => {
      const done = (answer: Response) => { clearTimeout(timer); this.waiting.delete(id); resolve(answer); };
      // Cleared with the answer: a timer left running keeps the object awake.
      const timer = setTimeout(() => done(trouble(504, "Yingxia didn't answer in time. Check with app_state how things stand before trying again.")), PATIENCE);
      this.waiting.set(id, { socket, done, timer });
      try { socket.send(JSON.stringify({ id, headers, body })); } catch { done(away()); }
    });
  }

  private connect(): Response {
    // The app came back, perhaps on another network: the old socket is of no use.
    for (const old of this.state.getWebSockets()) this.drop(old, 4000);
    const { 0: theirs, 1: ours } = new WebSocketPair();
    this.state.acceptWebSocket(ours);
    ours.serializeAttachment(Date.now());
    return new Response(null, { status: 101, webSocket: theirs });
  }

  private socket(): WebSocket | undefined {
    return this.state.getWebSockets().find((socket) => {
      if (socket.readyState !== WebSocket.OPEN) return false;
      const heard = this.state.getWebSocketAutoResponseTimestamp(socket)?.getTime() ?? (socket.deserializeAttachment() as number);
      if (Date.now() - heard < SILENCE) return true;
      this.drop(socket, 4001);
      return false;
    });
  }

  webSocketMessage(_socket: WebSocket, message: string | ArrayBuffer): void {
    if (typeof message !== "string") return;
    let answer: Partial<Answer> & { id?: unknown };
    try { answer = JSON.parse(message); } catch { return; }
    if (typeof answer?.id !== "string") return;
    const asked = this.waiting.get(answer.id);
    if (!asked) return;
    const headers = new Headers({ "cache-control": "no-store" });
    for (const [name, value] of Object.entries(answer.headers ?? {})) {
      if (PASSED_BACK.includes(name.toLowerCase()) && typeof value === "string") headers.set(name, value);
    }
    const status = Number.isInteger(answer.status) && answer.status! >= 200 && answer.status! < 600 ? answer.status! : 502;
    asked.done(new Response(answer.body ? String(answer.body) : null, { status, headers }));
  }

  webSocketClose(socket: WebSocket): void { this.drop(socket, 1000); }
  webSocketError(socket: WebSocket): void { this.drop(socket, 1011); }

  private drop(socket: WebSocket, code: number): void {
    try { socket.close(code); } catch { /* closed already */ }
    for (const asked of [...this.waiting.values()]) {
      if (asked.socket === socket) asked.done(trouble(502, "The connection to Yingxia was lost. Check with app_state how things stand before trying again."));
    }
  }
}
