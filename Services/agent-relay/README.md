# yingxia-agents

Lets a viewer's own agent (Claude Code, Codex, Cursor…) reach Yingxia from any network, with nothing else to install.
Part of Connect Agents; see "Other agents" in [Docs/agent.md](../../Docs/agent.md).

- **The app** (`Sources/TVCore/Agent/AgentRelay.swift`) opens a WebSocket to `/v1/connect` with a secret made from its
  key. Its address is the start of that secret's SHA-256, so nobody else can take its place. The secret doesn't give
  away the key. A new key means a new address.
- **An agent** posts MCP messages to `/<address>/mcp`. They go to the app as they are, `Authorization` included, and
  the app decides. The prompt's script signs its requests and never sends the key; an MCP client that sends
  `Authorization: Bearer <key>` does, over HTTPS and through this Worker's memory.
- **Sign-in:** the app has to be signed in to a Yingxia account. The Worker asks yingxia-accounts (`GET /v1/me`) whose
  session it is and takes a good one for good for ten minutes. An agent needs only the key.
- **Kept or logged:** no messages. For those ten minutes, which account a session's hash belongs to.
- **Cost:** one Durable Object per connected app, asleep between calls (hibernating WebSocket, pings answered without
  waking it). It is awake while an agent waits for an answer.
- **Limits:** 240 requests and 30 connections a minute per IP address (and connections per account), 1 MB a message, 290 s for an answer.

Tests: `node --test test/*.test.ts` runs it in Miniflare (from `website/node_modules`).

Deploy from this folder: `../../website/node_modules/.bin/wrangler deploy`. To turn it off for everyone, delete the
route: apps keep working on the same Wi-Fi.
