# Yingxia (jo32/tvbox-silicon)

Read the repository's `AGENTS.md` first; it wins over this file.

**Where things are**
- `App/LayerMotion.swift` (PR #9048): `LayerMotionView`, `ShimmerBand`, `DriftingGlows`,
  `TurningCover`, `PlayingWaveform`. Reuse these before writing another.
- `AudienceStack` (PR #9045) turns the faces on covers in Core Animation.
- Method and results: the descriptions of PRs #9045 and #9048. The original reports are in git history (#9043, #9044).
- Known and left alone: the fan of faces on the Audience page (4 to 5%), and the waveforms in the podcast play button, novel
  read-aloud and dictation.

**Building:** schemes `TVBox-macOS`, `TVBox-iOS`, `TVBox-tvOS`; bundle IDs `com.jo32.yingxia.macos`, `.ios`, `.tv`. Use a warm
worktree and switch its branch; don't make a new one per task.

**Launch arguments (Debug builds):**
- Page: `-qaSection settings|search|home|sites|live|manga|novels|history|favorites|downloads|music|Discover`
- Content: `-qaSubscription <address>`, `-qaFakeHistory 1`, `-qaMusicDemo 8 -qaMusicOpen 1`, `-qaDiscoverOffset 900`
- Quiet: `-qaMute 1`, `-discover.autoplayTrailers NO`
- No message alert over the page: `-messages.feed '<7b226d65737361676573223a5b5d7d>'`
- A new install also shows a one-time alert about recommended sources, which that argument does not stop. Check the picture.
- Mac: `-qaIsolatedData 1` with `CFFIXED_USER_HOME` set to an empty folder. Preferences are still the owner's: export them
  with `defaults export` before, compare after, and put changed keys back.

**Project rules**
- No design changes, and animations stay at 60 fps or more.
- Measure on simulators you made for it. Don't open windows on a Mac someone is using, and don't pass `-qa` arguments to
  anyone's own device.
- Do macOS, iOS and tvOS together.
- PRs are in English and Chinese, without screenshots (`Docs/PR_STANDARD.md`).
- Movement between two states, rather than decoration that runs forever, is covered by the `continuous-motion` skill.
