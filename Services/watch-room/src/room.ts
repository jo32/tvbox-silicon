// What a Watch Together room is and what each message does to it. No sockets and no storage here, so the tests can run it
// by itself; index.ts keeps it in a Durable Object.
//
// A title is only what it is called: every device plays it from its own viewer's sources. For those who don't have it, the
// host's app may lend its subscription (`Shared`) to the people the host says yes to, one by one (`grants`). It goes with the
// host or the room.

export const SEATS = 10;
/// How many of the last messages someone who joins late sees.
export const KEPT_MESSAGES = 60;
export const TEXT_LIMIT = 300;
/// How long the seat of someone whose connection dropped is kept, in milliseconds.
export const GRACE = 45_000;
/// From the host's Play to the first moment of the title: the countdown, then a little time for every player to open.
export const COUNTDOWN = 6_500;

export const REACTIONS = ["heart", "laugh", "wow", "cry", "clap", "fire"] as const;
const STATUSES = ["choosing", "finding", "ready", "missing", "watching", "paused", "buffering"] as const;
export type Status = (typeof STATUSES)[number];

export interface Title {
  name: string;
  year?: number;
  /// TMDB's, when the title is known there.
  tmdb?: number;
  kind?: "movie" | "tv" | "live";
  /// A live channel that is a streaming platform's public room: `<platform>-live://room/<id>`.
  room?: string;
  original?: string;
  poster?: string;
  backdrop?: string;
  season?: number;
  /// The episode's number and name, for a series.
  episode?: number;
  episodeName?: string;
}

/// The host's subscription, lent to the room, and where in it the title is.
export interface Shared {
  address: string;
  /// The source's key and the title's ID there.
  site?: string;
  video?: string;
  /// For live TV: the playlist's address.
  list?: string;
  by: string;
}

export interface Person {
  id: string;
  name: string;
  avatar?: string;
  status: Status;
  joined: number;
  /// Since when their connection is gone.
  away?: number;
}

export interface Message { id: number; by: string; name: string; avatar?: string; text: string; at: number }

/// Where the picture is: `position` seconds at the moment `at`.
export interface Play { playing: boolean; position: number; at: number; by?: string }

export interface Room {
  code: string;
  /// Lets someone in without a Yingxia account: SharePlay carries it to the people on the call.
  pass: string;
  title: Title;
  host: string;
  needsHost?: boolean;
  /// Only the host plays, pauses and seeks.
  locked: boolean;
  tracks?: { audio?: string; subtitles?: string };
  started: boolean;
  play: Play;
  shared?: Shared;
  /// Who the host lends to. Missing for an app from before it asked: that one lends to everyone in the room.
  grants?: string[];
  people: Person[];
  messages: Message[];
  next: number;
  /// People the host removed.
  removed: string[];
  /// People the host muted, even if they leave and come back.
  muted?: string[];
}

/// What the room sends: to everyone, to everyone but the sender, or only back.
export interface Out { to: "all" | "others" | "me"; message: Record<string, unknown>; /** Only this person, on all their devices. */ only?: string }

export function text(value: unknown, limit: number): string | undefined {
  if (typeof value !== "string") return undefined;
  // Control and direction characters can hide or reorder what others read.
  const clean = value.replace(/[\u0000-\u001f\u007f-\u009f\u200e\u200f\u202a-\u202e\u2066-\u2069]+/g, " ").trim();
  return clean ? [...clean].slice(0, limit).join("") : undefined;
}

const whole = (value: unknown, most: number): number | undefined => (Number.isInteger(value) && (value as number) >= 0 && (value as number) <= most ? (value as number) : undefined);

/// Pictures come only from TMDB: a source's own cover would tell everyone which source the host uses.
function picture(value: unknown): string | undefined {
  if (typeof value !== "string" || value.length > 300) return undefined;
  return /^https:\/\/image\.tmdb\.org\/t\/p\/[A-Za-z0-9_]+\/[A-Za-z0-9_-]+\.(jpg|png|webp)$/.test(value) ? value : undefined;
}

export function readTitle(value: unknown): Title | undefined {
  if (typeof value !== "object" || value === null) return undefined;
  const given = value as Record<string, unknown>, name = text(given.name, 120);
  if (!name) return undefined;
  const title: Title = {
    name, year: whole(given.year, 3000), tmdb: whole(given.tmdb, 1e9), kind: given.kind === "tv" || given.kind === "movie" || given.kind === "live" ? given.kind : undefined,
    room: given.kind === "live" && typeof given.room === "string" && /^[a-z0-9]{2,20}-live:\/\/room\/[\w.-]{1,64}$/.test(given.room) ? given.room : undefined,
    original: text(given.original, 120), poster: picture(given.poster), backdrop: picture(given.backdrop),
    season: whole(given.season, 200), episode: whole(given.episode, 10_000), episodeName: text(given.episodeName, 120),
  };
  return JSON.parse(JSON.stringify(title)) as Title;
}

