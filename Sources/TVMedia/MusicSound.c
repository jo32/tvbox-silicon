// Music's sound processing: see include/MusicSound.h and Docs/music-audio-effects.md.
//
// Real-time rules for everything reached from yx_sound_process and yx_loudness_add: no allocation, no locks, no
// system calls, no unbounded loops. Memory is allocated in the create functions; prepare only clears it.

#include "MusicSound.h"

#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define MAXCH YX_SOUND_MAX_CHANNELS
#define BANDS YX_SOUND_BANDS
/// Parameters glide and coefficients are designed once per block; inside a block they are interpolated per sample.
#define BLOCK 32
/// Look-ahead of the limiter, in samples at most (1.5 ms at 192 kHz fits).
#define LOOKAHEAD_MAX 512
/// -55 dBFS: below this the input counts as silence.
#define QUIET 0.0017782794100389228
/// Time constant of the parameters' glide, seconds.
#define GLIDE 0.03
/// The dry/wet crossfade when the engine is switched on or off, seconds. Raised-cosine: a linear ramp's corners, times
/// the difference between the sound and its look-ahead-delayed copy, showed as a small click on a pure tone.
#define SWITCH_SECONDS 0.020

// MARK: - State-variable filter (Andrew Simper, "Linear trapezoidal integrated SVF")

typedef struct { double a1, a2, a3, m0, m1, m2, g, k; } svf_c;
typedef struct { double ic1, ic2; } svf_s;

static double clamp_frequency(double f, double rate) { return fmin(fmax(f, 1.0), rate * 0.45); }

static svf_c svf_make(double g, double k, double m0, double m1, double m2) {
    svf_c c;
    c.g = g; c.k = k;
    c.a1 = 1.0 / (1.0 + g * (g + k));
    c.a2 = g * c.a1;
    c.a3 = g * c.a2;
    c.m0 = m0; c.m1 = m1; c.m2 = m2;
    return c;
}

/// Peaking bell, `db` at `f`; 0 dB is the identity (m1 = 0 exactly).
static svf_c svf_bell(double f, double q, double db, double rate) {
    double A = pow(10.0, db / 40.0), g = tan(M_PI * clamp_frequency(f, rate) / rate), k = 1.0 / (q * A);
    return svf_make(g, k, 1.0, k * (A * A - 1.0), 0.0);
}

static svf_c svf_low_shelf(double f, double q, double db, double rate) {
    double A = pow(10.0, db / 40.0), g = tan(M_PI * clamp_frequency(f, rate) / rate) / sqrt(A), k = 1.0 / q;
    return svf_make(g, k, 1.0, k * (A - 1.0), A * A - 1.0);
}

/// Band-pass with 0 dB at its centre.
static svf_c svf_band_pass(double f, double q, double rate) {
    double g = tan(M_PI * clamp_frequency(f, rate) / rate), k = 1.0 / q;
    return svf_make(g, k, 0.0, k, 0.0);
}

/// Magnitude, dB, of a designed filter at `f` (the bilinear transform's exact digital response).
static double svf_mag_db(svf_c c, double f, double rate) {
    double w = tan(M_PI * fmin(fmax(f, 0.0), rate * 0.4999) / rate) / c.g;
    double dr = 1.0 - w * w, di = c.k * w;
    double nr = c.m0 * dr + c.m2, ni = (c.m0 * c.k + c.m1) * w;
    return 10.0 * log10((nr * nr + ni * ni) / (dr * dr + di * di));
}

/// Runs `n` samples through the filter, its coefficients moving in a straight line from `from` to `to`.
static void svf_run(double *x, int n, const svf_c *from, const svf_c *to, svf_s *s) {
    double inv = 1.0 / n;
    double da1 = (to->a1 - from->a1) * inv, da2 = (to->a2 - from->a2) * inv, da3 = (to->a3 - from->a3) * inv;
    double dm0 = (to->m0 - from->m0) * inv, dm1 = (to->m1 - from->m1) * inv, dm2 = (to->m2 - from->m2) * inv;
    double ic1 = s->ic1, ic2 = s->ic2;
    if (da1 == 0 && da2 == 0 && da3 == 0 && dm0 == 0 && dm1 == 0 && dm2 == 0) {
        double a1 = to->a1, a2 = to->a2, a3 = to->a3, m0 = to->m0, m1 = to->m1, m2 = to->m2;
        for (int i = 0; i < n; i++) {
            double v0 = x[i], v3 = v0 - ic2;
            double v1 = a1 * ic1 + a2 * v3;
            double v2 = ic2 + a2 * ic1 + a3 * v3;
            ic1 = 2.0 * v1 - ic1;
            ic2 = 2.0 * v2 - ic2;
            x[i] = m0 * v0 + m1 * v1 + m2 * v2;
        }
    } else {
        for (int i = 0; i < n; i++) {
            double t = i + 1;
            double a1 = from->a1 + da1 * t, a2 = from->a2 + da2 * t, a3 = from->a3 + da3 * t;
            double m0 = from->m0 + dm0 * t, m1 = from->m1 + dm1 * t, m2 = from->m2 + dm2 * t;
            double v0 = x[i], v3 = v0 - ic2;
            double v1 = a1 * ic1 + a2 * v3;
            double v2 = ic2 + a2 * ic1 + a3 * v3;
            ic1 = 2.0 * v1 - ic1;
            ic2 = 2.0 * v2 - ic2;
            x[i] = m0 * v0 + m1 * v1 + m2 * v2;
        }
    }
    // Decaying state never lingers as denormals (slow on Intel Macs).
    if (fabs(ic1) < 1e-30) ic1 = 0;
    if (fabs(ic2) < 1e-30) ic2 = 0;
    s->ic1 = ic1; s->ic2 = ic2;
}

