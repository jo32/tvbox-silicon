# Widgets (iPhone, iPad, Mac)

Home Screen, desktop, Lock Screen and Control Center widgets for Yingxia (#3714). Apple TV has no widgets (Top Shelf
is separate). One WidgetKit extension serves iOS/iPadOS 17+ and macOS 15+.

## The widgets

| Widget | Families | Shows | Tap |
| --- | --- | --- | --- |
| Continue Watching | small, medium, large, extra large; Lock Screen circular, rectangular, inline | unfinished titles: poster, episode, source, progress | resumes that title (`Store.resume`) |
| Continue Reading (Comics) | small, medium, large, extra large; Lock Screen rectangular | comics read lately: cover, chapter, how far through | the comic, straight into the reader at the saved chapter and page |
| Continue Reading (Novels) | small, medium, large; Lock Screen rectangular | books on the shelf that were started: cover, chapter, how far | the book, straight into the reader |
| My Shows (Up Next) | small, medium, large; Lock Screen rectangular, inline | followed shows (My Shows) with their next episodes, soonest first; without follows, what airs today (TMDB calendar) | the show's page, or Discover |
| Favorites | medium, large, extra large | favorite videos as a poster wall | the title's page |
| Live TV | small, medium, large | favorite channels with logos | plays the channel |
| Now Playing | small, medium; Lock Screen circular, rectangular | the song, artist and cover, with Previous / Play-Pause / Next buttons | the buttons act in place; the rest opens Music |
| Liked Songs | small, medium, large | liked songs' covers, with Shuffle and Play | plays from that song |
| Quick Actions | small, medium | Search, Live TV, Music, Comics (or Discover / Novels when one is hidden) | opens that section |
| Dashboard | medium, large, extra large | counts (airing today, My Shows, watching), the continue-watching hero, then My Shows, Live TV and reading rows; empty rows are left out | each count and row opens its item or section |
| Controls (iOS 18+, macOS 26+) | Control Center, Lock Screen, Action button | Play/Pause music (`YingxiaPlayPause`), Search (`YingxiaSearch`), Continue Watching (`YingxiaContinueWatching`) | open the app there; Play/Pause acts in place |

Every widget has an empty state that says how to fill it, a gallery preview with sample content, and a placeholder.
Continue Watching, My Shows, Favorites, Live TV and Liked Songs can be set to a profile (Edit Widget); by default they
follow the profile open in the app. Comics, novels and music are not per profile in the app, so neither are their widgets.
Dashboard is set to a profile the same way, and Edit Widget also chooses whether its Live TV and reading rows show
and whether its rows are compact; everything shows at the standard density by default. It reads the same snapshot
lists as the single-list widgets (watching, up next, airing today, channels, comics, novels), so the app writes
nothing extra for it, and its provider decodes only the thumbnails each row draws.

## Architecture

```
 App (iOS/macOS)                                 App Group container                      Widget extension
 App/WidgetPublisher.swift  -- JSON + thumbs -->  Widgets/shared.json                <--  Widgets/Extension (providers)
  observes Store, MangaStore, NovelStore,          Widgets/profiles/<profile>.json          Widgets/Shared (views, intents)
  music; throttled writes + reloadTimelines        Widgets/nowplaying.json
 App/WidgetLinks.swift  <-- yingxia://widget/...   Widgets/images/<sha256>
```

- `Sources/WidgetData` is a tiny SwiftPM target (Foundation, ImageIO, CryptoKit only): the snapshot models, the
  container layout, image thumbnails, deep links and the reload throttle. TVCore depends on it; the extension links
  only it, never TVCore, so none of the runtimes (Java, Node, Python, FFmpeg) end up in the extension.