const address = (value: unknown): string | undefined => {
  if (typeof value !== "string" || value.length > 1500) return undefined;
  try {
    const url = new URL(value);
    // A name and password in it is someone's sign-in.
    return ["http:", "https:"].includes(url.protocol) && !url.username && !url.password ? value : undefined;
  } catch { return undefined; }
};
const key = (value: unknown, limit: number): string | undefined => (typeof value === "string" && value.length > 0 && value.length <= limit ? value : undefined);

export function readShared(value: unknown, by: string): Shared | undefined {
  if (typeof value !== "object" || value === null) return undefined;
  const given = value as Record<string, unknown>, from = address(given.address);
  if (!from) return undefined;
  return JSON.parse(JSON.stringify({ address: from, site: key(given.site, 200), video: key(given.video, 800), list: address(given.list), by })) as Shared;
}
/// Whoever lent it is gone, or it was for another title. `off`: its owner took it back, so nobody goes on with it.
const taken = (off = false): Out => ({ to: "all", message: { type: "shared", off } });
function takeBack(room: Room): Out[] {
  if (room.grants) room.grants = room.grants.filter((id) => room.people.some((person) => person.id === id));
  if (!room.shared) return [];
  const gone = !room.people.some((person) => person.id === room.shared!.by);
  // Whoever lent it can only take it back as the host.
  if (!gone && !(room.grants && room.shared.by !== room.host)) return [];
  delete room.shared;
  if (room.grants) room.grants = [];
  return [taken(!gone)];
}

/// Which Bilibili title it is, without the subscription: that is everyone's.
function page(shared: Shared): Shared | undefined {
  const video = shared.site === "builtin.bilibili" ? shared.video ?? "" : "";
  const at = /^BV[0-9A-Za-z]{8,12}$/.test(video) ? "video/" + video : /^season_[0-9]{1,12}$/.test(video) ? "bangumi/play/ss" + video.slice(7) : undefined;
  return at ? { address: "https://www.bilibili.com/" + at, site: shared.site, video, by: shared.by } : undefined;
}
/// What someone may know of it: all of it once the host said yes to them.
function visible(room: Room, id: string): Shared | undefined {
  const { shared, grants } = room;
  return !shared || !grants || id === shared.by || grants.includes(id) ? shared : page(shared);
}
/// Tells each person what changed for them, and the host who has it now.
function retell(room: Room, change: () => void): Out[] {
  const before = new Map(room.people.map(({ id }) => [id, JSON.stringify(visible(room, id))]));
  change();
  return room.people.flatMap(({ id }): Out[] => {
    const shared = visible(room, id);
    if (id !== room.host && before.get(id) === JSON.stringify(shared)) return [];
    return [{ to: "all", only: id, message: { type: "shared", shared, off: !shared, grants: id === room.host ? room.grants : undefined } }];
  });
}

export function create(code: string, pass: string, title: Title, host: string, now: number): Room {
  return { code, pass, title, host, locked: false, started: false, play: { playing: false, position: 0, at: now }, people: [], messages: [], next: 1, removed: [] };
}

export const present = (room: Room): Person[] => room.people.filter((person) => person.away === undefined);
/// Only the people still in the room are shown.
const seats = (room: Room) => room.people.map((person) => ({ ...person, muted: room.muted?.includes(person.id) ?? false }));
const people = (room: Room): Out => ({ to: "all", message: { type: "people", people: seats(room), host: room.host } });

/// Everything someone needs who just came in.
export function snapshot(room: Room, id: string, now: number): Record<string, unknown> {
  const { removed: _, next: __, muted: ___, ...shown } = room;
  return { type: "hello", you: id, now, room: { ...shown, people: seats(room), canMute: true,
    canGrant: true, shared: visible(room, id), grants: id === room.host ? room.grants : undefined } };
}