/// One-pole low-pass (trapezoidal); the high-pass is the input minus it, so the two add up to the input exactly.
static inline double one_pole(double x, double G, double *s) {
    double v = (x - *s) * G, lp = v + *s;
    *s = lp + v;
    return lp;
}

static double one_pole_gain(double f, double rate) {
    double g = tan(M_PI * clamp_frequency(f, rate) / rate);
    return g / (1.0 + g);
}

static double band_frequency(int band) { return 1000.0 * pow(2.0, band - 5); }

// Effects' fixed shapes.
#define BASS_SHELF_HZ 100.0
#define BASS_SHELF_Q 0.707
#define BASS_SHELF_DB 9.0
#define BASS_HARMONIC_IN_HZ 70.0
#define BASS_HARMONIC_OUT_HZ 160.0
#define BASS_HARMONIC_MIX 0.35
#define VOCAL_PRESENCE_HZ 3000.0
#define VOCAL_PRESENCE_Q 0.8
#define VOCAL_PRESENCE_DB 5.0
#define VOCAL_MUD_HZ 250.0
#define VOCAL_MUD_Q 0.9
#define VOCAL_MUD_DB -3.0
#define WIDTH_BASS_HZ 150.0
#define CROSSFEED_HZ 700.0
/// -4.5 dB, the crossfeed level of bs2b's default.
#define CROSSFEED_LEVEL 0.5956621435290105

// MARK: - Engine

struct YXSoundEngine {
    // Parameters: a triple buffer. The writer fills `back`, then swaps it with `middle` and marks it fresh (bit 2); the
    // audio thread swaps a fresh `middle` with `front`.
    YXSoundParams slots[3];
    _Atomic int middle;
    int back, front;
    YXSoundParams p;

    double rate;
    int channels;
    int neutral_start;

    // Gliding values.
    double band_db[BANDS], gain_db, level_db, bass, vocal, crossfeed, width;
    double gain_lin;
    /// 0: dry (bypassed), 1: processed.
    double mix;

    svf_c band_c[BANDS];
    svf_s band_s[BANDS][MAXCH];
    int band_on[BANDS];
    svf_c bass_c, harm_in_c, harm_out_c;
    svf_s bass_s[MAXCH], harm_in_s[MAXCH], harm_out_s[MAXCH];
    int bass_on;
    svf_c vocal_hi_c, vocal_lo_c;
    svf_s vocal_hi_s[MAXCH], vocal_lo_s[MAXCH];
    double width_G, width_s;
    double cross_G, cross_s[2];

    // Fades, set from any thread.
    _Atomic double fade_out_start, fade_out_len, fade_in_len;
    double heard_from;

    // Limiter: delay line, sliding minimum (monotonic deque) of the gains each sample needs, release, box average.
    int la;
    double *delay;
    int dpos;
    double *dq_val;
    long long *dq_idx;
    int dq_head, dq_len;
    long long count;
    double env, rel;
    double *box;
    double box_sum;
    int box_pos, box_nonunit;
    long long box_refresh;

    // Statistics.
    double expected;
    double quiet_local;
    _Atomic double last_time, quiet_since, first_sound, reduction;
};

static YXSoundParams neutral_params(void) {
    YXSoundParams p;
    memset(&p, 0, sizeof p);
    p.band_q = 1.41;
    p.width = 1.0;
    p.ceiling = 1.0;
    return p;
}

YXSoundEngine *yx_sound_create(void) {
    YXSoundEngine *e = calloc(1, sizeof *e);
    if (!e) return NULL;
    e->delay = calloc((size_t)LOOKAHEAD_MAX * MAXCH, sizeof(double));
    e->dq_val = calloc(LOOKAHEAD_MAX + 1, sizeof(double));
    e->dq_idx = calloc(LOOKAHEAD_MAX + 1, sizeof(long long));
    e->box = calloc(LOOKAHEAD_MAX, sizeof(double));
    if (!e->delay || !e->dq_val || !e->dq_idx || !e->box) { yx_sound_destroy(e); return NULL; }
    for (int i = 0; i < 3; i++) e->slots[i] = neutral_params();
    e->p = neutral_params();
    e->front = 0; e->back = 2;
    atomic_init(&e->middle, 1);
    atomic_init(&e->fade_out_start, NAN);
    atomic_init(&e->fade_out_len, 0.0);
    atomic_init(&e->fade_in_len, 0.0);
    atomic_init(&e->last_time, NAN);
    atomic_init(&e->quiet_since, NAN);
    atomic_init(&e->first_sound, NAN);
    atomic_init(&e->reduction, 1.0);
    e->width = 1.0;
    e->gain_lin = 1.0;
    e->expected = NAN;
    e->quiet_local = NAN;
    e->heard_from = NAN;
    return e;
}

