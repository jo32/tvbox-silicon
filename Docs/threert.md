# ThreeRT: the yearly recap's 3D scenes, drawn by the app

A Pro recap (`/y/<id>`) is a film: 3D scenes in three.js, played by scrolling. The website draws it with WebGL. The iPhone and iPad app draws the same scenes itself with [ThreeRT](https://github.com/meshy-dev/ThreeRT) (MIT), which runs three.js on Metal without a browser. There is no switch. Where the app can't draw them, the page draws them itself, as in a browser. The Mac opens a recap in the browser.

## How it works

- ThreeRT can't run inside a web page. The page lies over a Metal view and is clear where the film is. It keeps the words, buttons, scrolling and trailers, and sends the app where each scene is, every frame (`website/src/recap/main.ts`, `Shot` in `native.ts`).
- The scenes are the website's own files (`hall.ts`, `ring.ts`, `discs.ts`, `books.ts`), so there is one film to maintain. `native.ts` adds what differs: how the picture is finished (bloom, tone, grain) and the ring's glass. `veil.native.ts` replaces the one shader ThreeRT can't translate.
- `App/RecapFilm.swift` loads the framework when a recap first opens, runs it on its own thread and answers its requests for pictures, from the recap's own site only.
- If ThreeRT is missing or fails, the page loads again and draws the film itself.

Different from the website: trailers are laid over the cinema's screen instead of drawn on it, so the seats don't take the trailer's colours, and jumping to another scene passes through black.

## Building

`Scripts/build-apple-threert.sh` makes `build/ThreeRTFilm` (about 15 MB in the app). It needs Node 24 and installs Rust inside `build/threert-kit` only. After a change in `website/src/recap`, `Scripts/build-apple-threert.sh --film` rebuilds the scenes in seconds. `Scripts/embed-threert.sh`, a build phase, adds the framework to the app; without it the app builds as before and recaps are drawn by the page. **Run it in a release's worktree before building the release.** In Debug builds `-qaRecapWeb 1` leaves the drawing to the page, to compare.

The page and the scenes in the app come from the same source but ship separately. When `Shot` changes in a way older apps can't read, raise the number in `window.yingxia.film` (`App/RecapWebView.swift`) and in `main.ts`, so that older apps get the website's film.
