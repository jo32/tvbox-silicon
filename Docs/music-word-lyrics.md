# Word-timed music lyrics

The music player sweeps through each word or syllable when the lyric source supplies timing. The active words lift and glow gently; Reduce Motion keeps the timing highlight without those movements. The player uses AVPlayer's media clock, including the per-song lyric offset, so pauses and seeks immediately affect the sweep.

NetEase songs with YRC data use word timing automatically. Songs with ordinary LRC lyrics retain line highlighting. Saved downloads can carry either format; older saved lyrics still decode.

On Mac, iPhone and iPad, open **Choose Lyrics → Import TTML…** to select a UTF-8 `.ttml` or `.xml` file up to 1 MiB. The file's parsed lyrics are saved for that song. Choosing **Automatic** or another catalog entry replaces the import. Apple TV shares the word renderer for catalog and downloaded lyrics.

Supported TTML includes absolute clock times (`mm:ss.sss`, `hh:mm:ss.sss`), `h`/`m`/`s`/`ms` offsets, `begin`/`end`/`dur`, nested word spans, line breaks, inline translations (`ttm:role="x-translation"`) and background spans. Romanization is excluded from sung text. Incomplete word timing keeps the readable line; files with no line times remain unsynced. DTDs, external entities, excessive nesting and oversized documents are rejected. This is a lyric reader, not a general TTML subtitle styling engine.

## Verification

`Tests/TVCoreTests/MusicTTMLTests.swift` covers parsing, time boundaries, gaps, overlapping voices, YRC punctuation, translations, script conversion and per-song persistence.

`PLAYBACK_ONLY_TESTING=PlaybackHistoryTests/MusicLyricsRenderingTests Scripts/test-playback-history.sh macOS` renders the production CoreText drawing into bitmaps. It checks the sweep, backward seeking, instrumental gaps, narrow wrapping and mixed-direction text, and attaches before/during/after images to the XCTest result. The same script accepts iOS or tvOS and a simulator UUID.

Run `Scripts/verify.sh` before submitting: all three app builds, the full package suite, the Apple runtime bridge and the Java host suite. The shared verification queue remains enabled.