void yx_sound_destroy(YXSoundEngine *e) {
    if (!e) return;
    free(e->delay); free(e->dq_val); free(e->dq_idx); free(e->box);
    free(e);
}

void yx_sound_start_neutral(YXSoundEngine *e) { if (e) e->neutral_start = 1; }

void yx_sound_set_params(YXSoundEngine *e, const YXSoundParams *p) {
    if (!e || !p) return;
    e->slots[e->back] = *p;
    e->back = atomic_exchange_explicit(&e->middle, e->back | 4, memory_order_acq_rel) & 3;
}

void yx_sound_set_fade_out(YXSoundEngine *e, double start, double duration) {
    if (!e) return;
    atomic_store(&e->fade_out_len, duration > 0 ? duration : 0.0);
    atomic_store(&e->fade_out_start, start);
}

void yx_sound_set_fade_in(YXSoundEngine *e, double duration) {
    if (e) atomic_store(&e->fade_in_len, duration > 0 ? duration : 0.0);
}

double yx_sound_last_time(const YXSoundEngine *e) { return e ? atomic_load(&((YXSoundEngine *)e)->last_time) : NAN; }
double yx_sound_quiet_since(const YXSoundEngine *e) { return e ? atomic_load(&((YXSoundEngine *)e)->quiet_since) : NAN; }
double yx_sound_first_sound(const YXSoundEngine *e) { return e ? atomic_load(&((YXSoundEngine *)e)->first_sound) : NAN; }
int yx_sound_latency(const YXSoundEngine *e) { return e && e->la > 0 ? e->la - 1 : 0; }

double yx_sound_take_reduction(YXSoundEngine *e) {
    if (!e) return 0;
    double least = atomic_exchange(&e->reduction, 1.0);
    return least < 1.0 ? 20.0 * log10(fmax(least, 1e-9)) : 0.0;
}

static void read_params(YXSoundEngine *e) {
    int middle = atomic_load_explicit(&e->middle, memory_order_acquire);
    if (middle & 4) {
        e->front = atomic_exchange_explicit(&e->middle, e->front, memory_order_acq_rel) & 3;
        e->p = e->slots[e->front];
    }
}

static void design_bands(YXSoundEngine *e) {
    for (int b = 0; b < BANDS; b++) e->band_c[b] = svf_bell(band_frequency(b), e->p.band_q, e->band_db[b], e->rate);
}

static void design_bass(YXSoundEngine *e) { e->bass_c = svf_low_shelf(BASS_SHELF_HZ, BASS_SHELF_Q, e->bass * BASS_SHELF_DB, e->rate); }

static void design_vocal(YXSoundEngine *e) {
    e->vocal_hi_c = svf_bell(VOCAL_PRESENCE_HZ, VOCAL_PRESENCE_Q, e->vocal * VOCAL_PRESENCE_DB, e->rate);
    e->vocal_lo_c = svf_bell(VOCAL_MUD_HZ, VOCAL_MUD_Q, e->vocal * VOCAL_MUD_DB, e->rate);
}

static void reset_limiter(YXSoundEngine *e) {
    e->dq_head = 0; e->dq_len = 0;
    e->env = 1.0;
    for (int i = 0; i < LOOKAHEAD_MAX; i++) e->box[i] = 1.0;
    e->box_sum = e->la;
    e->box_pos = 0;
    e->box_nonunit = 0;
}