- `Widgets/Shared` (views, App Intents) is compiled into both the extension and the iOS/Mac apps: the app runs the
  music intents (`AudioPlaybackIntent`, so they run in the app's process) and renders the views for QA.
- `Widgets/Extension` holds the `WidgetBundle`, timeline providers, configuration intents and controls.
- Timelines: one entry now; My Shows adds an entry at each of the next midnights, and the widget words the days
  ("Today", "Tomorrow", a weekday) and drops aired episodes itself, so it stays right without the app.
- The app writes snapshots; widgets never read the app's stores or the network. Thumbnails are at most 300 px
  (JPEG, PNG for images with transparency such as channel logos), named by the SHA-256 of their source, and unused ones
  are removed after each write.
- Writes are debounced (2 s), skipped when nothing changed (progress rounded to 1 %), and reloads are throttled per
  widget kind (at most one per 20 s for library widgets, 1 s for Now Playing). Only the kinds whose data changed reload.
- Up Next comes from the follow schedules the app already caches (`AirSchedules`); the general "airing today" list is
  fetched by the app from the TMDB Worker at most every 6 hours. The extension does no networking.

### App Group

Each app variant has its own group, so Yingxia, Yingxia Beta and Yingxia Pro installed side by side never show each
other's library: `group.<app bundle ID>` on iOS (`group.com.jo32.yingxia.ios`, `.ios.beta`, `.ios.pro`) and the
team-prefixed `WWNM49L69R.com.jo32.yingxia.macos` on the Mac (a Developer ID app may use a team-prefixed group without a
provisioning profile; `group.*` groups need one on macOS 15+). The group is in the Info.plist (`YingxiaAppGroup`), so
the code never hard-codes it; sideloaded builds re-signed by AltStore/SideStore use their `ALTAppGroups` instead.
Without a usable group (unsigned builds) the publisher does nothing.

`YINGXIA_APP_ID` (project.yml) is the app's bundle ID; the extension is `$(YINGXIA_APP_ID).widgets`. Release scripts set
`YINGXIA_APP_ID` (not `PRODUCT_BUNDLE_IDENTIFIER`, which would give the extension the app's ID too).

Entitlements: the iPhone/iPad app signs with `Config/iOS/<file>.entitlements` (`App`, `iCloud`, `AppleSignIn`,
`iCloud-AppleSignIn`: the files in `Config/` plus the App Group, picked through `ICLOUD_ENTITLEMENTS`); the Apple TV
app keeps `Config/<file>.entitlements`. The extensions use `Config/iOS/Widgets.entitlements` and
`Config/macOS/Widgets.entitlements` (sandboxed), the Mac app `Config/macOS/App.entitlements`.

## Privacy

- Incognito: nothing new is written while it is on. Now Playing still shows the play state and buttons, but no song.
- App Lock, or a locked profile: that profile's snapshot holds no titles or images, only `locked`; the widgets show a
  lock and "Open Yingxia to unlock". With App Lock on, comics and novels are withheld too.
- Personal content is `.privacySensitive()`, so a locked iPhone (Lock Screen, StandBy) redacts it.
- Music widgets are in every build. While Music is hidden (App Store/TestFlight builds until a subscription is added,
  or a hidden section) they show a neutral "Open Yingxia" state and their buttons and the Control Center toggle do
  nothing.

## Deep links

`yingxia://widget/<action>?id=...&profile=...`, parsed by `WidgetLink` (Sources/WidgetData/WidgetLink.swift) and
handled by `App/WidgetLinks.swift`: `watch`, `favorite`, `comic`, `novel`, `channel`, `show`, `upnext`, `calendar`,
`section?name=`, `nowplaying`, `liked?shuffle=1`, `song?id=`. A link for another profile switches to it first (asking
for its passcode when it is locked).

## Localization

The extension's text is in `Widgets/Resources/<language>.lproj/Widgets.strings` (en, zh-Hans, zh-Hant, ja, ko), looked
up through `strings.text("...")` (`WidgetStrings`, in the environment) in the language the app is shown in (written to
the snapshot), so a widget follows the app's language setting rather than the system's. Intent and control titles are
`LocalizedStringResource("...", table: "Widgets")`. `Scripts/check-localizations.py` checks the table in all five
languages, that every literal in `Widgets/` and `App/Widget*.swift` has a key, and that no key is unused.

## QA

- `-qaWidgetGallery <dir>` (Debug, iOS and Mac app code; run it on an iOS simulator): draws one PNG per widget with
  every family in light and dark plus its empty, locked and not-set-up states (sample content), and `done.txt` with what
  the App Group holds. The publisher stays off for that run. `-qaWidgetGallerySource snapshot` draws the App Group's
  real snapshot instead (seed it first with a normal run, e.g. `-qaIsolatedData 1`), `-qaWidgetGalleryLanguage ja`
  picks the language. The accented (tinted) and vibrant (Lock Screen) modes are drawn by the system only: check those
  on a device or a simulator's Home Screen.
- Unit tests: `swift test --filter WidgetDataTests` (snapshot round trip, library and locks, links, throttle, changed
  kinds, thumbnails, the app-side item mappings).
- Never run the Mac Debug app for this (it shares the real defaults and drive accounts): Mac widgets are checked by
  the build and by the same views rendered on an iOS simulator.

## Release

New App IDs, capabilities and profiles (once):

- App Groups capability on `com.jo32.yingxia.ios`, `.ios.beta`, `.ios.pro`, each with its group
  `group.com.jo32.yingxia.ios` / `.ios.beta` / `.ios.pro`; regenerate their App Store profiles
  ("Yingxia iOS App Store", "Yingxia Beta iOS App Store", "Yingxia Pro iOS App Store").
- New App IDs `com.jo32.yingxia.ios.widgets`, `.ios.beta.widgets`, `.ios.pro.widgets` with App Groups (the same group as
  their app), and App Store profiles "Yingxia iOS Widgets App Store", "Yingxia Beta iOS Widgets App Store",
  "Yingxia Pro iOS Widgets App Store".
- Mac: nothing to create. `package-mac-release.sh` signs the extension with Developer ID, the hardened runtime and
  Config/macOS/Widgets.entitlements (sandbox + the team-prefixed group); notarization covers it with the app.
