# Music sound: equalizer, effects, volume levelling, crossfade, quality

Issues #1861, #4396, #4407 (sound effects / equalizer), #4480 (smooth transitions), #4882 (quality in Now Playing).
Everything here is OFF by default. With every switch off, playback is exactly what it was: no tap, no audio mix,
no extra player.

## How songs play today (what this builds on)

- `MusicPlaybackSession` (App/MusicPlaybackSession.swift) plays one song at a time on ONE `AVPlayer`
  (`replaceCurrentItem` per song, not `AVQueuePlayer`). `allowsExternalPlayback = false`, so AirPlay gets the sound
  this process renders, never the stream's address (#376).
- The next song's channel is found 25 s before the end (`MusicPreparedSelection`, #834/#1876); its item is only made
  when the song ends, so there is a short silence between songs. Songs are not gapless today.
- A song's end is `AVPlayerItemDidPlayToEndTime`, a FLAC clock past the length (#2346), or a stall within 3 s of the
  end (`watchForStallAtEnd`, #3677/#3779).
- Sources: catalog songs come from channels as progressive HTTP files (FLAC, MP3, M4A/AAC), downloaded songs are local
  files, TVBox listening sources (audiobooks, radio, podcasts) can be anything, HLS included.
- `MusicAudioLevels` (Studio skin's wave) already puts an `MTAudioProcessingTap` on the item's audio mix while the skin
  shows. Its own comment: taps see file streams; HLS gives nothing.
- Lock Screen / Control Center: `MusicRemoteControl` publishes from the session's state, not from the player.

## Approach: one processing tap per item, DSP in C

**Where the sound is changed.** An `MTAudioProcessingTap` on the `AVPlayerItem`'s `AVAudioMix` (one input parameter
for the audio track, pre-effects). It gets the decoded PCM (Float32, the file's own sample rate and channel count)
before the system's mixer, so everything after it (volume, AirPlay, Bluetooth, the speaker, the background) is
unchanged. Moving to `AVAudioEngine` was rejected: it would mean decoding progressive HTTP FLAC/MP3 ourselves, and
give up AVPlayer's buffering, stall handling, Now Playing integration and every fix built on it.

**One tap, several users.** An item gets at most one tap, `MusicAudioTap` (Sources/TVCore/MusicAudioTap.swift). It
carries the sound processor, the loudness meter and the level listener (the Studio wave), so the skin and the
equalizer never replace each other's audio mix. A tap is put on an item only when something needs it:
the Studio wave is showing, or Sound has something on. For a new song the tap is installed before the player is
told to play (`loadTracks` first, which playing waits for anyway), so the first sample is already processed; no
"pop" a few hundred ms in. Turned on mid-song, the playing item gets its tap then (its audio mix is set while it
plays) and the processing glides in from neutral. Turned off, a tap that ran stays on, neutral, until the song ends.

**The DSP** is a small C kernel (Sources/TVMedia/MusicSound.c): no allocation, no locks, no Objective-C, no Swift
ARC on the audio thread. Parameters arrive through a lock-free triple buffer; statistics leave through C11 atomics.
C rather than Swift because the app's Debug builds compile Swift packages at -Onone (a per-sample Swift loop is
20-50x slower there); C at -O0 is still cheap, and Release builds are -O2 either way.

- Filters: topology-preserving-transform state-variable filters (Simper's SVF), in double precision. They stay
  stable and quiet while their coefficients move (unlike direct-form biquads), and are exact at low frequencies
  (31 Hz at 96 kHz). Coefficients are designed per sample rate (44.1/48/96 kHz and anything else).
- Smoothing: every parameter glides with a 30 ms one-pole in dB, recomputed every 32 samples, and the coefficients
  are interpolated linearly per sample inside each 32-sample block. Sliders and presets never click or zipper.
- Flat is bit-transparent: a band at 0 dB is skipped (and its state cleared); gains of exactly 1 are skipped.
  With the kernel active but every setting neutral, output = input, sample for sample (delayed, see limiter).
- Headroom: the processor's own peak gain (from the designed response, EQ + effects + preamp) is taken off the
  input ("automatic headroom"), then a look-ahead limiter (1.5 ms look-ahead, 80 ms release, -0.5 dBFS ceiling)
  catches what phase shifts still push over; a final clamp makes "never above the ceiling" a guarantee.
  The look-ahead costs 1.5 ms of latency while the kernel runs. It is switched on with a 20 ms raised-cosine
  dry/wet crossfade (a linear ramp's corners clicked faintly on a pure tone) and, once on, stays on (neutral) until
  the song ends, so the latency never jumps.
- Mono and stereo; up to 8 channels for the equalizer (stereo-only effects skip other layouts).

**Equalizer.** 10 octave bands (31 Hz-16 kHz, ISO centres), ±12 dB, plus a ±12 dB preamp. Adjacent bells overlap,
so the filter gains are solved from the slider values (Newton iterations on the real digital response at the band
centres, `MusicEqualizerDesign`): the response at every centre equals its slider within 0.5 dB, for any setting, at
any sample rate. The curve in the editor is that computed response. 14 presets (Flat, Bass Booster, Bass Reducer,
Treble Booster, Vocal Booster, Rock, Pop, Classical, Jazz, Electronic, Acoustic, Loudness, Small Speakers, Late
Night; "Booster" so the presets don't read as the Bass Boost effect) and the listener's own (named, saved, renamed,
deleted; at most 30, kept in UserDefaults with the settings, as tvOS keeps the app's SQLite in Caches).

**Effects** (from #4407's screenshot, the ones that are honest signal processing):
- Bass Boost: a 100 Hz low shelf (up to +9 dB) and a little second-harmonic synthesis (rectified 70 Hz band, filtered
  to 160 Hz) so small speakers suggest bass they can't play.
- Vocal Clarity: on the centre (mid) signal only, +5 dB presence at 3 kHz and -3 dB at 250 Hz; sides untouched.
- Stereo Width: 0-200 % on the side signal; widening leaves the side signal below 150 Hz alone (bass stays centred).
- Headphone Crossfeed: Bauer-style (bs2b): the other ear gets the opposite channel low-passed at 700 Hz, -4.5 dB;
  direct and crossed paths are complementary, so mono content is untouched.
- Skipped: "5.1 surround", "near-field/front surround", "ACG" and other branded virtualizers (no real HRTF
  rendering, and no fake Dolby/DTS naming), reverb/"hall" presets, karaoke vocal removal, Late Night as a compressor
  (Late Night is an EQ curve here).

**Volume levelling** ("Volume Leveling" in the app; ReplayGain/R128 style). An ITU-R BS.1770-4 meter (K-weighting, 400 ms blocks with 75 %
overlap, absolute and relative gating, in a fixed histogram: real-time safe) runs in the tap on the unprocessed
audio. Each song's integrated loudness and sample peak are saved in the lookups database (`music_loudness`, Caches,
newest 5,000 songs). Target -14 LUFS; gain clamped to -12...+6 dB and so the measured peak stays under the ceiling.
- Known song (played to the end before, or a downloaded file measured offline when it starts): exact gain from the
  first sample.
- ReplayGain tags in the file (REPLAYGAIN_TRACK_GAIN in FLAC/ID3/MP4 metadata) when no measurement exists.
- Otherwise the first play starts at the median gain of measured songs and glides (3 s time constant) to the
  running measurement once 8 s are heard. That first play is the only approximate one.

**Crossfade** (#4480), 1-12 s, equal-power (cos/sin) curves applied sample-accurately in the tap by item time.
- The outgoing song keeps playing on its own `AVPlayer`; the session's `player` becomes a new one with the next song
  (the same swap `replacePlayer` does after a media-services reset). With crossfade on, the next song's channel is
  found earlier (`prepareLead`); its player and item (tap on, paused, buffering) are made 6 s before the earliest
  moment the fade could start, and dropped again if the listener seeks back. The Lock Screen, lyrics, Up Next and
  the Apple TV transport bar show the new song as the fade starts.
- The fade starts at the time the tap has processed to (it runs ahead of what is heard), so no sound already sent out
  at full level is faded retroactively. A skip, pause or seek during a fade fades the outgoing song away within 80 ms
  along its own curve (no jump back up), then stops it.
- Pressing Next while the next song's player is ready plays it at once, without a fade.
- Only between songs, never: inside an album played in order (consecutive tracks of the same album), with Repeat One,
  for audiobook chapters / TVBox sources, when the Sleep Timer ends with the song, or when the next song isn't ready.
  Then the song ends exactly as today.
- Silence: the tap reports where sound stopped; in the last part of a song, 1.5 s below -55 dBFS starts the fade
  early. The incoming fade-in is anchored at its first audible sample.
- #3779 untouched: the end-stall watch and every end path still run for the song that is current; the fading-out
  player has no observers, and is stopped and released when its fade ends, on skip, pause, stop or seek.

**Quality picker** (#4882). Now Playing shows the format read from the audio (`MusicAudioFormat.label`, e.g.
"FLAC · 24-bit / 96 kHz", "MP3 · 320 kbps") in the ⋯ menu (iPhone/iPad/Mac) and the transport bar (Apple TV):
Lossless / High (320 kbps) / Standard (128 kbps) for this song, and Default Audio Quality (the existing Music Settings ›
Audio Quality preference, all four choices). For this song the resolver is asked again with that tier while the song
plays on; the new stream takes over at the same second when it is the same recording (as Channels does), and when
no channel has the tier (or lossless comes back lossy) the song stays as it is with a short notice. Channels serve
three tiers (`MusicAudioQuality`); what a channel delivered is always read from the file. Not offered for downloaded
songs (the file is the quality) or TVBox sources.

## Behaviour by situation

| Situation | What happens |
|---|---|
| Everything off | No tap, no mix, identical to before. |
| AirPlay | Processed: AirPlay receives the rendered sound (`allowsExternalPlayback = false`). AirPlay 2 buffers seconds ahead, so slider changes are heard after that delay. |
| Bluetooth / wired / speaker | Processed before the system mixer; route changes don't reset settings. |
| Background, Lock Screen | The tap runs on the audio render thread; nothing depends on the UI. |
| Interruptions (call, Siri) | AVPlayer pauses and resumes as before; filter state is kept. |
| Level meter (Studio) | Shares the tap; reads the unprocessed audio as before. |
| Downloaded files | Processed; levelling measures the file offline before it plays (exact on first play). |
| Progressive HTTP streams (FLAC/MP3/M4A) | Processed. |
| HLS (some TVBox listening sources) | AVFoundation runs no audio-mix taps on HLS: no effects, no levelling; Sound says so for that stream. Crossfade never applies to sources. |
| Seek | Filters keep their state; a song fading out under the new one is faded away within 80 ms. |
| Sound turned on mid-song | The tap is put on the playing item; processing glides in from neutral (30 ms glide, 20 ms dry/wet). |

## Verification

- `Tests/TVCoreTests/MusicSoundTests.swift`: sines at each band centre through the C kernel (44.1/48/96 kHz,
  every preset and random settings) within ±0.5 dB of the slider; flat = bit-identical (after the 1.5 ms delay);
  every preset at +12 dB with full-scale pink noise never exceeds the ceiling; parameter jumps produce no
  discontinuity (second difference bounded); BS.1770 meter against the EBU reference tones; crossfade eligibility.
- Offline harness, generated signals only (no music files):
  ```
  python3 Scripts/check-sound-spectrum.py generate build/sig
  swift run TVBoxProbe --sound-render build/sig/tones-48000.wav build/out.wav rock bass=0.5
  python3 Scripts/check-sound-spectrum.py check build/sig/tones-48000.wav build/out.wav
  ```
  `--sound-render` runs the file through the same tap (an `AVAssetReaderAudioMixOutput` with the tap's audio mix)
  and writes a 32-bit float WAV plus `<out>.json` (the curve asked for, the headroom gain, the measured input
  loudness, speed). The script checks band-centre gains (Goertzel, ±0.5 dB), the ceiling, and sample steps (clicks).