void yx_sound_prepare(YXSoundEngine *e, double rate, int channels) {
    if (!e) return;
    read_params(e);
    e->rate = rate > 0 ? rate : 44100.0;
    e->channels = channels < 1 ? 1 : (channels > MAXCH ? MAXCH : channels);
    int la = (int)lround(0.0015 * e->rate);
    e->la = la < 1 ? 1 : (la > LOOKAHEAD_MAX ? LOOKAHEAD_MAX : la);
    e->rel = 1.0 - exp(-1.0 / (0.08 * e->rate));
    if (e->neutral_start) {
        for (int b = 0; b < BANDS; b++) e->band_db[b] = 0;
        e->gain_db = 0; e->level_db = 0; e->bass = 0; e->vocal = 0; e->crossfeed = 0; e->width = 1.0;
        e->mix = 0;
        e->neutral_start = 0;
    } else {
        for (int b = 0; b < BANDS; b++) e->band_db[b] = e->p.band_db[b];
        e->gain_db = e->p.gain_db; e->level_db = e->p.level_db; e->bass = e->p.bass; e->vocal = e->p.vocal;
        e->crossfeed = e->p.crossfeed; e->width = e->p.width;
        e->mix = e->p.active ? 1.0 : 0.0;
    }
    e->gain_lin = pow(10.0, (e->gain_db + e->level_db) / 20.0);
    design_bands(e);
    design_bass(e);
    design_vocal(e);
    e->harm_in_c = svf_band_pass(BASS_HARMONIC_IN_HZ, 0.8, e->rate);
    e->harm_out_c = svf_band_pass(BASS_HARMONIC_OUT_HZ, 0.7, e->rate);
    e->width_G = one_pole_gain(WIDTH_BASS_HZ, e->rate);
    e->cross_G = one_pole_gain(CROSSFEED_HZ, e->rate);
    memset(e->band_s, 0, sizeof e->band_s);
    memset(e->bass_s, 0, sizeof e->bass_s);
    memset(e->harm_in_s, 0, sizeof e->harm_in_s);
    memset(e->harm_out_s, 0, sizeof e->harm_out_s);
    memset(e->vocal_hi_s, 0, sizeof e->vocal_hi_s);
    memset(e->vocal_lo_s, 0, sizeof e->vocal_lo_s);
    for (int b = 0; b < BANDS; b++) e->band_on[b] = e->band_db[b] != 0;
    e->bass_on = e->bass != 0;
    e->width_s = 0; e->cross_s[0] = 0; e->cross_s[1] = 0;
    memset(e->delay, 0, (size_t)LOOKAHEAD_MAX * MAXCH * sizeof(double));
    e->dpos = 0;
    e->count = 0;
    reset_limiter(e);
    e->expected = NAN;
    e->quiet_local = NAN;
    e->heard_from = NAN;
    atomic_store(&e->quiet_since, NAN);
    atomic_store(&e->first_sound, NAN);
    atomic_store(&e->last_time, NAN);
}

/// Moves `value` toward `target` by `alpha`, landing on it exactly once close.
static int glide(double *value, double target, double alpha) {
    if (*value == target) return 0;
    double next = *value + (target - *value) * alpha;
    if (fabs(target - next) < 1e-6) next = target;
    *value = next;
    return 1;
}

static double fade_gain(YXSoundEngine *e, double t, double out_start, double out_len, double in_len) {
    double g = 1.0;
    if (!isnan(out_start) && out_len > 0) {
        double p = (t - out_start) / out_len;
        g *= p <= 0 ? 1.0 : (p >= 1 ? 0.0 : cos(M_PI_2 * p));
    }
    if (in_len > 0) {
        if (isnan(e->heard_from)) g = 0;
        else {
            double p = (t - e->heard_from) / in_len;
            g *= p <= 0 ? 0.0 : (p >= 1 ? 1.0 : sin(M_PI_2 * p));
        }
    }
    return g;
}

/// The limiter for one frame of `nch` samples in `w` (processed): writes the frame due out now (delayed by la - 1).
static void limit_frame(YXSoundEngine *e, double *w, int nch, double *out, double *least) {
    double peak = 0;
    for (int c = 0; c < nch; c++) peak = fmax(peak, fabs(w[c]));
    double ceiling = e->p.ceiling > 0 ? e->p.ceiling : 1.0;
    double need = (e->p.limit && peak > ceiling) ? ceiling / peak : 1.0;
    long long index = e->count++;
    // Sliding minimum over the last `la` frames.
    int cap = LOOKAHEAD_MAX + 1;
    while (e->dq_len > 0 && e->dq_val[(e->dq_head + e->dq_len - 1) % cap] >= need) e->dq_len--;
    int tail = (e->dq_head + e->dq_len) % cap;
    e->dq_val[tail] = need; e->dq_idx[tail] = index; e->dq_len++;
    while (e->dq_idx[e->dq_head] <= index - e->la) { e->dq_head = (e->dq_head + 1) % cap; e->dq_len--; }
    double floor_gain = e->dq_val[e->dq_head];
    // Down at once, back up with the release; never above what the window needs.
    double env = e->env;
    if (floor_gain <= env) env = floor_gain;
    else {
        env += (floor_gain - env) * e->rel;
        if (floor_gain - env < 1e-9) env = floor_gain;
    }
    e->env = env;
    // Box average over the look-ahead: each gain it averages is at most what the frame leaving now needs.
    double old = e->box[e->box_pos];
    if (old != 1.0) e->box_nonunit--;
    if (env != 1.0) e->box_nonunit++;
    e->box[e->box_pos] = env;
    e->box_sum += env - old;
    e->box_pos = (e->box_pos + 1) % e->la;
    if (++e->box_refresh >= 65536) {
        e->box_refresh = 0;
        double sum = 0;
        for (int i = 0; i < e->la; i++) sum += e->box[i];
        e->box_sum = sum;
    }
    double gain;
    if (e->box_nonunit == 0) { gain = 1.0; e->box_sum = e->la; }
    else gain = fmin(1.0, e->box_sum / e->la);
    if (gain < *least) *least = gain;
    int read = (e->dpos + 1) % e->la;
    for (int c = 0; c < nch; c++) {
        double *line = e->delay + (size_t)c * LOOKAHEAD_MAX;
        line[e->dpos] = w[c];
        double y = line[read];
        if (gain != 1.0) y *= gain;
        if (e->p.limit) y = fmax(-ceiling, fmin(ceiling, y));
        out[c] = y;
    }
    e->dpos = read;
}