/// Takes a seat, or takes back the one still kept. Nothing when the room is full or the host removed them.
export function join(room: Room, who: { id: string; name: string; avatar?: string }, now: number): Out[] | "full" | "removed" {
  if (room.removed.includes(who.id)) return "removed";
  const outs = prune(room, now);
  const seated = room.people.find((person) => person.id === who.id);
  if (seated) {
    delete seated.away;
    seated.name = who.name; seated.avatar = who.avatar;
  } else {
    if (room.people.length >= SEATS) return "full";
    room.people.push({ ...who, status: "choosing", joined: now });
  }
  if (room.needsHost) passOn(room);
  return [people(room), ...outs.filter((out) => out.message.type !== "people"), ...takeBack(room)];
}

/// The connection dropped: the seat is kept for a moment, so a tunnel or another network is not a goodbye.
export function drop(room: Room, id: string, now: number): Out[] {
  const person = room.people.find((person) => person.id === id);
  if (!person || person.away !== undefined) return [];
  person.away = now;
  return [people(room)];
}

/// Nobody is at the picture any more: it waits where it is, rather than running on without them.
export function rest(room: Room, now: number): Out[] {
  if (room.title.kind === "live" || !room.play.playing || now < room.play.at + 20_000) return [];
  if (room.people.some((person) => ["watching", "paused", "buffering"].includes(person.status))) return [];
  room.play = { playing: false, position: room.play.position + (now - room.play.at) / 1000, at: now };
  return [{ to: "all", message: { type: "play", play: room.play, now } }];
}

export function leave(room: Room, id: string): Out[] {
  const before = room.people.length;
  room.people = room.people.filter((person) => person.id !== id);
  if (room.people.length === before) return [];
  passOn(room);
  return [people(room), ...takeBack(room)];
}

/// Lets go of the seats kept too long.
export function prune(room: Room, now: number): Out[] {
  const before = room.people.length;
  room.people = room.people.filter((person) => person.away === undefined || now - person.away < GRACE);
  if (room.people.length === before) return [];
  passOn(room);
  return [people(room), ...takeBack(room)];
}

/// The host left: whoever has been here longest is host. If nobody is here, the first to come in takes over.
function passOn(room: Room): void {
  if (!room.needsHost && room.people.some((person) => person.id === room.host)) return;
  const next = present(room)[0];
  if (!next) { room.needsHost = true; return; }
  makeHost(room, next.id);
  delete room.needsHost;
}

function makeHost(room: Room, id: string): void {
  if (room.host === id) return;
  delete room.tracks;
  if (room.grants) room.grants = [];
  if (room.muted) room.muted = room.muted.filter((person) => person !== id);
  room.host = id;
}

const position = (value: unknown): number | undefined => (typeof value === "number" && Number.isFinite(value) && value >= 0 && value < 360_000 ? value : undefined);

