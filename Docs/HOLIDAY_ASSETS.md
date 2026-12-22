# Task: holiday page assets + festivals.json (Yingxia)

<!-- A brief for an agent (or a designer) making a holiday's art. Hand it over as: "Read and follow Docs/HOLIDAY_ASSETS.md,
     Christmas first." Keep it in step with FestivalFeed.swift and the Holidays section of DEVELOPMENT.md. -->

You are making the art and config for the Holidays page of Yingxia, an Apple TV / iPhone / iPad / Mac video app.
The work is in the `tvbox-silicon` repo.

The app now reads a holiday's look from `website/public/festivals.json`. The schema is in
`Sources/TVCore/FestivalFeed.swift` (`Scene`, `Media`, `TitleImage`, `Colors`). Docs are in
`Docs/DEVELOPMENT.md` › Holidays.

The page has these layers, from back to front:

1. **background**: a looping clip that fills the whole screen behind the page. Rows of posters scroll over its lower
   part, and the app lays a veil of `colors.background` over it that deepens as you scroll.
2. **hero**: the top part of the page, as tall as Discover's hero. It shows the greeting (title image or text) and the
   subtitle centred near its foot. It can also play optional mascot clips (`heroes`, already supported).
3. **overlay**: a transparent looping clip over the top of the page: ornaments, lights, garlands hanging down from the top
   edge and swaying. It is drawn as wide as the screen at its own aspect ratio, and scrolls away with the hero.
4. **weather**: the app draws snow, glitter or embers itself (`scene.weather`). Don't bake heavy snow into the clips if
   weather is on.

## Holidays to do

These are already in the file: `2026-christmas` (Dec 20–27), `2027-new-year` (Dec 30–Jan 4) and
`2027-spring-festival` (Feb 3–21). Do Christmas first. It's live now.

## Files per holiday

Put them in `website/public/festival/<id>/` (for example `website/public/festival/2026-christmas/`). They are served at
`https://yingxia.getmegaportal.com/festival/<id>/<file>`.

