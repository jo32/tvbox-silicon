# Discover on macOS — how Rex and Yingxia handle scrolling, images and idle CPU

**Start with the audience badges.** On the same shelves in Yingxia, hiding Show Who Watched reduced
stationary CPU from 47.3% of one core to 8.9% and median physical footprint by 29.2 MiB. This was the
clearest result from changing one setting. A static version could keep the information visible while
reducing work. That variant still needs testing.

**Rex's memory advantage varied with browsing history.** It used 128.9 MiB less at the first matched
view and 12.7 MiB less in a later warm run. Its Discover page used reusable AppKit cells and only two
or three live banner pages in the states inspected. Both apps retained substantial artwork after a scroll.

[Measurements](#measurements) · [Audience badges](#audience-badges) · [Rendering and loading](#rendering-and-loading) ·
[Memory breakdown](#memory-breakdown) · [Experiments to run next](#experiments-to-run-next) ·
[What changed afterwards](#what-changed-afterwards) ·
[Reproduction](#reproduction) · [Runtime evidence](#runtime-evidence) · [Timing data](#timing-data)

The [Rex architecture follow-up](rex-macos-architecture.md) traces navigation, shelf loading,
image visibility, banner animation, recommendations and playback. It includes a separate
nine-stop memory experiment.

## Measurements

The comparison covered the configurable Home page under Discover in Rex and the main Discover
(发现) page in Yingxia. It covered the featured banner and the horizontal shelves below it.
Search results, title details and full-screen playback were outside the comparison.

| Test condition | Value |
|---|---|
| System | Apple silicon, arm64, macOS 27.3 (26C62) |
| Rex | 1.2 (30), `tv.rexnow.app`, installed release, already running |
| Yingxia | 1.8.63 (102), `com.jo32.yingxia.macos`, installed release launched for this test |
| Windows | Both 1680 × 1410 side by side during the comparison |
| Excluded | The unrelated Rex Beta process and the separate Yingxia Debug build |
| App state | Existing caches, languages, catalogs, history and shelf order. No cache reset. |
| Source reference | [Yingxia 1.8.63](https://github.com/jo32/tvbox-silicon/commit/3a5806564f14303c01c06da80a6e41d83b1ca1b9). Source links below point to that revision. |

### Physical footprint

| Whole process | Rex | Yingxia | Yingxia minus Rex |
|---|---:|---:|---:|
| First matched view at the top | 260.5 MiB | 389.4 MiB | 128.9 MiB |
| Bottom of each feed | 411.0 MiB | 532.7 MiB | 121.7 MiB |
| Back at the top | 411.8 MiB | 533.6 MiB | 121.8 MiB |
| Later warm run, two pages down, median over 19.906 s | 496.8 MiB | 509.5 MiB | 12.7 MiB |

The first three rows are snapshots. The first scroll automation stopped partway through the comparison.
Rex had reached the bottom while Yingxia still had more shelves. The endpoints were checked separately
and Yingxia was taken to the end using its accessibility scroll action. Use those rows to compare
retention at each endpoint. They cannot establish which app scrolls faster.

Rex retained an extra 151.3 MiB and Yingxia an extra 144.2 MiB on returning to the top.
Neither immediately dropped to its starting footprint. A single trip cannot distinguish a warm cache,
live views and allocator reuse from unbounded growth. Before the last run the Rex banner had been
changed and returned to page 1, and Yingxia's page had been reopened during the badge test.

### CPU while the page was stationary

| Observation | Rex | Yingxia |
|---|---:|---:|
| Earlier stationary interval, different positions, 52.82 s | 0.18% | 28.0% |
| Later warm run after the same two-page input, 19.906 s | 0.17% | 62.8% |

The warm run began at the top of both feeds. Each received a two-page downward scroll.
Rex reached roughly 74% of its scroll range. Yingxia showed a different mix of shelves and badges.
The timed window began after both scrolls finished. CPU is cumulative user plus system CPU time
divided by elapsed time, with one logical core equal to 100%. The process totals include background
work. Content density, foreground status, trailer activity and cache state were not held constant
between apps. These numbers describe individual intervals. Cold launch, frame times, GPU usage,
energy consumption and bandwidth were not measured.

## Audience badges

The most useful control was within Yingxia. The test used **Settings → Account → Audience → Show Who
Watched** (显示观看者), the [device-only cover switch](https://github.com/jo32/tvbox-silicon/blob/3a5806564f14303c01c06da80a6e41d83b1ca1b9/App/AccountView.swift#L541) keyed by
`audience.showFaces`. The separate title-page switch and watch-sharing settings were untouched.

1. With badges enabled, scroll down two pages and capture a baseline heap snapshot.
2. Hide the badges, reopen Discover and repeat the two-page scroll.
3. Restore the setting, reopen Discover and repeat the same input. Verify that the same shelf
   headings and the audience labels have returned.

The timed intervals began about 10.5 seconds after each scroll finished. Heap snapshots were taken
separately. Their footprints can differ from the medians in the timed windows.

| Yingxia, same two-page input | Initially on | Hidden | Restored |
|---|---:|---:|---:|
| Timed CPU | — | 8.88% | 47.32% |
| Timed median footprint | — | 488.2 MiB | 517.4 MiB |
| Snapshot footprint | 520.9 MiB | 491.5 MiB | 514.6 MiB |
| `PosterBitmap` | 257 | 254 | 256 |
| `PosterImage.Kept` | 207 | 208 | 207 |
| `CALayer` exact-class count | 1,437 | 709 | 1,538 |
| `CGImage` exact-class count | 2,146 | 1,845 | 2,144 |
| Heap allocations matching SwiftUI | 67.7 MiB | 52.2 MiB | 68.9 MiB |

The hidden run used about **81% less CPU** relative to the restored run, a difference of 38.44
percentage points. The poster counts barely changed. Hiding badges also removed avatar loading,
text, overlapping shapes, shadows and view state. This experiment measures their combined cost.
It cannot assign the whole reduction to animation. There was one timed pair, in a fixed order.

### Why a still page can keep drawing

[DiscoverTile](https://github.com/jo32/tvbox-silicon/blob/3a5806564f14303c01c06da80a6e41d83b1ca1b9/App/DiscoverView.swift#L1699) adds an [AudienceCoverBadge](https://github.com/jo32/tvbox-silicon/blob/3a5806564f14303c01c06da80a6e41d83b1ca1b9/App/AudienceViews.swift#L130)
to the poster. The badge asks the shared audience store for a summary on appearance when enabled.
It draws up to three overlapping pictures with rings, a count pill when appropriate and a shadow.
An avatar can display a picture or a gradient and initial.

[AudienceStack](https://github.com/jo32/tvbox-silicon/blob/3a5806564f14303c01c06da80a6e41d83b1ca1b9/App/AudienceViews.swift#L37) starts a task keyed by the number of people.
For more than three people, the initial delay is randomized between 0.6 and 1.6 times 2.8 seconds.
It then advances every 2.8 seconds, using a 0.55-second spring with 0.25 bounce and scale and opacity
transitions. Reduce Motion skips the animated advance. The loop still sleeps and wakes until cancelled.
Different start times spread the work across the interval. Multiple eligible stacks can keep the page
drawing while the pointer and scroll position are still.

Stationary samples included `NSHostingView.layout`, SwiftUI display-list updates, text drawing and
`AudienceStack.body`. Those samples show where work occurred. They do not establish how many
offscreen tasks were still active, or that every layout pass came from a badge.

## Rendering and loading

The evidence below separates live object counts and sampled execution from interpretations of Rex's
compiled Swift type and field names. Rex source was unavailable. A field name alone cannot confirm
a policy, its thresholds or how frequently a path runs.

### Native reusable cells and horizontal shelves

Rex had one `MacBoardCollectionView`, one `NSCollectionViewCompositionalLayout` and a typed
`NSCollectionViewDiffableDataSource` for `MacDiscoverViewController.SectionID` and `ItemID`.
AppKit's orthogonal scrolling controller was present. Scroll samples entered visible-cell updates,
`makeItem` and reusable-item dequeue. The collection provides a vertical page with horizontally
scrollable sections. The sampled dequeue path confirms actual reuse.

The section identifier distinguishes a banner from a row. Item identity carries section, kind,
identity and occurrence. Kinds include banner, media, person, card, skeleton and status.
This structure can distinguish repeated titles and apply incremental updates. The frequency of
whole-snapshot replacements was not measured.

| Rex live objects | First top | Bottom | Back at top | Banner page 10 |
|---|---:|---:|---:|---:|
| `MacPosterCardItem` | 28 | 28 | 28 | 28 |
| `MacCoverItem` | 6 | 14 | 14 | 14 |
| `MacBoardSectionHeaderView` | 4 | 6 | 6 | 6 |
| `MacImageView` | 63 | 205 | 205 | 207 |
| `MacPageDotButton` | 20 | 20 | 20 | 20 |
| `MacBannerBackdropPageView` | 2 | 2 | 2 | 3 |
| `MacBannerInfoView` | 2 | 2 | 2 | 3 |
| Nuke image-cache linked-list nodes | 49 | 310 | 310 | 333 |

Other item types accumulated as their shelves appeared, including 25 person items and 14 wide
stack items at the bottom. The stable count of 28 poster cells applies to one class only.

Yingxia places the first hero outside [DiscoverRows](https://github.com/jo32/tvbox-silicon/blob/3a5806564f14303c01c06da80a6e41d83b1ca1b9/App/DiscoverView.swift#L2696) to avoid
rebuilding the pager on return. On Mac the rows use a SwiftUI `LazyVStack`. [DiscoverRail](https://github.com/jo32/tvbox-silicon/blob/3a5806564f14303c01c06da80a6e41d83b1ca1b9/App/DiscoverView.swift#L1544)
uses [ScrollStrip](https://github.com/jo32/tvbox-silicon/blob/3a5806564f14303c01c06da80a6e41d83b1ca1b9/App/DiscoveryView.swift#L2407) around horizontal content, typically a `LazyHStack`.
Each strip manages scroll position, edge masks, gestures, geometry and arrows. Live drag tracking
uses a plain reference to avoid invalidating the view for every change. Lazy construction still allows
SwiftUI to keep view state after a card leaves the viewport.

[The vertical scroll observer](https://github.com/jo32/tvbox-silicon/blob/3a5806564f14303c01c06da80a6e41d83b1ca1b9/App/DiscoverView.swift#L401) already clamps the backdrop offset at the
hero height and only toggles toolbar state across a threshold. [Trailer playback](https://github.com/jo32/tvbox-silicon/blob/3a5806564f14303c01c06da80a6e41d83b1ca1b9/App/DiscoverView.swift#L1189)
requires autoplay, an active hero and a scroll offset below 35% of its height. These existing guards
matter when investigating continued CPU usage farther down the feed.

### Banner artwork

Rex's 20 page buttons coexisted with two backdrop views and two information views on page 1.
Selecting page 10 produced three of each. The banner has a current index, page storage, swipe
progress and velocity, display-link and spring state. The counts fit a current-page-plus-neighbors
design. They do not prove which indexes are retained or how much art the image cache holds.
After the switch to page 10, the process measured 471.2 MiB. A small view count can coexist with a
growing pixel cache.

Yingxia's [featured list](https://github.com/jo32/tvbox-silicon/blob/3a5806564f14303c01c06da80a6e41d83b1ca1b9/App/DiscoverView.swift#L292) takes up to ten titles with posters, or up
to eight trending titles after an empty featured response. The [warm-up loop](https://github.com/jo32/tvbox-silicon/blob/3a5806564f14303c01c06da80a6e41d83b1ca1b9/App/DiscoverView.swift#L1213)
starts two workers and enqueues another item after each completion until it exhausts the list or
the task is cancelled. Two is a concurrency limit. The loop can prepare every title.

- [Detail lookup](https://github.com/jo32/tvbox-silicon/blob/3a5806564f14303c01c06da80a6e41d83b1ca1b9/App/DiscoverView.swift#L1229) reuses answers younger than a day, keeps results
  for three days and can fall back to a kept result on failure. The Mac tries the detail backdrop,
  catalog backdrop, hero poster and catalog poster in order, skipping repeated URLs.
- [DiscoverPainter](https://github.com/jo32/tvbox-silicon/blob/3a5806564f14303c01c06da80a6e41d83b1ca1b9/App/DiscoverArtwork.swift#L21) coalesces pending work. It promotes eligible
  TMDB w500 and w780 URLs to w1280, retries the original on failure and caps the decoded long side
  at 1600 pixels. It samples a palette and precomputes a progressive blur and tint with Core Image.
  Its context disables intermediate caching. The finished image still occupies memory.
- [Hero state](https://github.com/jo32/tvbox-silicon/blob/3a5806564f14303c01c06da80a6e41d83b1ca1b9/App/DiscoverView.swift#L1118) stores successful paints by title. The shared painter
  also retains up to 12 results in insertion order. These references can point to the same pixels.
  [Collection cards](https://github.com/jo32/tvbox-silicon/blob/3a5806564f14303c01c06da80a6e41d83b1ca1b9/App/DiscoverView.swift#L1720) also call the painter and retain a paint to
  display its color. Computing a palette alone is worth testing for these cards.

The detailed memory map showed ten dirty Core Image regions of 3,600 KiB each, plus two of
6,800 KiB and one of 6,704 KiB. The ten equal allocations match the size of ten 1280 × 720
four-byte images. Allocation sizes suggest a connection to the hero. Ownership was not traced.

```text
1280 × 720 × 4 bytes = 3,686,400 bytes = 3,600 KiB per backdrop
10 backdrops = 35.16 MiB
 3 backdrops = 10.55 MiB
 7 released  = 24.61 MiB of potential pixel savings
```

This estimate requires all owners to release those seven buffers. The change in whole-process
footprint could differ because of other caches, rendering surfaces and allocator reuse.

### Visible work and prefetch work

The Rex heap contained a `MacLiveHomeSession`, a `ShelfBoardViewModel`, row load states and task
dictionaries. Type metadata gives a more detailed picture of the decisions the model can represent.

| Component | Fields or cases observed | What they suggest |
|---|---|---|
| Board | `contentByRow`, `contentByCard`, `rowLoadStates`, `loadTasks`, `scrollVelocity` | Work can be tracked per row or card as the viewport moves. |
| Board cache | `restoredCacheRows`, `restoredCacheCards`, `initialCachedRowIDs` | Cached results can be distinguished from later updates. |
| Task | `startsAsPrefetch`, `phase`, `prefetchSlots`, `visibleSlots`, `scope` | A request can have speculative and visible consumers. |
| Priority and phase | `visible`, `prefetch`, `queued`, `started` | Waiting work can be distinguished from running work. |
| Mac controller | `lastScrollVisibleSections`, `railClipOrigins`, `verticalClipOrigin`, `snapshotGeneration` | Visibility, horizontal positions and snapshot versions are tracked separately. |

The metadata supports prioritizing visible work. It does not reveal the prefetch distance, how
velocity affects scheduling, whether a request is promoted or cancelled, or the order of actual
network requests.

Yingxia's [shared model](https://github.com/jo32/tvbox-silicon/blob/3a5806564f14303c01c06da80a6e41d83b1ca1b9/App/DiscoverView.swift#L9) reads kept lists off the main thread and
shows them together. [DiscoverModel.load](https://github.com/jo32/tvbox-silicon/blob/3a5806564f14303c01c06da80a6e41d83b1ca1b9/App/DiscoverView.swift#L159) checks 22 catalog feeds,
collections and two calendars. The normal freshness interval is five minutes and the foreground
interval is 30 minutes. Manual refresh can force new answers. These are freshness checks, so the
number of requests can be much lower. A failed refresh can leave kept content on screen.

[Other tasks](https://github.com/jo32/tvbox-silicon/blob/3a5806564f14303c01c06da80a6e41d83b1ca1b9/App/DiscoverView.swift#L519) handle Douban when enabled, followed shows and the
popular and commented shelves when applicable. The core feed loop considers the entire list
independently of the current viewport. Its main-actor model writes results to a shared observed
`pages` dictionary as they arrive. Measure how many readers are invalidated by an individual write
before changing the observation model.

### Image decoding, scheduling and retention

Rex had three Nuke `ImagePipeline` instances, three `MacImageTransportDataLoader` instances, a map
from `MacImageryChannel` to pipeline, one `ImageCache`, one `DataCache` and an `ImageHostScheduler`.
The channels were named `home`, `detail` and `heavy`. This supports separate queues by workload.
The test did not establish a fixed one-to-one mapping for specific requests.

- The scheduler's lane type has `maximumConcurrent` and `maximumPerHost`. Its state includes
  waiters, running counts and per-host state. Exact limits were unavailable.
- The image view carries `targetSize`, `processorKey`, `loadedScale`, `isOffscreen`,
  `loadingVisibilityHost`, `originalPriority`, `requestID` and deferred resize state.
  `MacImageTaskLifetime` tracks image and retry tasks. Those names describe possible scheduling
  inputs. They do not prove that every offscreen request is cancelled.
- A bounded decoder type has a maximum pixel size. ImageIO thumbnail creation appeared in worker
  samples. The board composition cache key includes layout, URLs, width, height, backing scale,
  geometry scale and appearance for platform grids and poster collages.

Yingxia's [PosterLoader](https://github.com/jo32/tvbox-silicon/blob/3a5806564f14303c01c06da80a6e41d83b1ca1b9/App/GlassKit.swift#L1598) already coalesces identical pending requests,
uses ImageIO thumbnails and charges decoded images by bytes per row times height. The default long
side is 720 pixels. [PosterImage on Mac](https://github.com/jo32/tvbox-silicon/blob/3a5806564f14303c01c06da80a6e41d83b1ca1b9/App/GlassKit.swift#L1747) rounds the target dimensions up
to multiples of 16 display pixels. It can keep the previous image during a resize and wait 250 ms
for the new size to settle. The cache key includes the resource, pixel limit and optional frame and
shape. Several variants can therefore exist for the same source.

The `NSCache` limits of 96 entries and 48 MiB apply to one cache. [PosterImage](https://github.com/jo32/tvbox-silicon/blob/3a5806564f14303c01c06da80a6e41d83b1ca1b9/App/GlassKit.swift#L1696)
can keep strong references in both SwiftUI state and a `Kept` object. Visible cards need to survive
cache eviction, including a trip into a detail view and back. Cache hits can also draw immediately.
A view task can be cancelled while the shared load continues. Removing the extra references without
a reliable reentry path risks blank posters. The source comments document earlier regressions
#6213 and #6233.

| Yingxia live objects | First top | Bottom | Back at top | Later two-page baseline |
|---|---:|---:|---:|---:|
| `PosterBitmap` | 159 | 330 | 334 | 257 |
| `PosterImage.Kept` | 110 | 281 | 286 | 207 |

These are object counts. Several references can share one decoded buffer, and a `Kept` object can
be empty. The later decline also argues for checking multiple round trips before diagnosing a leak.

## Memory breakdown

All sizes below are MiB. The first three numeric columns are dirty regions from `vmmap`.
A dash indicates no separate Core Image region in the snapshot. The SwiftUI estimate sums the
byte column of heap rows containing `SwiftUI`, including generic storage. The last column counts
objects of exactly the `CALayer` class, excluding subclasses. Heap and region accounting overlap.
Do not add them to each other or to physical footprint.

| App and state | Core Image | CG raster | Core Animation | Heap matching SwiftUI | CALayer count |
|---|---:|---:|---:|---:|---:|
| Rex, top | — | 51.5 | 54.6 | 4.6 | 359 |
| Yingxia, top | 46.2 | 46.9 | 60.5 | 40.9 | 950 |
| Rex, bottom | — | 94.4 | 91.6 | 4.7 | 606 |
| Yingxia, bottom | 55.0 | 71.8 | 94.7 | 68.9 | 1,660 |
| Rex, back at top | — | 94.4 | 91.5 | 4.7 | 606 |
| Yingxia, back at top | 55.0 | 69.5 | 90.9 | 71.5 | 1,623 |
| Rex, banner page 10 | — | 138.4 | 135.6 | 4.7 | 606 |
| Yingxia, badges initially on | 55.0 | 64.7 | 90.6 | 67.7 | 1,437 |
| Yingxia, badges hidden | 55.0 | 60.1 | 77.2 | 52.2 | 709 |
| Yingxia, badges restored | 55.0 | 64.7 | 87.2 | 68.9 | 1,538 |

Rex's raster allocation exceeded Yingxia's on return, and grew again when changing banners.
Its lower overall footprint at the first endpoint cannot be explained by uniformly smaller image
allocations. Yingxia's SwiftUI-associated heap grew from 40.9 to 71.5 MiB. This grouping includes
the rest of the app. After returning, `Swift.StringStorage` also accounted for 19.5 MiB in
Yingxia and 1.4 MiB in Rex. The test did not attribute those strings to a particular feature.

## Experiments to run next

These are proposed Mac experiments. No product behavior changed as part of the investigation.

1. **Separate static badges from animation.** Compare current, static and hidden variants on the
   same fixed shelves with identical avatar images, autoplay and window focus. Keep the audience
   count and accessibility label. Try animation only on hover or keyboard focus. Count active
   tasks and view updates above, inside and below the viewport. Check Reduce Motion and inactive
   windows. Measure the stationary CPU cost again before changing the rendering framework.
2. **Bound prepared artwork.** Keep the selected backdrop and immediate neighbors. Retain metadata
   and compressed files for the rest. Reprioritize on rapid jumps and remove obsolete entries from
   hero state on refresh. Apply a byte budget to the shared painter too. Test a palette-only path
   for collection cards. Check page changes, fallback posters, failed downloads and refresh while
   the current title changes. Confirm released bytes with allocation tracking.
3. **Prioritize visible shelves.** Preserve the immediate disk restore. Check visible rows first,
   then a small lookahead. Defer hidden rows and coalesce updates per shelf. Record cache misses,
   request starts, cancellation, duplicate work and time to first visible artwork. Keep shared loads
   alive until the last consumer leaves.
4. **Retire distant poster state.** Measure distinct backing buffers, retained bytes and live cards
   over repeated round trips. Release artwork well outside the visible range only when a cache hit
   or a restarted task will restore it. Check detail navigation, aggressive cache eviction, live
   resize, rapid reverse scrolling and memory pressure.
5. **Prototype an AppKit collection if measured hitches persist.** Keep the existing model, image
   loader, badge behavior and data fixed. Compare a Mac-only `NSCollectionView` with stable item
   identifiers and orthogonal sections against the SwiftUI baseline. Measure frame-time percentiles
   and hitches with Instruments. Check horizontal position, scroll anchoring, keyboard focus, drag
   behavior and accessibility. The current data cannot quantify the benefit of a rewrite.

## What changed afterwards

The first three experiments were built for macOS, iOS and tvOS together. The measurements above describe
1.8.63 and stay as they were.

| Optimized Debug builds, page still, badges turning | CPU before | CPU after | Footprint before | Footprint after |
|---|---:|---:|---:|---:|
| Mac, two shelves down | 62.2% | 0.4% | 221 MB | 162 MB |
| iPhone 17 simulator, 900 points down | 12.5% | 0.8% | 177 MB | 123 MB |
| iPhone 17 simulator, after 5,000 points down and back | 15.1% | 0.2% | 177 MB | 122 MB |
| Apple TV 4K simulator, top of the page | 9.8% | 1.0% | 194 MB | 148 MB |

Each row is one or two runs of 12 to 15 seconds on the same cached lists, on a Mac with other builds running.
CPU is the app's own process: Core Animation's share is drawn by the system and is not in it. GPU and energy
were not measured. The Mac was not measured after a scroll.

- **Badges** keep turning and look the same. `AudienceStack` draws each face once and Core Animation moves the
  layers, so the app does no work between turns. Stacks out of sight, in a covered window or in the background
  don't turn. A static or hover-only badge was not needed.
- **Covers:** the hero keeps painted covers for the title on show and its neighbours (one to each side on the Mac, two
  on iOS and tvOS); the others wait on disk. The painter keeps at most 24 MB. Collection cards, person pages and
  list backgrounds read a colour without keeping a cover.
- **Shelves:** each list is observed by itself, unchanged answers redraw nothing, and lists are asked for in page
  order, eight at a time, hidden shelves last. A load belongs to the model, so a page rebuilt while it loads no
  longer cancels it and stays empty.
- **Not done:** retiring distant posters (experiment 4), as the iPhone's footprint after a scroll was no higher than
  before it; and the AppKit collection (experiment 5), as nothing here showed hitches it would fix. In two pairs of
  20-second automated scrolls on the iPhone simulator, frames over 25 ms were 14 and 11 before, 12 and 13 after.

### The other pages

Every section was then opened on the iPhone and Apple TV simulators and left alone. Most already rested at 0 to 0.4%.
These did not:

| Optimized Debug builds, page still | CPU before | CPU after |
|---|---:|---:|
| Mac, a playlist with a song playing (display asleep) | 49.0% | 1.7% |
| iPhone, a playlist with a song playing | 13.5% | 0.9% |
| iPhone, Music home with a song playing | 10.0% | 1.1% |
| iPhone, Now Playing | 11.5% | 1.6% |
| iPhone, a source that is slow to answer | 14.1% | 1.1% |
| iPhone, Discover's search page | 3.6% | 1.3% |
| iPhone, Settings | 2.5% | 0.3% |
| Apple TV, the music player | 16.6% | 2.3% |

One run of 8 to 15 seconds each, the app's own process only. Memory stayed within a few megabytes, except on the Mac
playlist (244 to 129 MB, one run).

- **The cause was the same everywhere:** a small decoration animated by SwiftUI, which works through the page again on
  every frame. The playing waveform was the worst. It cost the same behind Apple TV's full-screen player.
- **The fix:** `App/LayerMotion.swift` sets up layers once and Core Animation moves them: the placeholders' shimmer, the
  glows behind Settings and search, Now Playing's turning cover and the waveform. The looks and speeds are the old ones.
- The system's image view is no way out for the waveform: its symbol effect also draws on the main thread.
- **Images** needed nothing: the caches on these pages already have limits.
- **Left alone:** the fan of faces on the Audience page (4 to 5%), and waveforms in the podcast play button, novel
  read-aloud and the assistant's dictation, which still use SwiftUI's effect.

## Reproduction

1. Record application build numbers, architecture, window dimensions, language, visible sections,
   autoplay, active window and cache state. Identify release PIDs by executable path. Multiple
   installed apps can share a display name or bundle identifier.
2. Take a footprint and heap snapshot at the top, at the verified end of each feed and on returning.
   For the banner, compare the first and a middle page. Keep heap collection outside timed intervals
   because it can briefly pause the target.
3. Capture process counters at roughly 10 Hz. This test used `proc_pid_rusage` with
   `RUSAGE_INFO_V2`. Convert the sum of `ri_user_time` and `ri_system_time` to seconds using
   `mach_timebase_info`. Divide `ri_phys_footprint` by 1,048,576 for MiB. Use differences between
   the first and last counters and the actual elapsed interval. Report the median footprint over
   the samples separately from any single snapshot.
4. Repeat the badge procedure above, then start each warmed app at the top and scroll down two
   pages. Let input settle before sampling. Verify the headings at each position. Repeat with
   randomized order and identical fixtures for a more controlled follow-up.
5. Sample the main thread and workers during scrolling and while stationary. Record the names of
   matching functions separately from any hypothesized causal chain. Restore settings and window
   positions when done.

Example macOS commands for a chosen release process, with `pid` set to its numeric PID.

```sh
vmmap -summary "$pid"
vmmap -w "$pid" | grep '^CoreImage '
heap -sortBySize "$pid"
sample "$pid" 6 2 -file "$TMPDIR/discover-$pid.sample"
```

## Runtime evidence

The following are independent matches from the heap and 2 ms sampling traces. A list of matches
does not describe a single call stack. Compiled type names came from the installed executable's
Swift reflection metadata. No account identifiers, media history or private source URLs are needed
to interpret the results.

```text
Rex Discover, live object counts at the top
1  MacBoardCollectionView
3  ImagePipeline
1  MacLiveHomeSession
1  NSCollectionViewCompositionalLayout
1  ShelfBoardViewModel
3  MacImageTransportDataLoader
1  DataCache
1  Swift._DictionaryStorage<RexMacUI.MacImageryChannel, Nuke.ImagePipeline>
1  ImageHostScheduler
1  _NSCollectionViewOrthogonalScrollerSectionController
1  ImageCache
1  AppKit.NSCollectionViewDiffableDataSource<RexMacUI.MacDiscoverViewController.SectionID, RexMacUI.MacDiscoverViewController.ItemID>

Rex scrolling  |  Selected sampled functions, independent matches across stacks
-[NSCollectionViewCompositionalLayout _extendedAttributesQueryIncludingOrthogonalScrollingRegions:]
-[_NSCollectionViewCore _updateVisibleCellsNow:]
-[_NSCollectionViewCore dequeueReusableItemWithReuseIdentifier:forIndexPath:]
-[NSCollectionView makeItemWithIdentifier:forIndexPath:]
CGImageSourceCreateThumbnailAtIndexEx

Yingxia stationary  |  Selected sampled functions, independent matches across stacks
@objc NSHostingView.layout()
DisplayList.ViewUpdater.render(rootView:from:time:version:maxVersion:environment:)
ResolvedStyledText.StringDrawing.draw(in:with:applyingMarginOffsets:containsResolvable:context:renderer:)
AudienceStack.body.getter

Yingxia scrolling  |  Selected sampled functions, independent matches across stacks
DiscoverPainter.render(_:headers:soft:shortFootWhenWide:)
closure #1 in PosterLoader.load(_:pixels:frame:)
closure #1 in closure #1 in AudienceStack.body.getter
```

## Timing data

| Window | Samples | Elapsed seconds | Process CPU seconds | CPU | Median footprint |
|---|---:|---:|---:|---:|---:|
| Yingxia, hidden | 115 | 11.836 | 1.0509 | 8.88% | 488.2 MiB |
| Yingxia, restored | 115 | 11.805 | 5.5867 | 47.32% | 517.4 MiB |
| Rex, both warm | 193 | 19.906 | 0.0346 | 0.17% | 496.8 MiB |
| Yingxia, both warm | 193 | 19.906 | 12.5014 | 62.80% | 509.5 MiB |

For example, `100 × 5.5867 / 11.805 = 47.32%` after rounding. Only Yingxia was under test during
the two badge windows. Both processes were recorded together. Times below are relative to the start
of each window. Each CPU column is cumulative within that window.

<details>
<summary>All 423 timed samples in CSV format</summary>

```csv
scenario,elapsed_s,rex_cpu_seconds_since_start,rex_footprint_mib,yingxia_cpu_seconds_since_start,yingxia_footprint_mib
badges_off,0.0,0.0,491.5019,0.0,488.1741
badges_off,0.105,0.0006,491.5019,0.0,488.1741
badges_off,0.21,0.0042,491.8925,0.0,488.1741
badges_off,0.315,0.0048,491.8925,0.0,488.1741
badges_off,0.42,0.0061,491.8925,0.0,488.1741
badges_off,0.523,0.0085,492.1581,0.0,488.1741
badges_off,0.628,0.0095,492.1581,0.0,488.1741
badges_off,0.731,0.0109,492.1581,0.0,488.1741
badges_off,0.833,0.0139,492.0175,0.0,488.1741
badges_off,0.939,0.0144,492.0175,0.0,488.1741
badges_off,1.044,0.0152,492.0175,0.0,488.1741
badges_off,1.148,0.0194,491.7988,0.0,488.1741
badges_off,1.253,0.02,491.7988,0.0,488.1741
badges_off,1.358,0.0206,491.7988,0.0,488.1741
badges_off,1.463,0.0225,491.0331,0.0,488.1741
badges_off,1.564,0.0238,491.0331,0.0,488.1741
badges_off,1.669,0.0243,491.0331,0.0,488.1741
badges_off,1.771,0.0272,491.0644,0.0,488.1741
badges_off,1.876,0.0277,491.0644,0.0,488.1741
badges_off,1.981,0.0319,491.3144,0.0,488.1741
badges_off,2.086,0.0325,491.3144,0.0,488.1741
badges_off,2.191,0.0332,491.3144,0.0,488.1741
badges_off,2.296,0.0373,491.4863,0.0,488.1741
badges_off,2.401,0.0388,491.4863,0.0,488.1741
badges_off,2.504,0.0393,491.4863,0.0,488.1741
badges_off,2.608,0.0424,491.5488,0.0468,488.0648
badges_off,2.71,0.0429,491.5488,0.0468,488.0648
badges_off,2.815,0.0447,491.5488,0.0469,488.0648
badges_off,2.919,0.0474,491.5175,0.0469,488.0648
badges_off,3.024,0.048,491.5175,0.0825,488.1273
badges_off,3.124,0.0486,491.5175,0.181,488.1898
badges_off,3.227,0.0509,491.5175,0.2825,488.1898
badges_off,3.328,0.0522,491.5331,0.3794,488.1898
badges_off,3.433,0.0528,491.5331,0.4817,488.1898
badges_off,3.538,0.0534,491.5331,0.5435,488.1585
badges_off,3.641,0.0578,491.4863,0.5437,488.1585
badges_off,3.746,0.0586,491.4863,0.5437,488.1585
badges_off,3.85,0.0594,491.4863,0.5439,488.1585
badges_off,3.953,0.0615,491.4394,0.5439,488.1585
badges_off,4.057,0.0627,491.4394,0.5443,488.1585
badges_off,4.158,0.0634,491.4394,0.5444,488.1585
badges_off,4.262,0.0662,491.4863,0.5444,488.1585
badges_off,4.363,0.0669,491.4863,0.5446,488.1585
badges_off,4.466,0.0682,491.4863,0.5446,488.1585
badges_off,4.569,0.071,491.455,0.5447,488.1585
badges_off,4.674,0.0719,491.455,0.5448,488.1585
badges_off,4.779,0.0725,491.455,0.5448,488.1585
badges_off,4.884,0.0754,491.6738,0.5449,488.1585
badges_off,4.988,0.0761,491.6738,0.545,488.1585
badges_off,5.092,0.0767,491.6738,0.545,488.1585
badges_off,5.198,0.0774,491.6738,0.5452,488.1585
badges_off,5.301,0.0806,491.7206,0.5452,488.1585
badges_off,5.407,0.081,491.7206,0.5453,488.1585
badges_off,5.512,0.0817,491.7206,0.5453,488.1585
badges_off,5.617,0.0846,491.58,0.5454,488.1585
badges_off,5.717,0.0858,491.58,0.5456,488.1585
badges_off,5.822,0.0865,491.58,0.5456,488.1585
badges_off,5.925,0.0887,491.6738,0.5457,488.1585
badges_off,6.029,0.0894,491.6738,0.5458,488.1585
badges_off,6.133,0.0917,491.6738,0.5458,488.1585
badges_off,6.237,0.0939,491.7206,0.5459,488.1585
badges_off,6.342,0.0946,491.7206,0.5459,488.1585
badges_off,6.446,0.0953,491.7206,0.5461,488.1585
badges_off,6.551,0.0969,491.7206,0.5461,488.1585
badges_off,6.652,0.099,491.4863,0.5462,488.1585
badges_off,6.755,0.0997,491.4863,0.5464,488.1585
badges_off,6.858,0.1003,491.4863,0.5464,488.1585
badges_off,6.962,0.1036,491.4863,0.5466,488.1585
badges_off,7.067,0.1043,491.4863,0.5466,488.1585
badges_off,7.169,0.1049,491.4863,0.5466,488.1585
badges_off,7.273,0.1076,491.4394,0.5468,488.1585
badges_off,7.378,0.109,491.4394,0.5468,488.1585
badges_off,7.482,0.1098,491.4394,0.5469,488.1585
badges_off,7.585,0.1124,491.4706,0.5469,488.1585
badges_off,7.689,0.1135,491.4706,0.5471,488.1585
badges_off,7.794,0.1147,491.4706,0.5473,488.1585
badges_off,7.899,0.1157,491.4706,0.5473,488.1585
badges_off,8.001,0.1184,491.4706,0.5475,488.1585
badges_off,8.106,0.12,491.4706,0.5475,488.1585
badges_off,8.207,0.1206,491.4706,0.5476,488.096
badges_off,8.311,0.1232,491.455,0.5477,488.096
badges_off,8.415,0.1237,491.455,0.5477,488.096
badges_off,8.519,0.1249,491.455,0.5478,488.096
badges_off,8.623,0.1276,491.455,0.5478,488.096
badges_off,8.724,0.1281,491.455,0.548,488.096
badges_off,8.829,0.1289,491.455,0.5482,488.096
badges_off,8.934,0.1322,491.4238,0.5482,488.096
badges_off,9.038,0.1328,491.4238,0.5749,488.1273
badges_off,9.14,0.1334,491.4238,0.6724,488.1898
badges_off,9.245,0.1356,491.4238,0.7753,488.1898
badges_off,9.35,0.1375,491.4238,0.879,488.1898
badges_off,9.453,0.1382,491.4238,0.9794,488.1898
badges_off,9.559,0.1394,491.4238,1.0492,488.0648
badges_off,9.662,0.1421,491.4238,1.0492,488.0648
badges_off,9.767,0.1434,491.4238,1.0493,488.0648
badges_off,9.871,0.144,491.4238,1.0495,488.0648
badges_off,9.975,0.1472,491.4238,1.0495,488.0648
badges_off,10.078,0.1477,491.4238,1.0496,488.0648
badges_off,10.178,0.149,491.4238,1.0496,488.0648
badges_off,10.28,0.1512,491.4863,1.0496,488.0648
badges_off,10.383,0.1517,491.4863,1.0498,488.0648
badges_off,10.488,0.1523,491.4863,1.0498,488.0648
badges_off,10.592,0.1554,491.4863,1.05,488.0648
badges_off,10.696,0.156,491.4863,1.05,488.0648
badges_off,10.801,0.1567,491.4863,1.0501,488.0648
badges_off,10.902,0.1593,491.4081,1.0502,488.0648
badges_off,11.005,0.1607,491.4081,1.0503,488.0648
badges_off,11.11,0.1614,491.4081,1.0504,488.0648
badges_off,11.215,0.162,491.4081,1.0504,488.0648
badges_off,11.318,0.1641,491.455,1.0504,488.0648
badges_off,11.422,0.1658,491.455,1.0506,488.0648
badges_off,11.523,0.1666,491.455,1.0506,488.0648
badges_off,11.625,0.1697,491.4238,1.0508,488.0648
badges_off,11.731,0.1704,491.4238,1.0508,488.0648
badges_off,11.836,0.1717,491.4238,1.0509,488.0648
badges_restored,0.0,0.0,490.58,0.0,517.3616
badges_restored,0.102,0.0006,490.58,0.0579,517.0491
badges_restored,0.207,0.0006,490.58,0.109,517.0491
badges_restored,0.312,0.0006,490.58,0.1614,516.971
badges_restored,0.415,0.0006,490.58,0.2099,516.9398
badges_restored,0.52,0.0006,490.58,0.2637,518.7054
badges_restored,0.625,0.0013,490.58,0.3301,517.1429
badges_restored,0.73,0.0013,490.58,0.3711,517.2366
badges_restored,0.831,0.0013,490.58,0.413,517.2054
badges_restored,0.932,0.0013,490.58,0.4531,517.1585
badges_restored,1.032,0.0021,490.58,0.4942,517.0648
badges_restored,1.137,0.0021,490.58,0.5613,517.471
badges_restored,1.242,0.0021,490.58,0.6144,517.596
badges_restored,1.347,0.0026,490.58,0.6719,517.8148
badges_restored,1.452,0.0026,490.58,0.7484,517.846
badges_restored,1.553,0.0026,490.58,0.7929,517.1741
badges_restored,1.658,0.0026,490.58,0.8445,517.2366
badges_restored,1.762,0.0033,490.58,0.9191,517.1898
badges_restored,1.863,0.0033,490.58,0.9878,517.4398
badges_restored,1.966,0.0033,490.58,1.0449,517.971
badges_restored,2.068,0.0033,490.58,1.0941,517.5335
badges_restored,2.169,0.0038,490.58,1.1505,517.4866
badges_restored,2.274,0.0041,490.58,1.2343,517.221
badges_restored,2.377,0.0041,490.58,1.3248,517.1898
badges_restored,2.478,0.0041,490.58,1.4203,518.2679
badges_restored,2.583,0.0048,490.58,1.5194,517.8304
badges_restored,2.687,0.0048,490.58,1.6215,517.5023
badges_restored,2.787,0.0048,490.58,1.6819,518.1898
badges_restored,2.891,0.0048,490.58,1.7339,518.8148
badges_restored,2.996,0.0048,490.58,1.7822,518.5335
badges_restored,3.097,0.0055,490.58,1.8338,517.5023
badges_restored,3.202,0.0055,490.58,1.8873,517.3929
badges_restored,3.307,0.0055,490.58,1.9373,517.3616
badges_restored,3.412,0.0062,490.58,1.985,517.5804
badges_restored,3.513,0.0062,490.58,2.0316,517.1741
badges_restored,3.617,0.0062,490.58,2.0769,517.5023
badges_restored,3.722,0.0062,490.58,2.1483,517.971
badges_restored,3.825,0.0067,490.58,2.1819,517.471
badges_restored,3.93,0.0067,490.58,2.2218,517.2523
badges_restored,4.034,0.0067,490.58,2.2723,517.596
badges_restored,4.139,0.0067,490.58,2.3269,517.7679
badges_restored,4.243,0.0075,490.58,2.3685,517.4398
badges_restored,4.346,0.0075,490.58,2.4243,517.8304
badges_restored,4.45,0.0075,490.58,2.4868,517.6116
badges_restored,4.554,0.0075,490.58,2.5431,517.1429
badges_restored,4.659,0.0081,490.58,2.6399,519.0023
badges_restored,4.76,0.0081,490.58,2.686,517.4554
badges_restored,4.866,0.0081,490.58,2.7383,517.4241
badges_restored,4.969,0.0081,490.58,2.7814,517.3148
badges_restored,5.074,0.0089,490.58,2.828,517.1585
badges_restored,5.179,0.0089,490.58,2.8708,517.1585
badges_restored,5.284,0.0089,490.58,2.9071,518.0023
badges_restored,5.388,0.0089,490.58,2.9355,517.0023
badges_restored,5.492,0.0093,490.58,2.972,517.2679
badges_restored,5.597,0.0093,490.58,3.0227,517.5648
badges_restored,5.702,0.0093,490.58,3.0708,519.2054
badges_restored,5.805,0.0093,490.58,3.1123,517.5804
badges_restored,5.909,0.01,490.58,3.1124,517.5335
badges_restored,6.014,0.0101,490.58,3.1124,517.5335
badges_restored,6.117,0.0101,490.58,3.1124,517.5335
badges_restored,6.222,0.0101,490.58,3.1124,517.5335
badges_restored,6.325,0.0108,490.58,3.1124,517.5335
badges_restored,6.431,0.0108,490.58,3.1124,517.5335
badges_restored,6.531,0.0108,490.58,3.1124,517.5335
badges_restored,6.631,0.0108,490.58,3.1124,517.5335
badges_restored,6.735,0.0115,490.58,3.1124,517.5335
badges_restored,6.838,0.0115,490.58,3.1124,517.5335
badges_restored,6.943,0.0115,490.58,3.1124,517.5335
badges_restored,7.047,0.0115,490.58,3.1966,519.0648
badges_restored,7.152,0.0122,490.58,3.2635,519.3304
badges_restored,7.257,0.0122,490.58,3.3302,517.8304
badges_restored,7.361,0.0124,490.58,3.3821,518.2054
badges_restored,7.465,0.0124,490.58,3.4466,523.4866
badges_restored,7.57,0.013,490.58,3.5268,521.2835
badges_restored,7.672,0.013,490.58,3.6068,517.2835
badges_restored,7.777,0.013,490.58,3.6698,517.1429
badges_restored,7.881,0.013,490.58,3.7252,519.5491
badges_restored,7.986,0.0137,490.58,3.7795,516.7991
badges_restored,8.087,0.0137,490.58,3.8114,516.6116
badges_restored,8.193,0.0137,490.58,3.8395,516.6116
badges_restored,8.298,0.0137,490.58,3.9136,516.346
badges_restored,8.399,0.0144,490.58,4.0103,516.4554
badges_restored,8.502,0.0144,490.58,4.1107,516.4398
badges_restored,8.607,0.0144,490.58,4.2042,516.5491
badges_restored,8.711,0.0144,490.58,4.2876,517.7366
badges_restored,8.815,0.0154,490.58,4.3502,518.2366
badges_restored,8.916,0.0154,490.58,4.3937,516.096
badges_restored,9.02,0.0154,490.58,4.4392,516.096
badges_restored,9.123,0.0154,490.58,4.4854,516.096
badges_restored,9.227,0.016,490.58,4.5348,516.2523
badges_restored,9.333,0.016,490.58,4.602,515.7054
badges_restored,9.438,0.016,490.58,4.6021,515.7054
badges_restored,9.542,0.016,490.58,4.6022,515.7054
badges_restored,9.646,0.0168,490.58,4.6022,515.7054
badges_restored,9.751,0.0168,490.58,4.6023,515.7054
badges_restored,9.853,0.0168,490.58,4.6026,515.6429
badges_restored,9.956,0.0168,490.58,4.6466,515.7991
badges_restored,10.056,0.0174,490.58,4.7178,517.1898
badges_restored,10.159,0.0174,490.58,4.7909,519.9241
badges_restored,10.262,0.0174,490.58,4.8338,519.8929
badges_restored,10.366,0.0174,490.58,4.8814,515.9241
badges_restored,10.466,0.0182,490.58,4.949,515.7054
badges_restored,10.569,0.0182,490.58,5.01,516.2054
badges_restored,10.669,0.0182,490.58,5.059,517.0804
badges_restored,10.773,0.0182,490.58,5.1196,516.846
badges_restored,10.876,0.0191,490.58,5.1721,515.2523
badges_restored,10.98,0.0191,490.58,5.2013,515.2523
badges_restored,11.082,0.0191,490.58,5.23,515.471
badges_restored,11.187,0.0191,490.58,5.2709,515.2054
badges_restored,11.291,0.0198,490.58,5.3262,518.4085
badges_restored,11.395,0.0198,490.58,5.3895,515.6741
badges_restored,11.499,0.0198,490.58,5.4442,515.4554
badges_restored,11.603,0.0198,490.58,5.4955,515.1898
badges_restored,11.705,0.0205,490.58,5.5403,516.2679
badges_restored,11.805,0.0205,490.58,5.5867,515.0648
both_warm_after_two_pages,0.0,0.0,497.2206,0.0,497.1116
both_warm_after_two_pages,0.104,0.0,497.2206,0.0696,497.096
both_warm_after_two_pages,0.208,0.0009,496.8612,0.1506,496.9398
both_warm_after_two_pages,0.31,0.0009,496.8612,0.2252,497.4398
both_warm_after_two_pages,0.41,0.0009,496.8612,0.2527,497.6273
both_warm_after_two_pages,0.515,0.0009,496.8612,0.2858,497.3304
both_warm_after_two_pages,0.618,0.0016,496.8612,0.3326,497.5648
both_warm_after_two_pages,0.722,0.0016,496.8612,0.3701,497.2991
both_warm_after_two_pages,0.827,0.0016,496.8612,0.4415,496.3304
both_warm_after_two_pages,0.927,0.0016,496.8612,0.5108,506.8148
both_warm_after_two_pages,1.031,0.0023,496.8612,0.565,501.9085
both_warm_after_two_pages,1.135,0.0023,496.8612,0.6297,501.8148
both_warm_after_two_pages,1.236,0.0023,496.8612,0.6935,503.2054
both_warm_after_two_pages,1.336,0.0023,496.8612,0.7571,500.9866
both_warm_after_two_pages,1.437,0.003,496.8612,0.8254,504.4241
both_warm_after_two_pages,1.542,0.003,496.8612,0.8926,500.971
both_warm_after_two_pages,1.646,0.003,496.8612,0.9677,501.6898
both_warm_after_two_pages,1.751,0.003,496.8612,1.0211,500.9241
both_warm_after_two_pages,1.854,0.0038,496.8612,1.0429,500.8148
both_warm_after_two_pages,1.958,0.0038,496.8612,1.1282,500.8773
both_warm_after_two_pages,2.064,0.0038,496.8612,1.2155,500.8616
both_warm_after_two_pages,2.167,0.0038,496.8612,1.3057,500.7991
both_warm_after_two_pages,2.273,0.0045,496.8612,1.3902,500.7679
both_warm_after_two_pages,2.378,0.0045,496.8612,1.4546,500.721
both_warm_after_two_pages,2.483,0.0045,496.8612,1.5296,500.721
both_warm_after_two_pages,2.583,0.0045,496.8612,1.5949,501.0023
both_warm_after_two_pages,2.689,0.0052,496.8612,1.6737,501.6273
both_warm_after_two_pages,2.794,0.0052,496.8612,1.7461,501.6116
both_warm_after_two_pages,2.896,0.0052,496.8612,1.8171,501.5804
both_warm_after_two_pages,3.001,0.0052,496.8612,1.8891,501.5491
both_warm_after_two_pages,3.106,0.0059,496.8612,1.9567,501.5023
both_warm_after_two_pages,3.208,0.0059,496.8612,2.0069,502.2991
both_warm_after_two_pages,3.31,0.0059,496.8612,2.0411,502.0023
both_warm_after_two_pages,3.415,0.0059,496.8612,2.0734,502.0179
both_warm_after_two_pages,3.517,0.0064,496.8612,2.1163,502.0804
both_warm_after_two_pages,3.617,0.0064,496.8612,2.1687,501.7523
both_warm_after_two_pages,3.722,0.0064,496.8612,2.2452,510.2835
both_warm_after_two_pages,3.827,0.0067,496.8612,2.3102,511.0179
both_warm_after_two_pages,3.932,0.0074,496.8612,2.3817,510.5179
both_warm_after_two_pages,4.037,0.0074,496.8612,2.4468,509.6898
both_warm_after_two_pages,4.142,0.0074,496.8612,2.5063,514.0023
both_warm_after_two_pages,4.247,0.0077,496.8612,2.5708,509.5335
both_warm_after_two_pages,4.352,0.0084,496.8612,2.6328,509.596
both_warm_after_two_pages,4.453,0.0086,496.8612,2.6941,509.7523
both_warm_after_two_pages,4.556,0.0086,496.8612,2.7473,510.2054
both_warm_after_two_pages,4.66,0.0093,496.8612,2.7827,509.4241
both_warm_after_two_pages,4.764,0.0093,496.8612,2.8668,509.4085
both_warm_after_two_pages,4.869,0.0093,496.8612,2.9521,509.4085
both_warm_after_two_pages,4.974,0.0093,496.8612,3.0372,509.346
both_warm_after_two_pages,5.076,0.0103,496.8612,3.1201,509.846
both_warm_after_two_pages,5.18,0.0103,496.8612,3.2059,509.2523
both_warm_after_two_pages,5.284,0.0103,496.8612,3.31,507.721
both_warm_after_two_pages,5.389,0.0103,496.8612,3.3918,507.721
both_warm_after_two_pages,5.493,0.011,496.8612,3.4849,507.7835
both_warm_after_two_pages,5.596,0.011,496.8612,3.5779,507.7835
both_warm_after_two_pages,5.701,0.011,496.8612,3.6677,507.7679
both_warm_after_two_pages,5.803,0.0111,496.83,3.7411,507.7679
both_warm_after_two_pages,5.908,0.0115,496.83,3.8135,508.2679
both_warm_after_two_pages,6.013,0.0115,496.83,3.8588,508.346
both_warm_after_two_pages,6.118,0.0115,496.83,3.8888,508.721
both_warm_after_two_pages,6.223,0.0115,496.83,3.9191,508.3616
both_warm_after_two_pages,6.328,0.0122,496.83,3.9668,509.2991
both_warm_after_two_pages,6.433,0.0122,496.83,4.0168,507.8929
both_warm_after_two_pages,6.536,0.0122,496.83,4.0897,508.0648
both_warm_after_two_pages,6.641,0.0122,496.83,4.1508,508.8304
both_warm_after_two_pages,6.743,0.0129,496.83,4.2135,506.8616
both_warm_after_two_pages,6.844,0.0129,496.83,4.2652,506.9085
both_warm_after_two_pages,6.949,0.0129,496.83,4.3258,507.9398
both_warm_after_two_pages,7.054,0.0129,496.83,4.3719,506.096
both_warm_after_two_pages,7.156,0.0136,496.83,4.4438,506.1116
both_warm_after_two_pages,7.261,0.0136,496.83,4.5099,511.4398
both_warm_after_two_pages,7.366,0.0136,496.83,4.5759,506.7366
both_warm_after_two_pages,7.468,0.0136,496.83,4.6085,505.2366
both_warm_after_two_pages,7.57,0.0143,496.83,4.6336,505.6585
both_warm_after_two_pages,7.674,0.0143,496.83,4.7021,505.0648
both_warm_after_two_pages,7.775,0.0143,496.83,4.7894,504.971
both_warm_after_two_pages,7.88,0.0143,496.83,4.883,504.9398
both_warm_after_two_pages,7.985,0.015,496.83,4.9646,505.2835
both_warm_after_two_pages,8.087,0.015,496.83,5.0224,504.8304
both_warm_after_two_pages,8.188,0.015,496.83,5.0832,505.0335
both_warm_after_two_pages,8.292,0.015,496.83,5.1432,504.8929
both_warm_after_two_pages,8.393,0.0157,496.83,5.2265,504.721
both_warm_after_two_pages,8.498,0.0157,496.83,5.2969,504.6585
both_warm_after_two_pages,8.602,0.0157,496.83,5.3677,504.596
both_warm_after_two_pages,8.707,0.0157,496.83,5.4398,504.9398
both_warm_after_two_pages,8.812,0.0164,496.83,5.4961,505.1585
both_warm_after_two_pages,8.914,0.0164,496.83,5.5215,505.2054
both_warm_after_two_pages,9.015,0.0164,496.83,5.5558,505.0335
both_warm_after_two_pages,9.116,0.0164,496.83,5.5828,505.0179
both_warm_after_two_pages,9.219,0.0172,496.83,5.6282,504.6741
both_warm_after_two_pages,9.324,0.0172,496.83,5.7018,503.9554
both_warm_after_two_pages,9.427,0.0172,496.83,5.7691,510.5648
both_warm_after_two_pages,9.532,0.0174,496.83,5.8204,510.4554
both_warm_after_two_pages,9.633,0.0179,496.83,5.8863,510.5179
both_warm_after_two_pages,9.738,0.0179,496.83,5.9404,509.7366
both_warm_after_two_pages,9.84,0.0179,496.83,5.994,509.846
both_warm_after_two_pages,9.944,0.0179,496.83,6.0628,511.3148
both_warm_after_two_pages,10.049,0.0187,496.83,6.1363,511.471
both_warm_after_two_pages,10.15,0.0187,496.83,6.1882,510.471
both_warm_after_two_pages,10.255,0.0187,496.83,6.2339,509.4085
both_warm_after_two_pages,10.359,0.0187,496.83,6.2519,509.3929
both_warm_after_two_pages,10.464,0.0194,496.83,6.2869,509.9085
both_warm_after_two_pages,10.569,0.0194,496.83,6.3758,509.1273
both_warm_after_two_pages,10.672,0.0194,496.83,6.4635,509.1116
both_warm_after_two_pages,10.777,0.0194,496.83,6.5481,509.221
both_warm_after_two_pages,10.878,0.02,496.83,6.618,509.0179
both_warm_after_two_pages,10.981,0.02,496.83,6.6791,509.0179
both_warm_after_two_pages,11.086,0.02,496.83,6.7392,509.0179
both_warm_after_two_pages,11.187,0.0203,496.83,6.7998,509.2991
both_warm_after_two_pages,11.293,0.0206,496.83,6.9041,509.221
both_warm_after_two_pages,11.393,0.0206,496.83,6.985,509.9398
both_warm_after_two_pages,11.498,0.0206,496.83,7.0733,509.1585
both_warm_after_two_pages,11.6,0.0214,496.83,7.1736,509.096
both_warm_after_two_pages,11.705,0.0214,496.83,7.2623,509.096
both_warm_after_two_pages,11.809,0.0214,496.83,7.2987,509.5335
both_warm_after_two_pages,11.913,0.0214,496.83,7.3319,509.5335
both_warm_after_two_pages,12.019,0.0221,496.83,7.368,509.5804
both_warm_after_two_pages,12.124,0.0221,496.83,7.4048,509.2835
both_warm_after_two_pages,12.229,0.0221,496.83,7.4945,513.0804
both_warm_after_two_pages,12.333,0.0221,496.83,7.5517,513.1741
both_warm_after_two_pages,12.437,0.0226,496.83,7.6302,514.0491
both_warm_after_two_pages,12.542,0.0226,496.83,7.6882,513.6898
both_warm_after_two_pages,12.646,0.0226,496.83,7.758,512.3616
both_warm_after_two_pages,12.751,0.0226,496.83,7.8148,512.3304
both_warm_after_two_pages,12.854,0.0233,496.83,7.8854,512.3616
both_warm_after_two_pages,12.958,0.0233,496.83,7.9602,513.1898
both_warm_after_two_pages,13.06,0.0233,496.83,8.0218,512.5491
both_warm_after_two_pages,13.165,0.0233,496.83,8.0388,512.5648
both_warm_after_two_pages,13.266,0.024,496.83,8.0748,513.0491
both_warm_after_two_pages,13.367,0.024,496.83,8.1573,512.7054
both_warm_after_two_pages,13.472,0.024,496.83,8.244,512.2523
both_warm_after_two_pages,13.573,0.024,496.83,8.3277,512.1898
both_warm_after_two_pages,13.674,0.0247,496.83,8.413,512.1898
both_warm_after_two_pages,13.78,0.0247,496.83,8.4874,512.1585
both_warm_after_two_pages,13.882,0.0247,496.83,8.549,512.6273
both_warm_after_two_pages,13.984,0.0247,496.83,8.6212,512.2366
both_warm_after_two_pages,14.089,0.0254,496.83,8.7182,512.2366
both_warm_after_two_pages,14.194,0.0254,496.83,8.7902,512.1741
both_warm_after_two_pages,14.299,0.0254,496.83,8.8573,512.1741
both_warm_after_two_pages,14.404,0.0254,496.83,8.9367,512.5804
both_warm_after_two_pages,14.506,0.0259,496.83,9.0106,512.5335
both_warm_after_two_pages,14.611,0.0259,496.83,9.0569,512.8148
both_warm_after_two_pages,14.715,0.0259,496.83,9.0902,512.6898
both_warm_after_two_pages,14.821,0.0259,496.83,9.1219,512.7679
both_warm_after_two_pages,14.923,0.0266,496.83,9.1661,512.3773
both_warm_after_two_pages,15.028,0.0266,496.83,9.2418,517.2054
both_warm_after_two_pages,15.128,0.0266,496.83,9.3019,517.9085
both_warm_after_two_pages,15.234,0.0266,496.83,9.3713,517.2835
both_warm_after_two_pages,15.338,0.0273,496.83,9.43,517.3929
both_warm_after_two_pages,15.442,0.0273,496.83,9.4979,518.596
both_warm_after_two_pages,15.547,0.0273,496.83,9.5732,518.2054
both_warm_after_two_pages,15.65,0.0273,496.83,9.6368,516.4866
both_warm_after_two_pages,15.755,0.028,496.83,9.7062,519.2054
both_warm_after_two_pages,15.86,0.028,496.83,9.7723,519.0648
both_warm_after_two_pages,15.965,0.028,496.83,9.7935,516.5491
both_warm_after_two_pages,16.067,0.028,496.83,9.815,516.5491
both_warm_after_two_pages,16.172,0.0286,496.83,9.8662,516.3773
both_warm_after_two_pages,16.273,0.0286,496.83,9.951,516.3304
both_warm_after_two_pages,16.378,0.0286,496.83,10.0391,516.3304
both_warm_after_two_pages,16.483,0.0286,496.83,10.1388,516.3304
both_warm_after_two_pages,16.587,0.0292,496.83,10.2071,516.2366
both_warm_after_two_pages,16.692,0.0292,496.83,10.2725,516.2366
both_warm_after_two_pages,16.797,0.0292,496.83,10.3385,516.3773
both_warm_after_two_pages,16.902,0.0292,496.83,10.4032,516.2366
both_warm_after_two_pages,17.004,0.0297,496.83,10.4863,516.8616
both_warm_after_two_pages,17.108,0.0297,496.83,10.5602,516.3148
both_warm_after_two_pages,17.209,0.0297,496.83,10.6307,516.3304
both_warm_after_two_pages,17.314,0.0297,496.83,10.7358,516.3929
both_warm_after_two_pages,17.415,0.0304,496.83,10.8185,516.5491
both_warm_after_two_pages,17.521,0.0304,496.83,10.9077,516.6741
both_warm_after_two_pages,17.626,0.0304,496.83,11.0081,516.6898
both_warm_after_two_pages,17.727,0.0304,496.83,11.1044,517.5023
both_warm_after_two_pages,17.832,0.0311,496.83,11.1812,519.9085
both_warm_after_two_pages,17.932,0.0311,496.83,11.2456,518.9241
both_warm_after_two_pages,18.035,0.0311,496.83,11.3192,522.1741
both_warm_after_two_pages,18.139,0.0311,496.83,11.3861,518.2366
both_warm_after_two_pages,18.244,0.0319,496.83,11.4553,517.721
both_warm_after_two_pages,18.347,0.0319,496.83,11.5314,517.7366
both_warm_after_two_pages,18.453,0.0319,496.83,11.5984,517.5335
both_warm_after_two_pages,18.558,0.0319,496.83,11.6702,518.2523
both_warm_after_two_pages,18.659,0.0326,496.83,11.7295,518.4398
both_warm_after_two_pages,18.764,0.0327,496.83,11.7605,517.6741
both_warm_after_two_pages,18.868,0.0327,496.83,11.7784,517.6741
both_warm_after_two_pages,18.972,0.0333,496.83,11.8108,517.6741
both_warm_after_two_pages,19.075,0.0333,496.83,11.8673,517.971
both_warm_after_two_pages,19.175,0.0333,496.83,11.9531,517.4554
both_warm_after_two_pages,19.28,0.0333,496.83,12.0399,517.4554
both_warm_after_two_pages,19.385,0.034,496.83,12.1311,517.3929
both_warm_after_two_pages,19.489,0.034,496.83,12.2066,517.3616
both_warm_after_two_pages,19.59,0.034,496.83,12.2744,517.3616
both_warm_after_two_pages,19.695,0.034,496.83,12.3377,517.3616
both_warm_after_two_pages,19.8,0.0346,496.83,12.4069,517.4241
both_warm_after_two_pages,19.906,0.0346,496.83,12.5014,517.5648
```

</details>