/// Feeds the delay line while bypassed, so the processed sound has its history when switched on.
static void feed_delay(YXSoundEngine *e, float **ch, const int *st, int nch, int off, int n) {
    for (int i = 0; i < n; i++) {
        for (int c = 0; c < nch; c++) e->delay[(size_t)c * LOOKAHEAD_MAX + e->dpos] = ch[c][(size_t)(off + i) * st[c]];
        e->dpos = (e->dpos + 1) % e->la;
    }
}

static void process_block(YXSoundEngine *e, float **ch, const int *st, int nch, int off, int n, double t0,
                          double out_start, double out_len, double in_len, double *least) {
    const double rate = e->rate;
    // What is heard, measured on the input.
    double peak = 0;
    int first = -1;
    for (int i = 0; i < n; i++) {
        for (int c = 0; c < nch; c++) {
            double v = fabs(ch[c][(size_t)(off + i) * st[c]]);
            if (v > peak) peak = v;
            if (first < 0 && v >= QUIET) first = i;
        }
    }
    if (peak >= QUIET) {
        e->quiet_local = NAN;
        if (isnan(e->heard_from)) {
            e->heard_from = t0 + first / rate;
            atomic_store(&e->first_sound, e->heard_from);
        }
    } else if (isnan(e->quiet_local)) e->quiet_local = t0;

    if (!e->p.active && e->mix == 0) {
        feed_delay(e, ch, st, nch, off, n);
        return;
    }

    // Glide the parameters; design what moved.
    double alpha = 1.0 - exp(-(double)n / (GLIDE * rate));
    double level_alpha = e->p.level_tau > 0 ? 1.0 - exp(-(double)n / (e->p.level_tau * rate)) : alpha;
    svf_c band_from[BANDS];
    for (int b = 0; b < BANDS; b++) {
        band_from[b] = e->band_c[b];
        int on = e->band_db[b] != 0 || e->p.band_db[b] != 0;
        if (on && !e->band_on[b]) {
            for (int c = 0; c < MAXCH; c++) e->band_s[b][c] = (svf_s){0, 0};
            band_from[b] = svf_bell(band_frequency(b), e->p.band_q, 0, rate);
        }
        e->band_on[b] = on;
        if (glide(&e->band_db[b], e->p.band_db[b], alpha)) e->band_c[b] = svf_bell(band_frequency(b), e->p.band_q, e->band_db[b], rate);
    }
    glide(&e->gain_db, e->p.gain_db, alpha);
    glide(&e->level_db, e->p.level_db, level_alpha);
    svf_c bass_from = e->bass_c;
    double bass_before = e->bass;
    int bass_on = e->bass != 0 || e->p.bass != 0;
    if (bass_on && !e->bass_on) {
        memset(e->bass_s, 0, sizeof e->bass_s);
        memset(e->harm_in_s, 0, sizeof e->harm_in_s);
        memset(e->harm_out_s, 0, sizeof e->harm_out_s);
    }
    e->bass_on = bass_on;
    if (glide(&e->bass, e->p.bass, alpha)) design_bass(e);
    svf_c vocal_hi_from = e->vocal_hi_c, vocal_lo_from = e->vocal_lo_c;
    if (glide(&e->vocal, e->p.vocal, alpha)) design_vocal(e);
    double width_before = e->width, cross_before = e->crossfeed;
    glide(&e->width, e->p.width, alpha);
    glide(&e->crossfeed, e->p.crossfeed, alpha);
    double gain_before = e->gain_lin;
    e->gain_lin = pow(10.0, (e->gain_db + e->level_db) / 20.0);
    double mix_before = e->mix;
    double mix_step = (double)n / (SWITCH_SECONDS * rate);
    e->mix = e->p.active ? fmin(1.0, e->mix + mix_step) : fmax(0.0, e->mix - mix_step);
    double fade_before = fade_gain(e, t0, out_start, out_len, in_len);
    double fade_after = fade_gain(e, t0 + n / rate, out_start, out_len, in_len);

    double w[MAXCH][BLOCK];
    for (int c = 0; c < nch; c++)
        for (int i = 0; i < n; i++) w[c][i] = ch[c][(size_t)(off + i) * st[c]];
    double dry[MAXCH][BLOCK];
    int mixing = mix_before != 1.0 || e->mix != 1.0;
    if (mixing) memcpy(dry, w, sizeof dry);

    // Input gain: preamp, automatic headroom, levelling.
    if (gain_before != 1.0 || e->gain_lin != 1.0) {
        double step = (e->gain_lin - gain_before) / n;
        for (int c = 0; c < nch; c++)
            for (int i = 0; i < n; i++) w[c][i] *= gain_before + step * (i + 1);
    }
    // Equalizer.
    for (int b = 0; b < BANDS; b++) {
        if (!e->band_on[b]) continue;
        for (int c = 0; c < nch; c++) svf_run(w[c], n, &band_from[b], &e->band_c[b], &e->band_s[b][c]);
        if (e->band_db[b] == 0 && e->p.band_db[b] == 0) e->band_on[b] = 0;
    }
    // Bass: the shelf, and a little second harmonic of the lowest notes.
    if (e->bass_on) {
        double step = (e->bass - bass_before) / n;
        for (int c = 0; c < nch; c++) {
            double h[BLOCK];
            memcpy(h, w[c], sizeof(double) * n);
            svf_run(h, n, &e->harm_in_c, &e->harm_in_c, &e->harm_in_s[c]);
            for (int i = 0; i < n; i++) h[i] = fabs(h[i]);
            svf_run(h, n, &e->harm_out_c, &e->harm_out_c, &e->harm_out_s[c]);
            svf_run(w[c], n, &bass_from, &e->bass_c, &e->bass_s[c]);
            for (int i = 0; i < n; i++) w[c][i] += (bass_before + step * (i + 1)) * BASS_HARMONIC_MIX * h[i];
        }
        if (e->bass == 0 && e->p.bass == 0) e->bass_on = 0;
    }
    // Vocal clarity on the centre, width on the sides.
    int vocal_on = e->vocal != 0 || vocal_hi_from.m1 != 0;
    if (!vocal_on) { memset(e->vocal_hi_s, 0, sizeof e->vocal_hi_s); memset(e->vocal_lo_s, 0, sizeof e->vocal_lo_s); }
    if (nch == 1 && vocal_on) {
        svf_run(w[0], n, &vocal_hi_from, &e->vocal_hi_c, &e->vocal_hi_s[0]);
        svf_run(w[0], n, &vocal_lo_from, &e->vocal_lo_c, &e->vocal_lo_s[0]);
    } else if (nch == 2 && (vocal_on || width_before != 1.0 || e->width != 1.0)) {
        double mid[BLOCK], side[BLOCK];
        for (int i = 0; i < n; i++) { mid[i] = 0.5 * (w[0][i] + w[1][i]); side[i] = 0.5 * (w[0][i] - w[1][i]); }
        if (vocal_on) {
            svf_run(mid, n, &vocal_hi_from, &e->vocal_hi_c, &e->vocal_hi_s[0]);
            svf_run(mid, n, &vocal_lo_from, &e->vocal_lo_c, &e->vocal_lo_s[0]);
        }
        double step = (e->width - width_before) / n;
        for (int i = 0; i < n; i++) {
            double width = width_before + step * (i + 1);
            double low = one_pole(side[i], e->width_G, &e->width_s);
            side[i] = width <= 1.0 ? side[i] * width : side[i] + (width - 1.0) * (side[i] - low);
            w[0][i] = mid[i] + side[i];
            w[1][i] = mid[i] - side[i];
        }
    } else {
        e->width_s = 0;
    }
    // Crossfeed for headphones: each ear also hears the other channel's lows, a little later and softer.
    if (nch == 2 && (cross_before != 0 || e->crossfeed != 0)) {
        double step = (e->crossfeed - cross_before) / n;
        for (int i = 0; i < n; i++) {
            double a = (cross_before + step * (i + 1)) * CROSSFEED_LEVEL;
            double l = w[0][i], r = w[1][i];
            double ll = one_pole(l, e->cross_G, &e->cross_s[0]), rl = one_pole(r, e->cross_G, &e->cross_s[1]);
            w[0][i] = (l + a * (l - ll) + a * rl) / (1.0 + a);
            w[1][i] = (r + a * (r - rl) + a * ll) / (1.0 + a);
        }
    } else {
        e->cross_s[0] = 0; e->cross_s[1] = 0;
    }
    // The crossfade's fades.
    if (fade_before != 1.0 || fade_after != 1.0) {
        double step = (fade_after - fade_before) / n;
        for (int c = 0; c < nch; c++)
            for (int i = 0; i < n; i++) w[c][i] *= fade_before + step * (i + 1);
    }
    // Limiter, then out (crossfading from the dry sound while switching on or off).
    double mix_step_sample = (e->mix - mix_before) / n;
    for (int i = 0; i < n; i++) {
        double frame[MAXCH], out[MAXCH];
        for (int c = 0; c < nch; c++) frame[c] = w[c][i];
        limit_frame(e, frame, nch, out, least);
        for (int c = 0; c < nch; c++) {
            double y = out[c];
            if (mixing) {
                double m = 0.5 - 0.5 * cos(M_PI * (mix_before + mix_step_sample * (i + 1)));
                y = dry[c][i] * (1.0 - m) + y * m;
            }
            ch[c][(size_t)(off + i) * st[c]] = (float)y;
        }
    }
    if (e->mix == 0 && !e->p.active) reset_limiter(e);
}

