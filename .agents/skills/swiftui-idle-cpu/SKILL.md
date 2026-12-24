---
name: swiftui-idle-cpu
description: Find and remove the CPU a SwiftUI page burns while nobody touches it, on iPhone, iPad, Mac and Apple TV, without changing how it looks. Covers measuring a still page, tracing the cost to the decoration behind it (shimmer, glows, waveforms, symbolEffect, repeatForever, TimelineView, rotating avatars) and moving that decoration to Core Animation. Use this whenever someone says an app runs hot, drains the battery, uses CPU while idle or in the background of another screen, or asks to refactor a page for performance, compare a page's CPU before and after, or "do the same for the other pages". Also use it BEFORE adding any animation that runs forever to a SwiftUI view, even if performance was not mentioned.
---

# Quiet SwiftUI pages

A page nobody touches should cost its app close to nothing. When it doesn't, the cause is usually a small decoration that
SwiftUI animates: on every frame SwiftUI works through the page's layout and display list again, so a 16-point waveform
can cost as much as a full scroll. Core Animation can play the same motion in the system's render server while the app
sleeps.

What this gave in one app (optimized Debug builds, the app's own process, page still):

| Page | Before | After |
|---|---:|---:|
| Mac, shelves of covers with turning avatars | 62.2% | 0.4% |
| iPhone, playlist with the playing waveform | 13.5% | 0.9% |
| iPhone, placeholders shimmering on a slow load | 14.1% | 1.1% |
| Apple TV, music player | 16.6% | 2.3% |

Most other pages already rested at 0 to 0.4%. So measure first and touch only the pages that are not quiet.

## 1. Measure every page before changing anything

Build Debug with `SWIFT_OPTIMIZATION_LEVEL=-O` into its own DerivedData: debug launch flags still work and the timings are
near a release. Keep a copy of the unchanged app; every later number is compared with it.

```bash
scripts/still.sh -o out/before-settings sim <udid> <bundle id> [launch arguments]   # simulator
scripts/still.sh -o out/before-settings pid <pid>                                   # Mac app that is already running
```

It waits for the page to settle, measures the process's CPU time over a window, and takes a picture on both sides of it.
Options: `-w` seconds to settle (16), `-t` seconds to measure (10), `-s` also writes a `sample`.

Use simulators you created for this and delete them afterwards, since relaunching an app on someone's own simulator or Mac
interrupts them. A page that needs taps to reach can be opened by a small UI test that then waits while you measure.

Visit the states as well as the pages: something playing, something loading that never finishes (a local server that
accepts and never answers does this), and a page left open underneath a full-screen player.

**Look at both pictures before believing a number.** A low figure is just as often a page that wasn't there:

- The Apple TV simulator often lands on the Home Screen after a relaunch.
- Playback started paused, so nothing was animating.
- An alert covered the page. A fresh install often shows one on its first launch only, so launch once and measure the second.
- The Mac's display was asleep, or the window was fully covered, so nothing was drawn.

Repeat any surprising result, good or bad, and run old and new the same way.

## 2. Find what is drawing

```bash
scripts/still.sh -s -o out/before-settings ...
python3 scripts/hot.py out/before-settings.sample 40
```

`hot.py` drops waiting threads and lists where the time went, counting callers. `ViewGraphDisplayLink` on a
still page is the clearest sign: SwiftUI is running an animation frame by frame, usually with layout and `CA::Transaction`
frames on the main thread beside it. It is gone once the motion belongs to Core Animation. The sample rarely names
the view, so search the page's code for the usual ones:

```bash
grep -rnE 'repeatForever|TimelineView|symbolEffect|phaseAnimator|keyframeAnimator|CADisplayLink|Timer\.|Task\.sleep' <sources>
```

Then switch off one suspect at a time in a scratch build and measure again. That is the proof; a stack alone is a guess.
Put the switch back out before committing.

`symbolEffect` deserves suspicion even on a tiny icon. The variable-colour effect costs the same through `UIImageView` or
`NSImageView`, because it also draws on the main thread, so changing the wrapper is no fix.

## 3. Choose the smallest fix

In this order:

1. **It isn't visible:** stop it. Off screen, behind a full-screen cover, in the background, or finished loading.
2. **It is visible and only moves, fades, scales or turns:** move it to layers. Read
   [references/core-animation.md](references/core-animation.md) before writing it; most of the traps there look fine in a
   first screenshot.
3. **A change of state redraws too much** (a list reloading redraws every shelf): let each part observe only its own data,
   and don't publish an answer equal to the last one.

Keep the design. The request is to make the page cheaper, so removing the motion, slowing it or making it hover-only is a
design change that needs the owner's yes. Lowering the frame rate is one as well.

Leave quiet pages and cheap decoration alone, and say what you left and what it costs.

## 4. Check that it is the same page, still moving

CPU near zero is also what a broken animation looks like. An effect that never started once passed as a fix here.

1. **Motion:** `scripts/motion.sh <udid> out/after.mov [seconds] [w:h:x:y]` records the simulator and prints how much the
   picture changes over time. Zeros mean it stands still. Crop to the decoration, or other movement hides the answer. Record
   the old build as well and compare the speed and rhythm.
2. **Look:** compare enlarged stills, old beside new, in light and dark mode. Pieces cut from one picture show seams only
   when enlarged.
3. **Life cycle:** leave the page and return; scroll it away and back; send the app to the background and return; pause and
   resume; change the item (its colours must follow); turn on Reduce Motion; resize the window on the Mac.
4. **CPU again,** on the final code. A last visual fix can bring the cost back.

Simulators don't show heat, battery or a real device's frame rate. Say so, and give the owner a short list of what to try
on their device.

## 5. Report

Give a table of before and after for each page, with the platform, the build type and the length of the run. State the limits
plainly: these numbers cover the app's own process, the render server's share is not in them, and GPU and energy were not
measured unless you did. List what you left alone and what you did not check.

## If the complaint is about scrolling

That is a different problem: count late frames, and compare main-thread time from the Time Profiler, which is steadier
between runs. Usual causes are rows rebuilt each time they return, a scroll offset stored in state that re-evaluates the
whole page, and `ViewThatFits` in every cell. Quieting the page first still helps, because its decoration competes with the
scroll for the main thread.

## In the Yingxia app

If the repository is `tvbox-silicon`, read [references/yingxia.md](references/yingxia.md) first: it has the launch flags,
bundle IDs, the existing layer code to reuse and the owner's rules.
