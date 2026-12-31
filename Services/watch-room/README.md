# Watch Together rooms

The Worker `yingxia-watch` (yingxia-watch.getmegaportal.com) keeps the rooms of Watch Together: who is there, what is said,
which title is on, and where the picture is. No video passes through it. A room
knows a title by its name, year, TMDB number and episode, or a live channel by its name. Every viewer's app finds that in the
viewer's own sources.

For friends who don't have the title, the host's app lends the room its subscription: the address, and which title in it. Only
people seated in the room are sent it, never the invitation page. It is forgotten when the host turns it off or leaves, and
with the room. Their apps use it in that room only, and add it to nothing. The host's sign-ins are never sent.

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
  If the room empties, the first person back becomes host. In a new room the creator is host even if a guest arrives first.
- Everyone may pause, skip and change the episode, unless the host keeps that to themselves.
- When `hello.room.canMute` is true, only the host may send `{ "type": "mute", "person": "<id>", "on": true }` for someone
  else in the room. Use `false` to let them speak again. Both `hello.room.people` and `people` carry each person's `muted` flag.
  The room ignores their `chat` and `react` even after they reconnect, leave and return, or the host changes. Becoming host
  lifts that person's mute.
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
