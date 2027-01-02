# Layout projects

A layout project is a folder of scripts that draws pages of Yingxia on iPhone and iPad: the player, Watch Now, Explore
(the Discover tab), the Music tab, the bookshelves of Manga and Novels, the pages of a title, a video, an album, an artist, a book and a comic, and the music player. Make one in **Sources › Layouts › New Project**, which asks for the
template to start from (Standard has the app's own pages, section by section), open a zipped one there, or add the web address of a zip.
What you made can be published in the Layout Store there; the app takes the pictures of its pages, with sample titles in them. The assistant, and agents connected to Yingxia, can write one too. One layout is in
use at a time. A page it has no file for stays the app's own, and so does one whose script fails. The ••• button on Watch
Now, Explore, Music and the shelves goes back to the standard layout.

```
project.json
pages/explore.js
pages/watch-now.js
pages/detail.js
shared/look.js          whatever the pages import from each other
pictures/shelf.webp     png, jpg or webp
```

```json
{
  "name": "Gallery", "author": "Me", "version": "1",
  "pages": {
    "explore": { "file": "pages/explore.js", "draw": "scene" },
    "detail": "pages/detail.js"
  }
}
```

| Page | What it is | Views | 3D |
|---|---|---|---|
| `player` | the video player's controls (its own guide: `ScriptAssets/player/guide.md`) | yes | over the video, under the controls |
| `watch-now` | Watch Now, on iPhone | yes | the whole page, or behind views |
| `explore` | the Discover tab | yes | the whole page, or behind views |
| `music` | the Music tab | yes | the whole page, or behind views |
| `comics`, `books` | the bookshelf of the Manga page; of the Novels page | yes | the whole page, or behind views |
| `detail` | a title's page, opened from Explore | yes | behind the views |
| `watch` | a source's video, under its player | yes | behind the views |
| `album`, `artist` | an album or a playlist; an artist | yes | behind the views |
| `book`, `comic` | a novel or audiobook; a comic | yes | the whole page, or behind views |
| `music-player` | what is playing, over the whole screen; it goes before the style in Music Settings | yes | behind the views |

Views are drawn natively by the app (SwiftUI, from a script that QuickJS runs). 3D is three.js, drawn by ThreeRT on Metal. Every
page can have both: `"scene"` names the file of the 3D scene that goes with the page's views (see "Views and a scene
together"), `"dark": true` makes a page of views dark in the light appearance too. `"draw": "scene"` gives a scene the whole page,
where the table says so; the other pages hold what only the app has, such as the video, the episodes or the lyrics.

```json
"album": { "file": "pages/album.js", "scene": "scenes/album.js", "dark": true }
```

Scripts are ES modules. They import only files of the project, by relative path (`import { look } from "../shared/look.js"`,
also `.json`), and a scene also `three`, `three/tsl` and a few addons. Files can't import each other in a circle. At most 200 files, 2 MB
of code and 10 MB of pictures; an empty file in a zip is left out.

## The data

Both kinds get what the page shows. An item's `id` is only for `page.open`, and its pictures only for `Cover` and
`page.image`.

```js
// explore and watch-now
{ language: "en-US", lists: [{ id: "trending", title: "Trending This Week", items: [item, …] }] }
// detail and watch
{ title: { id (detail only), name, overview, kind, genres, source, year, rating, minutes, poster, backdrop } }
// album, artist, book, comic
{ language, wide, title: { name, author, kind, overview, genres, tags, source, year, rating, count, status, place, poster }, items: [song or chapter, …] }
// music: `kind` of a list is songs, albums, playlists, charts or recent; `song` plays now, or did last
{ language, song, playing, source, loading, library: [{ id, name, kind, count }], lists: [{ id, title, kind, all, items: [song or album, …] }] }
// comics and books: the shelf in the reader's own order; `filter` is what it is narrowed to
{ language, count, filter, items: [{ id, resume, name, author, poster, progress, read, count, fresh, started, place, audio }, …] }
// music-player
{ language, song, upNext: [song, …], playing, busy, order, repeats, podcast, panel, sideways, wide }
```

- An item of a catalog: `id, name, overview, kind ("movie" or "tv"), year, rating, genres, poster, backdrop`.
- Of what was watched: `id, name, episode, progress (0 to 1), position, duration (seconds), source, poster`.
- Of favorites: `id, name, source, poster`.
- A song: `id, name, artist, album, duration, poster, current` (playing now). `page.open(song)` plays the list from it.
- A chapter: `id, name, read, current` (where reading stopped). `page.open(chapter)` opens it. Only the first 300 songs or
  chapters are in `items`; the page's own part has all of them.
- On a shelf `page.open(item)` opens the book's page and `page.open(item.resume)` reads on. `read` of `count` chapters, `fresh` new ones, `place` in words.
  A `comic` also has `related`, books like those of a shelf.
- In a list of `music`, a song plays and an album opens; `page.open(list.all)` shows all of it. An item of `library` opens its page.
- `kind` is `album` or `playlist`, `artist`, `book` or `audiobook`, `comic`. `count` is how many songs or chapters, `status`
  how a comic stands ("Ongoing") or a book's length, `place` where reading stopped, in words. `wide`: an iPad's room.
  `failed`: why the chapters can't be had, in words; say it and offer `page.run("retry")`. `busy`: the app opens the reader itself once they are in.

Watch Now's lists are `continue` and `favorites`. Explore's have the names of `explore.list` below. **Lists can be empty or
missing, and any value but `id` and `name` can be `null`**: right after a launch nothing has loaded. The page is told when
that changes.

More can be asked for, **on every page but the player**: with `page.load(question, options)` in views, `page.fetch` in a scene.

| About titles and people (TMDB) | Options | Answer |
|---|---|---|
| `explore.list` | `list` (`trending`, `nowPlaying`, `topMovies`…; a wrong one's error names them all), `page` | `items`, `page`, `pages` |
| `explore.search` | `query`, `kind` (`movie` or `tv`), `page` | `items`, `page`, `pages` |
| `explore.filter` | `kind`, `genres` (`["comedy", "crime"]`; a wrong one's error names them all), `language` (`ja`), `from` and `to` (years), `minMinutes`, `maxMinutes`, `sort` (`popular`, `rating`, `newest`), `page` | `items`, `page`, `pages` |
| `explore.title` | `id`: of an item, or `page.title.id` on `detail`, or `title/movie:603` | the item, with `genreList, originalName, tagline, minutes, date, votes, countries, networks, status, logo, studios, stills, cast, crew, seasons, related` |
| `explore.season` | `id`, `season`: one of the numbers in `seasons` | `name, overview, poster`, and episodes in `items`: `number, name, overview, date, minutes, rating, poster` |
| `explore.people` | `query`, or nothing for who is popular | people in `items`: `id, name, role, poster` |
| `explore.person` | `id`: of someone in `cast`, `crew` or `explore.people` | `name, role, overview, birthday, birthplace, poster`, and their titles in `items`, with `role` |
| `explore.upcoming` | | what is still to come: items with `date` |
| `explore.calendar` | `kind` (`tv` or `anime`), for `tv` a `region` (`all`, `cn`, `hktw`, `us`, `jp`, `kr`, `gb`) | this week's `days`: `date, weekday` (1 is Monday)`, today`, and `items` with `season, episode, time, network`. Show `credits`, whose data it is |
| `explore.douban` | `list`: `movies`, `tv` or `variety` | what is hot on Douban |
| `explore.brands` | | `networks` and `studios`: `name, poster`, and `list` for `explore.list` |
| `explore.ratings` | `items`: 60 titles at most, as they came in an answer | `items`: `id, ratings`, in that order. For titles whose `ratings` is null, as those followed |

A title's `ratings` are other sites' scores, those there are: `douban`, `imdb`, `trakt` (of 10), `letterboxd` (of 5), `metacritic`,
`rottenTomatoes` and `rottenTomatoesAudience` (of 100).

| About Yingxia's viewers | Options | Answer |
|---|---|---|
| `yingxia.popular` | | what is watched most now |
| `yingxia.commented` | | what is written about most: items with `count` and the newest `notes` |
| `yingxia.notes` | `id` of a title, `page` | `count`, `more`, and `items`: `text, date, person` |
| `yingxia.audience` | `id` of a title | `count`, and who watched it last in `items` |
| `yingxia.audience` | `items`: 40 titles at most | `items`: `id, count, people` (the last three) |

A person is `name, poster, tier` (`pro`, `core` or `member`). With Show Who Watched off, nobody is listed.

| About this device | Options | Answer |
|---|---|---|
| `watch.continue`, `watch.history`, `watch.favorites` | `limit` | `items` |
| `watch.following` | `limit` | the series followed, as items of Explore, with `next` (or null): `season, episode, episodes` ("7-8")`, date` |
| `live.recent`, `live.favorites` | `limit` | channels: `id, name, group, poster` |
| `downloads.list` | `limit` | `items`: `id, name, episode, status` (`completed`, `downloading`, `paused`, `failed`…)`, progress, size` (bytes)`, poster` |
| `music.now` | `limit` | `song` (or null), `playing`, `duration`, `saved`, and what comes next in `items` |
| `music.recent`, `music.liked` | `limit` | songs |
| `music.playlists` | `limit` | `items`: `id, name, count, poster` |
| `music.playlist` | `id`: of a playlist | `name`, `count`, songs |
| `books.shelf`, `comics.shelf` | `limit` | books as on a shelf, those read last first |
| `item.saved` | `id` | `saved`: whether a title is followed or on the list, or a song liked |
| `app.sections` | | the app's sections that are there now: `id, name, icon` (a symbol); `page.open` goes to one |

| Others | Options | Answer |
|---|---|---|
| `music.search` | `query`, `kind` (`songs`, `artists`, `albums`, `playlists`) | songs, or `id, name, artist, kind, count, year, poster` |
| `page.items` | `from`: more than the first 300 chapters, on `book` and `comic` | `items` |

`limit` is 50 unless given, 300 at most. Answers about this device **stay true**: the page runs again when a song changes, a title is followed or a download
moves on. Ask only for what the page shows. A section the viewer doesn't have (no sources for Manga, say) answers with no items.

```js
// Watch Now with what plays and who is in the last film
const { song, playing } = page.load("music.now") ?? {};
const about = page.load("explore.title", { id: "title/movie:603" });
...
song && HStack(Cover(song, { ratio: 1, radius: 8 }).width(48), Text(song.name), Button(playing ? "pause.fill" : "play.fill", page.playPause)),
about && Rail(about.cast.map(one => VStack(Cover(one, { ratio: 1, radius: 50 }), Text(one.name, { lines: 1 })).width(90).onTap(() => page.open(one)))),
```

**Ask once for a list, not once for each item.** Answers of servers are kept for 5 minutes to an hour and shared by all pages, so asking
again costs nothing and brings nothing new. New questions go four at a time and 60 a minute, the rest wait in line; with 100 waiting
more are refused. What a page asked and doesn't have yet is dropped when it leaves the screen.

There is no other way out: no network, files, accounts or addresses. What a page knows stays on the device.

### What a page can do

| | |
|---|---|
| `page.open(item)` | its page, a person's, a channel, a section of the app (`page.open("section/music")`; the names are in `app.sections`) |
| `page.play(item)` | at once, where `open` shows a page first: what was watched goes on, a playlist plays, a book is read on. Otherwise as `open` |
| `page.favorite(item)` | follows a series, puts a film on the list, likes a song; again takes it back. `item.saved` says which |
| `page.playPause()`, `next()`, `previous()`, `shuffle()`, `repeat()`, `seek(seconds)` | the music, on every page. In a scene `page.run(name, value)` |
| `page.haptic()` | a light tap under the finger |
| `page.save(name, value)` | (views) keeps a choice for all pages of the layout and after a restart: `page.saved.name`. JSON, 20 KB in all; null lets go of it |
| `page.reload(question, options)` | (views) asks again, from a touch or `onAppear`, not while drawing; the last answer stays until the new one comes |
| `page.follow(question, options, action)` | (scenes) as `fetch`, and `action` is called again when the answer changes. It gives a function that ends it |

**Only a touch can open, play or change something.** Asked for while drawing, or by a scene nobody touched in the last 5 seconds, it is left out.
`page.version` is 2 where all of this is there, and missing in an older app.

`away` is true on a shelf, a book and a comic while a reader is open over the page: nobody sees it then, so nothing needs to move. `held` is true on a
book and a comic opened from a shelf whose book already stands in the page's place (`shared/shelf.js`), so that it needn't come in again.

`page.open(name)` also takes a few words, and so does `page.run(name)`: `search`, `source`, `settings`, `refresh`, `player`, `resume` (play or pause) on `music`;
`browse`, `all` (no filter), `refresh` on a shelf; `read`, `favorite`, `select` (choose chapters to download) on a comic that is all scene;
`read`, `favorite` (on or off the shelf), `contents`, `source` on such a book.

## The app's own pages, rearranged

With `"base": "standard"` a page is the app's own, and its script says which section goes where:

```js
// "explore": { "file": "pages/explore.js", "base": "standard" }
export default ({ page }) => VStack({ spacing: 30, align: "leading" },
  page.sections.filter(name => name !== "people").map(name => Section(name)),   // Discover without the people
  Text("That's all for today").font(13).color("secondary").padding({ horizontal: 20 }));
```

`Section(name)` is a section just as the app draws it, with all it can do; one there is nothing for takes no room. Views of your own can stand
between them. New Project › Standard has every page written this way, looking exactly as the app does, with the names in the comments:
change a line, or take `"base"` away and draw the page anew.

- `page.sections`: what Explore, Watch Now and Music show now, in the order set in Edit Layout. The first `page.eager` are laid out at once; put the
  others into `VStack({ lazy: true }, …)`, as `shared/column.js` does, or the page is slow to open.
- `page.wide`: an iPad's room. Detail, book and comic then have one section `top` instead of several. `page.panel`: `lyrics` or `queue` in the music player.
- `detail`: `art, title, facts, actions, overview, ratings, audience, loading, failure, episodes, cast, crew, studios, genres, stills, trailer, notes, about, related, link`.
- `watch`: `heading, extras, actions, banner, tmdb, overview, episodes, related`. `album`: `header, waiting, songs, about, related`. `artist`: `header, waiting, songs, albums, about`.
- `book`, `comic`: `book, heading, actions, about, chapters`, and `related` for a comic. `comics`, `books`: `shelf`. `music-player`: `space, cover, heading, lyrics, panel, controls`.

## Pages of views

```js
export default ({ page, state }) => {
  const top = page.load("explore.list", { list: "topMovies" });      // undefined until it is there
  return VStack({ spacing: 28, align: "leading" },
    page.lists.map(list => VStack({ align: "leading", spacing: 10 },
      Text(list.title).font(22, "bold").padding({ horizontal: 20 }),
      Rail({ spacing: 12 }, list.items.map(item =>
        VStack({ align: "leading", spacing: 6 }, Cover(item), Text(item.name, { lines: 1 }).font(13))
          .width(130).onTap(() => page.open(item)))))),
    top && Text(`${top.items.length} more`),
  ).padding({ bottom: 40 }).background(page.dark ? Gradient("#1b1030", "#000") : Gradient("#efe6ff", "#fff"));
};
```

The script runs again when the data changes, an answer to `page.load` comes, or one of its functions ran; never for a frame.
At most 4,000 views. The page scrolls by itself. The views, their modifiers and `state` are the player guide's, except live values, parts
of the player, `Shade`, `onDrag` and `animation`. More here:

- `Rail(…)` scrolls sideways. `{ spacing, inset }`; `inset` (20) is the room at its ends.
- `Cover(item, { wide, ratio, radius, blur })` fills the width it gets; `blur` in points, for a cover as light behind others. `Picture("pictures/shelf.webp", { ratio, radius })`.
- `Grid({ columns: 3, spacing: 12 }, …)`, or `{ min: 110 }` for as many as fit: rows and columns. `Pages({ inset: 20 }, …)`: one view at a time, a swipe apart.
- `Progress(0.4, { width: 4, color, track })` is a bar, with `ring: true` a ring. `Gradient("#000", "#fff", { to: "trailing" })`, or `{ radial: true }`.
- `TextField(text, text => { … }, { prompt })`, `Toggle("Large covers", page.saved.large, on => page.save("large", on))`, `Slider(value, value => { … }, { from, to, label })`,
  and a menu: `Choices("ellipsis", [{ name: "Newest", icon: "clock", on: true, action: () => { … } }], { label })`; instead of a symbol it takes a view.
- `.shadow(radius, color)`, `.rotation(degrees)`, `.blur(radius)`, `.clip(radius)` and `.ratio(1.5)` are for any view.
- `.onAppear(() => pages.set(pages.value + 1))` is called when the view comes on screen: put it on the last one of a long list to ask for more. It can change `state`, nothing else.
- A width in percent is of the page. Text takes `{ lines, align: "center" }`, and `.font(32, "bold", "serif")` also `rounded` and `monospaced`. Colours also `primary`, `secondary`, `accent`;
  the first two follow the appearance, and `page.dark` says which it is.
- `background` on the outermost view is behind the whole page; on `detail` and `watch` it begins where the picture or the video ends. `page.open("search")` opens the search.

`detail` and `watch` place the page's own blocks, which work as they always do. One there is nothing for takes no room.
`Episodes()` has to be there: it is how the video is played.

- `detail`: `Heading, Actions, Episodes, Overview, Ratings, Audience, Cast, Crew, Studios, Genres, Stills, Trailer, Notes,
  Facts, Related`. They keep their own margins (20 points). The title's picture is behind the page.
- `watch`: `Heading, Actions, Episodes, Overview, Related`. They stand inside the page's margins. A Bilibili video's page
  stays as it is.

`album`, `artist`, `book` and `comic` have no margins of their own; give them some (`.padding({ horizontal: 20 })`). `size` is a
part's width in points: `Artwork({ size: 240 })`. What couldn't load, and trying again, the app puts on top by itself.

- `album`: `Artwork, Heading, Actions, Songs, About, Related` (more by the artist). `Actions` or `Songs` has to be there.
- `artist`: `Artwork, Heading, Actions, Songs, Albums, About`. `Actions` or `Songs` has to be there.
- `book`: `Book` (the volume, turning in space), `Heading, Actions, Tags, Overview, Contents` (a row that opens the chapters)`, Source, Chapters`
  (all of them). `Actions`, `Contents` or `Chapters` has to be there.
- `comic`: `Book, Heading, Actions, Facts, Tags, Overview, Bookmarks, Chapters, Related`. `Actions` or `Chapters` has to be there.

### The music player

`music-player` takes the whole screen and doesn't scroll, so use `Spacer()` and `.align()`. It is always dark. Behind it is the
cover, blurred, unless the outermost view has a `background`. The way to close it stays the app's.

- Parts: `Artwork` (as large as its room, or `{ size }`), `Heading` (song, artist, heart and menu), `Scrubber, Status`
  (what went wrong, sleep timer, speed)`, Format` (the sound's format)`, Transport` (previous, play, next)`, Options` (the row of shuffle, lyrics, AirPlay, queue,
  repeat)`, LyricLine` (the lines being sung, for songs that have them timed)`, Lyrics` and `Queue` (they fill their room). One by one:
  `Previous, PlayPause, Next, Shuffle, Repeat, AirPlay, Favorite, Menu`. `Transport` or `PlayPause` has to be there.
- `page.show("lyrics")`, `page.show("queue")` and `page.show(null)` change `page.panel`, as the buttons of `Options` do: put `Lyrics()`
  or `Queue()` where the cover was when `panel` says so.
- `page.playPause()`, `next()`, `previous()`, `seek(seconds)`, `shuffle()`, `repeat()` and `close()` are for buttons of your own.
  `page.open(page.upNext[2])` plays that song.
- `sideways`: an iPhone on its side, with little height. The script isn't told the time; `Scrubber` and `Lyrics` follow it.

## Views and a scene together

`SceneSpace()` is the room the views leave for the scene: `SceneSpace().height(360)`. The scene is drawn behind the whole of what
is seen of the page and stands still while the views scroll over it; `page.place` says where that room is now, so that
what stands in it moves along. Taps and sideways drags in the room are the scene's, up and down scrolls the page.

```js
// pages/album.js: buttons and songs are the app's own parts
export default ({ page }) => VStack({ spacing: 20 },
  page.scene ? SceneSpace().height(330) : Artwork({ size: 236 }),   // false where 3D can't be drawn, or when the scene failed
  Heading(), Actions(), Songs());

// scenes/album.js
export default (page) => ({ update(seconds) {
  const { x, y, width, height } = page.place;                       // in points, from the top left of the screen
  record.position.set(x + width / 2, -(y + height / 2), 0);
  return page.data.playing && y + height > 0;                       // draws on only while it turns and is seen
} });
```

It gets the same data as the views, and is written as a page that is all scene (below). More for it:

- `page.place`: `{ x, y, width, height }`. `page.finger`: `{ x, y }` while a finger is on it, or null; for turning things.
- `page.run(name)`: `playPause`, `next`, `previous`, `shuffle`, `repeat`, `close` for the music, `read` on a book's or a comic's page (reads on where
  one stopped), `seek` with seconds as its second value. `page.open(song)` as everywhere.
- `page.moment`: `{ position, duration }` of the song or the video in seconds, told every few seconds: count on between.
- `album` and `artist` have `playing` in their data: whether the music plays (`current` says which song).
- `player`: the scene lies over the video, seen through wherever nothing is drawn, and comes and goes with the controls; only while
  the player fills the screen. `data` is what the player's script finds in `player`, and `visible`. Draw in `page.scene`; a `stage` would hide
  the video. It isn't touched: buttons are the views'. `page.run` takes the player's actions (`playPause`, `skip` with seconds…).
- One scene runs at a time; one that was covered starts again when it is back.

## Pages as a scene

```js
import * as THREE from "three";

export default (page) => {
  const cards = [];
  function data({ lists }) {
    cards.splice(0).forEach(page.remove);
    (lists[0]?.items ?? []).forEach((item, i) => {
      const card = new THREE.Mesh(new THREE.PlaneGeometry(160, 240), new THREE.MeshBasicMaterial({ color: "#333" }));
      if (item.poster) page.image(item.poster).then(map => { card.material.map = map; card.material.color.set("#fff"); card.material.needsUpdate = true; }, () => {});
      page.onTap(card, () => page.open(item), { label: item.name });
      page.scene.add(card); cards.push(card);
    });
    page.slide.max = Math.max(0, cards.length - 1) * 180;
    page.slide.step = 180;
  }
  data(page.data);
  return {
    data,
    update(seconds) { cards.forEach((card, i) => card.position.set(page.width / 2 + i * 180 - page.slide.at, -page.height / 2, 0)); },
  };
};
```

The script answers with functions, each optional: `update(seconds)` before a frame, `data(data)` when the data, the light or
the safe area changed, `resize(width, height)`. One unit is one point at z = 0, from the top left corner; down is minus y.

**Nothing is drawn while the page rests.** A frame comes after a touch, new data, a picture, `page.wake()`, or while
`update` returns `true`. Return `true` only while something moves by itself; it costs battery.

| `page.` | |
|---|---|
| `scene`, `camera` | three.js's own; the renderer is the app's |
| `width`, `height`, `safe` | points; `safe.top`, `safe.bottom`… is what the bars cover |
| `dark`, `still` | the appearance; Reduce Motion is on (leave out what swings and flies) |
| `data` | as above |
| `saved` | an object for your own notes (JSON, 20 KB). The page starts anew when it comes back from another; `saved`, `scroll` and `slide` are as they were |
| `fetch(question, options)` | a promise of the answer |
| `image(address)` | a promise of a texture, for a cover or `./pictures/shelf.webp`; 300 at a time. Ask for it when it comes near the screen; `drop(address)` lets go of it |
| `text(words, { size, weight, color, width, lines, align })` | a flat shape with the words; `userData.width` and `.height` |
| `scroll`, `slide` | up and down, and sideways: set `max` (and `step` to stop at, `far` for how many steps a throw may take), read `at`, `held`, `speed`; `to(at, jump, seconds)` moves there. Or `stops`: `[0, 800, { at: 2400, seconds: 5 }]`, places a swipe goes to one by one |
| `rail(key, hit)` | a row of its own that scrolls sideways, like `slide`; `hit(x, y)` says whether that place on the screen is on it. The same key gives the same row, where it was left; 100 at most |
| `pressed` | what a finger is on, one of `onTap`, until it moves or leaves |
| `tilt` | how the device is tilted: `{ x, y }`, gravity on the screen (x right, y down), each -1...1; upright is `{ x: 0, y: 1 }`, lying flat near `{ x: 0, y: 0 }`. Told as it moves, for parallax or a tilt-driven game; it doesn't wake the page under Reduce Motion (`still`) |
| `stage(scene, camera, finish)`, `show(stage, light)` | a scene of your own under `page.scene`, below |
| `canvas(width, height)`, `texture(canvas)` | something to draw on in 2D, and that as a texture |
| `room(blur)` | soft light all around, for glass and metal: `scene.environment = page.room(0.03)` |
| `onTap(object, action, { label })` | `label` is what VoiceOver says, words or a function that gives them; always give one |
| `open(item)`, `play(item)`, `favorite(item)`, `haptic()`, `follow(…)` | "What a page can do", above |
| `run(name, value)`, `place`, `finger`, `moment` | with views, above |
| `remove(object)` | takes it away and frees its memory; use it instead of `scene.remove` |

### Scenes with a camera of their own

`page.scene` is flat, for words and buttons. A room to fly through goes on a stage under it, and what its picture goes
through is written in TSL:

```js
import { bloom } from "three/addons/tsl/display/BloomNode.js";
import { renderOutput, vec4 } from "three/tsl";

const hall = page.stage(scene, camera, (seen) => renderOutput(vec4(seen.rgb.add(bloom(seen, 0.2, 0.4, 0.9).rgb), 1), THREE.ACESFilmicToneMapping).rgb);
hall.warm().then(page.wake);   // makes its shaders, so that the first look doesn't stutter
// in update: page.show(hall, 0.8), or page.show(null)
```

One stage is drawn at a time, `light` (0 to 1) fades it, and there can be 8; `hall.dispose()` lets go of one. `finish` can be
left out. Shaders can be GLSL (`ShaderMaterial`) or TSL. These addons are there: `environments/RoomEnvironment.js`,
`geometries/RoundedBoxGeometry.js`, `tsl/display/BloomNode.js` and `utils/BufferGeometryUtils.js`.

### The example

Gallery, one of the templates of New Project, has Explore and Watch Now as pages that scroll, with rows that go sideways:

- `shared/look.js`: margins, corners and the colours of light and dark. Start here.
- `shared/cards.js`: the kinds of cards (`poster`, `ranked`, `wide`, `story`, `watching`). Another kind is another function.
- `shared/column.js`: `column` puts blocks under each other and makes only those near the screen; `row` is a heading with cards.
- `shared/draw.js`: the rounded shape everything is drawn with, covers, text at a place, fading in.
- `shared/hero.js`: the large top of Explore, the Music tab and the bookshelves: pictures a finger pushes on, words over their foot, and what stands before them.
- `pages/music.js`: the Music tab, with what plays, the library, a crate of sleeves, records and songs (`shared/sleeve.js`).
- `shared/shelf.js`: both bookshelves, by covers or by backs; `shared/volume.js` is a book light enough for hundreds.
- `shared/title.js`: a comic's or a novel's whole page. The large book opens (`shared/book.js`), a comic's chapters are cut from its cover (`shared/panels.js`).
- `scenes/turntable.js`: the music player's record, in its stand or on the turntable (`shared/vinyl.js`, `shared/deck.js`); `scenes/album.js` and
  `scenes/artist.js` use the same records.
- `shared/controls.js` and `shared/icons.js`: buttons and their signs.
- `shared/room.js`: their camera, which keeps what it looks at in `page.place`, the glow, and the colours taken from a cover.
- `shared/blocks.js`: the light, the plates and the pills of the album and artist pages.
- `pages/explore.js`: the featured titles on top, and `ROWS`, how the rows look in turn. `pages/watch-now.js`: what comes in which order.

A script may take 3 million loop steps a frame and 40 million while it starts. There are no timers, DOM, loaders of
other files, `eval` or `Function`. `console.log` is seen in Debug builds.
