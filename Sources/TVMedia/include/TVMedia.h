#ifndef TVMEDIA_H
#define TVMEDIA_H

#include <stddef.h>
#include <stdint.h>
// The module's umbrella header: the styled subtitle renderer (libass) is part of it.
#include "TVSubtitles.h"
// Music's equalizer, effects and loudness meter.
#include "MusicSound.h"

/// Repackages a media file AVPlayer can't open (MKV, AVI, FLV, WMV, RMVB, ...) into fragmented MP4, one HLS
/// segment at a time, with FFmpeg. Video and audio that Apple devices decode are copied as they are; only what
/// they can't decode is converted. See Docs/mkv-playback-plan.md. Times are microseconds of the file's own clock.

#ifdef __cplusplus
extern "C" {
#endif

typedef struct TVMInput TVMInput;
typedef struct TVMCursor TVMCursor;

/// Reads up to `size` bytes at `offset`. Returns the count, 0 at the end of the file, or a negative value on failure.
typedef int (*TVMReadFunction)(void *context, int64_t offset, uint8_t *buffer, int size);
/// Nonzero stops the work in progress (the file is closed or the segment no longer wanted).
typedef int (*TVMInterruptFunction)(void *context);
/// A track's output bytes, in order.
typedef void (*TVMWriteFunction)(void *context, int track, const uint8_t *bytes, int size);
/// A subtitle event: its raw packet text (SubRip, ASS event, WebVTT or tx3g) and when it shows.
typedef void (*TVMCueFunction)(void *context, int track, int64_t start, int64_t end, const uint8_t *text, int size);
/// FFmpeg's warnings and errors.
typedef void (*TVMLogFunction)(int level, const char *message);

enum { TVMKindVideo = 0, TVMKindAudio = 1, TVMKindSubtitle = 2, TVMKindOther = 3 };

typedef struct {
    int kind;
    /// FFmpeg's codec name: h264, hevc, av1, aac, ac3, eac3, dts, truehd, subrip, ass, hdmv_pgs_subtitle, ...
    char codec[32];
    int profile, level;
    int width, height;
    /// Bits per sample of the picture, and its chroma subsampling: 420, 422, 444 (0 unknown).
    int bitDepth, chroma;
    double frameRate;
    int sampleAspectNum, sampleAspectDen;
    /// FFmpeg's AVColorTransferCharacteristic and AVColorPrimaries.
    int colorTransfer, colorPrimaries;
    /// H.264 that x264 encoded with intra refresh: no keyframe a player can start at after the first.
    int intraRefresh;
    /// The picture is interlaced: each frame two fields, a moment apart (broadcast 1080i).
    int interlaced;
    /// Dolby Vision profile and level from the stream's configuration record, -1 when it has none.
    int doviProfile, doviLevel, doviCompatibility;
    /// The container declares no Dolby Vision: the profile was read from the picture itself.
    int doviUndeclared;
    /// Dolby Vision 7's enhancement layer, as its first RPU says: 2 full (FEL), 1 minimal (MEL), 0 unknown or none.
    int doviEnhancement;
    /// Dolby Vision 7 whose enhancement layer is a stream of its own (a UHD Blu-ray's PID 0x1015, a second track): this
    /// stream is its base layer, which may carry no Dolby Vision record (`doviProfile` -1) and no RPUs.
    int doviSeparateLayer;
    int sampleRate, channels;
    int64_t bitRate;
    /// Microseconds, -1 when unknown.
    int64_t startTime, duration;
    char language[16];
    char title[160];
    int isDefault, isForced;
    /// A text subtitle (not a picture-based one such as PGS).
    int isText;
    /// The container's id for the stream: an MPEG transport stream's PID.
    int id;
    /// The codec's configuration bytes (avcC, hvcC, ...), valid while the input is open.
    const uint8_t *extradata;
    int extradataSize;
} TVMStream;

/// FLAC: sound that is lossless in the file (TrueHD, DTS-HD Master Audio, LPCM) stays lossless, with every channel.
enum { TVMModeCopy = 0, TVMModeAAC = 1, TVMModeH264 = 2, TVMModeHEVC = 3, TVMModeFLAC = 4 };
/// Drop: the configuration is left out (the base layer plays as HDR10). P81: profile 7 is rewritten as 8.1 on an hvc1
/// entry, its enhancement layer left out (`tvm_dovi_unit_p81`).
enum { TVMDolbyVisionDrop = 0, TVMDolbyVisionHVC1 = 1, TVMDolbyVisionDVH1 = 2, TVMDolbyVisionP81 = 3 };

/// Non-zero when this build of FFmpeg has the encoder ("flac").
int tvm_encoder_available(const char *name);

typedef struct {
    /// The input stream this track comes from.
    int stream;
    /// TVMModeCopy, or the codec it is converted to.
    int mode;
    /// Bits per second of a converted track.
    int bitRate;
    /// Channels of converted audio: 1, 2 or 6, or 8 as well for FLAC.
    int channels;
    /// How copied HEVC keeps a Dolby Vision configuration (TVMDolbyVision...).
    int dolbyVision;
    /// Non-zero: converted HDR video is tone mapped to 8-bit SDR (BT.709), for a device that doesn't show HDR.
    int toneMap;
    /// The size converted video is made at; 0 keeps the source's.
    int width, height;
    /// Non-zero: interlaced frames of converted video are deinterlaced first (`deinterlace`).
    int deinterlace;
} TVMTrack;

void tvm_set_log(TVMLogFunction log);

/// Opens a file of `size` bytes (-1 when unknown, which also makes it unseekable). On failure returns NULL and
/// writes FFmpeg's reason into `error`.
TVMInput *tvm_open(void *context, TVMReadFunction read, TVMInterruptFunction interrupted, int64_t size,
                   char *error, int errorSize);
/// Opens a single in-memory segment of `size` bytes, allowing FFmpeg to probe past the default 4 MiB / 2 s window so a
/// track whose first packet sits late in a high-bitrate segment (such as audio in a 4K MPEG-TS chunk) is not missed.
TVMInput *tvm_open_segment(void *context, TVMReadFunction read, TVMInterruptFunction interrupted, int64_t size,
                           char *error, int errorSize);
void tvm_close(TVMInput *input);
/// The demuxer's name (matroska,webm / avi / flv / asf / rm / mpegts / mpeg / mov,mp4,... / ogg).
const char *tvm_format(const TVMInput *input);
/// Microseconds, -1 when unknown.
int64_t tvm_duration(const TVMInput *input);
/// When the file's clock begins, in microseconds (0 when unknown).
int64_t tvm_start_time(const TVMInput *input);
/// Whether the demuxer has an input start time, rather than returning its zero fallback.
int tvm_has_start_time(const TVMInput *input);
int tvm_stream_count(const TVMInput *input);
int tvm_stream(const TVMInput *input, int index, TVMStream *stream);
/// A metadata tag of a stream, such as an attachment's "filename" or "mimetype", into `out`. Returns its length, -1
/// when the stream has none.
int tvm_stream_tag(const TVMInput *input, int index, const char *key, char *out, int size);

// MARK: Bitmap subtitles (#576 M3)

/// A decoder of a bitmap subtitle stream (Blu-ray PGS, DVD VobSub) of an input.
typedef struct TVMBitmapDecoder TVMBitmapDecoder;
/// One picture of a bitmap subtitle at (x, y) of its canvas: premultiplied BGRA, `width * 4` bytes a row.
typedef struct {
    int x, y, width, height;
    uint8_t *pixels;
} TVMBitmapRect;
/// What one packet shows from `start` to `end` (microseconds of the file's clock; `end` -1 when the next one
/// ends it), on a `canvasWidth` × `canvasHeight` frame (0 when the stream doesn't say). No rects clears the screen.
typedef struct {
    int64_t start, end;
    int canvasWidth, canvasHeight;
    int count;
    TVMBitmapRect rects[8];
} TVMBitmapSubtitle;

/// Whether FFmpeg here decodes the bitmap subtitle codec FFmpeg names `codec`.
int tvm_bitmap_available(const char *codec);
/// A decoder for stream `index` of `input`; NULL when it isn't a bitmap subtitle FFmpeg here decodes.
TVMBitmapDecoder *tvm_bitmap_open(const TVMInput *input, int index);
/// Decodes one packet whose time is `time` (and length `duration`, or -1) in microseconds. Returns 1 when `out`
/// holds a subtitle (free it with `tvm_bitmap_clear`), 0 when the packet showed nothing, negative on error.
int tvm_bitmap_decode(TVMBitmapDecoder *decoder, const uint8_t *data, int size, int64_t time, int64_t duration,
                      TVMBitmapSubtitle *out);
void tvm_bitmap_clear(TVMBitmapSubtitle *subtitle);
void tvm_bitmap_close(TVMBitmapDecoder *decoder);
/// The stream's keyframes known from the file's index (Matroska Cues, AVI idx1, ...), ascending, in microseconds.
/// Returns how many there are, which may be more than `capacity`.
int tvm_keyframes(const TVMInput *input, int index, int64_t *times, int capacity);

/// A reader over the open input that writes `tracks` (at most one video track). `offset` is added to every
/// output timestamp, so none is negative. The input belongs to the cursor's thread while it is in use.
TVMCursor *tvm_cursor_create(TVMInput *input, const TVMTrack *tracks, int count, int64_t offset);
/// Do not emit audio before this input timestamp (microseconds). Does not seek or move either track's timestamps.
void tvm_cursor_audio_not_before(TVMCursor *cursor, int64_t timestamp);
void tvm_cursor_free(TVMCursor *cursor);
/// The initialization segment (ftyp and moov) of an audio or video track.
int tvm_cursor_init(TVMCursor *cursor, int track, void *context, TVMWriteFunction write, char *error, int errorSize);
/// Writes the segment from the keyframe at `start` to the one at `end` (exclusive; `end` < 0: to the end of the
/// file) for the tracks whose `active` flag is set. A segment that begins where the previous one ended goes
/// on reading from there, so playing through never seeks. Returns 0, or FFmpeg's negative error code.
int tvm_cursor_segment(TVMCursor *cursor, int64_t start, int64_t end, const uint8_t *active, void *context,
                       TVMWriteFunction write, TVMCueFunction cue, char *error, int errorSize);

// MARK: Dolby Vision 5 to SDR

/// What `tvm_cursor_segment` returns when a Dolby Vision 5 picture couldn't be reshaped to SDR: it was decoded in
/// software, or the GPU failed.
#define TVM_ERROR_DOLBY_VISION (-0x35564f44)

/// How a Dolby Vision 5 picture becomes BT.2020 PQ. Profile 5 codes its picture in Dolby's own IPT-PQ-c2, which each
/// frame's metadata (the RPU) reshapes first; shown as YCbCr it is green and purple. Samples are their code divided by
/// 2^bit depth. The steps are libplacebo's (src/shaders/colorspace.c, LGPL-2.1).
typedef struct {
    /// Per component: how many pieces its curve has (0 keeps the component as it is) and where they begin and end.
    int pieces[3];
    float pivots[3][9];
    /// Per piece: 0 a polynomial (`poly`, x^0 to x^2), 1 a regression on all three components (`mmr`, of `order` 1-3).
    int method[3][8], order[3][8];
    float poly[3][8][3];
    float mmrConstant[3][8];
    float mmr[3][8][3][7];
    /// The reshaped samples less `offset`, by `toLMS` (row by row): PQ-coded LMS. Linear LMS by `toRGB`: linear BT.2020.
    float offset[3], toLMS[9], toRGB[9];
} TVMReshaping;

/// A pixel of a Dolby Vision 5 picture (Y, then the two chroma samples) as BT.2020 R'G'B', PQ-coded from 0 to 1: what
/// `tvm_compose` makes on the GPU, on the CPU.
void tvm_dovi_pixel(const TVMReshaping *mapping, const float ycc[3], float rgb[3]);
/// The mapping of the first frame of stream `index` that carries Dolby Vision 5 metadata, decoded on the CPU from the
/// start of the input. Returns 0, or a negative value when none does within its first packets.
int tvm_dovi_first(TVMInput *input, int index, TVMReshaping *out);
/// The mapping in a frame's RPU, from its 0x19 prefix on, with or without emulation prevention: what AVFoundation attaches
/// to the frames it hands out (`DolbyVisionRPUData`), which it leaves in Dolby's own colours. Returns 1 with `out` filled, 2
/// when the frame reuses an earlier one's (`out` untouched), 0 when the picture isn't profile 5, -1 when it can't be read.
int tvm_dovi_reshaping(const uint8_t *rpu, size_t size, TVMReshaping *out);
/// `toRGB` from the RPU's own RGB to LMS matrix.
void tvm_dovi_to_rgb(const float lms[9], float rgb[9]);

/// One access unit of a Dolby Vision 7 picture as profile 8.1, into `out`: the enhancement layer's NAL units (type 63)
/// are left out and each RPU (type 62) is rewritten for the base layer alone. `lengthSize` is the size of each NAL
/// unit's length field (an hvcC's), 0 for start codes (Annex B, which `out` then has too). Returns the size written, -1
/// when the unit can't be read, -2 when `capacity` is too small.
long tvm_dovi_unit_p81(const uint8_t *data, size_t size, int lengthSize, uint8_t *out, size_t capacity);

// MARK: Dolby Vision 7's enhancement layer

/// How a frame of Dolby Vision 7 with a full enhancement layer (FEL) is put together, from its RPU: the base layer's
/// sample is mapped to a prediction by a curve in pieces, and the enhancement layer's sample, dequantized, is added.
/// Coefficients are fixed point with `denom` fraction bits.
typedef struct {
    int blDepth, elDepth, vdrDepth, denom;
    /// Per component: the pivots between its curve's pieces (one more than the pieces).
    int pivots[3];
    uint16_t pivot[3][9];
    /// Per piece: a polynomial of `order` 1 or 2 (`poly`), or with `regression` one on all three components (`mmr`).
    int regression[3][8], order[3][8];
    int64_t poly[3][8][3];
    int64_t mmrConstant[3][8];
    int64_t mmr[3][8][3][7];
    /// The residual's quantizer: the layer's code for zero, the largest residual, and the dead zone's slope and threshold.
    int offset[3];
    int64_t maximum[3], slope[3], threshold[3];
} TVMEnhancement;

/// Reads an RPU NAL unit (type 62, with its two header bytes). Returns 1 with `out` filled for a full enhancement
/// layer, 2 when the frame reuses the previous frame's (`out` untouched), 0 when it has none to add (profile 8, or a
/// minimal layer), -1 when it can't be read.
int tvm_dovi_enhancement(const uint8_t *nal, size_t size, TVMEnhancement *out);
/// One sample of the whole picture, of `vdrDepth` bits: component `c` (0 luma, 1 and 2 chroma) from the base layer's
/// `bl` and the enhancement layer's `el` (at its place, both in their own depths); `y`, `u`, `v` are the base layer's
/// three samples there, which a regression takes.
int tvm_enhancement_sample(const TVMEnhancement *mapping, int c, int bl, int el, int y, int u, int v);
/// Its two parts, each scaled to 16 bits: the prediction, and the residual (signed).
int tvm_enhancement_predict(const TVMEnhancement *mapping, int c, int bl, int y, int u, int v);
int tvm_enhancement_residual(const TVMEnhancement *mapping, int c, int el);
/// The enhancement layer of one access unit: its NAL units (type 63) unwrapped into `layer`, each after a 4-byte
/// length, and where the unit's RPU lies in `data`. `lengthSize` as in `tvm_dovi_unit_p81`. Returns the size written
/// (0: no layer), -1 when the unit can't be read, -2 when `capacity` is too small.
long tvm_dovi_layers(const uint8_t *data, size_t size, int lengthSize, uint8_t *layer, size_t capacity,
                     const uint8_t **rpu, size_t *rpuSize);

/// Maps decoded Dolby Vision 5 pictures on the GPU (Metal); one per thread.
typedef struct TVMComposer TVMComposer;
TVMComposer *tvm_composer_create(void);
void tvm_composer_free(TVMComposer *composer);
/// Maps `source` (a CVPixelBufferRef: a decoded Dolby Vision 5 picture, 4:2:0 in two planes) into `target` (a
/// CVPixelBufferRef in `x420`: 10-bit 4:2:0 YCbCr in limited range) as BT.2020 PQ, scaled to the target's size.
/// Returns 0, or a negative value.
int tvm_compose(TVMComposer *composer, const TVMReshaping *mapping, void *source, void *target);

/// Opens a local file for reading, as `tvm_open` would with a reader over it.
TVMInput *tvm_open_file(const char *path, char *error, int errorSize);

/// Writes a text subtitle event's plain text (UTF-8, no markup) into `out`; returns its length, 0 to leave it out.
typedef int (*TVMTextFunction)(void *context, int track, const uint8_t *text, int size, uint8_t *out, int capacity);
/// How far the reader is (a byte position in the input); nonzero stops the work.
typedef int (*TVMProgressFunction)(void *context, int64_t position);

/// Copies `streams` (the input's stream indices; video and audio as they are, text subtitles as tx3g) from the
/// start of the input into a plain MP4 file at `path`, which AVPlayer opens by itself. `dolbyVision` says how copied
/// HEVC keeps a Dolby Vision configuration (TVMDolbyVision...). `track` in `text` is the stream's place in
/// `streams`. Returns 0, or FFmpeg's negative error code; a failed file is removed.
int tvm_rewrap(TVMInput *input, const int *streams, int count, int dolbyVision, const char *path, void *context,
               TVMTextFunction text, TVMProgressFunction progress, char *error, int errorSize);

// MARK: Speech audio (generated subtitles, Docs/speech-subtitles.md)

/// The sample rate speech audio comes out at: mono float, what speech models listen to.
#define TVM_SPEECH_RATE 16000
typedef struct TVMSpeechAudio TVMSpeechAudio;
/// The input's main audio stream (FFmpeg's pick, `preferred` first when it is one), -1 when it has none.
int tvm_speech_stream(const TVMInput *input, int preferred);
/// A decoder of `stream` that hands out 16 kHz mono float samples. Every other stream of the input is discarded from
/// then on. NULL on failure, with FFmpeg's reason in `error`.
TVMSpeechAudio *tvm_speech_open(TVMInput *input, int stream, char *error, int errorSize);
/// Goes to `time` (microseconds of the file's clock): the next samples start there. Returns 0 or FFmpeg's error.
int tvm_speech_seek(TVMSpeechAudio *audio, int64_t time);
/// Up to `capacity` samples into `out` and when the first one plays in `start`; 0 once the sound ended, or FFmpeg's
/// negative error. A gap in the sound comes out as silence.
int tvm_speech_read(TVMSpeechAudio *audio, float *out, int capacity, int64_t *start);
void tvm_speech_close(TVMSpeechAudio *audio);

#ifdef __cplusplus
}
#endif

#endif
