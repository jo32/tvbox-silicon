# ThreeRT: the yearly recap's 3D scenes, drawn by the app

A Pro recap (`/y/<id>`) is a film: 3D scenes in three.js, played by scrolling. The website draws it with WebGL. The iPhone and iPad app draws the same scenes itself with [ThreeRT](https://github.com/meshy-dev/ThreeRT) (MIT), which runs three.js on Metal without a browser. There is no switch. Where the app can't draw them, the page draws them itself, as in a browser. The Mac shows the page in its window, which draws the film itself. Apple TV has no web view: it draws the year in SwiftUI (`App/RecapTV.swift`), without this.

## How it works

- ThreeRT can't run inside a web page. The page lies over a Metal view and is clear where the film is. It keeps the words, buttons, scrolling and trailers, and sends the app where each scene is, every frame (`website/src/recap/main.ts`, `Shot` in `native.ts`).
- The scenes are the website's own files (`hall.ts`, `ring.ts`, `discs.ts`, `books.ts`), so there is one film to maintain. `native.ts` adds what differs: how the picture is finished (bloom, tone, grain) and the ring's glass. `veil.native.ts` replaces the one shader ThreeRT can't translate.
- `App/RecapFilm.swift` loads the framework when a recap first opens, runs it on its own thread and answers its requests for pictures, from the recap's own site only.
- If ThreeRT is missing or fails, the page loads again and draws the film itself.

Different from the website: trailers are laid over the cinema's screen instead of drawn on it, so the seats don't take the trailer's colours, and jumping to another scene passes through black.

## Building

`Scripts/build-apple-threert.sh` makes `build/ThreeRTFilm` (about 15 MB in the app). It needs Node 24 and installs Rust inside `build/threert-kit` only. After a change in `website/src/recap`, `Scripts/build-apple-threert.sh --film` rebuilds the scenes in seconds. `Scripts/embed-threert.sh`, a build phase, adds the framework to the app; without it the app builds as before and recaps are drawn by the page. **Run it in a release's worktree before building the release.** In Debug builds `-qaRecapWeb 1` leaves the drawing to the page, to compare.

The page and the scenes in the app come from the same source but ship separately. When `Shot` changes in a way older apps can't read, raise the number in `window.yingxia.film` (`App/RecapWebView.swift`) and in `main.ts`, so that older apps get the website's film.

## The store

Settings > Store (`App/StoreView.swift`) is a second scene, `store.js`, from `website/src/store`. It has no page over it: SwiftUI draws the words and buttons and sends fingers to the scene as they are. Pro opens its page on ifdian; the others have I Want One, counted once per install by `Services/error-reports` (`/v1/wishes`; read them with `Scripts/store-wishes.py`). The order is `StoreItem`'s and `KINDS`'s, which have to agree. Builds without ThreeRT show pictures instead. Apple TV plays the same stage as a film (`Config/tvOS/StoreStage.mov`), made with the pictures. The Mac draws the same stage in a web view: `page.ts`, built into `Config/macOS/StoreStage.html`, which is kept in the repository.

- `shop.ts` is the stage and what a finger does, `rope.ts` the line (a string under tension), `cloth.ts` the shirt's cloth (110 points, worked out by the script), `shirt.ts` how the GPU bends the shirt along it.
- The shirt is sewn in advance and settles on a hanger over a chest and two arms that are not drawn, which keep its sleeves open: `node Scripts/sew-shirt.mjs` (about 10 seconds) writes `shirt-mesh.json`. Run it after changing the cut.
- The shirt's prints are `shirt-front.webp` and `shirt-back.webp`, cut to their edges and made small (640 and 1280 wide); `art.ts` says where they go and what colour the cloth is.
- After any change: `Scripts/build-apple-threert.sh --film` for the iPhone and iPad app, `node Scripts/build-store-page.mjs` for the Mac, and `node Scripts/store-stills.mjs` (needs Google Chrome) for the pictures.
- Names and prices are in `StoreItem`. In Debug builds `-qaSection settings -qaStore 1` opens the store.

## Pages of layout projects

A layout project's 3D pages (Watch Now, Explore) are the third scene, `pages.js`, from `website/src/pages`. `native.ts` is what a script gets (`page`), `App/PageScene.swift` the other side, and `Sources/TVCore/ScriptAssets/layouts/guide.md` the guide for writing one. ThreeRT only runs classic scripts, so `link.ts` joins a project's modules itself, with acorn. It also counts loops, so that an endless one ends, and hides the globals a script has no use for. Pictures are asked of the app at `https://layout.local/`, which answers only for covers it named and the project's own files.

After a change: `node Scripts/test-page-link.mjs` and `Scripts/build-apple-threert.sh --film`. In Debug builds `-qaLayoutProject <folder>` uses a project from a folder.
