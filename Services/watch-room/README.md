# Watch Together rooms

The Worker `yingxia-watch` (yingxia-watch.getmegaportal.com) keeps the rooms of Watch Together: who is there, what is said,
which title is on, and where the picture is. No video passes through it. A room
knows a title by its name, year, TMDB number and episode, or a live channel by its name. Every viewer's app finds that in the
viewer's own sources.

An explicit grant lets one seat receive a public HTTPS CMS endpoint, its type and a numeric video ID.
The service sees these fields. Guests fetch their own catalog details. Subscription documents, drive sign-ins,
playlist links and plugin configuration stay off the loan channel. Public Bilibili IDs remain visible to everyone.
A grant survives a brief reconnect and ends on revocation, seat expiry, departure, host transfer or room deletion.
Revocation cannot invalidate a copied public URL.

| File | What it is |
| --- | --- |
| `src/room.ts` | A room's rules, without network or storage |
| `src/index.ts` | The routes, and one Durable Object per room |
| `src/page.ts` | The invitation a link opens in a browser |
| `test/room.test.ts` | The rules, and the Worker in Miniflare |
| `test/serve.mjs` | A room server for the simulators |

## Routes

- `POST /v1/rooms` with a Yingxia session: a new room, `{ code, pass }`.
- `GET /v1/rooms/<code>`: its title and who is there, for the invitation page.
- `GET /v1/rooms/<code>/socket`: the room itself, a WebSocket. A Yingxia session, or on a SharePlay call the room's `pass` and a
  name. The pass is only ever in the SharePlay activity, never in a link.
- `GET /<code>`: the invitation page, which opens `yingxia://watch/<code>`.

## Rules

- Ten seats. A dropped connection keeps its seat for 45 seconds. When the host leaves, whoever has been there longest is host.
- Everyone may pause, skip and change the episode, unless the host keeps that to themselves.
- The host's Play starts 6.5 seconds later for everyone: three to count down, the rest for slow players to open.
- Live TV is live: `play` does nothing in a room that watches a channel; changing the channel takes everyone along.
- The last 60 messages are kept while the room is open. A room is deleted, with everything in it, 30 minutes after the last
  person left, or a day after it opened.

## Cost

The object sleeps between messages (WebSocket hibernation), answers pings without waking, and sets one alarm rather than any
timer. A two-hour film for ten people is a few thousand messages, a fraction of a cent.

## Trying it

```sh
node --test test/*.test.ts
node test/serve.mjs 8797   # sessions "viewer-<name>-…" are signed in as <name>
```

A debug build with `-qaWatchRooms http://127.0.0.1:8797 -qaWatchName Ann` uses it. `-qaWatchOpen "<name>|movie|<backdrop>"` opens
a room, `-qaWatchJoin <code>` joins one, and `-qaWatchStart 5` presses Play.