void yx_sound_process(YXSoundEngine *e, AudioBufferList *list, int frames, double start) {
    if (!e || !list || frames <= 0 || e->rate <= 0) return;
    float *ch[MAXCH];
    int st[MAXCH];
    int nch = 0;
    for (UInt32 b = 0; b < list->mNumberBuffers && nch < MAXCH; b++) {
        AudioBuffer *buffer = &list->mBuffers[b];
        int k = buffer->mNumberChannels ? (int)buffer->mNumberChannels : 1;
        if (!buffer->mData || (size_t)buffer->mDataByteSize < (size_t)frames * k * sizeof(float)) continue;
        for (int c = 0; c < k && nch < MAXCH; c++) { ch[nch] = (float *)buffer->mData + c; st[nch] = k; nch++; }
    }
    if (nch == 0) return;
    read_params(e);
    if (!isfinite(start)) start = isnan(e->expected) ? 0 : e->expected;
    // A seek: what was quiet before says nothing now.
    if (!isnan(e->expected) && fabs(start - e->expected) > 0.05) e->quiet_local = NAN;
    e->expected = start + frames / e->rate;
    double out_start = atomic_load(&e->fade_out_start), out_len = atomic_load(&e->fade_out_len);
    double in_len = atomic_load(&e->fade_in_len);
    double least = 1.0;
    for (int off = 0; off < frames; off += BLOCK) {
        int n = frames - off < BLOCK ? frames - off : BLOCK;
        process_block(e, ch, st, nch, off, n, start + off / e->rate, out_start, out_len, in_len, &least);
    }
    if (least < 1.0 && least < atomic_load(&e->reduction)) atomic_store(&e->reduction, least);
    atomic_store(&e->quiet_since, e->quiet_local);
    atomic_store(&e->last_time, e->expected);
}