/// One message from someone in the room.
export function act(room: Room, id: string, message: Record<string, unknown>, now: number): Out[] {
  const me = room.people.find((person) => person.id === id);
  if (!me || me.away !== undefined) return [];
  const isHost = room.host === id, controls = isHost || !room.locked;
  /// Said back to someone whose tap did not count, so their player goes back to where everyone is.
  const refused: Out[] = [{ to: "me", message: { type: "play", play: room.play, now } }];
  switch (message.type) {
    case "status": {
      const status = STATUSES.find((status) => status === message.status);
      if (!status || me.status === status) return [];
      me.status = status;
      return [people(room), ...rest(room, now)];
    }
    case "start": {
      if (!isHost) return [];
      const at = now + COUNTDOWN;
      room.started = true;
      room.play = { playing: true, position: position(message.position) ?? 0, at, by: id };
      return [{ to: "all", message: { type: "start", play: room.play, now } }];
    }
    case "play": {
      const where = position(message.position);
      if (where === undefined || typeof message.playing !== "boolean") return [];
      // Live TV is live: nobody stops it or winds it back for the others.
      if (room.title.kind === "live") return [];
      if (!controls || !room.started) return refused;
      const seek = message.seek === true;
      room.play = { playing: message.playing, position: where, at: now, by: id };
      return [{ to: "all", message: { type: "play", play: room.play, now, seek } }];
    }
    case "title": {
      const title = readTitle(message.title);
      if (!title || !controls) return [];
      // Every player goes on to the next episode by itself: only the first to say so changes anything.
      if (same(title, room.title)) return [];
      // Where the host has one title says nothing about another. A playlist has every channel.
      const other = title.kind !== "live" && !same({ ...title, episode: undefined, episodeName: undefined }, { ...room.title, episode: undefined, episodeName: undefined });
      const lent = other && room.shared ? [taken()] : [];
      if (other) delete room.shared;
      room.title = title;
      delete room.tracks;
      room.play = { playing: room.started, position: 0, at: now, by: id };
      for (const person of room.people) if (person.id !== id) person.status = "finding";
      return [{ to: "all", message: { type: "title", title, play: room.play, now } }, people(room), ...lent];
    }
    case "share": {
      if (!isHost) return [];
      if (message.shared === undefined || message.shared === null) {
        if (!room.shared && !room.grants?.length) return [];
        delete room.shared;
        if (room.grants) room.grants = [];
        return [taken(true)];
      }
      const shared = readShared(message.shared, id);
      if (!shared) return [];
      // `granted`: only for the people the host said yes to.
      if (message.granted === true) return retell(room, () => { room.shared = shared; room.grants ??= []; });
      room.shared = shared; delete room.grants;
      return [{ to: "all", message: { type: "shared", shared } }];
    }
    case "grant": {
      if (!isHost || message.person === id || !room.people.some((person) => person.id === message.person)) return [];
      const person = message.person as string, shared = message.shared == null ? undefined : readShared(message.shared, id);
      if (message.shared != null && !shared) return [];
      return retell(room, () => {
        // Yes to one subscription is not yes to another.
        const others = shared && room.shared && !page(room.shared) && room.shared.address !== shared.address ? [] : (room.grants ?? []).filter((other) => other !== person);
        room.grants = shared ? [...others, person] : others;
        if (shared) room.shared = shared;
        else if (!others.length && room.shared) { const known = page(room.shared); if (known) room.shared = known; else delete room.shared; }
      });
    }
    case "tracks": {
      const title = readTitle(message.title);
      if (!isHost || me.away !== undefined || !room.started || !title || !same(title, room.title)) return [];
      const tracks = message.tracks as Record<string, unknown>;
      if (!tracks || typeof tracks !== "object") return [];
      // No filenames, track IDs or free-form source metadata.
      const valid = (tag: unknown) => tag === undefined || typeof tag === "string" && /^[a-z]{2,3}(-[a-z]{2,4})?:[0-7]$/.test(tag);
      if (!valid(tracks.audio) || tracks.subtitles !== "off" && !valid(tracks.subtitles)) return [];
      room.tracks = { audio: tracks.audio as string | undefined, subtitles: tracks.subtitles as string | undefined };
      return [{ to: "all", message: { type: "tracks", tracks: room.tracks } }];
    }
    case "chat": {
      if (room.muted?.includes(id)) return [];
      const words = text(message.text, TEXT_LIMIT);
      if (!words) return [];
      const said: Message = { id: room.next++, by: id, name: me.name, avatar: me.avatar, text: words, at: now };
      room.messages.push(said);
      if (room.messages.length > KEPT_MESSAGES) room.messages.splice(0, room.messages.length - KEPT_MESSAGES);
      return [{ to: "all", message: { type: "chat", message: said } }];
    }
    case "react": {
      if (room.muted?.includes(id)) return [];
      const reaction = REACTIONS.find((reaction) => reaction === message.reaction);
      return reaction ? [{ to: "others", message: { type: "react", by: id, reaction } }] : [];
    }
    case "mute": {
      const { person, on } = message;
      if (!isHost || typeof on !== "boolean" || typeof person !== "string" || person === id || !room.people.some((other) => other.id === person)) return [];
      const muted = room.muted ?? [];
      if (muted.includes(person) === on) return [];
      room.muted = on ? [...muted, person] : muted.filter((other) => other !== person);
      return [people(room)];
    }
    case "lock":
      if (!isHost || typeof message.locked !== "boolean") return [];
      room.locked = message.locked;
      return [{ to: "all", message: { type: "lock", locked: room.locked } }];
    case "host": {
      const next = room.people.find((person) => person.id === message.person);
      if (!isHost || !next || next.away !== undefined) return [];
      makeHost(room, next.id);
      return [people(room), ...takeBack(room)];
    }
    case "remove":
      if (!isHost || typeof message.person !== "string" || message.person === id) return [];
      if (!room.people.some((person) => person.id === message.person)) return [];
      room.removed.push(message.person);
      return leave(room, message.person);
    case "time":
      return [{ to: "me", message: { type: "time", sent: message.sent, now } }];
    default:
      return [];
  }
}

export function same(a: Title, b: Title): boolean {
  const work = a.tmdb !== undefined && b.tmdb !== undefined ? a.tmdb === b.tmdb && a.kind === b.kind : a.name === b.name;
  return work && (a.season ?? 0) === (b.season ?? 0) && (a.episode ?? 0) === (b.episode ?? 0)
    && (a.episode !== undefined || (a.episodeName ?? "") === (b.episodeName ?? ""));
}
