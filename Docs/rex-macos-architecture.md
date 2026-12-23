# How Rex builds its macOS browsing experience

Rex keeps a visited destination ready for the return trip, replaces the small set of banner
pages around the selection, and gives detail screens their own lifetime. Those three choices
explain different parts of the experience. A quick return to Home can cost memory.
A settled banner can stop drawing while its images stay resident.

This is a reconstruction of Rex 1.2 (30) on Apple silicon. It extends the
[matched comparison with Yingxia](mac-discover-performance.md). Read the
[lifetime experiment](#what-survived-navigation) for direct evidence and
[the Yingxia plan](#what-to-try-in-yingxia) for changes we can test independently.

| Question | Strongest observation | What remains open |
|---|---|---|
| How does Home come back so quickly? | The Home session and collection stayed at the same addresses during Search. The scroll bar returned to 0.634969325153 and the banner still showed page 11. | Eviction after visiting many destinations or under pressure |
| Does Rex build all 20 banner pages? | Two foreground and two backdrop views at each endpoint, three of each in the middle. Two in each group survived one step. | How many compressed or decoded assets it prepares ahead |
| What stops continuous drawing? | The banner spring has an explicit display-link invalidation path. | Other animations and video have independent lifetimes |
| Is memory always low? | Returning to the same detail screen after exploring took the process from 519.9 to 593.5 MiB. | Plateau after repeated trips and reclamation under pressure |
| Are there recommendations? | Search has a recommendation state, three feed options and a cache keyed by kind and feed. | Personalization and the active source for a given home row |

[Application structure](#application-structure) · [Home data flow](#from-a-configurable-home-to-a-visible-card) ·
[Collection](#how-the-collection-updates) · [Banner](#the-featured-banner-in-detail) ·
[Artwork and trailers](#artwork-pipeline-and-video-previews) · [Search](#search-recommendations-and-exploration) ·
[Detail and playback](#what-happens-beyond-the-home-board) · [Reproduction](#reproduction-and-limits)

## How to read the evidence

- **Observed** means a screen transition, a count from the running process, the same allocation
  address in successive samples, or a sampled execution path from the earlier comparison.
- **Implementation** means installed Swift type information, stored field types, Objective-C
  entry points and, where stated, calls or arithmetic in the compiled UI path. A branch can
  exist without executing on this machine. Type names below use short forms.
- **Inference** describes how pieces likely cooperate. Order, thresholds and cache limits
  are unknown unless specifically measured or recovered. The diagram and pseudocode are
  explanatory reconstructions. We have no Rex source or server-side visibility.

## What survived navigation

We sampled the same warm process throughout on macOS 27.3 (26C62), with a 1122 × 828 captured
window. The starting screen was a title detail above Home. We closed it, checked the first
page, jumped to page 10, advanced to 11, scrolled three pages down, switched to Search without
typing, selected Home again, scrolled up, jumped to 20, selected 1 and reopened the same title.
The original screen was restored. No playback was requested and no history or cache was cleared.

| Stop | Footprint MiB | Board collections | Navigation stacks | Info / backdrop pages | Image views | Poster items | Card trailer hosts | Image cache nodes |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Detail initially | 519.9 | 2 | 1 | 2 / 2 | 217 | 28 | 116 | 355 |
| Home at top | 518.5 | 1 | 1 | 2 / 2 | 205 | 28 | 112 | 355 |
| Page 10 | 575.1 | 1 | 1 | 3 / 3 | 207 | 28 | 112 | 362 |
| Page 11 | 582.5 | 1 | 1 | 3 / 3 | 207 | 28 | 112 | 365 |
| Below banner | 581.7 | 1 | 1 | 3 / 3 | 207 | 28 | 112 | 372 |
| Search | 534.4 | 2 | 2 | 3 / 3 | 228 | 28 | 133 | 378 |
| Back on Home | 535.8 | 2 | 2 | 3 / 3 | 228 | 28 | 133 | 378 |
| Page 20 | 582.5 | 2 | 2 | 2 / 2 | 226 | 28 | 133 | 392 |
| Page 1 then detail | 593.5 | 3 | 2 | 2 / 2 | 238 | 28 | 137 | 394 |

Counts cover the whole process. The image columns count `MacImageView` and Nuke linked-list
nodes for image cache keys. Poster refers only to `MacPosterCardItem`. A card host is a place
to mount video. It tells us nothing about the number of active decoders.

### Lifetime follows navigation semantics

- **Pop a detail.** `MacDetailViewController`, `MacLiveDetailHost`, `MediaDetailsViewModel`,
  `MediaDetailsRequestScheduler`, `MacStillPreviewController` and three `MacResourceCardItem`
  instances disappeared. They were present again on reopening the title. One background and
  one autoplay controller disappeared with the detail. Physical footprint fell only 1.4 MiB.
- **Move between adjacent pages.** From 10 to 11, two of three info view addresses and two of
  three backdrop addresses matched. The accessible title sets also intersected in two titles.
  All 20 dot button addresses matched. On the jump from the first page to 10, zero backdrop
  addresses matched and one info address matched despite disjoint title sets. Object reuse and
  address recycling both prevent assigning a title to an address with certainty.
- **Scroll down.** All 28 poster item addresses matched, as did 14 cover item addresses and
  six section header addresses. Only 100 of 112 card image view addresses matched. The banner
  subtree remained allocated after its titles disappeared from the accessibility tree.
  Allocation, visibility and permission to start work are distinct states.
- **Change destination.** Search added one navigation controller, one collection and both
  `MacSearchSession` and `MediaSearchSession`. All 207 previous image view addresses still
  occurred in the Search sample. All three banner foreground and backdrop pairs persisted.
  The Search objects survived returning to Home and reopening detail. One `MacMainViewController`,
  `MacDiscoverViewController`, `MacLiveHomeSession` and `ShelfBoardViewModel` each kept the
  same address across all nine samples.
- **Return to the same title.** The final three collections are consistent with Home, retained
  Search and the new detail. The two navigation stacks are consistent with detail being pushed
  on Home. This is strong evidence for caching visited roots and popping pushed screens. We
  did not test every destination or measure time to first frame.

### Memory accounting

| Stop | CG Raster Data resident | CoreAnimation resident | Default malloc zone bytes allocated | CGImage objects |
|---|---:|---:|---:|---:|
| Initial detail | 95.4 MiB | 74.8 MiB | 90.7 MiB | 886 |
| Home | 93.7 MiB | 73.5 MiB | 85.6 MiB | 868 |
| Page 10 | 115.7 MiB | 95.5 MiB | 86.0 MiB | 871 |
| Page 11 | 119.4 MiB | 99.2 MiB | 86.2 MiB | 871 |
| Below banner | 120.8 MiB | 100.5 MiB | 86.4 MiB | 876 |
| Search | 121.1 MiB | 101.3 MiB | 90.4 MiB | 1025 |
| Back on Home | 121.1 MiB | 101.4 MiB | 95.8 MiB | 1026 |
| Page 20 | 136.1 MiB | 116.4 MiB | 101.4 MiB | 1051 |
| Final detail | 141.6 MiB | 121.6 MiB | 109.0 MiB | 1083 |

The jump to page 10 coincided with **22 MiB more resident raster data and 22 MiB more
resident CoreAnimation memory**, while default-zone allocations grew by 0.4 MiB. Opening Search
added 149 CGImage objects while physical footprint **fell** 47.3 MiB. Neither the number of views
nor the number of image objects predicts process footprint by itself. The measurements are
different accounting views, so adding the columns to reconstruct physical footprint would be
misleading. Other regions and asynchronous releases were uncontrolled.

The process peak rose from 629.9 to 703.5 MiB. It was already warm at the start. The final
73.6 MiB increase includes a newly visited destination and new artwork. It cannot establish a
leak, a fixed cache budget, or a permanent saving over Yingxia. The earlier paired test used
larger windows and a different browsing history. Keep the two experiments separate.

## Application structure

The arrows below represent responsibilities and data flow reconstructed from typed references.
Some are callbacks or weak references. The diagram omits unrelated settings and account flows.

```mermaid
flowchart TD
    A[RexMacAppServices] --> K[RexKernelRuntime]
    A --> P[Catalog and script providers]
    A --> T[Tracking owner]
    A --> L[Player launcher]
    C[MacAppCoordinator] --> W[Main window and sidebar]
    C --> Y[Player window]
    W --> N[Navigation stack per visited destination]
    N --> H[Discover controller]
    N --> S[Search controller]
    H --> D[Detail pushed onto Home]
    P --> B[ShelfBoardViewModel]
    K --> R[Watch and playback stores]
    R --> T
    T --> U[Home session]
    B --> U
    U --> V[MacBoardDocument]
    V --> H
    H --> F[Compositional collection]
    H --> G[Board background]
    F --> I[Image views and trailer hosts]
    G --> I
    L --> Y
```

### Shell and routing

**Implementation.** `RexMacAppServices` brings together the runtime, environment center,
catalog store, routing and page cache, remote gateway, vault, TMDB client, script shelf provider,
module directory, home store, tracking owner, detail factory and player launcher.
`MacAppCoordinator` has main, player, settings and Pro window references. It tracks home
reload and availability generations. `MacMainWindowController` keeps separate toolbar and
windowed presentation state for full-screen transitions.

`MacMainViewController` has a root factory taking a destination and sidebar state, a current
destination, and a dictionary keyed by `MacDestination` with `MacNavigationController` values.
Each navigation controller has an array of view controllers, a stack-change callback and its own
back control. Destinations distinguish Discover, Search, configuration management and a page.
Page cases cover continue watching, watchlist, favorites, subscriptions, downloads, calendar,
library and the user area.

The sidebar is a table beside an atmosphere layer and content container. `MacSidebarState`
holds homes, selected home ID, available and stored pages, subscription and download state.
The sidebar controller tracks displayed choices and selection synchronization. The content
view exposes a leading inset. Banner and board layout also carry leading insets. This gives
the shell a way to extend artwork behind the glass sidebar while keeping controls aligned
with the unobscured region.

## From a configurable home to a visible card

### 1. Persist the composition

`ShelfDocumentStore` is an actor with configuration storage, active-document selection,
environment settings, a kernel store, changes, updates and mutation waiters. A
`StoredShelfDocument` has metadata and rows. A `ShelfRow` describes ID, title, enabled
state, browse mode, server page, home directory IDs and its cards. A `ShelfCard` carries
source and function identifiers, parameters, grid dimensions, count, style, display titles,
cover style and optional widget, music or HTML presentation information.

This structure lets two rows use the same provider with different parameters. A card can
describe an entire feed or a slot in a grid. Row identity survives title changes and can
also carry the user's enabled state independently of whether a request succeeds.

**Editing.** `ShelfConfirmSession` records the original section, row ID, items, option states,
preview tasks, dynamic option tasks, scopes and generations. Placement supports inserting or
appending a section, replacing a section and appending items. `ShelfRowsEdit` covers activation,
browse mode, row and card updates, deletion, board merge, append and template application.
The kernel write description includes a delta, preserved row IDs and deleted row IDs.
On Mac the controller tracks an edit overlay, drag state, inactive rows and a pending
follow-up position containing row ID, screen Y and home ID. Preserving the edited row's
screen position across a reorder is a likely use. We left the configuration untouched.

### 2. Resolve content and track demand

There are three useful levels of scheduling. The board decides which data a screen needs.
Catalog and script components manage network and module work. Image views separately decide
when to request or display pixels. An item can remain in the board model after its picture
has stopped loading.

| Level | Implementation evidence | Consequence for a design |
|---|---|---|
| Screen | `LoadScope` has parent, children, cancellation handlers, ownership (shared or owned), purpose (supplemental, browsing, detail, playback) and live priority (prefetch or visible). | A view can withdraw demand independently of the owner's lifetime. |
| Row | `ShelfBoardViewModel` holds row load states, screen scope, refresh generation, scroll velocity, restored cache rows and cards, initial cached row IDs, status-only loads and retry timestamps. | Restore, refresh, failure and revisiting a row can have separate handling. |
| Slot | `LoadTaskID` is full width by row ID or card by row ID and integer slot. A task record has a task, scope, initial prefetch flag, phase and **two sets** of slot IDs, visible and prefetch. | A task can record that its original purpose changed and multiple slots now want its result. |
| Catalog | `RemoteGateway` references per-library schedulers, a response cache and `RequestCoalescer`. `LoadLane` distinguishes server, supplemental server work, server playback, TMDB and script. | Expensive optional metadata can have distinct limits from playback. |
| Script | `ScriptEngineHub` keeps engines and load tasks. A module engine has separate invocation and request gates. | Loading a module, running an invocation and fetching data can be scheduled separately. |
| Images | `ImageHostScheduler` tracks waiting and running work by lane and host. Each lane has overall and per-host maxima. | Several consumers can request art without giving one host all capacity. |

**Example of the model's expressive power.** A full-width row could begin with a speculative
slot, gain a visible slot as it approaches the viewport, then lose the speculative one. The
record can still represent one live task with a visible consumer. The record alone cannot tell
us whether the transport priority is changed, how soon Rex cancels, or how far it looks ahead.
No request counts or queue limits were inferred from the shape of these types.

The board stores media summaries by row and card loads by row then slot. A card load includes
titles, total count and an error message. People and card faces have their own collections.
`ShelfContentUpdate` carries titles plus cache and status-only flags. Callbacks distinguish
cached content, regular changes, document replacement, projection changes, refresh start and
application of banner, poster and watch-progress titles. A content change identifies a row or
slot. A failed slot therefore has somewhere to put its own error alongside usable results.

### 3. Share providers and cache at multiple levels

**Observed.** The initial detail heap included one `ScriptEngineHub`, two `ScriptModuleEngine`
instances, two `ScriptJavaScriptRuntime` instances, two JavaScriptCore contexts and two virtual
machines. The typed runtime holds a VM, optional context, queue, callbacks and pending invocations.
This is evidence for embedded JavaScript running behind native UI. The count does not establish a
permanent one-to-one mapping or how many modules a page can use.

- `ScriptShelfProvider` references the hub, environment access, result cache, TMDB and a media
  identifier resolver. Enrichment jobs distinguish Douban, IMDb and TMDB. The result cache
  actor tracks a directory, in-flight entries, memory order, prepared titles and their order,
  maximum entries, read tasks, revisions and module owners. A snapshot carries payload, items,
  storage time and cache duration. `ScriptShelfLoadScopes` separates a waiter from a shared fill
  and from source and environment cancellation.
- `ResponseCache` has its own directory, in-memory order and maximum entry count. Its generations
  are global, per library and per endpoint. `RequestCoalescer` has a separate in-flight map.
  Sharing a running request, deciding freshness and reusing a ready-to-show title are different
  decisions. None of these metadata caches directly measures decoded image cost.
- `MacLibraryBrowserBoardSession` supports a module or server as its source. It has a board of
  the same model type, its own load, mutation, update, identity and menu tasks, a generation,
  presentation state, route URL, environment rebind flag and initial failure state. The Discover
  controller has optional references for both home and library sessions. This supports reusing
  the board renderer across providers. We did not navigate into a private library.

### 4. Publish a Mac-specific representation

`MacLiveHomeSession` references the controller weakly. It owns the board model, loaded
document, active ID, presented row IDs and state for loading, visibility, exploration and
retirement. It separates loading, display invalidation, horizontal artwork and publishing
tasks. A set of pending row IDs, a publish task and a full-publication flag suggest that
several updates can be combined. The batching interval and frequency of full replacements
were not measured.

`ShelfHeaderEnrichmentSession` tracks page index, row ID, generation, titles, pending requests,
completed media IDs and tasks. Its events include seeded, began, applied and cancelled.
`HorizontalLogoCoverSession` has a deadline wait and a fallback release callback. There were five
of these objects in the initial heap. The design can show one representation while a more
specific logo or header becomes available.

The display contract is smaller than the provider graph.

| Value | Contents |
|---|---|
| `MacBoardDocument` | Banner media, loading flag, optional banner status and rows |
| `MacBoardRow` | Stable ID, optional source card, browse mode, continuous-playback support, title, kind, state and content |
| Row state and content | Loading, loaded, empty with message or failed with message. Content is media, people or cards. |
| `MacBoardMedia` | ID, summary and source summaries, library IDs, season and episode targets, progress and display strings, ratings, poster, backdrop, logo and horizontal cover URLs |

The 19 Mac row kinds group into single-title layouts (poster, backdrop, watch progress, person,
cover, portrait image, poster wall, backdrop feature), stacks (2×1, 3×2, 2×2, 4×4, editorial),
lists (4×4, 3×3, compact), poster collage and cover grids (2×2 and 3×2). A layout kind can have
its own reusable item without changing how the provider fetches the source data.

## How the collection updates

**Observed.** The earlier scrolling samples entered AppKit item creation and reusable-item
dequeue. The Home heap had one `MacBoardCollectionView`, an AppKit compositional layout,
orthogonal scrolling infrastructure and a diffable data source specialized for the Discover
section and item identifiers.

**Implementation.** The compiled layout builder calls absolute and fractional dimension
constructors, horizontal and vertical groups, fixed spacing, orthogonal scrolling behavior,
section insets, boundary supplementary items and background decorations. This lets one
vertical collection host several different horizontal layouts. It also explains why counting
only poster cells misses stacked cards, person items and headers.

1. A section is either the banner or a row. An item carries section, kind, identity and
   occurrence. Kinds cover banner, media, person, card, skeleton and status. Occurrence gives
   two appearances of the same title distinct identifiers within a row.
2. The snapshot construction path reads existing section and item identifiers, constructs
   sections and items, queries visible index paths and can call `reloadItems` and
   `invalidateLayout`. Another path deletes sections. An apply path passes an enabled
   difference-animation flag and a completion, with a branch that sets the enclosing animation
   duration to zero. This permits an incremental diff even for a visually immediate change.
   It leaves open how often a refresh rebuilds the entire snapshot.
3. The controller holds current sections, layout rows by ID, retiring sections by integer
   index with old ID and last-section flag, and a snapshot generation. **Inference.** During a
   transition a layout callback can still ask about an old index. Keeping old layout information
   until the relevant completion would prevent a row from borrowing another row's geometry.
4. `MacBoardCollectionView` exposes layout begin, finish and completion hooks. Its layout path
   visits subviews, adjusts background drawing and reaches main-queue dispatch. A pending
   notification bit is consistent with collapsing repeated layout notifications.
5. `MacPosterCardItem.prepareForReuse` reaches explicit image, hidden-state and background
   setters and a sublayer traversal with `removeAnimation(forKey:)`. Reuse includes visual
   cleanup. It would be unsafe to let a previous title's animation survive rebinding.

### Two axes of scroll and three visibility modes

`MacActivityScrollView` handles clip bounds changes and reads system uptime. The Discover
controller stores a vertical origin, an array of observed rail clip views, origins keyed by
object identity and the last visible section set. Its vertical callback reads bounds, current
event and visible paths. A helper manages bounds notifications on child scroll views. The rail
callback reads the sending object and bounds, reaches a pointer-in-rectangle check and can
dispatch to the main queue. Horizontal motion can thus change visible artwork without any
change in the vertically visible section set.

The same image traversal helper is reachable from both Home and Detail. This is stronger
evidence than the presence of an `isOffscreen` property. The call sites pass three different
values. These names describe the observed behavior of the branches.

| Input | Call sites in this build | Effect |
|---|---|---|
| 0 | Home and Detail will-display callbacks | Pass an on-screen state to descendant image views |
| 1 | Both end-display callbacks and Home disappearance | Pass an off-screen state |
| 2 | Home appearance and a helper reached from both vertical and rail scroll callbacks | Recalculate using the actual image and host geometry |

In mode 2 the traversal loads a weak visibility host, falling back to the image view itself.
The image and its host must each have a window. The host must have no hidden ancestor, must
itself be visible and must have a nonempty `visibleRect`. Otherwise the off-screen path wins.
The helper descends through subviews. This allows a nested card to use an enclosing view as
the unit of visibility. Geometric visibility alone cannot tell whether another window obscures it.

The off-screen branch reaches a task cleanup routine which clears request state and calls
Swift task cancellation. A return path checks image and task state and can enter the same
update routine used at the end of live resize. The lifetime object carries separate image and
retry tasks. Cancelling a consumer does not establish when a shared download ends or when a
decoded image is evicted.

## The featured banner in detail

### Two view trees advance together

`MacBannerView` stores media, an integer selection, continuous progress, a clipped pager and
an integer-keyed dictionary of `MacBannerInfoView`. Each info view has logo, title, metadata,
overview, ratings and geometry state. The pager exposes separate page-change and progress
callbacks. The controller keeps weak references to the banner view and its collection item.

Behind it, `MacBoardBackgroundView` owns a pager, a list of artwork URLs and a second
integer-keyed dictionary of `MacBannerBackdropPageView`. A backdrop page contains an image
view and a trailer host. The background also keeps page, progress, scroll Y, a pending theme
task and ID, theme prefetch URLs, leading gradient, tint layer and mask, and an ambient layer.
The theme carries a color and a light-text preference. Detail mode has a viewport layer,
image and trailer host. The background also tracks a front index and pending image transition.
These fields allow theme acquisition, artwork replacement, vertical scrolling and horizontal
motion to proceed on different schedules.

**Compiled behavior.** Both page-management paths calculate a clamped interval one page to
each side, construct a set of indices, remove subviews and add newly required ones. The normal
visual pager positions the info views using the clip width and fractional progress while keeping
their existing vertical origin. For a nonempty list the corresponding math is

```text
first = max(0, selectedIndex - 1)
last  = min(count - 1, selectedIndex + 1)
desired = all integers from first through last
infoOriginX(i) = 16 + (i - progress) * max(1, clipWidth)
```

The indices are zero-based. Page 10 of 20 wants indices 8, 9, 10. Page 11 wants 9, 10, 11.
That predicts two retained pairs, which the live samples support. The first and last pages
each need two pairs. The 20 dot buttons belong to a separate control. This limits the number of
**mounted pages**, while cache entries, colors and prefetches can extend farther. The music
cover-flow path has its own view and was outside this test.

### How a trackpad swipe resolves

The following reconstruction comes from the arithmetic reachable from `scrollWheel:`,
the spring setup and `stepSpring:` in this arm64 build. The UI experiment used dot clicks
to make individual pages reproducible. Trackpad timing was not captured.

1. At gesture start, horizontal movement must dominate vertical movement and there must be
   at least two items for the horizontal path. It interrupts the old spring, records the
   starting page and timestamp, initializes raw progress and resets velocity. The handler also
   examines momentum phase and has a path back to the superclass.
2. Each nonzero horizontal step contributes `-scrollingDeltaX / max(1, clipWidth)` pages.
   For a positive time step, instantaneous velocity is the step in pages divided by elapsed
   seconds. If the previous velocity is zero the first estimate is used directly. Otherwise
   the new estimate is `0.3 × previous + 0.7 × instantaneous`.
3. Raw progress keeps accumulating. The displayed progress compresses overshoot of magnitude
   `d` past either edge to `1 - 1 / (1 + 0.55 × d)` pages, with the appropriate sign. Dragging
   one full width beyond the edge displays about 0.355 pages of overshoot.
4. On release the velocity contribution becomes zero if the last sample is over 0.1 seconds
   old. The handler projects from displayed progress, rounds to the nearest page with ties
   away from zero and limits the target to one page from the gesture's starting page, clipped
   to the media list. A direct page-button jump is independent of that swipe limit.

```text
v = 0 if sampleAge > 0.1 else estimatedVelocity
projected = progress + v × 0.998 / (1 - 0.998) / 1000
target = clamp(roundNearestAway(projected), max(0, start - 1), min(count - 1, start + 1))
```

At progress 9.2 and start index 9, a fresh velocity of 0.8 pages/s projects to 9.5992,
selecting index 10. After a 150 ms pause the same position selects index 9. That difference
lets a short flick advance a page while a slow partial drag can snap back.

### Why the animation can go idle

The setup records the starting progress, velocity, target and media time. It creates a display
link on the main run loop only if one is absent. The step evaluates a critically damped spring
from elapsed time. A slow frame advances to the current point on the curve without replaying
missed ticks.

```text
w = 4π
a = startProgress - target
b = initialVelocity + w × a
offset(t) = (a + b × t) × exp(-w × t)
velocity(t) = (b - w × (a + b × t)) × exp(-w × t)
progress(t) = target + offset(t)
```

When absolute speed is below 0.01 pages/s **and** absolute offset is below 0.0005 pages,
or elapsed time exceeds 3 seconds, the step reaches display-link invalidation and applies the
exact target. A fresh gesture can also invalidate the previous link. For a one-page move from
rest the model reaches 82.1% at 250 ms and 98.6% at 500 ms. Evaluating it at 60 and 120 Hz
gives a first settled sample at 800 ms in both calculations. These numbers are predictions
for the specified initial conditions. They are independent of screen-refresh measurements.

This is a concrete mechanism for stopping banner frame callbacks. The earlier low stationary
CPU reading is compatible with it. It does not establish how much of the cross-app CPU gap
the banner caused.

## Artwork pipeline and video previews

### From URL to a layer

**Observed.** Three Nuke `ImagePipeline` instances, one `ImageCache`, one `DataCache` and
one `ImageHostScheduler` retained their addresses throughout. The starting heap also contained
three `MacImageTransportDataLoader` instances and 37 `LoadScope` objects. A scope can cover
multiple requests. Each snapshot had as many `MacImageTaskLifetime` objects as image views.

**Implementation.** The app defines home, detail and heavy image channels and a dictionary
mapping channels to pipelines. A data loader references transport, lane, scheduler and loaders.
The retry state counts failures and gateway failures. A network monitor holds availability,
path signature and sleepers. This supports separate capacity and retry behavior for different
workloads. The exact routing and parallelism for a given URL are unknown.

1. **Configure.** `MacImageView` holds URL, target size, scale, fill or fit mode, processors,
   processor key, optional baked radius and channel. It also keeps the displayed image,
   placeholder and state for preserving the previous image while updating blur.
2. **Decide whether to work.** Window attachment, visibility, live resize and configuration
   state are separate inputs. A request ID and the original priority travel with the view.
   Layout, movement between windows, changes in backing properties and effective appearance
   all have dedicated entry points. The end-of-resize path reaches a routine that reads the
   window or screen backing scale. Fields for size coalescing and a deferred update let the
   view postpone a resolution change during a drag.
3. **Decode and process.** `BoundedImageDecoder` has scale, thumbnail and maximum-pixel-size
   fields. ImageIO thumbnail work appeared on worker threads in the earlier samples. The
   bottom gradient blur processor has radius, start and end locations and darkening opacity.
   Platform grids and poster collages have a composition cache key containing layout, URLs,
   dimensions, backing scale, geometry scale and dark appearance. We saw 19 composition key
   objects throughout. That count is unrelated to the number of row styles.
4. **Commit.** A helper in the image update path requests a CGImage representation from
   NSImage, opens a Core Animation transaction and has explicit branches for adding or
   removing a keyed animation. It can disable implicit actions, set layer contents and
   contents scale, commit and mark the view for display. `updateLayer` also handles background
   appearance. Static artwork can remain in a layer between changes.
5. **Release or reuse.** Image task lifetime, displayed image, decoded cache, data cache and
   layer contents are different owners or resources. Proving that one task ended says little
   about the other four. The rise in resident raster memory while the number of mounted banner
   pages stayed small is a practical reason to measure them separately.

### How many players does a wall of posters require?

`MacCardImageView` contains an image, trailer host, overlay and border. The Home sample had
112 such hosts and **one** `RexMacRailTrailerController`. The rail controller has one optional
playback reference, a target, container lookup, dwell task, load task, generation, presentation
and expansion state, app activity, host visibility, autoplay and sound flags. Its target is
row ID, media ID and occurrence. The Discover controller also records a pending rail handoff
target and a handoff-in-progress flag.

The general autoplay session has separate gate, manual pause, suspension, window visibility
and application activity state. Its host interface includes attachment, detachment, release,
visibility and mute indication. The environment includes adoption and parking operations.
`RexAutoplayTrailerPlayback` has typed `AVPlayer` and `AVPlayerLayer` references and readiness,
failure and end callbacks.

**Inference.** A card provides a mounting point. A coordinator can wait for hover to settle,
resolve one target, check it is still current and attach playback there. Separate autoplay
controllers exist for Home and Detail. The observed counts support centralized control. We
did not time the dwell, count simultaneous decoders during playback or prove a specific player
is reused across a handoff.

## Search, recommendations and exploration

**Yes, Rex implements recommendations.** They appear in the search model as a distinct
content state, beside history, skeleton, filtering, filter results, empty results and failure.
The home board, typed search, filtered discovery, related titles on detail and continuous
browsing have different inputs and lifetimes.

| Path | What determines the content | Implementation evidence |
|---|---|---|
| Configured Home | The selected document, its active rows and provider parameters | `ShelfDocumentStore`, `ShelfRow`, `ShelfCard`, `ShelfBoardViewModel` |
| Search recommendations | Media kind and chosen feed | `MediaSearchRecommendationFeed` and `TMDBRecommendationFeed` both contain `trendingDay`, `trendingWeek` and `popular`. The core recommendation key stores `kind` and `feed`. |
| Typed search | Keyword, selected sources and result kinds | TMDB, drive, catalog and script source kinds. Recent keywords and opened items are stored separately. |
| Filtered discovery | Filter, current page and whether more pages exist | Media type, genres, sorting, year bounds, average vote and count thresholds, language, origin, network, company, keywords and runtime bounds |
| Related titles | Current detail context and provider policy | Related source ID, result and partial maps, tasks and observers plus a related section |
| Continuous exploration | Source cards, initial titles, candidates and paging cursors | `ShelfExplorationSource`, `RexExplorationCandidate`, `RexExplorationPages` and the continuous coordinator |

**Observed.** Selecting Search created both Mac and core search sessions. The UI exposed a
popularity sort control. A popularity sort alone cannot identify a recommendation feed.
No query was submitted. The active recommendation feed, source of a specific banner and use
of personal history for ranking remain unverified.

**Implementation.** `MacSearchViewController` has separate keyword, recommendation, filter,
reselection and pagination tasks. The Mac session has an optional live core session. Both keep
query results, recommendations and paged discovery separate, with independent generation
counters. Failed search kinds, failed recommendation kinds and pending recommendation kinds
can be represented independently. The core recommendation cache maps a kind/feed pair to
an array of media items. A filter-to-home callback accepts a discover filter, title and a
home template. This supports turning a filtered list into a configured shelf.

A practical consequence for Yingxia is that changing the keyword need not invalidate the
trending shelf. Feed and media type alone would be insufficient for a global cache spanning
multiple accounts, catalogs or languages. The observed key belongs to a session. Its scope
matters.

## What happens beyond the home board

### Opening a shelf, person or library

Screen-specific controllers reuse pieces of the system. The typed `MacBoardCollectionView`
field appears on Home, Search, Detail and the home template picker. Other controllers can
choose different collections.

- A shelf's longer list has `MacBrowseListViewController`. Its collection is typed as
  `NSCollectionView`, with an item ID and integer sections. It stores media and a raw media
  count, visual layout flags, a bottom trigger, a generation, loading tasks and
  `MacBrowsePagination`. The pagination state includes current and pending page, loading,
  has-more, consecutive empty pages, consecutive failures and a user-nudge flag. These allow
  automatic paging to pause when repeated requests make no progress.
- The person controller keeps all works and visible works, year groups, role and work filters,
  next offset and next page, pages without visible progress and extra metadata patches. A
  successful provider page can yield no new visible work after filtering.
- The library root has separate catalog and module callbacks, an environment ID, generation,
  load state and group mutation tasks. The file browser keeps drive and local entries, rows by
  ID, table and collection presentations, sorting, separate search and action scopes and a
  directory warning. This is distinct from presenting a server's shelf board.

### Detail loads incrementally

**Observed.** Opening the title resulted in a second board before visiting Search and a third
afterward. The accessible header, ratings and collection row were usable while the resource
area displayed a failure. The model, scheduler and detail host disappeared after Back. The
remaining Home objects preserved their identities across that change.

**Implementation.** `MacLiveDetailHost` holds a seed, provider, parent and local scopes,
view model, load task, suspended and retired state, separate trailer scope, resource badge
revision and route generation. It tracks whether incoming season and episode targets have
been applied. The model has distinct season and episode state, local and Trakt watch work,
selection revisions, resource selection, related titles and offline availability.

`AggregatingMediaDetailsProvider` has ordered metadata and resource sources, context tasks
and observers, partial context, related tasks, partials and results, a metadata timeout and
separate scopes. The aggregation policy distinguishes source order, fallback sources,
disabled sources and resource union. `MediaDetailsRequestScheduler` distinguishes resources,
episodes, details and optional work. It tracks active and waiting requests, a limit and a background
limit. This structure supports showing useful partial data if an optional or resource request
fails. Exact timeout values and execution order were not established.

The rendering layer has sections for header, episodes, files, chapters, resources, stream
information, missing resources, team, guide, categories, trailers, stills, related items and
footer. Item identity includes section, key and occurrence. The controller tracks displayed
sections, image visibility hosts, scheduled demand, a pending presentation, deferred rails,
a snapshot scroll anchor and gesture generation. Its scroll path refreshes visible item and
supplementary hosts. Both display callbacks also reach the shared visibility helper.
Deferring structural updates while the user scrolls and restoring an anchor are plausible
uses of this state. The fields cannot establish exactly which changes Rex defers.

### Watch progress, local storage and sync

`RexKernelRuntime` references `DatabaseActor`, playback, watch and watched stores, settings,
a watching refresh scheduler and an optional sync controller. It tracks independent database
and environment readiness, startup generation, foreground owners, background requests and
interrupted playback recovery. The database actor has a typed `WCDBSwift.Database` reference,
an executor, content files and a `ChangeBus`. The starting heap had one database actor, change
bus, watch projection cache, sync controller, sync engine and CloudKit transport each.

The change bus keeps pending work, a pending set, a scheduled flush, subscribers and revisions
for progress, history, settings, marks and statistics. `WatchProjectionCache` has incremental
and disk state, with a key that includes scope, settings, active home, available libraries
and episode-count policy. `RexMacTrackingOwner` maintains page projections and separate page
and statistics observers. `WatchingViewModel` separates visible collections, statistics,
favorites, watchlist and selected-day work. A tracking page has its own refresh task and
artwork visibility flag.

**Inference.** One playback change can invalidate the affected watch projection and a pending
watch row on Home while leaving unrelated catalog rows intact. To verify that claim we would
need a controlled progress event and a trace of the resulting publications. We did not
change playback history or initiate synchronization. A live CloudKit transport alone cannot
prove that a sync was enabled or transferring data.

### Main playback and continuous browsing

This part is based on typed components and the idle heap. During the initial detail sample
there was a player window controller and a placeholder. There was no live class entry for
`MacLivePlayerViewController`, `PlaybackSession` or `KSPlayerPlaybackEngine`. A window object
can exist before there is a playing item.

- **Launch.** `RexPlayerLauncher` references catalog and script services, queue and playback
  settings, the watch stores, route and lifecycle providers, a preload policy provider and
  subtitle and danmu artifact locations. `MacLivePlayerWindowController` has an optional
  player, pending presentation, presentation generation, lifecycle records by session, progress
  drain, replacement callback and preload coordinator.
- **Play.** `MacLivePlayerViewController` holds a `PlaybackSession` and its engine field is
  typed as `RexPlayerKSPlayer.KSPlayerPlaybackEngine`. The session exposes state changes,
  batched notifications, transition requests, completion, queue end, track recovery, seeking,
  thumbnails and subtitle tasks. The engine tracks player layer, seek generation, buffer and
  cache policy state. This identifies the integration boundary. Which decoding backend or
  hardware path a particular stream uses remains open.
- **Explore.** The Discover controller tracks continuous rows, a continuous home identity,
  a retained-for-browsing flag and return navigation. `MacContinuousHomeViewController`
  carries startup, retry, visibility, exit and restoration callbacks. A continuous playback
  coordinator tracks current ID, neighbors, settling, pending movement, queued input during
  resolution, generation and preview session. The player view records frame readiness, a
  cover, video shield, still and page-settled state. These are the pieces needed to cover a
  transition while waiting for the next frame. The normal banner pager has its own code path.
- **Prepare the next item.** `PlaybackNextItemPreloadPolicy` exposes engine prewarm, danmu
  and skip prefetch flags, credits and end timing, byte targets, cache limit, minimum adoption
  progress, maximum prepared age and resource expiry margin. The feed policy has a byte
  limit and minimum buffer ahead. Its coordinator tracks the lookahead generation, window
  key, attempted items, retained resources and validity. The KSPlayer integration has traffic
  fields for adopted and dropped bytes, requests and frames from cache versus reopened frames.
  These show which costs the design can track. We have no measured default byte budget,
  adoption rate or time-to-first-frame data.

## What to try in Yingxia

The following source review uses [Yingxia at d11e0d47d8](https://github.com/jo32/tvbox-silicon/tree/d11e0d47d87f43622798408c77568776eb85ce87).
The earlier paired measurements used the installed 1.8.63 release. These are proposed Mac
experiments. No app behavior changed.

### First, make idle work explicit

The [audience badge experiment](mac-discover-performance.md#audience-badges) is the strongest
within-app result. Hiding Show Who Watched reduced stationary CPU from 47.3% to 8.9% of one
logical core and median footprint by 29.2 MiB in that comparison. This includes the cost of
avatars, rendering, observation and animation together.

[AudienceStack](../App/AudienceViews.swift#L37) starts a repeating task above three people,
staggers its start and changes the displayed faces every 2.8 seconds with a spring. Reduce Motion
skips the state change while the loop still wakes. First compare the current version, a static
version with identical assets and labels, and the hidden version. Gate any remaining motion on
window activity, real visibility, user focus and accessibility preferences. Count task wakeups
after leaving the page. The goal is no periodic badge work on an unattended page.

### Second, bound prepared images by demand and bytes

[DiscoverHeroBackground](../App/DiscoverView.swift#L1211) starts two warm-ups, adds another
on each completion and traverses the sequence. [DiscoverHeroState](../App/DiscoverView.swift#L1123)
keeps results by title. [DiscoverPainter](../App/DiscoverArtwork.swift#L21) coalesces pending
work, retains up to 12 successful entries in insertion order, and uses a maximum thumbnail edge
of 1600 pixels. Eviction from that actor cannot free a buffer still held by hero state. The
two-task limit controls concurrency. It does not bound the total number of warm results.

For scale, a tightly packed 1280 × 720 image at four bytes per pixel costs about 3.52 MiB.
Twenty such distinct outputs would take 70.3 MiB, three about 10.5 MiB. These are arithmetic
examples. Actual images have different dimensions, strides, pixel formats, sharing and layer
lifetimes. No 59.8 MiB saving was measured.

A small prototype can keep the existing SwiftUI interface and change ownership first.

```text
on selection, resize bucket change, refresh or destination change
    advance generation if the result identity changed
    compute the selected and adjacent title IDs from the current order
    pin the visible paint until the replacement is ready
    reuse ready variants and attach to matching in-flight jobs
    withdraw consumers outside the window
    request the selected variant first, then adjacent variants

on completion
    check generation, resource, target size and current consumers
    publish only to interested views
    trim unpinned decoded variants against a shared byte budget
    retain lightweight metadata and the compressed disk entry for reentry
```

The old first title is a fallback in the current code. Test a failed new selection, an empty
refresh and removal of the current title before dropping that fallback. Track both actor and
page references to each unique image. Count `bytesPerRow × height` once per owned backing
buffer where identity is known. Keep estimated image cost separate from physical footprint.

[PosterLoader](../App/GlassKit.swift#L1599) already coalesces pending work and uses a
costed cache with defaults of 96 entries and 48 MiB. [PosterImage](../App/GlassKit.swift#L1697)
can retain a bitmap in state and a `Kept` object to protect fast returns. Add a visible consumer
and a restart-on-reentry test before releasing distant card state. Reproduce eviction during
detail navigation and rapid direction reversals. A blank first frame would be a regression.

### Third, separate the lifetime of the data from the screen

[DiscoverModel.load](../App/DiscoverView.swift#L159) builds its freshness checks for the
whole feed list after restoration and receives results in a shared page dictionary. A check can
be a cache hit. Introduce a viewport signal and keep the instant restore. Measure visible,
adjacent and distant refresh starts separately. Batch changed row IDs, publish only changed
row presentations and reject stale generations after a language, account or source change.
Retain scroll anchors and IDs on an inactive root. Drop heavy artwork under pressure and
rebuild it on reentry. A popped screen should release its observers and private request scope.

Use these acceptance checks before considering a different collection implementation.

| Scenario | Record | Failure to catch |
|---|---|---|
| Rest at top, mid-feed and inactive for 30 s each | CPU time, frame callbacks, timers, active preview and badge tasks | Hidden work continues after settling |
| Jump 1 → 10 → 11 → 20 → 1, then change size | Unique prepared images, bytes, stale completions, placeholder frames | Unbounded variant retention or an old cover overwriting the new title |
| Scroll to bottom and back ten times | Physical footprint, resident raster and layer regions, live items, queue depth | Persistent growth after the content has warmed |
| Visit Search, return, open and pop a detail repeatedly | First useful frame, selected ID, scroll anchor, session and observer counts | Lost state, retained detail work or duplicate refreshes |
| Fail a shelf, recover and rapidly change sources | Cache hits, requests started, promoted, shared, cancelled and discarded | One slow provider blocks visible shelves or stale data wins |
| Start a preview, move off the card and deactivate the app | Active decoders, audio, frame callbacks and time to stop | A hidden host still plays |

Only if measured hitches remain, compare [DiscoverRows](../App/DiscoverView.swift#L2766)
and [DiscoverRail](../App/DiscoverView.swift#L1560) with one Mac collection prototype.
Keep the same data, badges, artwork window, window size, refresh policy and autoplay settings.
Measure p50, p95 and p99 frame times and hitches per minute. Test keyboard navigation, VoiceOver,
horizontal position, drag handling, live resize and Reduce Motion. Existing observations cannot
isolate a framework-level advantage.

## Reproduction and limits

1. Identify the installed release by its executable, bundle `tv.rexnow.app`, version 1.2 (30)
   and arm64 build UUID `D575DB3A-E9D5-3443-9D3F-4B1D703B7318`. Exclude the separate beta.
   Use a warm configured board with a 20-entry visual banner and record the window size.
2. Repeat the nine states in the table. Record the selected sidebar row, visible title set
   overlap and normalized scroll position through accessibility. Avoid recording the user's
   actual media, queries, account or library information.
3. At each stop take `vmmap -summary "$pid"` followed by `heap --addresses=all --noContent -q "$pid"`.
   Use physical footprint and peak, the **resident** column for VM regions, and **bytes allocated**
   for the default malloc zone. Filter class labels locally. Compare sets of allocation addresses
   within the same process using the intersection with the preceding stop. Save counts only.
   The tools run sequentially and can disturb execution. Use these snapshots to compare
   occupancy. Measuring latency needs a separate run. Address reuse can imitate object survival.
4. To audit the implementation claims, inspect the release's Swift field metadata and
   Objective-C method listings with the local Apple toolchain. Follow UI entry points through
   their Swift thunks with `xcrun llvm-objdump`, and match imported framework calls with
   `otool` and `swift-demangle`. For the banner start with `scrollWheel:`, `stepSpring:` and
   `layout`. For visibility compare the two collection display callbacks and Home's appearance,
   disappearance and scroll handlers. For reuse start with `prepareForReuse`. A static branch
   establishes a possible path. Only runtime observation shows that a path was taken.
5. Verify the math separately. For 20 entries compare the two edge windows and the intersection
   of indices 9 and 10. For one page of travel from rest evaluate the position and speed
   every 1/60 and 1/120 second. At 750 ms speed is already under the threshold while position
   error is still too large. At 800 ms both tests pass. This calculation does not benchmark
   the display driver.

This investigation did not modify Rex, inspect private application records, capture network
payloads, start full playback or measure cold launch, GPU time, frame delivery, sustained
decode cost or service-side recommendation ranking. The measured behavior is specific to this
build, catalog state and navigation sequence.