double yx_sound_band_response_db(int band, double gain_db, double q, double rate, double frequency) {
    if (band < 0 || band >= BANDS || gain_db == 0) return 0;
    return svf_mag_db(svf_bell(band_frequency(band), q, gain_db, rate), frequency, rate);
}

double yx_sound_response_db(const YXSoundParams *p, double rate, double f) {
    if (!p) return 0;
    double db = 0;
    for (int b = 0; b < BANDS; b++) db += yx_sound_band_response_db(b, p->band_db[b], p->band_q, rate, f);
    if (p->bass > 0) db += svf_mag_db(svf_low_shelf(BASS_SHELF_HZ, BASS_SHELF_Q, p->bass * BASS_SHELF_DB, rate), f, rate);
    if (p->vocal > 0) {
        db += svf_mag_db(svf_bell(VOCAL_PRESENCE_HZ, VOCAL_PRESENCE_Q, p->vocal * VOCAL_PRESENCE_DB, rate), f, rate);
        db += svf_mag_db(svf_bell(VOCAL_MUD_HZ, VOCAL_MUD_Q, p->vocal * VOCAL_MUD_DB, rate), f, rate);
    }
    return db;
}

// MARK: - Loudness (ITU-R BS.1770-4 / EBU R 128)

/// Block loudness histogram: -70 to +10 LUFS in 0.05 LU steps.
#define HIST_BINS 1600
#define HIST_FLOOR -70.0
#define HIST_STEP 0.05

typedef struct { double b0, b1, b2, a1, a2; } biquad;

struct YXLoudness {
    double rate;
    int channels;
    biquad shelf, highpass;
    double z[MAXCH][4];
    double sub_sum;
    long sub_count, sub_len;
    double subs[4];
    int sub_pos, sub_total;
    double *hist_power;
    long *hist_count;
    long long frames;
    _Atomic double integrated, peak, seconds;
};

YXLoudness *yx_loudness_create(void) {
    YXLoudness *m = calloc(1, sizeof *m);
    if (!m) return NULL;
    m->hist_power = calloc(HIST_BINS, sizeof(double));
    m->hist_count = calloc(HIST_BINS, sizeof(long));
    if (!m->hist_power || !m->hist_count) { yx_loudness_destroy(m); return NULL; }
    atomic_init(&m->integrated, -INFINITY);
    atomic_init(&m->peak, 0.0);
    atomic_init(&m->seconds, 0.0);
    return m;
}

void yx_loudness_destroy(YXLoudness *m) {
    if (!m) return;
    free(m->hist_power); free(m->hist_count);
    free(m);
}

void yx_loudness_prepare(YXLoudness *m, double rate, int channels) {
    if (!m) return;
    m->rate = rate > 0 ? rate : 48000.0;
    m->channels = channels < 1 ? 1 : (channels > MAXCH ? MAXCH : channels);
    // The K-weighting filters for any rate, from their analogue design (as libebur128 derives them).
    double f0 = 1681.974450955533, G = 3.999843853973347, Q = 0.7071752369554196;
    double K = tan(M_PI * f0 / m->rate), Vh = pow(10.0, G / 20.0), Vb = pow(Vh, 0.4996667741545416);
    double a0 = 1.0 + K / Q + K * K;
    m->shelf = (biquad){(Vh + Vb * K / Q + K * K) / a0, 2.0 * (K * K - Vh) / a0, (Vh - Vb * K / Q + K * K) / a0,
                        2.0 * (K * K - 1.0) / a0, (1.0 - K / Q + K * K) / a0};
    f0 = 38.13547087602444; Q = 0.5003270373238773;
    K = tan(M_PI * f0 / m->rate);
    a0 = 1.0 + K / Q + K * K;
    m->highpass = (biquad){1.0, -2.0, 1.0, 2.0 * (K * K - 1.0) / a0, (1.0 - K / Q + K * K) / a0};
    memset(m->z, 0, sizeof m->z);
    m->sub_sum = 0; m->sub_count = 0;
    m->sub_len = lround(m->rate * 0.1);
    if (m->sub_len < 1) m->sub_len = 1;
    m->sub_pos = 0; m->sub_total = 0;
    memset(m->hist_power, 0, HIST_BINS * sizeof(double));
    memset(m->hist_count, 0, HIST_BINS * sizeof(long));
    m->frames = 0;
    atomic_store(&m->integrated, -INFINITY);
    atomic_store(&m->peak, 0.0);
    atomic_store(&m->seconds, 0.0);
}

