// The player layout API (ScriptAssets/player/guide.md). A layout is `export default (context) => view`: it answers with a
// tree of views, which the app measures and draws natively. The script runs when something it can see changes or one
// of its handlers is called, never for a frame; what moves with the video (`player.progress`) is a live value the app follows.
"use strict";
(() => {
  // Nothing outside this file is reachable: no network, files, sign-ins or other modules.
  delete globalThis.__host;
  delete globalThis.__tvboxTimerScope;

  let handlers = [], commands = [], states = [], cursor = 0, main = null, counted = 0, run_ = 0;
  // The handlers of the last answers: a tap can come while the next one is on its way.
  const kept = new Map();
  // A page of covers has more than a player.
  let limit = 600;

  const plain = value => value && typeof value === "object" && !Array.isArray(value) && !(value instanceof View) && !(value instanceof Live);
  const flat = list => list.flat(Infinity).filter(item => item !== null && item !== undefined && item !== false && item !== true && item !== "");
  const handler = (action, what) => {
    if (typeof action !== "function") throw new TypeError(what + " needs a function");
    handlers.push(action);
    return handlers.length - 1;
  };
  const number = (value, what) => {
    if (typeof value === "number" && Number.isFinite(value)) return value;
    throw new TypeError(what + " needs a number");
  };
  // A length: points, or a part of the room there is ("50%").
  const length = (value, what) => value instanceof Live ? value
    : typeof value === "string" && /^\d+(\.\d+)?%$/.test(value) ? { percent: parseFloat(value) / 100 }
    : value === Infinity || value === "fill" ? { fill: true } : number(value, what);

  // A number the app reads for itself as the video plays.
  class Live {
    constructor(name, from = 0, to = 1) { this.live = name; this.from = from; this.to = to; }
    /// The same value on another scale: `player.progress.map(20, 80)`.
    map(from, to) { return new Live(this.live, number(from, "map()"), number(to, "map()")); }
    toJSON() { return { live: this.live, from: this.from, to: this.to }; }
    valueOf() { throw new TypeError("A live value has no number in the script. Give it to a view: Capsule().width(player.progress)"); }
  }

  // The parts with glass of their own.
  const PLATED = new Set(["Back", "PlayPause", "SkipBack", "SkipForward", "FullScreen", "Lock", "SaveFrame", "SeekBar", "Tags"]);

  class View {
    constructor(kind, options, children) {
      if (++counted > limit) throw new RangeError("A layout can have at most " + limit + " views");
      this.k = kind; this.o = options || {}; this.c = children || []; this.m = [];
    }
    with(name, value) { this.m.push([name, value === undefined ? {} : value]); return this; }

    padding(value = 16) {
      if (!plain(value)) { const all = number(value, "padding()"); return this.with("padding", { top: all, left: all, bottom: all, right: all }); }
      const { horizontal = 0, vertical = 0 } = value;
      return this.with("padding", { top: value.top ?? vertical, bottom: value.bottom ?? vertical, left: value.left ?? horizontal, right: value.right ?? horizontal });
    }
    frame(options) {
      const out = {};
      for (const [key, value] of Object.entries(options || {})) out[key] = key === "align" ? String(value) : length(value, "frame()");
      return this.with("frame", out);
    }
    width(value) { return this.frame({ width: value }); }
    height(value) { return this.frame({ height: value }); }
    minWidth(value) { return this.frame({ minWidth: value }); }
    maxWidth(value) { return this.frame({ maxWidth: value }); }
    minHeight(value) { return this.frame({ minHeight: value }); }
    maxHeight(value) { return this.frame({ maxHeight: value }); }
    /// Takes all the room there is and stands at one side or corner of it: "top", "bottomTrailing", "center"…
    align(where) { return this.frame({ minWidth: 0, minHeight: 0, maxWidth: "fill", maxHeight: "fill", align: where }); }
    /// A part of the player or a symbol: its size across.
    size(value) { if (value !== null && value !== undefined) this.o.size = number(value, "size()"); return this; }
    /// Larger or smaller as a whole, with the room it takes.
    scale(value) { return this.with("scale", number(value, "scale()")); }
    offset(x, y = 0) { return this.with("offset", { x: x instanceof Live ? x : number(x, "offset()"), y: number(y, "offset()") }); }
    opacity(value) { return this.with("opacity", number(value, "opacity()")); }
    background(fill, radius) { return this.with("background", { view: fill instanceof View ? fill : Rectangle().fill(fill).cornerRadius(radius ?? 0) }); }
    overlay(view) { if (!view) return this; return this.with("overlay", { view }); }
    /// The player's glass behind it: `glass()`, `glass(12)` for its corners, `glass({ radius, style: "clear", tint: "#ff5a5f55" })`,
    /// or `glass(false)` for none. A part that comes with glass of its own keeps that one, or has yours in its place.
    glass(value = true) {
      if (value === null) value = true;
      const own = !onPage && this.k === "part" && PLATED.has(this.o.name);
      if (value === false) { this.o.plain = true; return this; }
      if (value === true) { if (own) { this.o.plain = false; return this; } return this.with("glass"); }
      if (own) this.o.plain = true;
      if (!plain(value)) return this.with("glass", { radius: number(value, "glass()") });
      const out = { style: value.style === "clear" ? "clear" : "regular" };
      if (value.radius !== undefined && value.radius !== null) out.radius = number(value.radius, "glass()");
      if (value.tint) out.tint = String(value.tint);
      return this.with("glass", out);
    }
    fill(value) { this.o.fill = value; return this; }
    stroke(color, width = 1) { this.o.stroke = { color, width: number(width, "stroke()") }; return this; }
    cornerRadius(value) { this.o.radius = number(value, "cornerRadius()"); return this; }
    shadow(radius = 4, color = "#00000099") { if (onPage) return this.with("shadow", { radius: number(radius, "shadow()"), color: String(color) }); this.o.shadow = { radius: number(radius, "shadow()"), color }; return this; }
    color(value) { this.o.color = value; return this; }
    font(size, weight, design) { this.o.font = { size: number(size, "font()"), weight: weight || "regular", ...(design ? { design: String(design) } : {}) }; return this; }
    /// One of the player's own parts without its glass, as `glass(false)`.
    plain() { this.o.plain = true; return this; }
    /// Keeps the part's room while the video doesn't offer it.
    keepsPlace() { this.o.keepsPlace = true; return this; }
    /// Steps aside while the seek bar is held, so the frame over it is in view.
    hidesWhileScrubbing() { return this.with("scrub"); }
    /// Notices that drop from the top of the picture come under this.
    topBar() { return this.with("topBar"); }
    /// Moves to its next place instead of jumping there: "spring", or seconds.
    animation(value = "spring") { return this.with("animation", typeof value === "number" ? { duration: value } : { spring: true }); }
    // On the app's pages only.
    /// Turned by degrees; out of focus; cut to rounded corners; as wide as `value` times its height.
    rotation(degrees) { return this.with("rotation", number(degrees, "rotation()")); }
    blur(radius) { return this.with("blur", number(radius, "blur()")); }
    clip(radius = 0) { return this.with("clip", number(radius, "clip()")); }
    ratio(value) { return this.with("ratio", number(value, "ratio()")); }
    /// Called when it comes on screen, to ask for more of a list. It can change `state`, and nothing else.
    onAppear(action) { return this.with("appear", handler(action, "onAppear()")); }
    onTap(action) { return this.with("tap", handler(action, "onTap()")); }
    onLongPress(action) { return this.with("press", handler(action, "onLongPress()")); }
    /// `player.scrub`: dragging across it moves through the video. Otherwise your function, called when the finger lifts.
    onDrag(action) { return this.with("drag", action === scrub ? { scrub: true } : { handler: handler(action, "onDrag()") }); }
    toJSON() { return { k: this.k, o: this.o, m: this.m, c: this.c }; }
  }

  const scrub = () => { throw new TypeError("player.scrub goes to onDrag()"); };
  const stack = kind => (...items) => {
    const options = plain(items[0]) ? items.shift() : {};
    const children = flat(items).map(item => item instanceof View ? item : Text(item));
    return new View(kind, options, children);
  };
  const Text = (value, options) => new View("text", { ...(options || {}), text: value instanceof Live ? value : String(value) });
  const Rectangle = () => new View("shape", { radius: 0 });
  const views = {
    VStack: stack("v"), HStack: stack("h"), ZStack: stack("z"),
    /// The first of its views that fits the width there is, or the last.
    ViewThatFits: stack("fits"),
    Spacer: () => new View("spacer"),
    Text, Rectangle,
    Icon: name => new View("icon", { name: String(name) }),
    RoundedRectangle: radius => new View("shape", { radius: number(radius, "RoundedRectangle()") }),
    Capsule: () => new View("shape", { capsule: true }),
    Circle: () => new View("shape", { circle: true }),
    /// Darkens the picture along an edge of the screen, past the safe area.
    Shade: (edge, height = 150) => new View("shade", { edge: edge === "bottom" ? "bottom" : "top", height: number(height, "Shade()") }),
    /// From the top down, or `{ to: "trailing" }`, `"bottomTrailing"`…, or `{ radial: true }` from the middle out.
    Gradient: (...colors) => {
      const options = plain(colors.at(-1)) ? colors.pop() : {};
      return { gradient: flat(colors).map(String), ...(options.to ? { to: String(options.to) } : {}), ...(options.radial ? { radial: true } : {}) };
    },
    /// A button of your own: a symbol's name or a view, and what it does.
    Button: (label, action, options) => {
      const face = label instanceof View ? label : new View("icon", { name: String(label), size: 17 }).frame({ width: 44, height: 44 });
      return new View("button", { action: handler(action, "Button()"), label: options?.label ? String(options.label) : "" }, [face]);
    },
  };
  // The player's own parts. One the video doesn't offer takes no room.
  for (const name of ["Back", "Title", "TitleStatus", "Status", "AirPlay", "PictureSize", "PictureAspect", "Favorite", "PictureInPicture",
    "ChangeSource", "SkipIntro", "Audio", "Settings", "PlayPause", "SkipBack", "SkipForward", "Previous", "Next", "Episodes", "Channels", "Guide", "BackToLive",
    "Unmute", "Danmaku", "Subtitles", "Speed", "Rotate", "FullScreen", "Lock", "SaveFrame", "SeekBar", "ReplayBar", "LiveBadge", "Logo", "Tags"]) {
    views[name] = options => new View("part", { ...(options || {}), name });
  }
  // For the app's pages (ScriptAssets/layouts/guide.md): a row that scrolls sideways, a cover, and the detail page's own blocks.
  Object.assign(views, {
    Rail: stack("rail"),
    /// Rows and columns: `{ columns: 3 }`, or as many as fit with `{ min: 110 }`.
    Grid: stack("grid"),
    /// One view at a time, as wide as the page, a swipe apart.
    Pages: stack("pages"),
    /// How much of it is done, 0 to 1: a bar, or a ring with `{ ring: true }`.
    Progress: (value, options) => new View("progress", { value: Math.min(1, Math.max(0, number(value ?? 0, "Progress()"))), ring: !!options?.ring, width: number(options?.width ?? 4, "Progress()"),
      ...(options?.color ? { color: String(options.color) } : {}), ...(options?.track ? { track: String(options.track) } : {}) }),
    /// What is typed goes to `action(text)` after a moment.
    TextField: (text, action, options) => new View("field", { text: String(text ?? ""), prompt: String(options?.prompt ?? ""), action: handler(action, "TextField()") }),
    Toggle: (label, on, action) => new View("toggle", { label: String(label ?? ""), on: !!on, action: handler(action, "Toggle()") }),
    Slider: (value, action, options) => new View("slider", { value: number(value, "Slider()"), from: number(options?.from ?? 0, "Slider()"), to: number(options?.to ?? 1, "Slider()"), label: String(options?.label ?? ""), action: handler(action, "Slider()") }),
    /// A menu that opens at a tap: `Choices("ellipsis", [{ name: "Newest", icon: "clock", on: true, action }])`.
    Choices: (label, items, options) => new View("choices", { label: String(options?.label ?? ""), items: flat([items]).map(one => ({ name: String(one.name), icon: one.icon ? String(one.icon) : "", on: !!one.on, action: handler(one.action, "Choices()") })) },
      [label instanceof View ? label : new View("icon", { name: String(label), size: 17 }).frame({ width: 44, height: 44 })]),
    /// A cover of an item of the data, or its wide picture with `{ wide: true }`. It fills the width it gets.
    Cover: (item, options) => new View("cover", { address: String((typeof item === "string" ? item : options?.wide ? item?.backdrop || item?.poster : item?.poster) || ""),
      ratio: number(options?.ratio ?? (options?.wide ? 16 / 9 : 2 / 3), "Cover()"), radius: number(options?.radius ?? 12, "Cover()"), blur: number(options?.blur ?? 0, "Cover()"), ...(item?.kind === "person" ? { person: true } : {}) }),
  });
  /// A picture of the project: `Picture("pictures/shelf.webp", { ratio: 2 })`.
  views.Picture = (path, options) => new View("cover", { address: String(path).replace(/^\.\//, ""), ratio: number(options?.ratio ?? 1, "Picture()"), radius: number(options?.radius ?? 0, "Picture()") });
  for (const name of ["Heading", "Actions", "Overview", "Ratings", "Audience", "Calendar", "Cast", "Crew", "Studios", "Genres", "Stills", "Trailer", "Notes", "Facts", "Related",
    "SceneSpace", "Format", "Artwork", "Songs", "Albums", "About", "Book", "Contents", "Chapters", "Bookmarks", "Source",
    "Scrubber", "Transport", "Options", "Lyrics", "LyricLine", "Queue", "Menu", "Previous", "Shuffle", "Repeat"])
    views[name] = options => new View("part", { ...(options || {}), name });
  /// A section of the app's own page, on a page whose base is standard: `Section("trending")`.
  views.Section = section => new View("part", { name: "Section", section: String(section) });
  for (const [name, make] of Object.entries(views)) Object.defineProperty(globalThis, name, { value: make });

  // A value kept from one run to the next, by the order of the calls.
  const state = initial => {
    const index = cursor++;
    if (!(index in states)) states[index] = initial;
    return {
      get value() { return states[index]; },
      set value(next) { this.set(next); },
      set(next) { states[index] = next; },
      toggle() { this.set(!states[index]); },
    };
  };
  const run = (name, value) => { commands.push(value === undefined ? { name } : { name, value }); };
  const actions = { scrub };
  for (const name of ["playPause", "next", "previous", "settings", "episodes", "channels", "guide", "subtitles", "audio", "source", "favorite",
    "pictureInPicture", "rotate", "fullScreen", "lock", "saveFrame", "unmute", "backToLive", "close"]) actions[name] = () => run(name);
  actions.skip = seconds => run("skip", number(seconds, "skip()"));
  const live = {};
  for (const name of ["progress", "buffered", "time", "duration", "remaining"]) live[name] = new Live(name);

  // What a page asked the app for, by question. `undefined` until the answer is there, which runs the script again.
  // The last 100 answers are kept, the least recently asked let go first, so a page that keeps asking new
  // questions (a search for each word typed) doesn't run out of room and fall back to the app's own page.
  const answers = new Map();
  let asks = [];
  const load = (name, options = {}) => {
    const key = JSON.stringify([String(name), options]);
    let found = answers.get(key);
    // An answer that never came (no network, say) is asked again once the page has run a while without it,
    // not on the very next run, which would ask and fail in a circle while the network is still away.
    if (found && found.failed !== undefined && run_ - found.failed >= 20) { answers.delete(key); found = undefined; }
    if (!found) {
      if (answers.size >= 100) {
        // Not one this run or the last one used: a page that needs them all would ask in a circle.
        for (const [old, kept] of answers) if (kept.used < run_ - 1) { answers.delete(old); break; }
        if (answers.size >= 100) throw new RangeError("A page can ask 100 questions at once");
      }
      answers.set(key, {}); asks.push({ key, name: String(name), options });
      return undefined;
    }
    found.used = run_; answers.delete(key); answers.set(key, found);
    if (found.error) throw new Error(found.error);
    return found.value;
  };
  const open = item => { commands.push({ name: "open", text: String(typeof item === "string" ? item : item?.id ?? "") }); };

  // Asks again, and keeps the answer there is until the new one comes. Not while drawing: each answer draws, and would ask again.
  const reload = (name, options = {}) => { if (drawing) return; const key = JSON.stringify([String(name), options]); if (answers.has(key)) asks.push({ key, name: String(name), options }); };
  const about = item => String(typeof item === "string" ? item : item?.id ?? "");

  // What a page can do besides `open`: the music, and what the music player shows in the cover's place.
  const does = { open, load, reload, version: 2,
    play: item => { commands.push({ name: "play", text: about(item) }); },
    favorite: item => { commands.push({ name: "favorite", text: about(item) }); },
    haptic: () => run("haptic"),
    /// Kept for all pages of the layout, and after a restart; `page.saved` has it.
    save: (key, value) => { commands.push({ name: "save", text: JSON.stringify({ [String(key)]: value ?? null }) }); last = { ...last, saved: { ...last.saved, [String(key)]: value } }; },
    /// By name, as a scene's: `page.run("refresh")`.
    run: (name, value) => { commands.push(typeof value === "number" ? { name: String(name), value } : value === undefined || value === null ? { name: String(name) } : { name: String(name), text: about(value) }); }, seek: seconds => run("seek", number(seconds, "seek()")),
    show: panel => { commands.push({ name: "show", text: panel ? String(panel) : "" }); } };
  for (const name of ["playPause", "next", "previous", "shuffle", "repeat", "close"]) does[name] = () => run(name);

  let last = {}, onPage = false, drawing = false;
  const render = () => {
    handlers = []; cursor = 0; counted = 0;
    let view;
    drawing = true;
    try { view = onPage
      ? main({ page: Object.freeze({ ...last, ...does }), state })
      : main({ player: Object.freeze({ ...last, isFullScreen: last.fullScreen, ...live, ...actions }), state }); } finally { drawing = false; }
    if (!(view instanceof View)) throw new TypeError("The layout has to return a view, such as ZStack(…)");
    kept.set(++run_, handlers);
    kept.delete(run_ - 5);
    return view;
  };
  const answer = view => { const out = { view, commands, asks, run: run_, handlers: handlers.length }; commands = []; asks = []; return out; };

  Object.defineProperty(globalThis, "__layout", { value: Object.freeze({
    use(module) {
      if (typeof module.default !== "function") throw new TypeError("A layout file needs `export default ({ player, state }) => …`, or ({ page, state }) for a page");
      main = module.default;
      const text = value => typeof value === "string" ? value.slice(0, 200) : "";
      globalThis.__layoutInfo = { name: text(module.name), author: text(module.author), version: text(module.version) };
    },
    // Only a touch asks the player for something: asked while drawing, each answer would ask again.
    render(player) { last = player; onPage = false; const view = render(); commands = []; return answer(view); },
    page(data) { last = { ...data, saved: data.saved || {} }; onPage = true; limit = 4000; const view = render(); commands = []; return answer(view); },
    answered(key, value, error) { answers.set(key, value === undefined && !error ? { failed: run_, used: run_ } : { value, error, used: run_ }); const view = render(); commands = []; return answer(view); },
    call(index, value, run) {
      const action = kept.get(run)?.[index];
      if (action) action(value);
      const asked = commands;
      commands = [];
      const view = render();
      commands = asked;
      return answer(view);
    },
  }) });
})();
