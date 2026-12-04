# Word-timed music lyrics

The music player sweeps through each word or syllable with a soft gradient when the lyric source supplies timing. The complete active word lifts and glows gently, with sustained notes holding their lift; the current line uses a subtle spring transition. Reduce Motion keeps the timing highlight without those movements. The player uses AVPlayer's media clock, including the per-song lyric offset, so pauses and seeks immediately affect the sweep.

## Online TTML

Enable **Music Settings → TTML Lyrics → Online TTML Lyrics** to fetch word-timed lyrics automatically from [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db). This optional setting starts off. Automatic lyrics try the song's catalog IDs, then a conservative title/artist/version/album match against the official service. The library does not cover every recording. Saved or catalog lyrics appear while the lookup runs; a matching TTML result upgrades them. Missing, invalid or unavailable TTML leaves the existing lyrics in place. Imported files and manually chosen catalog entries take priority.

**AMLL TTML DB Address** uses the official service when empty. A custom mirror takes an HTTPS template such as `https://example.org/%p/%s.ttml`, where `%s` is the escaped song ID and `%p` is `ncm-lyrics` or `qq-lyrics`. Mirror mode looks up known catalog IDs only and does not silently send metadata searches to the official service. Source changes refresh the current automatic lyrics without clearing manual choices. The bounded in-memory cache separates mirrors and stores successful results and short-lived misses; downloaded songs also save their selected lyrics for offline playback.

The online flow and animation behavior were informed by [SPlayer-Next](https://github.com/SPlayer-Dev/SPlayer-Next) (reference revision `4f6dab8e760eed52d4f449e492d5aea8b85c2995`). Rendering remains native SwiftUI/CoreText. Independent backing-vocal lines, duet alignment and romanization display are not implemented.

NetEase songs with YRC data use word timing automatically. Songs with ordinary LRC lyrics retain line highlighting. Saved downloads can carry either format; older saved lyrics still decode.

On Mac, iPhone and iPad, open **Choose Lyrics → Import TTML…** to select a UTF-8 `.ttml` or `.xml` file up to 1 MiB. The file's parsed lyrics are saved for that song. Choosing **Automatic** or another catalog entry replaces the import. Apple TV shares the word renderer for catalog and downloaded lyrics.

Supported TTML includes absolute clock times (`mm:ss.sss`, `hh:mm:ss.sss`), `h`/`m`/`s`/`ms` offsets, `begin`/`end`/`dur`, nested word spans, line breaks, inline translations (`ttm:role="x-translation"`) and background spans. Romanization is excluded from sung text. Incomplete word timing keeps the readable line; files with no line times remain unsynced. DTDs, external entities, excessive nesting and oversized documents are rejected. This is a lyric reader, not a general TTML subtitle styling engine.

## Verification

`Tests/TVCoreTests/MusicTTMLTests.swift` covers parsing, time boundaries, gaps, overlapping voices, YRC punctuation, translations, script conversion and per-song persistence.

`Tests/TVCoreTests/MusicOnlineTTMLTests.swift` covers online lookup, strict matching, configuration, cache isolation, failure fallback and cancellation with controlled HTTP responses. Its live service smoke check is opt-in with `ONLINE_TTML_SMOKE=1` so ordinary test runs do not depend on the service being available.

`PLAYBACK_ONLY_TESTING=PlaybackHistoryTests/MusicLyricsRenderingTests Scripts/test-playback-history.sh macOS` renders the production CoreText drawing into bitmaps. It checks the sweep, backward seeking, instrumental gaps, narrow wrapping and mixed-direction text, and attaches before/during/after images to the XCTest result. The same script accepts iOS or tvOS and a simulator UUID.

Run `Scripts/verify.sh` before submitting: all three app builds, the full package suite, the Apple runtime bridge and the Java host suite. The shared verification queue remains enabled.
