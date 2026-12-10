#ifndef TVMEDIA_MUSIC_SOUND_H
#define TVMEDIA_MUSIC_SOUND_H

#include <stdint.h>
#include <CoreAudioTypes/CoreAudioTypes.h>

/// Music's sound processing (Docs/music-audio-effects.md): the equalizer, the effects, volume levelling, the crossfade's
/// fades and a look-ahead limiter, run on the audio thread of an MTAudioProcessingTap. Nothing in `yx_sound_process`
/// allocates, locks or calls into Objective-C or Swift: parameters arrive through a lock-free triple buffer, and what
/// the kernel measures leaves through atomics. Times are seconds of the item's own clock.

#ifdef __cplusplus
extern "C" {
#endif

#define YX_SOUND_BANDS 10
#define YX_SOUND_MAX_CHANNELS 8

/// What the sound should be. Filter gains are the designed ones (`MusicEqualizerDesign`), not the sliders.
typedef struct YXSoundParams {
    /// 0: pass the audio through untouched (after a short crossfade from the processed sound).
    int active;
    /// Gain of each octave band's bell filter, dB, centred on 1000 * 2^(band - 5) Hz.
    double band_db[YX_SOUND_BANDS];
    /// The bands' quality factor.
    double band_q;
    /// Input gain, dB: the preamp with the automatic headroom taken off.
    double gain_db;
    /// Volume levelling, dB, and how fast it moves (time constant, seconds; 0 = as fast as the other parameters).
    double level_db;
    double level_tau;
    /// 0...1 each.
    double bass;
    double vocal;
    double crossfeed;
    /// 0...2; 1 is the recording's own width.
    double width;
    /// Nonzero: peaks are held under `ceiling` (linear).
    int limit;
    double ceiling;
} YXSoundParams;

typedef struct YXSoundEngine YXSoundEngine;

YXSoundEngine *yx_sound_create(void);
void yx_sound_destroy(YXSoundEngine *engine);
/// The next `prepare` starts from neutral settings and glides to the parameters, instead of starting at them (a tap
/// put on a song already playing).
void yx_sound_start_neutral(YXSoundEngine *engine);
/// The format the audio comes in. Clears the filters' state. Called by the tap's prepare callback.
void yx_sound_prepare(YXSoundEngine *engine, double sample_rate, int channels);
/// Any thread; a single writer.
void yx_sound_set_params(YXSoundEngine *engine, const YXSoundParams *params);
/// The outgoing song's fade: from item time `start` over `duration` seconds to silence; a NaN start cancels it.
void yx_sound_set_fade_out(YXSoundEngine *engine, double start, double duration);
/// The incoming song's fade-in over `duration` seconds from its first audible sample; 0 cancels it.
void yx_sound_set_fade_in(YXSoundEngine *engine, double duration);
/// Processes `frames` frames of 32-bit float audio in place, interleaved or not. `start` is the item time of the
/// first frame.
void yx_sound_process(YXSoundEngine *engine, AudioBufferList *list, int frames, double start);
/// Item time just after the last frame processed; NaN before any.
double yx_sound_last_time(const YXSoundEngine *engine);
/// Item time since which the input has stayed below -55 dBFS; NaN while it sounds.
double yx_sound_quiet_since(const YXSoundEngine *engine);
/// Item time of the first input sample at or above -55 dBFS; NaN before it.
double yx_sound_first_sound(const YXSoundEngine *engine);
/// The limiter's deepest gain reduction since the last call, dB (0 when it did nothing).
double yx_sound_take_reduction(YXSoundEngine *engine);
/// Samples of delay the look-ahead adds while the engine is active.
int yx_sound_latency(const YXSoundEngine *engine);

/// ITU-R BS.1770-4 loudness: K-weighting, 400 ms blocks every 100 ms, absolute (-70 LUFS) and relative (-10 LU)
/// gates, kept in a fixed histogram so adding audio never allocates.
typedef struct YXLoudness YXLoudness;
YXLoudness *yx_loudness_create(void);
void yx_loudness_destroy(YXLoudness *meter);
void yx_loudness_prepare(YXLoudness *meter, double sample_rate, int channels);
void yx_loudness_add(YXLoudness *meter, const AudioBufferList *list, int frames);
/// Integrated loudness so far, LUFS; -INFINITY before any block passes the gates.
double yx_loudness_integrated(const YXLoudness *meter);
/// The highest absolute sample value so far.
double yx_loudness_peak(const YXLoudness *meter);
/// Seconds of audio measured.
double yx_loudness_seconds(const YXLoudness *meter);

/// The magnitude response, dB, of the parameters' filters (equalizer bands plus the bass shelf and, for the centre
/// signal, vocal clarity) at `frequency`, for drawing the curve and finding the headroom.
double yx_sound_response_db(const YXSoundParams *params, double sample_rate, double frequency);
/// The equalizer bands alone, one band at a time: band `band` at `gain_db` dB, measured at `frequency`.
double yx_sound_band_response_db(int band, double gain_db, double q, double sample_rate, double frequency);

#ifdef __cplusplus
}
#endif

#endif
