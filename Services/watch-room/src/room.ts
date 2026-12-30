// What a Watch Together room is and what each message does to it. No sockets and no storage here, so the tests can run it
// by itself; index.ts keeps it in a Durable Object.
//
// A title is only what it is called: every device plays it from its own viewer's sources. For those who don't have it, the
// host's app may lend the room its subscription (`Shared`). Only the people seated in the room are told, and it goes with
// the host or the room.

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
  /// Only the host plays, pauses and seeks.
  locked: boolean;
  started: boolean;
  play: Play;
  grants?: string[];
  shared?: Shared;
  people: Person[];
  messages: Message[];
  next: number;
  /// People the host removed.
  removed: string[];
}

/// What the room sends: to everyone, to everyone but the sender, or only back.
export interface Out { recipient?: string; to: "all" | "others" | "me"; message: Record<string, unknown> }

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
    return ["http:", "https:"].includes(url.protocol) && !url.username && !url.password && !/[?#|]/.test(decodeURIComponent(value)) ? value : undefined;
  } catch { return undefined; }
};
export function readShared(value: unknown, by: string): Shared | undefined {
  if (typeof value !== "object" || value === null) return;
  const given = value as Record<string, unknown>, from = address(given.address);
  const { site, video } = given;
  if (!from || given.list !== undefined || typeof video !== "string") return;
  if (site === "builtin.bilibili") {
    if (/^BV[0-9A-Za-z]{8,12}$/.test(video) && from === "https://www.bilibili.com/video/" + video ||
        /^season_[0-9]{1,12}$/.test(video) && from === "https://www.bilibili.com/bangumi/play/ss" + video.slice(7))
      return { address: from, site, video, by };
    return;
  }
  if ((site !== "cms-1" && site !== "cms-4") || !/^[0-9]{1,18}$/.test(video) ||
      !/^https:\/\/[a-zA-Z0-9.-]+\/(?:index[.]php\/)?api[.]php\/provide\/vod\/?$/.test(from)) return;
  return { address: from, site, video, by };
}
/// Whoever lent it is gone, or it was for another title. `off`: its owner took it back, so nobody goes on with it.
const taken = (off = false): Out => ({ to: "all", message: { type: "shared", off } });
// A public Bilibili page identifies the work even for viewers using their own account.
function visible(room: Room, id: string): Shared | undefined {
  const s = readShared(room.shared, room.host);
  if (s && room.shared?.by === room.host && (id === room.host || room.grants?.includes(id) || s.site === "builtin.bilibili")) return s;
}

function distribute(room: Room): Out[] {
  return room.people.map(({ id }) => ({
    to: "all", recipient: id, message: { type: "shared", shared: visible(room, id), off: true,
      grants: id === room.host ? room.grants ?? [] : undefined }
  }));
}

function takeBack(room: Room): Out[] {
  room.grants = room.grants?.filter(id => room.people.some(p => p.id === id));
  if (!room.people.some(p => p.id === room.host) || room.shared && room.shared.by !== room.host) room.grants = [];
  if (!room.shared || room.shared.by === room.host && room.people.some(p => p.id === room.host)) return [];
  delete room.shared;
  return [taken(true)];
}

export function create(code: string, pass: string, title: Title, host: string, now: number): Room {
  return { code, pass, title, host, locked: false, started: false, play: { playing: false, position: 0, at: now }, people: [], messages: [], next: 1, removed: [] };
}

export const present = (room: Room): Person[] => room.people.filter((person) => person.away === undefined);
const people = (room: Room): Out => ({ to: "all", message: { type: "people", people: room.people, host: room.host } });

/// Everything someone needs who just came in.
export function snapshot(room: Room, id: string, now: number): Record<string, unknown> {
  const { removed: _, next: __, ...shown } = room;
  return { type: "hello", you: id, now, room: { ...shown, canGrant: true, shared: visible(room, id), grants: id === room.host ? room.grants ?? [] : undefined } };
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
  return [people(room), ...outs.filter((out) => out.message.type !== "people")];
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

/// The host left: whoever has been here longest is host. An empty room keeps its host, who may come back.
function passOn(room: Room): void {
  if (room.people.some((person) => person.id === room.host)) return;
  const next = present(room)[0] ?? room.people[0];
  if (next) room.host = next.id;
}

const position = (value: unknown): number | undefined => (typeof value === "number" && Number.isFinite(value) && value >= 0 && value < 360_000 ? value : undefined);

/// One message from someone in the room.
export function act(room: Room, id: string, message: Record<string, unknown>, now: number): Out[] {
  const me = room.people.find((person) => person.id === id);
  if (!me) return [];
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
      const lent = other && room.shared ? [taken(true)] : [];
      if (other) { delete room.shared; room.grants = []; }
      room.title = title;
      room.play = { playing: room.started, position: 0, at: now, by: id };
      for (const person of room.people) if (person.id !== id) person.status = "finding";
      return [{ to: "all", message: { type: "title", title, play: room.play, now } }, people(room), ...lent];
    }
    case "grant": {
      const target = room.people.find(p => p.id === message.person);
      if (!isHost || !target || target.id === id || me.away !== undefined) return [];
      const grants = new Set(room.grants);
      if (message.shared == null) {
        grants.delete(target.id);
        if (!grants.size) delete room.shared;
      } else {
        const shared = readShared(message.shared, id);
        if (!shared || target.away !== undefined) return [];
        if (room.shared?.address !== shared.address || room.shared?.list !== shared.list) grants.clear();
        room.shared = shared;
        grants.add(target.id);
      }
      room.grants = [...grants];
      return distribute(room);
    }
    case "share": {
      if (!isHost) return [];
      if (message.shared === undefined || message.shared === null) {
        if (!room.shared) return [];
        delete room.shared; room.grants = [];
        return [taken(true)];
      }
      const shared = readShared(message.shared, id);
      if (!shared) return [];
      if (room.shared?.address !== shared.address || room.shared?.list !== shared.list) room.grants = [];
      room.shared = shared;
      return distribute(room);
    }
    case "chat": {
      const words = text(message.text, TEXT_LIMIT);
      if (!words) return [];
      const said: Message = { id: room.next++, by: id, name: me.name, avatar: me.avatar, text: words, at: now };
      room.messages.push(said);
      if (room.messages.length > KEPT_MESSAGES) room.messages.splice(0, room.messages.length - KEPT_MESSAGES);
      return [{ to: "all", message: { type: "chat", message: said } }];
    }
    case "react": {
      const reaction = REACTIONS.find((reaction) => reaction === message.reaction);
      return reaction ? [{ to: "others", message: { type: "react", by: id, reaction } }] : [];
    }
    case "lock":
      if (!isHost || typeof message.locked !== "boolean") return [];
      room.locked = message.locked;
      return [{ to: "all", message: { type: "lock", locked: room.locked } }];
    case "host": {
      const next = room.people.find((person) => person.id === message.person);
      if (!isHost || !next) return [];
      if (next.id === id) return [];
      room.grants = [];
      const revoked = room.shared ? [taken(true)] : [];
      delete room.shared;
      room.host = next.id;
      return [people(room), ...revoked];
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