| File | Size | Format | Notes |
|---|---|---|---|
| `background.mp4` | 1920×1080 | H.264 High (or HEVC with `hvc1` tag), 30 fps, no audio, `+faststart` | Seamless loop, 8–20 s. Must be under 25 MB (the Worker's file limit); aim for 6–12 MB. |
| `background.webm` | 1920×1080 | VP9, no audio | Same clip, for the website. The app ignores it. |
| `background.jpg` | 1920×1080 | JPEG q85 | First frame. Shown while loading, with Reduce Motion, and on Watch Now's card. |
| `background-portrait.mp4/.webm/.jpg` | 1080×1920 | same as above | Phones held upright. |
| `overlay.mov` | 2560×640 (4:1) | **HEVC with alpha**, `hvc1`, 30 fps, no audio | Transparent except the ornaments. Seamless loop, 4–8 s. Aim for under 6 MB. |
| `overlay.webm` | 2560×640 | VP9 with alpha (`yuva420p`) | For the website. |
| `overlay.png` | 2560×640 | PNG with alpha | A resting frame. |
| `overlay-portrait.mov/.webm/.png` | 1170×780 (3:2) | same as above | Phones held upright: fewer, bigger ornaments. |
| `title-en.png`, `title-zh-hans.png`, `title-zh-hant.png` (optional `title-ja.png`, `title-ko.png`) | 1200×400 (3:1); every language the same size | PNG with alpha, trimmed, centred | The greeting as lettering ("Merry Christmas" / "圣诞快乐" / "聖誕快樂"). The app draws it up to about 88 pt tall on a phone, so it must read at that size. No subtitle in the picture. |

**Apple's players can't play WebM.** The app plays only `video` (MP4/MOV). An overlay must be HEVC with alpha, or
its transparency is lost. Always make both.

## Art direction

- **Background:** atmospheric, cinematic, slow motion. Christmas: snowy night village or forest, warm window lights,
  aurora, soft bokeh. New Year: city skyline with fireworks and a reflection on the water. Spring Festival: red and gold,
  lanterns, misty mountains.
  - Keep the lower 40% calm and darker: white text and posters sit there.
  - Keep the centre of the lower-middle band clear and mid-dark: the title sits there (around 75–90% of the hero's
    height).
  - No text, logos or watermarks. Loop seamlessly (the first and last frames match).
- **Overlay:**
  - Christmas: glossy metallic baubles (red, gold, silver, green) on gold strings, with a pine garland and fairy
    lights.
  - New Year: beveled gold stars, mirror balls and champagne baubles.
  - Spring Festival: red lanterns with gold caps and tassels, and gold bead swags.
  - Everything hangs from the top edge and swings gently, as if in a breeze. Stay in the top ~70% of the frame, and
    leave the bottom fully transparent.
  - Real 3D look: specular highlights and reflections. Clean alpha edges with no dark or white fringes, made from
    straight (unpremultiplied) alpha sources.
- **Title:** polished metal or foil lettering (gold for Christmas and Spring, champagne for New Year), with a subtle
  glow and drop shadow built in so it reads on any background. Make the Chinese and English versions in the same style.
- **Colors:** pick them from the art. Use `#RRGGBB`, or `#RRGGBBAA` for transparency.
  - `accent` for buttons, `background` for the page tint and veil (dark), `text`, `secondaryText`.
  - `title` and `titleGlow` colour the text greeting for languages without a title image.

If you can't generate video yourself, ask the owner for source footage. Don't ship placeholder art.

## Encoding (ffmpeg on macOS: `hevc_videotoolbox` needs a Mac)

```sh
# background
ffmpeg -i src.mov -an -vf "scale=1920:1080:force_original_aspect_ratio=increase,crop=1920:1080,fps=30" \
  -c:v libx264 -profile:v high -pix_fmt yuv420p -crf 22 -preset slow -movflags +faststart background.mp4
ffmpeg -i src.mov -an -vf "scale=1920:1080,fps=30" -c:v libvpx-vp9 -b:v 0 -crf 34 -row-mt 1 background.webm
ffmpeg -i background.mp4 -frames:v 1 -q:v 3 background.jpg

# overlay with alpha, from a PNG sequence or ProRes 4444 (straight alpha)
ffmpeg -framerate 30 -i overlay_%04d.png -an -c:v hevc_videotoolbox -alpha_quality 0.9 -b:v 5M -tag:v hvc1 overlay.mov
ffmpeg -framerate 30 -i overlay_%04d.png -an -c:v libvpx-vp9 -pix_fmt yuva420p -b:v 0 -crf 32 -auto-alt-ref 0 overlay.webm
cp overlay_0001.png overlay.png
# A WebM source with alpha must be decoded with libvpx to keep the alpha:
#   ffmpeg -c:v libvpx-vp9 -i src.webm ...
```

Check that the HEVC overlay kept its alpha. This must print `true`:

```sh
swift -e 'import AVFoundation; let a = AVURLAsset(url: URL(filePath: CommandLine.arguments[1])); let t = try! await a.loadTracks(withMediaType: .video)[0]; print(t.hasMediaCharacteristic(.containsAlphaChannel))' overlay.mov
```

## Config to add (in each holiday's entry in `website/public/festivals.json`)

```json
"titleImage": {
  "url": { "en": "https://yingxia.getmegaportal.com/festival/2026-christmas/title-en.png",
           "zh-Hans": "https://yingxia.getmegaportal.com/festival/2026-christmas/title-zh-hans.png",
           "zh-Hant": "https://yingxia.getmegaportal.com/festival/2026-christmas/title-zh-hant.png" },
  "width": 1200, "height": 400
},
"colors": { "accent": "#F2C35B", "background": "#06101F", "text": "#FFFFFF", "secondaryText": "#FFFFFFCC",
            "title": "#FFE7A8", "titleGlow": "#FFB347" },
"scene": {
  "background":         { "video": ".../background.mp4", "webm": ".../background.webm", "poster": ".../background.jpg", "width": 1920, "height": 1080 },
  "backgroundPortrait": { "video": ".../background-portrait.mp4", "webm": ".../background-portrait.webm", "poster": ".../background-portrait.jpg", "width": 1080, "height": 1920 },
  "overlay":            { "video": ".../overlay.mov", "webm": ".../overlay.webm", "poster": ".../overlay.png", "width": 2560, "height": 640 },
  "overlayPortrait":    { "video": ".../overlay-portrait.mov", "webm": ".../overlay-portrait.webm", "poster": ".../overlay-portrait.png", "width": 1170, "height": 780 },
  "weather": "snow"
}
```

Rules:

- Write full `https://yingxia.getmegaportal.com/...` URLs, not `...`.
- `weather` is `snow`, `glitter`, `embers` or `none`.
- `appTheme` is the holiday's look on the app's other pages (colours, still ornaments, the snowfall over Watch Now), not
  its own page: `"appTheme": { "platforms": ["ios", "tvos"], "ornaments": true, "snowfall": true }`. `platforms` takes
  `ios`, `tvos` and `macos`; `[]` turns it off everywhere. Leave it as the owner set it unless asked.
- Keep `style`, `title` and `subtitle` as they are: older app builds and VoiceOver use them.
- Every part is optional. Leave out a part you don't have rather than pointing at a missing file.
- `width` and `height` must match the real pixel size: the app uses them for the shape.
- The `en` key of `titleImage.url` is the default for other languages.

## Check and publish

The website goes straight to `main` with no PR. Stage only your own paths; never use `git add -A`.

1. `swift test --filter Festival` must pass. `websiteFestivalsAreValid` checks https, file types, colours, weather and
   the title image.
2. Open each file's URL after deploying and check the size with `curl -sI`.
3. Steps:
   - `git fetch`, then fast-forward `main`.
   - `git add website/public/festival/<id> website/public/festivals.json`, then commit and push.
   - Deploy with `npm run deploy` in `website/`, from a clean checkout of the pushed commit.
4. Report what you made, the file sizes and the deploy version.