static inline double biquad_run(const biquad *f, double x, double *z) {
    double y = f->b0 * x + z[0];
    z[0] = f->b1 * x - f->a1 * y + z[1];
    z[1] = f->b2 * x - f->a2 * y;
    return y;
}

static void loudness_publish(YXLoudness *m) {
    double power = 0;
    long count = 0;
    for (int i = 0; i < HIST_BINS; i++) { power += m->hist_power[i]; count += m->hist_count[i]; }
    if (count == 0) return;
    double gate = -0.691 + 10.0 * log10(power / count) - 10.0;
    int from = (int)floor((gate - HIST_FLOOR) / HIST_STEP);
    if (from < 0) from = 0;
    double gated = 0;
    long kept = 0;
    for (int i = from; i < HIST_BINS; i++) {
        // The bin holding the gate counts by its centre.
        if (i == from && HIST_FLOOR + (i + 0.5) * HIST_STEP <= gate) continue;
        gated += m->hist_power[i]; kept += m->hist_count[i];
    }
    if (kept > 0) atomic_store(&m->integrated, -0.691 + 10.0 * log10(gated / kept));
}

void yx_loudness_add(YXLoudness *m, const AudioBufferList *list, int frames) {
    if (!m || !list || frames <= 0 || m->rate <= 0) return;
    const float *ch[MAXCH];
    int st[MAXCH], nch = 0;
    for (UInt32 b = 0; b < list->mNumberBuffers && nch < MAXCH; b++) {
        const AudioBuffer *buffer = &list->mBuffers[b];
        int k = buffer->mNumberChannels ? (int)buffer->mNumberChannels : 1;
        if (!buffer->mData || (size_t)buffer->mDataByteSize < (size_t)frames * k * sizeof(float)) continue;
        for (int c = 0; c < k && nch < MAXCH; c++) { ch[nch] = (const float *)buffer->mData + c; st[nch] = k; nch++; }
    }
    if (nch == 0) return;
    double peak = atomic_load(&m->peak);
    int published = 0;
    for (int i = 0; i < frames; i++) {
        double sum = 0;
        for (int c = 0; c < nch; c++) {
            double x = ch[c][(size_t)i * st[c]];
            if (fabs(x) > peak) peak = fabs(x);
            double y = biquad_run(&m->shelf, x, m->z[c]);
            y = biquad_run(&m->highpass, y, m->z[c] + 2);
            // Surround channels weigh 1.41 (channels 4 and 5 of a 5.1 layout); front ones 1.
            sum += (c >= 3 ? 1.41 : 1.0) * y * y;
        }
        m->sub_sum += sum;
        if (++m->sub_count == m->sub_len) {
            m->subs[m->sub_pos] = m->sub_sum / m->sub_len;
            m->sub_pos = (m->sub_pos + 1) % 4;
            m->sub_sum = 0; m->sub_count = 0;
            if (++m->sub_total >= 4) {
                double power = 0.25 * (m->subs[0] + m->subs[1] + m->subs[2] + m->subs[3]);
                double loudness = -0.691 + 10.0 * log10(fmax(power, 1e-30));
                if (loudness > HIST_FLOOR) {
                    int bin = (int)floor((loudness - HIST_FLOOR) / HIST_STEP);
                    if (bin >= HIST_BINS) bin = HIST_BINS - 1;
                    m->hist_power[bin] += power;
                    m->hist_count[bin] += 1;
                    published = 1;
                }
            }
        }
    }
    for (int c = 0; c < nch; c++)
        for (int k = 0; k < 4; k++) if (fabs(m->z[c][k]) < 1e-30) m->z[c][k] = 0;
    m->frames += frames;
    if (published) loudness_publish(m);
    atomic_store(&m->peak, peak);
    atomic_store(&m->seconds, m->frames / m->rate);
}

double yx_loudness_integrated(const YXLoudness *m) { return m ? atomic_load(&((YXLoudness *)m)->integrated) : -INFINITY; }
double yx_loudness_peak(const YXLoudness *m) { return m ? atomic_load(&((YXLoudness *)m)->peak) : 0; }
double yx_loudness_seconds(const YXLoudness *m) { return m ? atomic_load(&((YXLoudness *)m)->seconds) : 0; }
