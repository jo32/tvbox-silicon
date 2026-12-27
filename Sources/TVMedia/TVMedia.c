#include "TVMedia.h"

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/audio_fifo.h>
#include <libavutil/dovi_meta.h>
#include <libavutil/hwcontext.h>
#include <libavutil/hwcontext_videotoolbox.h>
#include <libavutil/intreadwrite.h>
#include <libavutil/opt.h>
#include <libavutil/pixdesc.h>
#include <libavutil/time.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>
#include <errno.h>
#include <pthread.h>
#include <fcntl.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <VideoToolbox/VideoToolbox.h>

/// How far before a keyframe's time a packet still counts as that keyframe (index times are rounded).
#define TOLERANCE 2000
/// A track with nothing past the segment's end stops being waited for once the reader is this far beyond it.
#define LOOKAHEAD 3000000
/// Each segment goes out in fragments of about this length, so its first bytes leave before it is finished.
#define FRAGMENT 1000000
/// Copied video ends its segment at the next keyframe; the reader gives up on one this far past the end.
#define MAXGOP 60000000
/// Beyond the keyframe index by this much, a seek guesses a byte position instead of reading up to the time.
#define UNINDEXED 30000000

static TVMLogFunction logger;

static void log_callback(void *object, int level, const char *format, va_list arguments) {
    if (!logger || level > AV_LOG_WARNING) return;
    char line[1024];
    int prefix = 1;
    av_log_format_line(object, level, format, arguments, line, sizeof line, &prefix);
    size_t length = strlen(line);
    while (length > 0 && (line[length - 1] == '\n' || line[length - 1] == '\r')) line[--length] = 0;
    if (length > 0) logger(level, line);
}

void tvm_set_log(TVMLogFunction log) {
    logger = log;
    av_log_set_level(AV_LOG_WARNING);
    av_log_set_callback(log_callback);
}

static int fail(char *error, int size, int code, const char *what) {
    if (error && size > 0) {
        char reason[AV_ERROR_MAX_STRING_SIZE] = {0};
        if (code == TVM_ERROR_DOLBY_VISION) snprintf(reason, sizeof reason, "Dolby Vision 5 picture not reshaped");
        else av_strerror(code, reason, sizeof reason);
        snprintf(error, size, "%s: %s", what, reason);
    }
    return code;
}

// MARK: - Input

struct TVMInput {
    AVFormatContext *format;
    AVIOContext *io;
    void *context;
    TVMReadFunction read;
    TVMInterruptFunction interrupted;
    int64_t size, position;
    /// The file `tvm_open_file` opened, closed with the input; -1 otherwise.
    int descriptor;
    /// The H.264 stream x264 encoded with intra refresh, -1 when none.
    int intraRefresh;
    /// Tone-mapped video too slow for its frame rate is made at half the rate (every other frame) from then on.
    int halveVideo;
    /// Dolby Vision 7's stream and what its first RPU says its enhancement layer is (`TVMStream.doviEnhancement`);
    /// `doviSeparate` when the layer is a stream of its own (`TVMStream.doviSeparateLayer`).
    int doviLayerStream, doviLayer, doviSeparate;
    /// The stream whose Dolby Vision configuration is stale: profile 7 declared, but no RPU in its first frames (a base
    /// layer kept alone, its RPUs and enhancement layer stripped). It is the HDR10 base it is; -1 when none.
    int doviAbsent;
    /// The streams (a bit each, the first 64) whose container declares their Dolby Vision, before `probe_colors` adds
    /// what one left out.
    uint64_t doviDeclared;
};

static int input_read(void *opaque, uint8_t *buffer, int size) {
    TVMInput *input = opaque;
    if (input->size >= 0 && input->position >= input->size) return AVERROR_EOF;
    int count = input->read(input->context, input->position, buffer, size);
    if (count == 0) return AVERROR_EOF;
    if (count < 0) return input->interrupted && input->interrupted(input->context) ? AVERROR_EXIT : AVERROR(EIO);
    input->position += count;
    return count;
}

static int64_t input_seek(void *opaque, int64_t offset, int whence) {
    TVMInput *input = opaque;
    switch (whence & ~AVSEEK_FORCE) {
    case AVSEEK_SIZE: return input->size >= 0 ? input->size : AVERROR(ENOSYS);
    case SEEK_SET: input->position = offset; break;
    case SEEK_CUR: input->position += offset; break;
    case SEEK_END:
        if (input->size < 0) return AVERROR(ENOSYS);
        input->position = input->size + offset;
        break;
    default: return AVERROR(EINVAL);
    }
    return input->position;
}

static int input_interrupt(void *opaque) {
    TVMInput *input = opaque;
    return input->interrupted ? input->interrupted(input->context) : 0;
}

/// Dolby's level for a picture of this size and rate: the lowest whose pixel rate and width it fits (FFmpeg's table).
static int dolby_vision_level(int width, int height, AVRational rate) {
    static const struct { int64_t pixels; int width; } levels[] = {
        {0, 0}, {1280 * 720 * 24, 1280}, {1280 * 720 * 30, 1280}, {1920 * 1080 * 24, 1920}, {1920 * 1080 * 30, 2560},
        {1920 * 1080 * 60, 3840}, {3840 * 2160 * 24, 3840}, {3840 * 2160 * 30, 3840}, {3840 * 2160 * 48, 3840},
        {3840 * 2160 * 60, 3840}, {3840 * 2160 * 120, 3840}, {3840 * 2160 * 120, 7680}, {7680LL * 4320 * 60, 7680},
        {7680LL * 4320 * 120, 7680}};
    double fps = rate.num > 0 && rate.den > 0 ? av_q2d(rate) : 24;
    int64_t pixels = (int64_t)(width * (double)height * fps);
    for (int level = 1; level < 13; level++)
        if (pixels <= levels[level].pixels && width <= levels[level].width) return level;
    return 13;
}

/// A Dolby Vision 5 picture whose container left out its configuration (an MKV written from a transport stream, or by
/// tools that don't know Dolby Vision) still carries Dolby's metadata in every frame. Without the configuration it is
/// copied as plain HEVC, and AVPlayer shows Dolby's own colour coding as if it were YCbCr: green and purple. Profile 5
/// is known by that coding when the picture names it (IPT-C2), else by the first frame's metadata, as FFmpeg's decoder
/// tells it (profile 0 metadata on a full-range picture); the configuration is then added as the container would have.
static void restore_dolby_vision(AVStream *st, const AVFrame *frame) {
    AVCodecParameters *par = st->codecpar;
    if (par->codec_id != AV_CODEC_ID_HEVC || av_packet_side_data_get(par->coded_side_data, par->nb_coded_side_data, AV_PKT_DATA_DOVI_CONF))
        return;
    if (par->color_space != AVCOL_SPC_IPT_C2) {
        const AVFrameSideData *data = frame ? av_frame_get_side_data(frame, AV_FRAME_DATA_DOVI_METADATA) : NULL;
        if (!data) return;
        const AVDOVIRpuDataHeader *header = av_dovi_get_header((const AVDOVIMetadata *)data->data);
        if (header->vdr_rpu_profile != 0 || !header->bl_video_full_range_flag) return;
    }
    size_t size;
    AVDOVIDecoderConfigurationRecord *record = av_dovi_alloc(&size);
    if (!record) return;
    record->dv_version_major = 1;
    record->dv_profile = 5;
    record->dv_level = dolby_vision_level(par->width, par->height, st->avg_frame_rate.num ? st->avg_frame_rate : st->r_frame_rate);
    record->rpu_present_flag = 1; record->bl_present_flag = 1;
    if (!av_packet_side_data_add(&par->coded_side_data, &par->nb_coded_side_data, AV_PKT_DATA_DOVI_CONF, record, size, 0)) av_free(record);
}

/// Dolby Vision 7 has two kinds of enhancement layer, which only its RPUs tell apart: a full one (FEL) that adds a
/// residual to the base layer, and a minimal one (MEL) that adds nothing. The stream's first RPUs say which: a FEL
/// frame can carry a residual of nothing (a black one), so a full layer in any of the first eight makes it a FEL.
///
/// The layer is in the base layer's own stream (NAL units of type 63, as MakeMKV writes it) or a stream of its own:
/// a UHD Blu-ray's transport stream has the base layer on PID 0x1011 and the enhancement layer, RPUs included, on
/// 0x1015, with no Dolby Vision descriptor on either; a dual-track MKV or MP4 marks the layer's track as profile 7
/// with the enhancement layer alone, and its base track as profile 7 with the base layer, or (Dolby's MP4) not at all.
static void rewind_input(AVFormatContext *format, int64_t first);

static void probe_dovi_layer(TVMInput *input) {
    AVFormatContext *format = input->format;
    const int transport = format->iformat && !strcmp(format->iformat->name, "mpegts");
    int base = -1, layer = -1, separateBase = -1, separateLayer = -1, unmarked = -1, unmarkedCount = 0, layers = 0;
    for (unsigned i = 0; i < format->nb_streams; i++) {
        const AVStream *stream = format->streams[i];
        const AVCodecParameters *par = stream->codecpar;
        if (par->codec_type != AVMEDIA_TYPE_VIDEO || par->codec_id != AV_CODEC_ID_HEVC) continue;
        if (transport) {
            if (stream->id == 0x1011) separateBase = (int)i;
            if (stream->id == 0x1015) separateLayer = (int)i;
            continue;
        }
        const AVPacketSideData *conf = av_packet_side_data_get(par->coded_side_data, par->nb_coded_side_data, AV_PKT_DATA_DOVI_CONF);
        const AVDOVIDecoderConfigurationRecord *record = conf && conf->size >= sizeof(AVDOVIDecoderConfigurationRecord)
            ? (const AVDOVIDecoderConfigurationRecord *)conf->data : NULL;
        if (!record) { unmarked = (int)i; unmarkedCount++; continue; }
        if (record->dv_profile != 7) continue;
        if (record->el_present_flag && !record->bl_present_flag) { separateLayer = (int)i; layers++; }
        else if (base < 0) base = (int)i;
    }
    if (transport) {
        if (separateBase < 0 || separateLayer < 0) return;
        base = separateBase; layer = separateLayer;
    } else if (layers == 1) {
        // Dolby's dual-track MP4 leaves the base track unmarked: the one HEVC track without a record stands in.
        if (base < 0 && unmarkedCount == 1) base = unmarked;
        if (base < 0) return;
        layer = separateLayer;
    } else if (layers == 0 && base >= 0) {
        layer = base;
    } else return;
    // A layer of its own is read from the start: `probe_colors` may have read past its first packets (a short file's all).
    if (layer != base) rewind_input(format, format->start_time == AV_NOPTS_VALUE ? 0 : format->start_time);
    const AVCodecParameters *par = format->streams[layer]->codecpar;
    const int lengthSize = par->extradata_size > 22 && par->extradata[0] == 1 ? (par->extradata[21] & 3) + 1 : 0;
    AVPacket *packet = av_packet_alloc();
    TVMEnhancement *mapping = malloc(sizeof(TVMEnhancement));
    int seen = 0, parsed = 0, rpus = 0, kind = 0;
    // A transport stream interleaves every audio track of the disc: more packets go by before eight of the layer's.
    const int budget = layer == base ? 64 : 1024;
    for (int count = 0; packet && mapping && count < budget && seen < 8 && av_read_frame(format, packet) >= 0; count++) {
        if (packet->stream_index != layer) { av_packet_unref(packet); continue; }
        seen++;
        uint8_t *split = malloc(packet->size + 4);
        const uint8_t *rpu = NULL;
        size_t rpuSize = 0;
        if (split && tvm_dovi_layers(packet->data, packet->size, lengthSize, split, packet->size + 4, &rpu, &rpuSize) >= 0) parsed++;
        if (rpu) rpus++;
        if (rpu) {
            const int found = tvm_dovi_enhancement(rpu, rpuSize, mapping);
            if (found == 1) kind = 2;
            else if (found == 0 && kind == 0) kind = 1;
        }
        free(split);
        av_packet_unref(packet);
        if (kind == 2) break;
    }
    free(mapping);
    av_packet_free(&packet);
    // Dolby Vision has an RPU in every frame: a profile 7 stream whose first frames, all read, have none is a base
    // layer whose RPUs were stripped with its enhancement layer, and only HDR10 (a remux that kept the old record).
    if (layer == base && seen > 0 && parsed == seen && rpus == 0) { input->doviAbsent = base; return; }
    // A separate layer is Dolby Vision 7 whatever its RPUs said; one inside the base layer counts once one was read.
    if (kind == 0 && layer == base) return;
    input->doviLayerStream = base;
    input->doviLayer = kind;
    input->doviSeparate = layer != base;
}

/// A picture whose container doesn't say how its colours are coded (an x265 encode in MKV, often) says it in
/// its frames: whether it is HDR10 or HLG must be known before the plan is made. A full-range HEVC picture with
/// no Dolby Vision configuration is read too, whatever transfer the container names: a remux that dropped the
/// configuration may have tagged profile 5's IPT picture PQ and BT.2020 instead, and only its first frame's
/// metadata tells it from HDR10 (`restore_dolby_vision`). A limited-range picture is an HDR10 base, never
/// profile 5, so it isn't decoded for this.
static void probe_colors(AVFormatContext *format) {
    for (unsigned index = 0; index < format->nb_streams; index++) {
        AVCodecParameters *par = format->streams[index]->codecpar;
        if (par->codec_type == AVMEDIA_TYPE_VIDEO) restore_dolby_vision(format->streams[index], NULL);
        int unnamed = par->color_trc == AVCOL_TRC_UNSPECIFIED;
        int bareVision = par->codec_id == AV_CODEC_ID_HEVC && par->color_range != AVCOL_RANGE_MPEG &&
                         !av_packet_side_data_get(par->coded_side_data, par->nb_coded_side_data, AV_PKT_DATA_DOVI_CONF);
        if (par->codec_type != AVMEDIA_TYPE_VIDEO || (!unnamed && !bareVision)) continue;
        if (par->codec_id != AV_CODEC_ID_HEVC && par->codec_id != AV_CODEC_ID_H264 && par->codec_id != AV_CODEC_ID_AV1) return;
        const AVCodec *codec = avcodec_find_decoder(par->codec_id);
        AVCodecContext *decoder = codec ? avcodec_alloc_context3(codec) : NULL;
        AVPacket *packet = av_packet_alloc();
        AVFrame *frame = av_frame_alloc();
        if (decoder && packet && frame && avcodec_parameters_to_context(decoder, par) >= 0 && avcodec_open2(decoder, codec, NULL) >= 0) {
            for (int count = 0; count < 300 && av_read_frame(format, packet) >= 0; count++) {
                int sent = packet->stream_index == (int)index ? avcodec_send_packet(decoder, packet) : 0;
                av_packet_unref(packet);
                if (sent < 0 && sent != AVERROR(EAGAIN)) break;
                if (avcodec_receive_frame(decoder, frame) < 0) continue;
                if (unnamed) {
                    par->color_trc = frame->color_trc; par->color_primaries = frame->color_primaries;
                    par->color_space = frame->colorspace;
                }
                restore_dolby_vision(format->streams[index], frame);
                break;
            }
        }
        av_frame_free(&frame); av_packet_free(&packet); avcodec_free_context(&decoder);
        return;
    }
}

/// A Matroska file written as a stream (a recording, FFmpeg's `-live`, a pipe) has no Duration, and one FFmpeg wrote
/// from a clock that doesn't start at zero gives the time it ends there instead of its length. The packets at the
/// end of the file say how long it is: a few MB of it are read, more only when no cluster starts in them.
static void probe_end(TVMInput *input) {
    AVFormatContext *format = input->format;
    int64_t start = format->start_time == AV_NOPTS_VALUE ? 0 : format->start_time;
    int unknown = format->duration == AV_NOPTS_VALUE || format->duration <= 0;
    if (input->size <= 0 || strncmp(format->iformat->name, "matroska", 8) || (!unknown && start <= 500000)) return;
    AVPacket *packet = av_packet_alloc();
    if (!packet) return;
    int64_t end = AV_NOPTS_VALUE;
    for (int64_t window = 4 << 20; end == AV_NOPTS_VALUE; window *= 4) {
        if (av_seek_frame(format, -1, FFMAX(input->size - window, 0), AVSEEK_FLAG_BYTE) < 0) break;
        for (int count = 0; count < 200000 && av_read_frame(format, packet) >= 0; count++) {
            const AVStream *st = format->streams[packet->stream_index];
            int64_t time = packet->pts != AV_NOPTS_VALUE ? packet->pts : packet->dts;
            if (time != AV_NOPTS_VALUE) {
                int64_t at = av_rescale_q(time + FFMAX(packet->duration, 0), st->time_base, AV_TIME_BASE_Q);
                if (end == AV_NOPTS_VALUE || at > end) end = at;
            }
            av_packet_unref(packet);
        }
        if (window >= input->size || window >= (256 << 20)) break;
    }
    av_packet_free(&packet);
    av_seek_frame(format, -1, 0, AVSEEK_FLAG_BYTE);
    if (end == AV_NOPTS_VALUE || end <= start) return;
    // A Duration that is the end time runs past the last packet by the start; one that is the length doesn't.
    if (unknown || (start + format->duration > end + 2000000 && llabs(format->duration - end) < 2000000)) format->duration = end - start;
}

/// x264's intra refresh has no keyframe after the first: what it marks as keyframes are recovery points, where
/// AVPlayer can't start decoding, so a segment that starts there shows no picture. x264 writes its settings into
/// the first picture. Reads the first packets, and the caller goes back to the start; -2 when it read none.
static int probe_intra_refresh(AVFormatContext *format) {
    int video = -1;
    for (unsigned index = 0; index < format->nb_streams && video < 0; index++) {
        const AVStream *st = format->streams[index];
        if (st->codecpar->codec_type == AVMEDIA_TYPE_VIDEO && !(st->disposition & AV_DISPOSITION_ATTACHED_PIC)) video = (int)index;
    }
    if (video < 0 || format->streams[video]->codecpar->codec_id != AV_CODEC_ID_H264) return -2;
    AVPacket *packet = av_packet_alloc();
    int found = -1;
    for (int count = 0; packet && count < 64 && av_read_frame(format, packet) >= 0; count++) {
        int first = packet->stream_index == video;
        if (first && packet->data && memmem(packet->data, packet->size, "intra_refresh=1", 15)) found = video;
        av_packet_unref(packet);
        if (first) break;
    }
    av_packet_free(&packet);
    return found;
}

/// `prepare`: probe the colours and go back to the first keyframe, as playing needs. Without it the reader stays
/// at the start of the file, with what finding the streams read still to come.
/// ByteVC2 (#957), which Hongguo sends some episodes in, is VVC under an MP4 sample entry FFmpeg doesn't know (`bvc2`,
/// with a `bv2C` box of ByteDance's own instead of vvcC). Its samples are VVC NAL units with 4-byte lengths, and every
/// keyframe carries the parameter sets. Named VVC, with a vvcC that says just that (4-byte lengths, no profile record,
/// no parameter sets), FFmpeg's own VVC decoder decodes it.
static void name_bytevc2(AVFormatContext *format) {
    for (unsigned i = 0; i < format->nb_streams; i++) {
        AVCodecParameters *par = format->streams[i]->codecpar;
        if (par->codec_type != AVMEDIA_TYPE_VIDEO || par->codec_id != AV_CODEC_ID_NONE || par->codec_tag != MKTAG('b', 'v', 'c', '2'))
            continue;
        uint8_t *record = av_mallocz(2 + AV_INPUT_BUFFER_PADDING_SIZE);
        if (!record) continue;
        record[0] = 0xfe; // reserved bits, lengthSizeMinusOne 3, ptl_present_flag 0; then num_of_arrays 0
        av_freep(&par->extradata);
        par->extradata = record;
        par->extradata_size = 2;
        par->codec_id = AV_CODEC_ID_VVC;
    }
}

/// Back to the first packet. MPEG-TS and MPEG-PS have no index: FFmpeg finds a time by the decode times of whatever
/// packets it meets, keyframes or not, so a seek to the start time (the sound's first, later than the picture's first
/// decode times when it reorders) landed on the second picture of an HLS segment, after its keyframe. Every packet
/// until the next keyframe was dropped, and the picture stood still for most of each segment while the sound played
/// on (#3198, #4108). Their first byte is where they begin; others go back by time, which also reads Matroska's Cues.
static void rewind_input(AVFormatContext *format, int64_t first) {
    const char *name = format->iformat->name;
    if (!strcmp(name, "mpegts") || !strcmp(name, "mpeg")) {
        if (av_seek_frame(format, -1, 0, AVSEEK_FLAG_BYTE) >= 0) return;
    }
    av_seek_frame(format, -1, first, AVSEEK_FLAG_BACKWARD);
}

static TVMInput *open_input(void *context, TVMReadFunction read, TVMInterruptFunction interrupted, int64_t size, int prepare,
                            int fullProbe, char *error, int errorSize) {
    TVMInput *input = av_mallocz(sizeof(TVMInput));
    if (!input) { fail(error, errorSize, AVERROR(ENOMEM), "open"); return NULL; }
    input->context = context; input->read = read; input->interrupted = interrupted; input->size = size;
    input->descriptor = -1;
    input->intraRefresh = -1;
    input->doviLayerStream = -1;
    input->doviAbsent = -1;
    const int bufferSize = 256 << 10;
    uint8_t *buffer = av_malloc(bufferSize);
    input->io = buffer ? avio_alloc_context(buffer, bufferSize, 0, input, input_read, NULL, size >= 0 ? input_seek : NULL) : NULL;
    if (!input->io) { av_free(buffer); av_free(input); fail(error, errorSize, AVERROR(ENOMEM), "open"); return NULL; }
    input->io->seekable = size >= 0 ? AVIO_SEEKABLE_NORMAL : 0;
    AVFormatContext *format = avformat_alloc_context();
    if (!format) { tvm_close(input); fail(error, errorSize, AVERROR(ENOMEM), "open"); return NULL; }
    format->pb = input->io;
    // GENPTS: AVI and FLV store decode times only; the MP4 muxer needs presentation times as well.
    format->flags |= AVFMT_FLAG_CUSTOM_IO | AVFMT_FLAG_GENPTS;
    format->interrupt_callback.callback = input_interrupt;
    format->interrupt_callback.opaque = input;
    if (fullProbe && size > 0) {
        // The whole segment is already in memory: let FFmpeg scan past 4 MiB / 2 s if a track's first packet sits late
        // in a high-bitrate segment (`avformat_find_stream_info` still stops as soon as every stream is known).
        format->probesize = size > (4 << 20) ? size : (4 << 20);
        format->max_analyze_duration = 0;
    } else {
        // Enough to learn every stream's parameters without reading far into a remote file.
        format->probesize = 4 << 20;
        format->max_analyze_duration = 2 * AV_TIME_BASE;
    }
    int status = avformat_open_input(&format, NULL, NULL, NULL);
    if (status < 0) { tvm_close(input); fail(error, errorSize, status, "open"); return NULL; }
    input->format = format;
    name_bytevc2(format);
    status = avformat_find_stream_info(format, NULL);
    if (status < 0) { tvm_close(input); fail(error, errorSize, status, "stream info"); return NULL; }
    if (!prepare) return input;
    for (unsigned index = 0; index < format->nb_streams && index < 64; index++) {
        const AVCodecParameters *par = format->streams[index]->codecpar;
        if (av_packet_side_data_get(par->coded_side_data, par->nb_coded_side_data, AV_PKT_DATA_DOVI_CONF))
            input->doviDeclared |= 1ULL << index;
    }
    if (size >= 0) probe_colors(format);
    // Any of its packets tells (the first read, or one after those `probe_colors` decoded); the rewind below follows.
    if (size >= 0) probe_dovi_layer(input);
    if (size >= 0) probe_end(input);
    // Matroska reads its Cues (the keyframe index) at the first seek; back to the start does it now.
    int64_t first = format->start_time == AV_NOPTS_VALUE ? 0 : format->start_time;
    if (size >= 0) rewind_input(format, first);
    int intraRefresh = size >= 0 ? probe_intra_refresh(format) : -2;
    if (intraRefresh != -2) {
        input->intraRefresh = intraRefresh;
        rewind_input(format, first);
    }
    return input;
}

TVMInput *tvm_open(void *context, TVMReadFunction read, TVMInterruptFunction interrupted, int64_t size,
                   char *error, int errorSize) {
    return open_input(context, read, interrupted, size, 1, 0, error, errorSize);
}

TVMInput *tvm_open_segment(void *context, TVMReadFunction read, TVMInterruptFunction interrupted, int64_t size,
                           char *error, int errorSize) {
    return open_input(context, read, interrupted, size, 1, 1, error, errorSize);
}

void tvm_close(TVMInput *input) {
    if (!input) return;
    if (input->format) avformat_close_input(&input->format);
    if (input->io) { av_freep(&input->io->buffer); avio_context_free(&input->io); }
    if (input->descriptor >= 0) close(input->descriptor);
    av_free(input);
}

const char *tvm_format(const TVMInput *input) { return input->format->iformat->name; }

int64_t tvm_duration(const TVMInput *input) {
    return input->format->duration == AV_NOPTS_VALUE ? -1 : input->format->duration;
}

int64_t tvm_start_time(const TVMInput *input) {
    return input->format->start_time == AV_NOPTS_VALUE ? 0 : input->format->start_time;
}

int tvm_has_start_time(const TVMInput *input) { return input->format->start_time != AV_NOPTS_VALUE; }

int tvm_stream_count(const TVMInput *input) { return (int)input->format->nb_streams; }

static int64_t microseconds(int64_t value, AVRational base) {
    return value == AV_NOPTS_VALUE ? -1 : av_rescale_q(value, base, AV_TIME_BASE_Q);
}

int tvm_stream(const TVMInput *input, int index, TVMStream *out) {
    if (index < 0 || index >= (int)input->format->nb_streams) return -1;
    const AVStream *st = input->format->streams[index];
    const AVCodecParameters *par = st->codecpar;
    memset(out, 0, sizeof *out);
    switch (par->codec_type) {
    case AVMEDIA_TYPE_VIDEO: out->kind = st->disposition & AV_DISPOSITION_ATTACHED_PIC ? TVMKindOther : TVMKindVideo; break;
    case AVMEDIA_TYPE_AUDIO: out->kind = TVMKindAudio; break;
    case AVMEDIA_TYPE_SUBTITLE: out->kind = TVMKindSubtitle; break;
    default: out->kind = TVMKindOther; break;
    }
    snprintf(out->codec, sizeof out->codec, "%s", avcodec_get_name(par->codec_id));
    out->profile = par->profile; out->level = par->level;
    out->width = par->width; out->height = par->height;
    if (par->codec_type == AVMEDIA_TYPE_VIDEO) {
        const AVPixFmtDescriptor *pixels = av_pix_fmt_desc_get(par->format);
        if (pixels) {
            out->bitDepth = pixels->comp[0].depth;
            if (pixels->nb_components >= 3)
                out->chroma = pixels->log2_chroma_w == 1 ? (pixels->log2_chroma_h == 1 ? 420 : 422) : (pixels->log2_chroma_h == 0 ? 444 : 0);
        } else out->bitDepth = par->bits_per_raw_sample;
        AVRational rate = st->avg_frame_rate.num && st->avg_frame_rate.den ? st->avg_frame_rate : st->r_frame_rate;
        out->frameRate = rate.num && rate.den ? av_q2d(rate) : 0;
        AVRational aspect = par->sample_aspect_ratio.num ? par->sample_aspect_ratio : st->sample_aspect_ratio;
        out->sampleAspectNum = aspect.num; out->sampleAspectDen = aspect.den;
        out->colorTransfer = par->color_trc; out->colorPrimaries = par->color_primaries;
        out->intraRefresh = input->intraRefresh == index;
        out->interlaced = par->field_order != AV_FIELD_UNKNOWN && par->field_order != AV_FIELD_PROGRESSIVE;
    }
    out->doviProfile = out->doviLevel = out->doviCompatibility = -1;
    const AVPacketSideData *dovi = av_packet_side_data_get(par->coded_side_data, par->nb_coded_side_data, AV_PKT_DATA_DOVI_CONF);
    if (dovi && dovi->size >= sizeof(AVDOVIDecoderConfigurationRecord)) {
        const AVDOVIDecoderConfigurationRecord *record = (const AVDOVIDecoderConfigurationRecord *)dovi->data;
        out->doviProfile = record->dv_profile; out->doviLevel = record->dv_level;
        out->doviCompatibility = record->dv_bl_signal_compatibility_id;
    }
    out->doviUndeclared = out->doviProfile > 0 && index < 64 && !(input->doviDeclared >> index & 1);
    if (input->doviAbsent == index) out->doviProfile = out->doviLevel = out->doviCompatibility = -1;
    out->doviEnhancement = input->doviLayerStream == index ? input->doviLayer : 0;
    out->doviSeparateLayer = input->doviLayerStream == index && input->doviSeparate;
    out->sampleRate = par->sample_rate;
    out->channels = par->ch_layout.nb_channels;
    out->bitRate = par->bit_rate;
    out->startTime = microseconds(st->start_time, st->time_base);
    out->duration = microseconds(st->duration, st->time_base);
    const AVDictionaryEntry *language = av_dict_get(st->metadata, "language", NULL, 0);
    if (language) snprintf(out->language, sizeof out->language, "%s", language->value);
    const AVDictionaryEntry *title = av_dict_get(st->metadata, "title", NULL, 0);
    if (title) snprintf(out->title, sizeof out->title, "%s", title->value);
    out->isDefault = (st->disposition & AV_DISPOSITION_DEFAULT) != 0;
    out->isForced = (st->disposition & AV_DISPOSITION_FORCED) != 0;
    const AVCodecDescriptor *descriptor = avcodec_descriptor_get(par->codec_id);
    out->isText = descriptor && (descriptor->props & AV_CODEC_PROP_TEXT_SUB);
    out->id = st->id;
    out->extradata = par->extradata;
    out->extradataSize = par->extradata_size;
    return 0;
}

int tvm_stream_tag(const TVMInput *input, int index, const char *key, char *out, int size) {
    if (index < 0 || index >= (int)input->format->nb_streams || !key) return -1;
    const AVDictionaryEntry *entry = av_dict_get(input->format->streams[index]->metadata, key, NULL, 0);
    if (!entry) return -1;
    if (out && size > 0) snprintf(out, size, "%s", entry->value);
    return (int)strlen(entry->value);
}

int tvm_keyframes(const TVMInput *input, int index, int64_t *times, int capacity) {
    if (index < 0 || index >= (int)input->format->nb_streams) return 0;
    AVStream *st = input->format->streams[index];
    int entries = avformat_index_get_entries_count(st), count = 0;
    int64_t last = INT64_MIN;
    for (int i = 0; i < entries; i++) {
        const AVIndexEntry *entry = avformat_index_get_entry(st, i);
        if (!entry || !(entry->flags & AVINDEX_KEYFRAME) || entry->timestamp == AV_NOPTS_VALUE) continue;
        int64_t time = av_rescale_q(entry->timestamp, st->time_base, AV_TIME_BASE_Q);
        if (time <= last) continue;
        if (count < capacity) times[count] = time;
        count++;
        last = time;
    }
    return count;
}

// MARK: - Cursor

typedef struct Track {
    struct TVMCursor *owner;
    int index;
    TVMTrack spec;
    AVStream *in;
    enum AVMediaType type;
    /// Output clock: 90 kHz for video, the sample rate for audio.
    AVRational outBase;
    int64_t outOffset;
    AVCodecContext *decoder, *encoder;
    SwrContext *resampler;
    AVChannelLayout resamplerLayout;
    int resamplerFormat, resamplerRate;
    /// More channels go in than the encoder takes: the resampler mixes in floating point, `soften` makes it 16-bit.
    int folding;
    AVAudioFifo *fifo;
    struct SwsContext *scaler;
    AVFrame *scaled;
    /// A deinterlaced copy of a decoded frame (the decoder's own isn't ours to change).
    AVFrame *woven;
    /// Tone mapping at a smaller size: the picture is shrunk first, in its own colors, which costs far less.
    struct SwsContext *shrinker;
    AVFrame *shrunk;
    /// Tone mapping on the media engine: VideoToolbox decodes, a pixel transfer shrinks and maps the picture, and
    /// the encoder takes it from a VideoToolbox frame pool, with no copy through memory.
    AVBufferRef *hwDevice, *hwFrames;
    VTPixelTransferSessionRef transfer;
    AVFrame *uploaded, *downloaded;
    /// The picture shrunk in its own colors before the tone mapping, which costs by the pixel: 4K mapped at once ran
    /// at ~15 ms a frame on an A15, too slow for 50 fps.
    VTPixelTransferSessionRef shrink;
    CVPixelBufferPoolRef shrinkPool;
    /// Dolby Vision 5: its stream's configuration says profile 5. Such a picture is reshaped on the GPU into BT.2020 PQ
    /// at the encoder's size (`tvm_compose`, from `composedPool`), then mapped to SDR like HDR10 (`map_picture`).
    int profile5;
    TVMComposer *composer;
    CVPixelBufferPoolRef composedPool;
    /// A tone-mapped picture over 30 fps that converts slower than it plays is made at half its rate (every other
    /// frame) from the next segment on (`TVMInput.halveVideo`): the SDR stand-in only has to keep up.
    int halve, parity;
    /// Tone mapping on worker threads while the next pictures decode (`Mapper`).
    struct Mapper *mapper;
    /// Audio: the next sample's time (output clock, before the offset); AV_NOPTS_VALUE after a reset.
    int64_t nextSample;
    /// Audio conversion just restarted: the encoder's priming before the segment's start is dropped.
    int fresh;
    /// Converted audio: the encoder has given every packet that starts before the segment's end. Until then the
    /// sound past the end is converted too, so that what the encoder still holds isn't lost to a jump (#4332).
    int reached;
    /// Converted audio encoded past the segment's end: the next segment's first packets, if it goes straight on.
    AVPacket **carried;
    int carriedCount, carriedCapacity;
    /// Video conversion: the next frame starts the segment, as a keyframe.
    int firstFrame;
    int64_t lastFramePts;
    /// Decoded video frames at or past the segment's end, for the segment after it.
    AVFrame **held;
    int heldCount, heldCapacity;
    AVFormatContext *mux;
    /// The writer's output passes through a filter of top-level boxes: an initialization segment keeps only
    /// ftyp and moov, a media segment everything else.
    int keepHeader, boxFill, boxPasses;
    uint8_t box[16];
    uint64_t boxLeft;
    /// The muxer needs a packet before its moov (AC-3 and E-AC-3 read their configuration from one): the
    /// track's first packet, kept for its initialization segment.
    int delayed;
    AVPacket *sample;
    int64_t fragmentStart, lastDts;
    /// The packet written last, held back until the next one gives its exact duration (container durations
    /// are often rounded, and the muxer takes a fragment's end from them).
    AVPacket *waiting;
    /// Copied video's decode times, rebuilt from presentation times (Matroska stores only those): the
    /// smallest of the last `reorder` + 1, in a sorted window. Each segment starts it afresh.
    int64_t window[17];
    int windowCount, reorder, decoded;
    int64_t frameDuration;
    int started, ended;
    /// Where a converted video segment's time went (microseconds), for the log.
    int64_t usDecode, usMap, usEncode;
    int frames, hwDecoded, reshaped;
} Track;

struct TVMCursor {
    TVMInput *input;
    Track *tracks;
    int count;
    int *trackOf;
    int videoStream;
    int64_t offset;
    /// Where a segment begins that just goes on reading; INT64_MIN when the reader must seek first.
    int64_t nextStart;
    int untouched, eof;
    AVPacket **pending;
    int pendingHead, pendingCount, pendingCapacity;
    AVPacket *packet, *encoded;
    AVFrame *frame;
    int64_t start, end, readPosition;
    int64_t audioNotBefore;
    const uint8_t *active;
    void *context;
    TVMWriteFunction write;
    TVMCueFunction cue;
    int64_t usRead;
};

static int header_box(const uint8_t *type) { return !memcmp(type, "ftyp", 4) || !memcmp(type, "moov", 4); }

static int sink_write(void *opaque, const uint8_t *bytes, int size) {
    Track *track = opaque;
    TVMCursor *cursor = track->owner;
    int total = size;
    while (size > 0) {
        if (!track->boxLeft) {
            // A box header: its size, its type, and a 64-bit size when the first one says 1.
            int need = track->boxFill >= 8 && track->box[0] == 0 && track->box[1] == 0 && track->box[2] == 0 && track->box[3] == 1 ? 16 : 8;
            int take = FFMIN(need - track->boxFill, size);
            memcpy(track->box + track->boxFill, bytes, take);
            track->boxFill += take; bytes += take; size -= take;
            if (track->boxFill < need) continue;
            if (need == 8 && track->box[0] == 0 && track->box[1] == 0 && track->box[2] == 0 && track->box[3] == 1) continue;
            uint64_t length = need == 16 ? AV_RB64(track->box + 8) : AV_RB32(track->box);
            track->boxPasses = header_box(track->box + 4) == track->keepHeader;
            if (track->boxPasses && cursor->write) cursor->write(cursor->context, track->index, track->box, need);
            track->boxLeft = length == 0 ? UINT64_MAX : (length > (uint64_t)need ? length - need : 0);
            track->boxFill = 0;
            continue;
        }
        int take = (int)FFMIN((uint64_t)size, track->boxLeft);
        if (track->boxPasses && cursor->write) cursor->write(cursor->context, track->index, bytes, take);
        if (track->boxLeft != UINT64_MAX) track->boxLeft -= take;
        bytes += take; size -= take;
    }
    return total;
}

// MARK: Dolby Vision 7

/// A copied Dolby Vision 7 stream's description as profile 8.1 (`TVMDolbyVisionP81`): its configuration names 8.1 (an
/// HDR10 base, no enhancement layer), and an hvcC record loses any arrays of Dolby's own NAL units (62, 63), where the
/// enhancement layer's parameter sets may be.
static void describe_p81(AVCodecParameters *par) {
    const AVPacketSideData *conf = av_packet_side_data_get(par->coded_side_data, par->nb_coded_side_data, AV_PKT_DATA_DOVI_CONF);
    if (conf && conf->size >= sizeof(AVDOVIDecoderConfigurationRecord)) {
        AVDOVIDecoderConfigurationRecord *record = (AVDOVIDecoderConfigurationRecord *)conf->data;
        record->dv_profile = 8;
        record->dv_bl_signal_compatibility_id = 1;
        record->rpu_present_flag = record->bl_present_flag = 1;
        record->el_present_flag = 0;
    }
    uint8_t *data = par->extradata;
    int size = par->extradata_size, at = 23;
    if (par->codec_id != AV_CODEC_ID_HEVC || size < 23 || data[0] != 1) return;
    for (int array = 0; array < data[22]; array++) {
        if (at + 3 > size) return;
        int count = AV_RB16(data + at + 1);
        at += 3;
        for (int i = 0; i < count; i++) {
            if (at + 2 > size) return;
            at += 2 + AV_RB16(data + at);
            if (at > size) return;
        }
    }
    int keep = 23, arrays = 0;
    at = 23;
    for (int array = 0, total = data[22]; array < total; array++) {
        int start = at, type = data[at] & 0x3f, count = AV_RB16(data + at + 1);
        at += 3;
        for (int i = 0; i < count; i++) at += 2 + AV_RB16(data + at);
        if (type == 62 || type == 63) continue;
        memmove(data + keep, data + start, at - start);
        keep += at - start;
        arrays++;
    }
    data[22] = arrays;
    memset(data + keep, 0, size - keep);
    par->extradata_size = keep;
}

/// A copied Dolby Vision 7 packet as 8.1 (`tvm_dovi_unit_p81`). One that can't be read is left as it is.
static int packet_p81(AVPacket *packet, const AVCodecParameters *par) {
    if (!packet->data || packet->size <= 0) return 0;
    const int lengthSize = par->extradata_size >= 23 && par->extradata[0] == 1 ? (par->extradata[21] & 3) + 1 : 0;
    size_t capacity = (size_t)packet->size + 1024;
    for (int attempt = 0; attempt < 2; attempt++, capacity = (size_t)packet->size * 3 + 1024) {
        AVBufferRef *buffer = av_buffer_alloc(capacity + AV_INPUT_BUFFER_PADDING_SIZE);
        if (!buffer) return AVERROR(ENOMEM);
        long size = tvm_dovi_unit_p81(packet->data, packet->size, lengthSize, buffer->data, capacity);
        if (size < 0 || size > INT_MAX) { av_buffer_unref(&buffer); if (size == -2) continue; return 0; }
        memset(buffer->data + size, 0, AV_INPUT_BUFFER_PADDING_SIZE);
        av_buffer_unref(&packet->buf);
        packet->buf = buffer;
        packet->data = buffer->data;
        packet->size = (int)size;
        return 0;
    }
    return 0;
}

static void free_mux(AVFormatContext **mux) {
    if (!*mux) return;
    if ((*mux)->pb) { av_freep(&(*mux)->pb->buffer); avio_context_free(&(*mux)->pb); }
    avformat_free_context(*mux);
    *mux = NULL;
}

/// A fragmented-MP4 writer for one track. Every segment's writer starts with the same ftyp and moov; only the
/// initialization segment keeps them. frag_discont makes each fragment's decode time the packet's own.
static int open_mux(Track *track, AVCodecContext *encoder, int keepHeader) {
    int delayed = track->delayed && !encoder;
    AVFormatContext *mux = NULL;
    int status = avformat_alloc_output_context2(&mux, NULL, "mp4", NULL);
    if (status < 0) return status;
    AVStream *st = avformat_new_stream(mux, NULL);
    if (!st) { free_mux(&mux); return AVERROR(ENOMEM); }
    status = encoder ? avcodec_parameters_from_context(st->codecpar, encoder) : avcodec_parameters_copy(st->codecpar, track->in->codecpar);
    if (status < 0) { free_mux(&mux); return status; }
    st->codecpar->codec_tag = 0;
    if (st->codecpar->codec_id == AV_CODEC_ID_HEVC)
        st->codecpar->codec_tag = track->spec.dolbyVision == TVMDolbyVisionDVH1 ? MKTAG('d', 'v', 'h', '1') : MKTAG('h', 'v', 'c', '1');
    if (encoder || track->spec.dolbyVision == TVMDolbyVisionDrop)
        av_packet_side_data_remove(st->codecpar->coded_side_data, &st->codecpar->nb_coded_side_data, AV_PKT_DATA_DOVI_CONF);
    else if (track->spec.dolbyVision == TVMDolbyVisionP81) describe_p81(st->codecpar);
    st->time_base = track->outBase;
    if (track->type == AVMEDIA_TYPE_AUDIO && !st->codecpar->frame_size) {
        switch (st->codecpar->codec_id) {
        case AV_CODEC_ID_AAC: st->codecpar->frame_size = 1024; break;
        case AV_CODEC_ID_AC3: case AV_CODEC_ID_EAC3: st->codecpar->frame_size = 1536; break;
        case AV_CODEC_ID_MP3: st->codecpar->frame_size = 1152; break;
        default: break;
        }
    }
    if (track->type == AVMEDIA_TYPE_VIDEO) {
        st->avg_frame_rate = track->in->avg_frame_rate;
        if (!st->codecpar->sample_aspect_ratio.num) st->codecpar->sample_aspect_ratio = track->in->sample_aspect_ratio;
    }
    const int bufferSize = 64 << 10;
    uint8_t *buffer = av_malloc(bufferSize);
    mux->pb = buffer ? avio_alloc_context(buffer, bufferSize, 1, track, NULL, sink_write, NULL) : NULL;
    if (!mux->pb) { av_free(buffer); free_mux(&mux); return AVERROR(ENOMEM); }
    // Dolby Vision's dvcC box is "unofficial" to FFmpeg; Apple players read it.
    mux->strict_std_compliance = FF_COMPLIANCE_UNOFFICIAL;
    mux->avoid_negative_ts = AVFMT_AVOID_NEG_TS_DISABLED;
    AVDictionary *options = NULL;
    av_dict_set(&options, "movflags", delayed ? "frag_custom+delay_moov+default_base_moof+frag_discont+skip_trailer"
                                               : "frag_custom+empty_moov+default_base_moof+frag_discont+skip_trailer", 0);
    av_dict_set(&options, "use_editlist", "0", 0);
    track->keepHeader = keepHeader;
    track->boxFill = 0; track->boxLeft = 0; track->boxPasses = 0;
    status = avformat_write_header(mux, &options);
    av_dict_free(&options);
    if (status >= 0) avio_flush(mux->pb);
    if (status < 0) { free_mux(&mux); return status; }
    track->mux = mux;
    track->fragmentStart = track->lastDts = AV_NOPTS_VALUE;
    if (track->waiting) av_packet_unref(track->waiting);
    return 0;
}

static int emit(Track *track) {
    AVPacket *packet = track->waiting;
    if (!packet || !packet->data) return 0;
    if (track->fragmentStart == AV_NOPTS_VALUE) track->fragmentStart = packet->dts;
    else if (av_rescale_q(packet->dts - track->fragmentStart, track->outBase, AV_TIME_BASE_Q) >= FRAGMENT) {
        int status = av_write_frame(track->mux, NULL);
        if (status < 0) { av_packet_unref(packet); return status; }
        avio_flush(track->mux->pb);
        track->fragmentStart = packet->dts;
    }
    int status = av_write_frame(track->mux, packet);
    av_packet_unref(packet);
    return status;
}

static int close_mux(Track *track) {
    if (!track->mux) return 0;
    int status = emit(track);
    if (status >= 0) status = av_write_frame(track->mux, NULL);
    if (status >= 0) status = av_write_trailer(track->mux);
    avio_flush(track->mux->pb);
    free_mux(&track->mux);
    return status < 0 ? status : 0;
}

/// Writes a packet already on the output clock (before the offset), in fragments of about a second.
static int write_out(Track *track, AVPacket *packet) {
    if (!track->mux) return 0;
    // A converted audio encoder can emit priming packets earlier than the common recovery boundary.
    if (track->type == AVMEDIA_TYPE_AUDIO && track->owner->audioNotBefore != INT64_MIN && packet->pts != AV_NOPTS_VALUE &&
        packet->pts < av_rescale_q(track->owner->audioNotBefore, AV_TIME_BASE_Q, track->outBase)) return 0;
    if (packet->pts != AV_NOPTS_VALUE) packet->pts += track->outOffset;
    if (packet->dts != AV_NOPTS_VALUE) packet->dts += track->outOffset;
    if (packet->dts == AV_NOPTS_VALUE) packet->dts = packet->pts;
    if (packet->pts == AV_NOPTS_VALUE) packet->pts = packet->dts;
    if (packet->dts == AV_NOPTS_VALUE) return 0;
    if (track->lastDts != AV_NOPTS_VALUE && packet->dts <= track->lastDts) packet->dts = track->lastDts + 1;
    if (packet->pts < packet->dts) packet->pts = packet->dts;
    track->lastDts = packet->dts;
    packet->stream_index = 0;
    if (track->type == AVMEDIA_TYPE_VIDEO && track->spec.mode == TVMModeCopy && track->spec.dolbyVision == TVMDolbyVisionP81) {
        int status = packet_p81(packet, track->in->codecpar);
        if (status < 0) return status;
    }
    if (!track->waiting && !(track->waiting = av_packet_alloc())) return AVERROR(ENOMEM);
    if (track->waiting->data) track->waiting->duration = packet->dts - track->waiting->dts;
    int status = emit(track);
    if (status < 0) return status;
    return av_packet_ref(track->waiting, packet);
}

static AVBufferRef *hardware_device(Track *track) {
    if (!track->hwDevice) av_hwdevice_ctx_create(&track->hwDevice, AV_HWDEVICE_TYPE_VIDEOTOOLBOX, NULL, NULL, 0);
    return track->hwDevice;
}

static enum AVPixelFormat hardware_format(AVCodecContext *decoder, const enum AVPixelFormat *formats) {
    for (const enum AVPixelFormat *format = formats; *format != AV_PIX_FMT_NONE; format++)
        if (*format == AV_PIX_FMT_VIDEOTOOLBOX) return *format;
    return avcodec_default_get_format(decoder, formats);
}

/// The VideoToolbox frame pool the encoder takes tone-mapped pictures from: 8-bit 4:2:0 at its size.
static int hardware_frames(Track *track, int width, int height) {
    if (track->hwFrames) return 0;
    if (!hardware_device(track)) return AVERROR(ENOSYS);
    AVBufferRef *frames = av_hwframe_ctx_alloc(track->hwDevice);
    if (!frames) return AVERROR(ENOMEM);
    AVHWFramesContext *context = (AVHWFramesContext *)frames->data;
    context->format = AV_PIX_FMT_VIDEOTOOLBOX;
    context->sw_format = AV_PIX_FMT_NV12;
    context->width = width;
    context->height = height;
    int status = av_hwframe_ctx_init(frames);
    if (status >= 0 && !(track->uploaded = av_frame_alloc())) status = AVERROR(ENOMEM);
    if (status < 0) { av_buffer_unref(&frames); return status; }
    track->hwFrames = frames;
    return 0;
}

static VTPixelTransferSessionRef tone_map_session(void) {
    VTPixelTransferSessionRef session = NULL;
    if (VTPixelTransferSessionCreate(kCFAllocatorDefault, &session) != noErr) return NULL;
    VTSessionSetProperty(session, kVTPixelTransferPropertyKey_DestinationColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2);
    VTSessionSetProperty(session, kVTPixelTransferPropertyKey_DestinationTransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2);
    VTSessionSetProperty(session, kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2);
    return session;
}

/// A pool of IOSurface pictures (which Metal also reads and writes) of this pixel format and size.
static CVPixelBufferPoolRef picture_pool(OSType format, size_t width, size_t height) {
    CVPixelBufferPoolRef pool = NULL;
    CFNumberRef w = CFNumberCreate(NULL, kCFNumberSInt64Type, &(int64_t){(int64_t)width});
    CFNumberRef h = CFNumberCreate(NULL, kCFNumberSInt64Type, &(int64_t){(int64_t)height});
    CFNumberRef f = CFNumberCreate(NULL, kCFNumberSInt32Type, &(int32_t){(int32_t)format});
    CFDictionaryRef surface = CFDictionaryCreate(NULL, NULL, NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    const void *keys[] = {kCVPixelBufferWidthKey, kCVPixelBufferHeightKey, kCVPixelBufferPixelFormatTypeKey, kCVPixelBufferIOSurfacePropertiesKey,
                          kCVPixelBufferMetalCompatibilityKey};
    const void *values[] = {w, h, f, surface, kCFBooleanTrue};
    CFDictionaryRef attributes = CFDictionaryCreate(NULL, keys, values, 5, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (CVPixelBufferPoolCreate(NULL, NULL, attributes, &pool) != kCVReturnSuccess) pool = NULL;
    CFRelease(attributes); CFRelease(surface); CFRelease(w); CFRelease(h); CFRelease(f);
    return pool;
}

/// A pool of pictures at the encoder's size in the source's own pixel format, for shrinking before the mapping.
static CVPixelBufferPoolRef shrink_pool(CVPixelBufferRef source, size_t width, size_t height) {
    return picture_pool(CVPixelBufferGetPixelFormatType(source), width, height);
}

// MARK: Dolby Vision 5

/// The frame's Dolby Vision 5 mapping (`TVMReshaping`), from the metadata FFmpeg's decoder read from its RPU, as
/// libplacebo takes it (pl_map_dovi_metadata and pl_shader_decode_color, LGPL-2.1). Returns 1 for a profile 5 picture
/// (its stream's configuration says so, or the RPU does: profile 0 metadata on a full-range picture), else 0.
static int dovi_mapping(const AVFrame *frame, int profile5, TVMReshaping *out) {
    const AVFrameSideData *data = frame ? av_frame_get_side_data(frame, AV_FRAME_DATA_DOVI_METADATA) : NULL;
    if (!data) return 0;
    const AVDOVIMetadata *metadata = (const AVDOVIMetadata *)data->data;
    const AVDOVIRpuDataHeader *header = av_dovi_get_header(metadata);
    if (!profile5 && (header->vdr_rpu_profile != 0 || !header->bl_video_full_range_flag)) return 0;
    if (!out) return 1;
    const AVDOVIDataMapping *mapping = av_dovi_get_mapping(metadata);
    const AVDOVIColorMetadata *color = av_dovi_get_color(metadata);
    memset(out, 0, sizeof *out);
    // Pivots are codes of the base layer; coefficients are fixed point.
    float sample = ldexpf(1, -header->bl_bit_depth), unit = ldexpf(1, -header->coef_log2_denom);
    for (int c = 0; c < 3; c++) {
        const AVDOVIReshapingCurve *curve = &mapping->curves[c];
        int pivots = FFMIN(curve->num_pivots, AV_DOVI_MAX_PIECES + 1);
        out->pieces[c] = pivots >= 2 ? pivots - 1 : 0;
        for (int i = 0; i < pivots; i++) out->pivots[c][i] = curve->pivots[i] * sample;
        for (int i = 0; i < out->pieces[c]; i++) {
            if (curve->mapping_idc[i] == AV_DOVI_MAPPING_MMR) {
                out->method[c][i] = 1;
                out->order[c][i] = FFMIN(FFMAX(curve->mmr_order[i], 1), 3);
                out->mmrConstant[c][i] = curve->mmr_constant[i] * unit;
                for (int j = 0; j < out->order[c][i]; j++)
                    for (int k = 0; k < 7; k++) out->mmr[c][i][j][k] = curve->mmr_coef[i][j][k] * unit;
            } else {
                for (int k = 0; k <= FFMIN(curve->poly_order[i], 2); k++) out->poly[c][i][k] = curve->poly_coef[i][k] * unit;
            }
        }
    }
    for (int i = 0; i < 3; i++) out->offset[i] = av_q2d(color->ycc_to_rgb_offset[i]);
    for (int i = 0; i < 9; i++) out->toLMS[i] = av_q2d(color->ycc_to_rgb_matrix[i]);
    // Dolby's LMS is BT.2020-referred Hunt-Pointer-Estevez LMS after the RPU's own matrix; this is its way back to RGB.
    static const double hpe[9] = {3.064396767855625, -2.165961226711146, 0.1015574148869036,
                                  -0.65613130540261551, 1.7855694129834121, -0.12943951030147041,
                                  0.017360633500538487, -0.047244531564539943, 1.0298894699757705};
    for (int i = 0; i < 3; i++) {
        for (int j = 0; j < 3; j++) {
            double sum = 0;
            for (int k = 0; k < 3; k++) sum += hpe[i * 3 + k] * av_q2d(color->rgb_to_lms_matrix[k * 3 + j]);
            out->toRGB[i * 3 + j] = (float)sum;
        }
    }
    return 1;
}

/// Tags a composed picture for VideoToolbox's tone mapping, which then maps it as it does HDR10. (It reads no
/// mastering display: a 4000-nit one made the same picture as none.)
static void tag_composed(CVPixelBufferRef buffer) {
    CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, kCVAttachmentMode_ShouldPropagate);
}

/// The first frame's mapping, for tests: decoded on the CPU from the start of the input.
int tvm_dovi_first(TVMInput *input, int index, TVMReshaping *out) {
    if (!input || index < 0 || index >= (int)input->format->nb_streams) return AVERROR(EINVAL);
    AVStream *st = input->format->streams[index];
    const AVCodec *codec = avcodec_find_decoder(st->codecpar->codec_id);
    AVCodecContext *decoder = codec ? avcodec_alloc_context3(codec) : NULL;
    AVPacket *packet = av_packet_alloc();
    AVFrame *frame = av_frame_alloc();
    const AVPacketSideData *conf = av_packet_side_data_get(st->codecpar->coded_side_data, st->codecpar->nb_coded_side_data, AV_PKT_DATA_DOVI_CONF);
    int profile5 = conf && ((const AVDOVIDecoderConfigurationRecord *)conf->data)->dv_profile == 5, found = AVERROR(ENOENT);
    av_seek_frame(input->format, -1, 0, AVSEEK_FLAG_BACKWARD);
    if (decoder && packet && frame && avcodec_parameters_to_context(decoder, st->codecpar) >= 0 && avcodec_open2(decoder, codec, NULL) >= 0) {
        for (int count = 0; count < 300 && found < 0 && av_read_frame(input->format, packet) >= 0; count++) {
            int sent = packet->stream_index == index ? avcodec_send_packet(decoder, packet) : 0;
            av_packet_unref(packet);
            if (sent < 0 && sent != AVERROR(EAGAIN)) break;
            while (found < 0 && avcodec_receive_frame(decoder, frame) >= 0) {
                if (dovi_mapping(frame, profile5, out)) found = 0;
                av_frame_unref(frame);
            }
        }
    }
    av_frame_free(&frame); av_packet_free(&packet); avcodec_free_context(&decoder);
    return found;
}

/// Shrinks `source` in its own colors when `pool` is given (no destination color keys), then maps it to SDR BT.709 at
/// the smaller size: the mapping costs by the pixel. A Dolby Vision 5 picture (`dovi`) is instead reshaped on the GPU
/// into BT.2020 PQ at the target's size, in a picture of `composed`, and mapped from there. The sessions and the
/// composer are made on first use.
static int map_picture(VTPixelTransferSessionRef *transfer, VTPixelTransferSessionRef *shrink, CVPixelBufferPoolRef pool,
                       TVMComposer **composer, CVPixelBufferPoolRef composed, const TVMReshaping *dovi,
                       CVPixelBufferRef source, CVPixelBufferRef target) {
    if (!*transfer && !(*transfer = tone_map_session())) return AVERROR_EXTERNAL;
    if (dovi) {
        CVPixelBufferRef picture = NULL;
        if (!composed || (!*composer && !(*composer = tvm_composer_create()))) return AVERROR(ENOSYS);
        if (CVPixelBufferPoolCreatePixelBuffer(NULL, composed, &picture) != kCVReturnSuccess) return AVERROR(ENOMEM);
        OSStatus result = -1;
        if (tvm_compose(*composer, dovi, source, picture) == 0) {
            tag_composed(picture);
            result = VTPixelTransferSessionTransferImage(*transfer, picture, target);
        }
        CVPixelBufferRelease(picture);
        if (result != noErr) av_log(NULL, AV_LOG_WARNING, "dolby vision mapping failed: %d\n", (int)result);
        return result == noErr ? 0 : AVERROR_EXTERNAL;
    }
    CVPixelBufferRef shrunk = NULL;
    if (pool && (CVPixelBufferGetWidth(source) != CVPixelBufferGetWidth(target) || CVPixelBufferGetHeight(source) != CVPixelBufferGetHeight(target))) {
        if (!*shrink && VTPixelTransferSessionCreate(kCFAllocatorDefault, shrink) != noErr) *shrink = NULL;
        if (*shrink && CVPixelBufferPoolCreatePixelBuffer(NULL, pool, &shrunk) == kCVReturnSuccess) {
            if (VTPixelTransferSessionTransferImage(*shrink, source, shrunk) == noErr) {
                CVBufferPropagateAttachments(source, shrunk);
                source = shrunk;
            } else { CVPixelBufferRelease(shrunk); shrunk = NULL; }
        }
    }
    OSStatus result = VTPixelTransferSessionTransferImage(*transfer, source, target);
    if (shrunk) CVPixelBufferRelease(shrunk);
    if (result != noErr) av_log(NULL, AV_LOG_WARNING, "pixel transfer failed: %d\n", (int)result);
    return result == noErr ? 0 : AVERROR_EXTERNAL;
}

// MARK: Tone mapping on worker threads

/// Decoding a 4K picture and mapping it to SDR take about as long each (~7 and ~11 ms on an A15); one after the other
/// they fell short of 60 fps. Workers map pictures while the reader decodes the next ones, and the encoder takes them
/// back in order.
#define MAP_DEPTH 4
#define MAP_WORKERS 2
enum { JOB_EMPTY, JOB_QUEUED, JOB_WORKING, JOB_DONE, JOB_FAILED };
typedef struct MapJob { AVFrame *source, *target; int state; } MapJob;
typedef struct Mapper Mapper;
typedef struct MapWorker { Mapper *mapper; int index; } MapWorker;
struct Mapper {
    pthread_mutex_t lock;
    pthread_cond_t changed;
    pthread_t threads[MAP_WORKERS];
    MapWorker workers[MAP_WORKERS];
    int running, stop;
    MapJob jobs[MAP_DEPTH];
    int head, count;
    CVPixelBufferPoolRef pool;
    /// Dolby Vision 5 (`Track.profile5`, or the frames' own metadata says so): pictures composed at the target's size.
    int profile5;
    CVPixelBufferPoolRef composed;
    /// Time the workers spent mapping this segment, microseconds.
    int64_t usBusy;
};

static void *map_worker(void *opaque) {
    Mapper *mapper = ((MapWorker *)opaque)->mapper;
    VTPixelTransferSessionRef transfer = NULL, shrink = NULL;
    TVMComposer *composer = NULL;
    TVMReshaping dovi;
    pthread_mutex_lock(&mapper->lock);
    for (;;) {
        MapJob *job = NULL;
        for (int i = 0; i < mapper->count && !job; i++) {
            MapJob *candidate = &mapper->jobs[(mapper->head + i) % MAP_DEPTH];
            if (candidate->state == JOB_QUEUED) job = candidate;
        }
        if (!job) {
            if (mapper->stop) break;
            pthread_cond_wait(&mapper->changed, &mapper->lock);
            continue;
        }
        job->state = JOB_WORKING;
        CVPixelBufferPoolRef pool = mapper->pool, composed = mapper->composed;
        int profile5 = mapper->profile5;
        pthread_mutex_unlock(&mapper->lock);
        int64_t began = av_gettime_relative();
        int reshaped = dovi_mapping(job->source, profile5, &dovi);
        int status = map_picture(&transfer, &shrink, pool, &composer, composed, reshaped ? &dovi : NULL,
                                 (CVPixelBufferRef)job->source->data[3], (CVPixelBufferRef)job->target->data[3]);
        int64_t spent = av_gettime_relative() - began;
        pthread_mutex_lock(&mapper->lock);
        job->state = status < 0 ? JOB_FAILED : JOB_DONE;
        mapper->usBusy += spent;
        pthread_cond_broadcast(&mapper->changed);
    }
    pthread_mutex_unlock(&mapper->lock);
    if (transfer) { VTPixelTransferSessionInvalidate(transfer); CFRelease(transfer); }
    if (shrink) { VTPixelTransferSessionInvalidate(shrink); CFRelease(shrink); }
    tvm_composer_free(composer);
    return NULL;
}

static Mapper *mapper_start(void) {
    Mapper *mapper = av_mallocz(sizeof(Mapper));
    if (!mapper) return NULL;
    pthread_mutex_init(&mapper->lock, NULL);
    pthread_cond_init(&mapper->changed, NULL);
    for (int i = 0; i < MAP_WORKERS; i++) {
        mapper->workers[i] = (MapWorker){mapper, i};
        if (pthread_create(&mapper->threads[i], NULL, map_worker, &mapper->workers[i]) != 0) break;
        mapper->running++;
    }
    return mapper;
}

/// Waits for the jobs being mapped and drops every job: the pictures they were for won't be encoded.
static void mapper_discard(Mapper *mapper) {
    if (!mapper) return;
    pthread_mutex_lock(&mapper->lock);
    for (;;) {
        int working = 0;
        for (int i = 0; i < MAP_DEPTH; i++) working |= mapper->jobs[i].state == JOB_WORKING;
        if (!working) break;
        pthread_cond_wait(&mapper->changed, &mapper->lock);
    }
    for (int i = 0; i < MAP_DEPTH; i++) {
        av_frame_free(&mapper->jobs[i].source);
        av_frame_free(&mapper->jobs[i].target);
        mapper->jobs[i].state = JOB_EMPTY;
    }
    mapper->head = mapper->count = 0;
    pthread_mutex_unlock(&mapper->lock);
}

static void mapper_free(Mapper **pointer) {
    Mapper *mapper = *pointer;
    if (!mapper) return;
    mapper_discard(mapper);
    pthread_mutex_lock(&mapper->lock);
    mapper->stop = 1;
    pthread_cond_broadcast(&mapper->changed);
    pthread_mutex_unlock(&mapper->lock);
    for (int i = 0; i < mapper->running; i++) pthread_join(mapper->threads[i], NULL);
    if (mapper->pool) CVPixelBufferPoolRelease(mapper->pool);
    if (mapper->composed) CVPixelBufferPoolRelease(mapper->composed);
    pthread_cond_destroy(&mapper->changed);
    pthread_mutex_destroy(&mapper->lock);
    av_freep(pointer);
}

/// Shrinks a decoded HDR picture and maps it to SDR BT.709 (VideoToolbox's own tone mapping) into `out`.
static int transfer_picture(Track *track, const AVFrame *frame, AVFrame *out) {
    CVPixelBufferRef source = (CVPixelBufferRef)frame->data[3], target = (CVPixelBufferRef)out->data[3];
    if (av_vt_pixbuf_set_attachments(NULL, source, frame) < 0 || av_vt_pixbuf_set_attachments(NULL, target, out) < 0) return AVERROR_EXTERNAL;
    TVMReshaping dovi;
    int reshaped = dovi_mapping(frame, track->profile5, &dovi);
    if (reshaped && !track->composedPool)
        track->composedPool = picture_pool(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, CVPixelBufferGetWidth(target), CVPixelBufferGetHeight(target));
    if (!reshaped && !track->shrinkPool) track->shrinkPool = shrink_pool(source, CVPixelBufferGetWidth(target), CVPixelBufferGetHeight(target));
    return map_picture(&track->transfer, &track->shrink, track->shrinkPool, &track->composer, track->composedPool, reshaped ? &dovi : NULL, source, target);
}

static int open_decoder(Track *track) {
    const AVCodec *codec = avcodec_find_decoder(track->in->codecpar->codec_id);
    if (!codec) return AVERROR_DECODER_NOT_FOUND;
    AVCodecContext *decoder = avcodec_alloc_context3(codec);
    if (!decoder) return AVERROR(ENOMEM);
    int status = avcodec_parameters_to_context(decoder, track->in->codecpar);
    if (status < 0) { avcodec_free_context(&decoder); return status; }
    decoder->pkt_timebase = track->in->time_base;
    const AVPacketSideData *dovi = av_packet_side_data_get(track->in->codecpar->coded_side_data, track->in->codecpar->nb_coded_side_data, AV_PKT_DATA_DOVI_CONF);
    track->profile5 = dovi && dovi->size >= sizeof(AVDOVIDecoderConfigurationRecord) && ((const AVDOVIDecoderConfigurationRecord *)dovi->data)->dv_profile == 5;
    decoder->thread_count = 0;
    // VP9 is decoded on the CPU, to be converted: each frame thread holds 4K frames of its own, and the encoder sets the
    // pace anyway. A 4K60 YouTube segment took 312 MB at 19 threads and 135 MB at 4, both faster than the encoder.
    if (track->in->codecpar->codec_id == AV_CODEC_ID_VP9) decoder->thread_count = 4;
    decoder->thread_type = FF_THREAD_FRAME | FF_THREAD_SLICE;
    // A picture tone mapped on the media engine is decoded there too; FFmpeg decodes it itself when it can't.
    if (track->spec.toneMap && hardware_device(track)) {
        decoder->hw_device_ctx = av_buffer_ref(track->hwDevice);
        decoder->get_format = hardware_format;
    }
    status = avcodec_open2(decoder, codec, NULL);
    if (status < 0) { avcodec_free_context(&decoder); return status; }
    track->decoder = decoder;
    return 0;
}

static int source_depth(const Track *track) {
    const AVPixFmtDescriptor *pixels = av_pix_fmt_desc_get(track->in->codecpar->format);
    return pixels ? pixels->comp[0].depth : 8;
}

static int open_video_encoder(Track *track, AVCodecContext **out) {
    const AVCodecParameters *par = track->in->codecpar;
    int hevc = track->spec.mode == TVMModeHEVC, deep = hevc && source_depth(track) > 8 && !track->spec.toneMap;
    const AVCodec *codec = avcodec_find_encoder_by_name(hevc ? "hevc_videotoolbox" : "h264_videotoolbox");
    if (!codec) return AVERROR_ENCODER_NOT_FOUND;
    AVCodecContext *encoder = avcodec_alloc_context3(codec);
    if (!encoder) return AVERROR(ENOMEM);
    encoder->width = track->spec.width > 0 ? track->spec.width : par->width;
    encoder->height = track->spec.height > 0 ? track->spec.height : par->height;
    // 8-bit 4:2:0 goes to VideoToolbox as it is; anything else is converted once, on the way in.
    encoder->pix_fmt = deep ? AV_PIX_FMT_P010LE : par->format == AV_PIX_FMT_YUV420P ? AV_PIX_FMT_YUV420P : AV_PIX_FMT_NV12;
    encoder->time_base = track->outBase;
    AVRational rate = track->in->avg_frame_rate.num && track->in->avg_frame_rate.den ? track->in->avg_frame_rate : track->in->r_frame_rate;
    track->halve = track->spec.toneMap && track->owner->input->halveVideo && rate.num && rate.den && av_q2d(rate) > 31;
    if (track->halve) rate = av_mul_q(rate, (AVRational){1, 2});
    if (rate.num && rate.den) encoder->framerate = rate;
    encoder->gop_size = rate.num && rate.den ? (int)(2 * av_q2d(rate) + 0.5) : 48;
    encoder->max_b_frames = 0;
    encoder->bit_rate = track->spec.bitRate > 0 ? track->spec.bitRate : 6000000;
    encoder->sample_aspect_ratio = par->sample_aspect_ratio.num ? par->sample_aspect_ratio : track->in->sample_aspect_ratio;
    encoder->color_range = par->color_range == AVCOL_RANGE_UNSPECIFIED ? AVCOL_RANGE_MPEG : par->color_range;
    encoder->color_primaries = par->color_primaries;
    encoder->color_trc = par->color_trc;
    encoder->colorspace = par->color_space;
    if (track->spec.toneMap) {
        encoder->color_range = AVCOL_RANGE_MPEG;
        encoder->color_primaries = AVCOL_PRI_BT709;
        encoder->color_trc = AVCOL_TRC_BT709;
        encoder->colorspace = AVCOL_SPC_BT709;
        // On the media engine the picture reaches the encoder as VideoToolbox frames; otherwise as above.
        if (hardware_frames(track, encoder->width, encoder->height) == 0) {
            encoder->pix_fmt = AV_PIX_FMT_VIDEOTOOLBOX;
            encoder->hw_frames_ctx = av_buffer_ref(track->hwFrames);
        }
    }
    encoder->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
    av_opt_set_int(encoder->priv_data, "allow_sw", 1, 0);
    av_opt_set_int(encoder->priv_data, "prio_speed", 1, 0);
    av_opt_set(encoder->priv_data, "profile", hevc ? (deep ? "main10" : "main") : "high", 0);
    int status = avcodec_open2(encoder, codec, NULL);
    if (status < 0) { avcodec_free_context(&encoder); return status; }
    *out = encoder;
    return 0;
}

static int audio_rate(const Track *track) {
    int rate = track->in->codecpar->sample_rate;
    return rate >= 8000 && rate <= 48000 ? rate : 48000;
}

int tvm_encoder_available(const char *name) { return avcodec_find_encoder_by_name(name) != NULL; }

static int converts_audio(const Track *track) { return track->spec.mode == TVMModeAAC || track->spec.mode == TVMModeFLAC; }

/// FLAC for sound that is lossless in the file: every channel, in the order FLAC itself gives each count (7.1 is
/// L R C LFE Lb Rb Ls Rs), which an MP4 has no other place to name. 24 bits where the file has more than 16.
static int open_flac_encoder(Track *track, AVCodecContext **out) {
    static const AVChannelLayout layouts[] = {
        AV_CHANNEL_LAYOUT_MONO, AV_CHANNEL_LAYOUT_STEREO, AV_CHANNEL_LAYOUT_SURROUND, AV_CHANNEL_LAYOUT_QUAD,
        AV_CHANNEL_LAYOUT_5POINT0, AV_CHANNEL_LAYOUT_5POINT1, AV_CHANNEL_LAYOUT_6POINT1, AV_CHANNEL_LAYOUT_7POINT1};
    const AVCodec *codec = avcodec_find_encoder_by_name("flac");
    if (!codec) return AVERROR_ENCODER_NOT_FOUND;
    if (track->spec.channels < 1 || track->spec.channels > 8) return AVERROR(EINVAL);
    AVCodecContext *encoder = avcodec_alloc_context3(codec);
    if (!encoder) return AVERROR(ENOMEM);
    const AVCodecParameters *par = track->in->codecpar;
    int bits = par->bits_per_raw_sample > 0 ? par->bits_per_raw_sample : par->bits_per_coded_sample;
    enum AVSampleFormat format = av_get_packed_sample_fmt(par->format);
    int deep = bits > 16 || (bits <= 0 && format != AV_SAMPLE_FMT_S16 && format != AV_SAMPLE_FMT_U8);
    encoder->sample_rate = audio_rate(track);
    encoder->ch_layout = layouts[track->spec.channels - 1];
    encoder->sample_fmt = deep ? AV_SAMPLE_FMT_S32 : AV_SAMPLE_FMT_S16;
    if (deep) encoder->bits_per_raw_sample = 24;
    encoder->time_base = (AVRational){1, encoder->sample_rate};
    encoder->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
    int status = avcodec_open2(encoder, codec, NULL);
    if (status < 0) { avcodec_free_context(&encoder); return status; }
    *out = encoder;
    return 0;
}

static int open_audio_encoder(Track *track, AVCodecContext **out) {
    if (track->spec.mode == TVMModeFLAC) return open_flac_encoder(track, out);
    const AVCodec *codec = avcodec_find_encoder_by_name("aac_at");
    if (!codec) return AVERROR_ENCODER_NOT_FOUND;
    AVCodecContext *encoder = avcodec_alloc_context3(codec);
    if (!encoder) return AVERROR(ENOMEM);
    encoder->sample_rate = audio_rate(track);
    // AudioToolbox takes 5.1 with side surrounds, not FFmpeg's default 5.1 (back).
    if (track->spec.channels == 6) encoder->ch_layout = (AVChannelLayout)AV_CHANNEL_LAYOUT_5POINT1;
    else av_channel_layout_default(&encoder->ch_layout, track->spec.channels == 1 ? 1 : 2);
    encoder->sample_fmt = AV_SAMPLE_FMT_S16;
    encoder->bit_rate = track->spec.bitRate > 0 ? track->spec.bitRate : 192000;
    encoder->time_base = (AVRational){1, encoder->sample_rate};
    encoder->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
    int status = avcodec_open2(encoder, codec, NULL);
    if (status < 0) { avcodec_free_context(&encoder); return status; }
    *out = encoder;
    return 0;
}

static void drop_held(Track *track) {
    for (int i = 0; i < track->heldCount; i++) av_frame_free(&track->held[i]);
    track->heldCount = 0;
}

static int hold(Track *track, const AVFrame *frame) {
    if (track->heldCount == track->heldCapacity) {
        int capacity = track->heldCapacity ? track->heldCapacity * 2 : 8;
        AVFrame **held = av_realloc_array(track->held, capacity, sizeof(AVFrame *));
        if (!held) return AVERROR(ENOMEM);
        track->held = held; track->heldCapacity = capacity;
    }
    AVFrame *copy = av_frame_clone(frame);
    if (!copy) return AVERROR(ENOMEM);
    track->held[track->heldCount++] = copy;
    return 0;
}

static void drop_carried(Track *track) {
    for (int i = 0; i < track->carriedCount; i++) av_packet_free(&track->carried[i]);
    track->carriedCount = 0;
}

/// Ends the AAC encoder. What it still holds is past the end of the segment made last, which has every packet
/// before its end already (`reached`), so it is drained and dropped: freed with frames queued, AudioToolbox
/// warns, and before `reached` those frames were the end of the segment's sound (#4332).
static void close_audio(Track *track) {
    drop_carried(track);
    track->reached = 0;
    if (!track->encoder) return;
    AVPacket *packet = track->owner->encoded;
    if (avcodec_send_frame(track->encoder, NULL) >= 0)
        while (avcodec_receive_packet(track->encoder, packet) >= 0) av_packet_unref(packet);
    avcodec_free_context(&track->encoder);
}

/// Forgets the reader's state after a seek: codecs restart and nothing carries over.
static void reset_track(Track *track) {
    track->started = track->ended = 0;
    if (track->decoder) avcodec_flush_buffers(track->decoder);
    mapper_discard(track->mapper);
    if (track->type == AVMEDIA_TYPE_AUDIO) close_audio(track);
    swr_free(&track->resampler);
    if (track->fifo) { av_audio_fifo_free(track->fifo); track->fifo = NULL; }
    drop_held(track);
    track->nextSample = AV_NOPTS_VALUE;
    track->fresh = 1;
    track->lastFramePts = AV_NOPTS_VALUE;
}

/// MPEG-TS carries AAC in ADTS frames and no configuration record, which an MP4 needs. FFmpeg's muxer would strip
/// the frame headers with a filter that fragmented output turns off, so the record is made from the stream's
/// parameters (what an ADTS header holds) and `copy_audio` drops each frame's header.
static void aac_configuration(AVCodecParameters *par) {
    static const int rates[] = {96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350};
    int sbr = par->profile == AV_PROFILE_AAC_HE || par->profile == AV_PROFILE_AAC_HE_V2;
    int rate = sbr ? par->sample_rate / 2 : par->sample_rate, index = -1;
    for (int i = 0; i < 13; i++) if (rates[i] == rate) index = i;
    int channels = par->ch_layout.nb_channels;
    if (par->profile == AV_PROFILE_AAC_HE_V2 && channels == 2) channels = 1;
    if (channels == 8) channels = 7;
    int object = par->profile >= AV_PROFILE_AAC_MAIN && par->profile <= AV_PROFILE_AAC_LTP ? par->profile + 1 : 2;
    if (index < 0 || channels < 1 || channels > 7) return;
    uint8_t *record = av_mallocz(2 + AV_INPUT_BUFFER_PADDING_SIZE);
    if (!record) return;
    record[0] = (uint8_t)(object << 3 | index >> 1);
    record[1] = (uint8_t)((index & 1) << 7 | channels << 3);
    par->extradata = record;
    par->extradata_size = 2;
}

static void strip_adts(AVPacket *packet) {
    if (packet->size < 7 || packet->data[0] != 0xFF || (packet->data[1] & 0xF6) != 0xF0) return;
    int header = packet->data[1] & 1 ? 7 : 9;
    if (packet->size <= header) return;
    packet->data += header;
    packet->size -= header;
}

TVMCursor *tvm_cursor_create(TVMInput *input, const TVMTrack *tracks, int count, int64_t offset) {
    if (count <= 0 || count > 128) return NULL; // more than `RemuxPlan.make` ever asks for
    TVMCursor *cursor = av_mallocz(sizeof(TVMCursor));
    if (!cursor) return NULL;
    int streams = (int)input->format->nb_streams;
    cursor->input = input;
    cursor->tracks = av_calloc(count, sizeof(Track));
    cursor->trackOf = av_malloc_array(streams, sizeof(int));
    cursor->packet = av_packet_alloc();
    cursor->encoded = av_packet_alloc();
    cursor->frame = av_frame_alloc();
    if (!cursor->tracks || !cursor->trackOf || !cursor->packet || !cursor->encoded || !cursor->frame) { tvm_cursor_free(cursor); return NULL; }
    cursor->count = count;
    cursor->offset = offset;
    cursor->videoStream = -1;
    cursor->nextStart = INT64_MIN;
    cursor->audioNotBefore = INT64_MIN;
    cursor->untouched = 1;
    for (int i = 0; i < streams; i++) cursor->trackOf[i] = -1;
    for (int i = 0; i < count; i++) {
        Track *track = &cursor->tracks[i];
        track->owner = cursor;
        track->index = i;
        track->spec = tracks[i];
        if (tracks[i].stream < 0 || tracks[i].stream >= streams || cursor->trackOf[tracks[i].stream] >= 0) { tvm_cursor_free(cursor); return NULL; }
        track->in = input->format->streams[tracks[i].stream];
        track->type = track->in->codecpar->codec_type;
        cursor->trackOf[tracks[i].stream] = i;
        if (track->type == AVMEDIA_TYPE_VIDEO) {
            cursor->videoStream = tracks[i].stream;
            track->outBase = (AVRational){1, 90000};
        } else if (track->type == AVMEDIA_TYPE_AUDIO) {
            track->outBase = (AVRational){1, converts_audio(track) ? audio_rate(track) : (track->in->codecpar->sample_rate > 0 ? track->in->codecpar->sample_rate : 48000)};
        } else track->outBase = AV_TIME_BASE_Q;
        track->outOffset = av_rescale_q(offset, AV_TIME_BASE_Q, track->outBase);
        track->nextSample = track->lastFramePts = AV_NOPTS_VALUE;
        track->fresh = 1;
        AVCodecParameters *par = track->in->codecpar;
        enum AVCodecID codec = par->codec_id;
        if (track->spec.mode == TVMModeCopy && codec == AV_CODEC_ID_AAC && !par->extradata_size) aac_configuration(par);
        track->delayed = track->spec.mode == TVMModeCopy &&
            (codec == AV_CODEC_ID_AC3 || codec == AV_CODEC_ID_EAC3 || codec == AV_CODEC_ID_TRUEHD ||
             (!par->extradata_size && (codec == AV_CODEC_ID_AAC || codec == AV_CODEC_ID_H264 || codec == AV_CODEC_ID_HEVC)));
    }
    // The demuxer skips what isn't written: other audio languages, cover art, fonts.
    for (int i = 0; i < streams; i++)
        input->format->streams[i]->discard = cursor->trackOf[i] >= 0 ? AVDISCARD_DEFAULT : AVDISCARD_ALL;
    return cursor;
}

static void clear_pending(TVMCursor *cursor) {
    for (int i = 0; i < cursor->pendingCount; i++)
        av_packet_free(&cursor->pending[(cursor->pendingHead + i) % cursor->pendingCapacity]);
    cursor->pendingHead = cursor->pendingCount = 0;
}

void tvm_cursor_audio_not_before(TVMCursor *cursor, int64_t timestamp) {
    if (cursor) cursor->audioNotBefore = timestamp;
}

void tvm_cursor_free(TVMCursor *cursor) {
    if (!cursor) return;
    if (cursor->pending) clear_pending(cursor);
    av_free(cursor->pending);
    for (int i = 0; cursor->tracks && i < cursor->count; i++) {
        Track *track = &cursor->tracks[i];
        free_mux(&track->mux);
        avcodec_free_context(&track->decoder);
        if (track->type == AVMEDIA_TYPE_AUDIO) close_audio(track);
        av_free(track->carried);
        avcodec_free_context(&track->encoder);
        swr_free(&track->resampler);
        av_channel_layout_uninit(&track->resamplerLayout);
        if (track->fifo) av_audio_fifo_free(track->fifo);
        sws_freeContext(track->scaler);
        av_frame_free(&track->scaled);
        av_frame_free(&track->woven);
        sws_freeContext(track->shrinker);
        av_frame_free(&track->shrunk);
        av_frame_free(&track->uploaded);
        av_frame_free(&track->downloaded);
        if (track->transfer) { VTPixelTransferSessionInvalidate(track->transfer); CFRelease(track->transfer); }
        if (track->shrink) { VTPixelTransferSessionInvalidate(track->shrink); CFRelease(track->shrink); }
        if (track->shrinkPool) CVPixelBufferPoolRelease(track->shrinkPool);
        if (track->composedPool) CVPixelBufferPoolRelease(track->composedPool);
        tvm_composer_free(track->composer);
        mapper_free(&track->mapper);
        av_buffer_unref(&track->hwFrames);
        av_buffer_unref(&track->hwDevice);
        drop_held(track);
        av_free(track->held);
        av_packet_free(&track->sample);
        av_packet_free(&track->waiting);
    }
    av_free(cursor->tracks);
    av_free(cursor->trackOf);
    av_packet_free(&cursor->packet);
    av_packet_free(&cursor->encoded);
    av_frame_free(&cursor->frame);
    av_free(cursor);
}

/// Moves the packet's data to the end of the queue the next segment reads first.
static int push_pending(TVMCursor *cursor, AVPacket *packet) {
    if (cursor->pendingCount == cursor->pendingCapacity) {
        int capacity = cursor->pendingCapacity ? cursor->pendingCapacity * 2 : 64;
        AVPacket **queue = av_malloc_array(capacity, sizeof(AVPacket *));
        if (!queue) return AVERROR(ENOMEM);
        for (int i = 0; i < cursor->pendingCount; i++)
            queue[i] = cursor->pending[(cursor->pendingHead + i) % cursor->pendingCapacity];
        av_free(cursor->pending);
        cursor->pending = queue; cursor->pendingCapacity = capacity; cursor->pendingHead = 0;
    }
    AVPacket *copy = av_packet_alloc();
    if (!copy) return AVERROR(ENOMEM);
    av_packet_move_ref(copy, packet);
    cursor->pending[(cursor->pendingHead + cursor->pendingCount) % cursor->pendingCapacity] = copy;
    cursor->pendingCount++;
    return 0;
}

static AVPacket *pop_pending(TVMCursor *cursor) {
    if (!cursor->pendingCount) return NULL;
    AVPacket *packet = cursor->pending[cursor->pendingHead];
    cursor->pendingHead = (cursor->pendingHead + 1) % cursor->pendingCapacity;
    cursor->pendingCount--;
    return packet;
}

// MARK: Audio

static int carry(Track *track, AVPacket *packet) {
    if (track->carriedCount == track->carriedCapacity) {
        int capacity = track->carriedCapacity ? track->carriedCapacity * 2 : 4;
        AVPacket **carried = av_realloc_array(track->carried, capacity, sizeof(AVPacket *));
        if (!carried) return AVERROR(ENOMEM);
        track->carried = carried; track->carriedCapacity = capacity;
    }
    AVPacket *copy = av_packet_alloc();
    if (!copy) return AVERROR(ENOMEM);
    av_packet_move_ref(copy, packet);
    track->carried[track->carriedCount++] = copy;
    return 0;
}

static int encode_audio(TVMCursor *cursor, Track *track, AVFrame *frame) {
    int status = avcodec_send_frame(track->encoder, frame);
    if (status < 0 && status != AVERROR_EOF) return status;
    int64_t start = av_rescale_q(cursor->start, AV_TIME_BASE_Q, track->outBase);
    int64_t end = cursor->end >= 0 ? av_rescale_q(cursor->end, AV_TIME_BASE_Q, track->outBase) : INT64_MAX;
    AVFormatContext *format = cursor->input->format;
    // A segment after the file's start begins with the packet at or after its start: the one across it ends the
    // segment before, made however it was (#4332).
    if (cursor->start <= (format->start_time == AV_NOPTS_VALUE ? 0 : format->start_time)) start -= track->encoder->frame_size - 1;
    while ((status = avcodec_receive_packet(track->encoder, cursor->encoded)) >= 0) {
        AVPacket *packet = cursor->encoded;
        // The encoder times its packets back by its delay (FFmpeg's frame queue), so a restarted one begins
        // with priming before the segment's start, which was played already.
        if (track->fresh && packet->pts != AV_NOPTS_VALUE && packet->pts < start) {
            av_packet_unref(packet);
            continue;
        }
        track->fresh = 0;
        // Past the end: every packet before it is out, and this one begins the next segment.
        if (packet->pts != AV_NOPTS_VALUE && packet->pts >= end) {
            track->reached = 1;
            status = carry(track, packet);
        } else status = write_out(track, packet);
        av_packet_unref(packet);
        if (status < 0) return status;
    }
    return status == AVERROR(EAGAIN) || status == AVERROR_EOF ? 0 : status;
}

static int drain_audio(TVMCursor *cursor, Track *track, int final) {
    AVCodecContext *encoder = track->encoder;
    if (!encoder || !track->fifo) return 0;
    while (av_audio_fifo_size(track->fifo) >= encoder->frame_size || (final && av_audio_fifo_size(track->fifo) > 0)) {
        AVFrame *frame = av_frame_alloc();
        if (!frame) return AVERROR(ENOMEM);
        frame->nb_samples = encoder->frame_size;
        frame->format = encoder->sample_fmt;
        frame->sample_rate = encoder->sample_rate;
        av_channel_layout_copy(&frame->ch_layout, &encoder->ch_layout);
        int status = av_frame_get_buffer(frame, 0);
        if (status < 0) { av_frame_free(&frame); return status; }
        int got = av_audio_fifo_read(track->fifo, (void **)frame->data, encoder->frame_size);
        if (got < encoder->frame_size)
            av_samples_set_silence(frame->data, got, encoder->frame_size - got, encoder->ch_layout.nb_channels, encoder->sample_fmt);
        frame->pts = track->nextSample;
        track->nextSample += encoder->frame_size;
        status = encode_audio(cursor, track, frame);
        av_frame_free(&frame);
        if (status < 0) return status;
    }
    return final ? encode_audio(cursor, track, NULL) : 0;
}

/// Floating-point samples to 16-bit, in place. Below -1 dBFS they pass unchanged; above, the curve bends so that no
/// level, however far over, reaches full scale: a fold's rare overs are rounded off instead of clipped.
static void soften(uint8_t *samples, int count) {
    const float *in = (const float *)samples;
    int16_t *out = (int16_t *)samples;
    const float knee = 0.891f;
    // Each 16-bit sample lands on bytes of a float already read.
    for (int i = 0; i < count; i++) {
        float level = in[i], size = fabsf(level);
        if (size > knee) level = copysignf(knee + (1 - knee) * tanhf((size - knee) / (1 - knee)), level);
        out[i] = (int16_t)lrintf(level * 32767.0f);
    }
}

static int write_silence(Track *track, int count) {
    AVCodecContext *encoder = track->encoder;
    uint8_t **silence = NULL;
    int status = av_samples_alloc_array_and_samples(&silence, NULL, encoder->ch_layout.nb_channels, count, encoder->sample_fmt, 0);
    if (status < 0) return status;
    av_samples_set_silence(silence, 0, count, encoder->ch_layout.nb_channels, encoder->sample_fmt);
    status = av_audio_fifo_write(track->fifo, (void **)silence, count);
    av_freep(&silence[0]);
    av_freep(&silence);
    return status < 0 ? status : 0;
}

static int feed_audio(TVMCursor *cursor, Track *track, AVFrame *frame) {
    int status;
    if (!track->encoder && (status = open_audio_encoder(track, &track->encoder)) < 0) return status;
    AVCodecContext *encoder = track->encoder;
    if (track->resampler && (frame->format != track->resamplerFormat || frame->sample_rate != track->resamplerRate ||
                             av_channel_layout_compare(&frame->ch_layout, &track->resamplerLayout)))
        swr_free(&track->resampler);
    if (!track->resampler) {
        // More than two channels become 5.1 (DTS and TrueHD 7.1 fold their back channels in), or stereo where the
        // encoder takes no more; fewer stay. Mixing into 16-bit, FFmpeg scales the whole mix down so that every
        // channel folded together peaking at once still fits: 4.6 dB quieter for 7.1 into 5.1, 7.7 dB for 5.1 into
        // stereo, the dialogue in the centre with it (#1406). Mixes never peak in every channel at once, so a fold
        // keeps the levels as mixed: in floating point, where FFmpeg doesn't scale, and `soften` rounds off overs.
        track->folding = frame->ch_layout.nb_channels > encoder->ch_layout.nb_channels && encoder->sample_fmt == AV_SAMPLE_FMT_S16;
        status = swr_alloc_set_opts2(&track->resampler, &encoder->ch_layout, track->folding ? AV_SAMPLE_FMT_FLT : encoder->sample_fmt,
                                     encoder->sample_rate, &frame->ch_layout, frame->format, frame->sample_rate, 0, NULL);
        if (status < 0 || (status = swr_init(track->resampler)) < 0) { swr_free(&track->resampler); return status; }
        track->resamplerFormat = frame->format;
        track->resamplerRate = frame->sample_rate;
        av_channel_layout_uninit(&track->resamplerLayout);
        av_channel_layout_copy(&track->resamplerLayout, &frame->ch_layout);
    }
    if (!track->fifo && !(track->fifo = av_audio_fifo_alloc(encoder->sample_fmt, encoder->ch_layout.nb_channels, encoder->frame_size * 4)))
        return AVERROR(ENOMEM);
    if (frame->best_effort_timestamp != AV_NOPTS_VALUE) {
        int64_t at = av_rescale_q(frame->best_effort_timestamp, track->in->time_base, track->outBase);
        int64_t expected = track->nextSample == AV_NOPTS_VALUE ? AV_NOPTS_VALUE : track->nextSample + av_audio_fifo_size(track->fifo);
        // The first frame, or a jump in the file's clock: samples count on from here.
        if (expected == AV_NOPTS_VALUE || llabs(at - expected) > encoder->sample_rate / 5) {
            av_audio_fifo_reset(track->fifo);
            // Silence before the first sample puts the encoder's packets on the same grid in every run, a frame
            // apart on the output clock: a segment made after a jump starts where the one before it ends (#4332).
            int lead = (int)((at - encoder->initial_padding) % encoder->frame_size);
            if (lead < 0) lead += encoder->frame_size;
            if (lead && (status = write_silence(track, lead)) < 0) return status;
            track->nextSample = at - lead;
        } else if (at - expected > encoder->sample_rate / 50) {
            // Sound the decoder dropped (damaged TrueHD access units, often dozens in a segment) leaves a hole in the
            // clock. Counted on, everything after it played that much early, ahead of the picture, until the hole
            // grew past the jump above (#3736, #3751). Silence fills it, so the sound stays where the file has it.
            if ((status = write_silence(track, (int)(at - expected))) < 0) return status;
        }
    } else if (track->nextSample == AV_NOPTS_VALUE) return 0;
    int capacity = swr_get_out_samples(track->resampler, frame->nb_samples);
    if (capacity <= 0) return 0;
    uint8_t **samples = NULL;
    status = av_samples_alloc_array_and_samples(&samples, NULL, encoder->ch_layout.nb_channels, capacity,
                                                track->folding ? AV_SAMPLE_FMT_FLT : encoder->sample_fmt, 0);
    if (status < 0) return status;
    int converted = swr_convert(track->resampler, samples, capacity, (const uint8_t **)frame->extended_data, frame->nb_samples);
    if (converted > 0 && track->folding) soften(samples[0], converted * encoder->ch_layout.nb_channels);
    if (converted > 0) av_audio_fifo_write(track->fifo, (void **)samples, converted);
    av_freep(&samples[0]);
    av_freep(&samples);
    if (converted < 0) return converted;
    return drain_audio(cursor, track, 0);
}

static int convert_audio(TVMCursor *cursor, Track *track, AVPacket *packet) {
    int status;
    if (!track->decoder && (status = open_decoder(track)) < 0) return status;
    status = avcodec_send_packet(track->decoder, packet);
    // A damaged packet is skipped, like a player would.
    if (status < 0 && status != AVERROR(EAGAIN) && status != AVERROR_EOF) return 0;
    while ((status = avcodec_receive_frame(track->decoder, cursor->frame)) >= 0) {
        status = feed_audio(cursor, track, cursor->frame);
        av_frame_unref(cursor->frame);
        if (status < 0) return status;
    }
    if (!packet) return drain_audio(cursor, track, 1);
    return status == AVERROR(EAGAIN) || status == AVERROR_EOF ? 0 : status;
}

/// Copied audio is retimed by its sample count: Matroska's millisecond clock would otherwise make every
/// frame's duration jitter.
static int copy_audio(Track *track, AVPacket *packet) {
    if (track->in->codecpar->codec_id == AV_CODEC_ID_AAC) strip_adts(packet);
    av_packet_rescale_ts(packet, track->in->time_base, track->outBase);
    int64_t samples = packet->duration > 0 ? packet->duration : av_get_audio_frame_duration2(track->in->codecpar, packet->size);
    if (packet->pts == AV_NOPTS_VALUE) packet->pts = packet->dts;
    if (track->nextSample != AV_NOPTS_VALUE &&
        (packet->pts == AV_NOPTS_VALUE || llabs(packet->pts - track->nextSample) <= track->outBase.den / 50))
        packet->pts = track->nextSample;
    if (packet->pts == AV_NOPTS_VALUE) return 0;
    packet->dts = packet->pts;
    if (samples > 0) packet->duration = samples;
    track->nextSample = packet->pts + (samples > 0 ? samples : 0);
    return write_out(track, packet);
}

// MARK: Video

static int receive_video(TVMCursor *cursor, Track *track) {
    int status;
    while ((status = avcodec_receive_packet(track->encoder, cursor->encoded)) >= 0) {
        status = write_out(track, cursor->encoded);
        av_packet_unref(cursor->encoded);
        if (status < 0) return status;
    }
    return status == AVERROR(EAGAIN) || status == AVERROR_EOF ? 0 : status;
}

/// HDR to SDR in software, into `track->scaled`.
static int tone_map_software(Track *track, const AVFrame *frame, enum AVPixelFormat format, int width, int height) {
    int status;
    // HDR to SDR: swscale's color management maps PQ or HLG BT.2020 to BT.709 (perceptual tone mapping, from
    // the frame's own mastering metadata) on the way to the encoder's 8-bit format.
    const AVFrame *source = frame;
    if (frame->width != width || frame->height != height) {
        if (!track->shrinker) {
            if (!(track->shrinker = sws_alloc_context())) return AVERROR(ENOMEM);
            track->shrinker->flags = SWS_BILINEAR;
            track->shrinker->threads = 0;
        }
        if (!track->shrunk) {
            if (!(track->shrunk = av_frame_alloc())) return AVERROR(ENOMEM);
            track->shrunk->format = frame->format;
            track->shrunk->width = width;
            track->shrunk->height = height;
            if ((status = av_frame_get_buffer(track->shrunk, 0)) < 0) return status;
        }
        if ((status = av_frame_make_writable(track->shrunk)) < 0) return status;
        // Same colors and metadata (the mastering display the tone mapping reads), smaller picture.
        if ((status = av_frame_copy_props(track->shrunk, frame)) < 0) return status;
        if ((status = sws_scale_frame(track->shrinker, track->shrunk, frame)) < 0) return status;
        source = track->shrunk;
    }
    if (!track->scaler) {
        if (!(track->scaler = sws_alloc_context())) return AVERROR(ENOMEM);
        track->scaler->flags = SWS_BILINEAR;
        track->scaler->intent = SWS_INTENT_PERCEPTUAL;
        track->scaler->threads = 0;
    }
    if (!track->scaled) {
        if (!(track->scaled = av_frame_alloc())) return AVERROR(ENOMEM);
        track->scaled->format = format;
        track->scaled->width = width;
        track->scaled->height = height;
        if ((status = av_frame_get_buffer(track->scaled, 0)) < 0) return status;
    }
    if ((status = av_frame_make_writable(track->scaled)) < 0) return status;
    track->scaled->color_range = AVCOL_RANGE_MPEG;
    track->scaled->color_primaries = AVCOL_PRI_BT709;
    track->scaled->color_trc = AVCOL_TRC_BT709;
    track->scaled->colorspace = AVCOL_SPC_BT709;
    track->scaled->sample_aspect_ratio = frame->sample_aspect_ratio;
    if ((status = sws_scale_frame(track->scaler, track->scaled, source)) < 0) return status;
    return 0;
}

/// HDR to SDR without the media engine, into the VideoToolbox picture `target`: a pixel transfer that failed.
static int map_software(Track *track, const AVFrame *frame, AVFrame *target) {
    int status;
    // Dolby Vision 5 is only reshaped on the GPU: in software it would come out green and purple. The segment fails,
    // and the player says the video can't play here.
    if (dovi_mapping(frame, track->profile5, NULL)) return TVM_ERROR_DOLBY_VISION;
    const AVFrame *source = frame;
    if (frame->format == AV_PIX_FMT_VIDEOTOOLBOX) {
        if (!track->downloaded && !(track->downloaded = av_frame_alloc())) return AVERROR(ENOMEM);
        av_frame_unref(track->downloaded);
        if ((status = av_hwframe_transfer_data(track->downloaded, frame, 0)) < 0) return status;
        if ((status = av_frame_copy_props(track->downloaded, frame)) < 0) return status;
        source = track->downloaded;
    }
    if ((status = tone_map_software(track, source, AV_PIX_FMT_NV12, target->width, target->height)) < 0) return status;
    return av_hwframe_transfer_data(target, track->scaled, 0);
}

/// Hands the workers' mapped pictures to the encoder in order: those finished at the head of the queue, or, with `all`,
/// every one, waiting for them. Also waits when the queue is full.
static int mapper_drain(TVMCursor *cursor, Track *track, int all) {
    Mapper *mapper = track->mapper;
    if (!mapper) return 0;
    int status = 0;
    pthread_mutex_lock(&mapper->lock);
    while (mapper->count > 0) {
        MapJob *job = &mapper->jobs[mapper->head];
        if (job->state == JOB_QUEUED || job->state == JOB_WORKING) {
            if (!all && mapper->count < MAP_DEPTH) break;
            int64_t began = av_gettime_relative();
            pthread_cond_wait(&mapper->changed, &mapper->lock);
            track->usMap += av_gettime_relative() - began;
            continue;
        }
        AVFrame *source = job->source, *target = job->target;
        int failed = job->state == JOB_FAILED;
        job->source = job->target = NULL;
        job->state = JOB_EMPTY;
        mapper->head = (mapper->head + 1) % MAP_DEPTH;
        mapper->count--;
        pthread_mutex_unlock(&mapper->lock);
        if (status >= 0 && failed) status = map_software(track, source, target);
        if (status >= 0 && track->encoder) {
            int64_t began = av_gettime_relative();
            status = avcodec_send_frame(track->encoder, target);
            if (status >= 0) status = receive_video(cursor, track);
            track->usEncode += av_gettime_relative() - began;
        }
        av_frame_free(&source);
        av_frame_free(&target);
        pthread_mutex_lock(&mapper->lock);
    }
    pthread_mutex_unlock(&mapper->lock);
    return status;
}

/// Queues a decoded VideoToolbox picture for the workers to map into a picture of the encoder's pool. Returns
/// AVERROR(ENOSYS) when there are no workers, and the picture is mapped at once instead.
static int mapper_queue(TVMCursor *cursor, Track *track, const AVFrame *frame, int64_t pts, int64_t duration, enum AVPictureType type) {
    if (!track->mapper && !(track->mapper = mapper_start())) return AVERROR(ENOSYS);
    Mapper *mapper = track->mapper;
    if (!mapper->running) return AVERROR(ENOSYS);
    int status;
    AVFrame *source = av_frame_clone(frame), *target = av_frame_alloc();
    if (!source || !target) { av_frame_free(&source); av_frame_free(&target); return AVERROR(ENOMEM); }
    if ((status = av_hwframe_get_buffer(track->hwFrames, target, 0)) < 0) { av_frame_free(&source); av_frame_free(&target); return status; }
    target->color_range = AVCOL_RANGE_MPEG;
    target->color_primaries = AVCOL_PRI_BT709;
    target->color_trc = AVCOL_TRC_BT709;
    target->colorspace = AVCOL_SPC_BT709;
    target->sample_aspect_ratio = frame->sample_aspect_ratio;
    target->pts = pts;
    target->duration = duration;
    target->pict_type = type;
    CVPixelBufferRef in = (CVPixelBufferRef)source->data[3], out = (CVPixelBufferRef)target->data[3];
    if (av_vt_pixbuf_set_attachments(NULL, in, frame) < 0 || av_vt_pixbuf_set_attachments(NULL, out, target) < 0) {
        av_frame_free(&source); av_frame_free(&target); return AVERROR_EXTERNAL;
    }
    int reshaped = dovi_mapping(frame, track->profile5, NULL);
    pthread_mutex_lock(&mapper->lock);
    int needsPool = !mapper->pool, needsComposed = reshaped && !mapper->composed;
    mapper->profile5 = track->profile5;
    pthread_mutex_unlock(&mapper->lock);
    if (needsPool || needsComposed) {
        // Made before the first job: the workers read them without making them.
        CVPixelBufferPoolRef pool = needsPool ? shrink_pool(in, CVPixelBufferGetWidth(out), CVPixelBufferGetHeight(out)) : NULL;
        CVPixelBufferPoolRef composed = needsComposed ? picture_pool(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, CVPixelBufferGetWidth(out), CVPixelBufferGetHeight(out)) : NULL;
        pthread_mutex_lock(&mapper->lock);
        if (!mapper->pool) mapper->pool = pool; else if (pool) CVPixelBufferPoolRelease(pool);
        if (!mapper->composed) mapper->composed = composed; else if (composed) CVPixelBufferPoolRelease(composed);
        pthread_mutex_unlock(&mapper->lock);
    }
    // Room in the queue: the finished pictures at its head go to the encoder (waiting for the head when it is full).
    if ((status = mapper_drain(cursor, track, 0)) < 0) { av_frame_free(&source); av_frame_free(&target); return status; }
    pthread_mutex_lock(&mapper->lock);
    MapJob *job = &mapper->jobs[(mapper->head + mapper->count) % MAP_DEPTH];
    job->source = source; job->target = target; job->state = JOB_QUEUED;
    mapper->count++;
    pthread_cond_broadcast(&mapper->changed);
    pthread_mutex_unlock(&mapper->lock);
    return 0;
}

static int deinterlace(Track *track, AVFrame **input);

static int encode_video(TVMCursor *cursor, Track *track, AVFrame *frame) {
    int status;
    if (!track->encoder) {
        if ((status = open_video_encoder(track, &track->encoder)) < 0) return status;
        track->firstFrame = 1;
        track->lastFramePts = AV_NOPTS_VALUE;
    }
    AVCodecContext *encoder = track->encoder;
    AVFrame *input = frame;
    // Every other frame of a fast picture; a segment opens with its first.
    if (track->halve) {
        track->parity = track->firstFrame ? 0 : !track->parity;
        if (track->parity) return 0;
    }
    int64_t began = av_gettime_relative();
    track->frames++;
    if (frame->format == AV_PIX_FMT_VIDEOTOOLBOX) track->hwDecoded++;
    if (track->spec.toneMap && dovi_mapping(frame, track->profile5, NULL)) {
        // Reshaped on the GPU from the decoder's own pictures; decoded in software, it can't be.
        if (frame->format != AV_PIX_FMT_VIDEOTOOLBOX || !track->hwFrames) return TVM_ERROR_DOLBY_VISION;
        track->reshaped++;
    }
    if (track->spec.toneMap && track->hwFrames && frame->format == AV_PIX_FMT_VIDEOTOOLBOX) {
        int64_t pts = av_rescale_q(frame->best_effort_timestamp, track->in->time_base, encoder->time_base);
        if (track->lastFramePts != AV_NOPTS_VALUE && pts <= track->lastFramePts) pts = track->lastFramePts + 1;
        int64_t duration = frame->duration > 0 ? av_rescale_q(frame->duration, track->in->time_base, encoder->time_base) * (track->halve ? 2 : 1) : 0;
        // Every segment opens with a keyframe of its own.
        status = mapper_queue(cursor, track, frame, pts, duration, track->firstFrame ? AV_PICTURE_TYPE_I : AV_PICTURE_TYPE_NONE);
        if (status != AVERROR(ENOSYS)) {
            if (status >= 0) { track->lastFramePts = pts; track->firstFrame = 0; }
            return status;
        }
    }
    if (track->spec.toneMap) {
        if (track->hwFrames) {
            av_frame_unref(track->uploaded);
            if ((status = av_hwframe_get_buffer(track->hwFrames, track->uploaded, 0)) < 0) return status;
            track->uploaded->color_range = AVCOL_RANGE_MPEG;
            track->uploaded->color_primaries = AVCOL_PRI_BT709;
            track->uploaded->color_trc = AVCOL_TRC_BT709;
            track->uploaded->colorspace = AVCOL_SPC_BT709;
            track->uploaded->sample_aspect_ratio = frame->sample_aspect_ratio;
            input = track->uploaded;
        }
        if (!(track->hwFrames && frame->format == AV_PIX_FMT_VIDEOTOOLBOX && transfer_picture(track, frame, track->uploaded) == 0)) {
            const AVFrame *source = frame;
            if (frame->format == AV_PIX_FMT_VIDEOTOOLBOX) {
                if (!track->downloaded && !(track->downloaded = av_frame_alloc())) return AVERROR(ENOMEM);
                av_frame_unref(track->downloaded);
                if ((status = av_hwframe_transfer_data(track->downloaded, frame, 0)) < 0) return status;
                if ((status = av_frame_copy_props(track->downloaded, frame)) < 0) return status;
                source = track->downloaded;
            }
            if ((status = tone_map_software(track, source, track->hwFrames ? AV_PIX_FMT_NV12 : encoder->pix_fmt, encoder->width, encoder->height)) < 0) return status;
            if (track->hwFrames) { if ((status = av_hwframe_transfer_data(track->uploaded, track->scaled, 0)) < 0) return status; }
            else input = track->scaled;
        }
    } else if (frame->format != encoder->pix_fmt || frame->width != encoder->width || frame->height != encoder->height) {
        track->scaler = sws_getCachedContext(track->scaler, frame->width, frame->height, frame->format,
                                             encoder->width, encoder->height, encoder->pix_fmt, SWS_BILINEAR, NULL, NULL, NULL);
        if (!track->scaler) return AVERROR(EINVAL);
        if (!track->scaled) {
            track->scaled = av_frame_alloc();
            if (!track->scaled) return AVERROR(ENOMEM);
            track->scaled->format = encoder->pix_fmt;
            track->scaled->width = encoder->width;
            track->scaled->height = encoder->height;
            if ((status = av_frame_get_buffer(track->scaled, 0)) < 0) return status;
        }
        if ((status = av_frame_make_writable(track->scaled)) < 0) return status;
        sws_scale(track->scaler, (const uint8_t *const *)frame->data, frame->linesize, 0, frame->height,
                  track->scaled->data, track->scaled->linesize);
        av_frame_copy_props(track->scaled, frame);
        input = track->scaled;
    }
    if (track->spec.deinterlace && input->format != AV_PIX_FMT_VIDEOTOOLBOX && (status = deinterlace(track, &input)) < 0) return status;
    int64_t pts = av_rescale_q(frame->best_effort_timestamp, track->in->time_base, encoder->time_base);
    if (track->lastFramePts != AV_NOPTS_VALUE && pts <= track->lastFramePts) pts = track->lastFramePts + 1;
    track->lastFramePts = pts;
    input->pts = pts;
    input->duration = frame->duration > 0 ? av_rescale_q(frame->duration, track->in->time_base, encoder->time_base) * (track->halve ? 2 : 1) : 0;
    // Every segment opens with a keyframe of its own.
    input->pict_type = track->firstFrame ? AV_PICTURE_TYPE_I : AV_PICTURE_TYPE_NONE;
    track->firstFrame = 0;
    int64_t mapped = av_gettime_relative();
    track->usMap += mapped - began;
    if ((status = avcodec_send_frame(encoder, input)) < 0) return status;
    status = receive_video(cursor, track);
    track->usEncode += av_gettime_relative() - mapped;
    return status;
}

/// The later field's lines of a plane, `first` on, every other one: where a pixel differs from the lines above and
/// below in the same direction (combing: the two fields caught different moments), it becomes their average; still
/// parts keep both fields' detail. A negative `threshold` averages every pixel.
static void deinterlace_plane(uint8_t *data, int linesize, int width, int height, int first, int threshold) {
    for (int y = first; y < height; y += 2) {
        uint8_t *row = data + (ptrdiff_t)y * linesize;
        const uint8_t *above = y > 0 ? row - linesize : row + linesize;
        const uint8_t *below = y + 1 < height ? row + linesize : above;
        for (int x = 0; x < width; x++) {
            int a = above[x], b = below[x], c = row[x];
            if (threshold < 0 || (c - a) * (c - b) > threshold) row[x] = (uint8_t)((a + b + 1) >> 1);
        }
    }
}

/// Interlaced broadcast video (1080i): AVPlayer on an iPhone, iPad or Apple TV shows both fields woven, a double
/// picture wherever anything moves. `*input` becomes a copy with the later field rebuilt where it combs.
static int deinterlace(Track *track, AVFrame **input) {
    AVFrame *source = *input;
    if (!(source->flags & AV_FRAME_FLAG_INTERLACED)) return 0;
    if (source->format != AV_PIX_FMT_YUV420P && source->format != AV_PIX_FMT_NV12) return 0;
    int status;
    if (source != track->scaled) {
        if (!track->woven && !(track->woven = av_frame_alloc())) return AVERROR(ENOMEM);
        av_frame_unref(track->woven);
        track->woven->format = source->format;
        track->woven->width = source->width;
        track->woven->height = source->height;
        if ((status = av_frame_get_buffer(track->woven, 0)) < 0) return status;
        if ((status = av_frame_copy(track->woven, source)) < 0) return status;
        if ((status = av_frame_copy_props(track->woven, source)) < 0) return status;
        source = track->woven;
    }
    // Top field first: the bottom (odd) lines are the later field.
    int first = source->flags & AV_FRAME_FLAG_TOP_FIELD_FIRST ? 1 : 0;
    deinterlace_plane(source->data[0], source->linesize[0], source->width, source->height, first, 100);
    if (source->format == AV_PIX_FMT_NV12) {
        deinterlace_plane(source->data[1], source->linesize[1], source->width, (source->height + 1) / 2, first, -1);
    } else {
        for (int plane = 1; plane < 3; plane++)
            deinterlace_plane(source->data[plane], source->linesize[plane], (source->width + 1) / 2, (source->height + 1) / 2, first, -1);
    }
    source->flags &= ~(AV_FRAME_FLAG_INTERLACED | AV_FRAME_FLAG_TOP_FIELD_FIRST);
    *input = source;
    return 0;
}

static int take_frame(TVMCursor *cursor, Track *track, AVFrame *frame) {
    if (frame->best_effort_timestamp == AV_NOPTS_VALUE) return 0;
    int64_t time = av_rescale_q(frame->best_effort_timestamp, track->in->time_base, AV_TIME_BASE_Q);
    if (time < cursor->start - TOLERANCE) return 0;
    if (cursor->end >= 0 && time >= cursor->end - TOLERANCE) {
        track->ended = 1;
        return hold(track, frame);
    }
    return encode_video(cursor, track, frame);
}

static int convert_video(TVMCursor *cursor, Track *track, AVPacket *packet) {
    int status;
    if (!track->decoder && (status = open_decoder(track)) < 0) return status;
    int64_t began = av_gettime_relative();
    status = avcodec_send_packet(track->decoder, packet);
    track->usDecode += av_gettime_relative() - began;
    if (status < 0 && status != AVERROR(EAGAIN) && status != AVERROR_EOF) return 0;
    while (began = av_gettime_relative(), (status = avcodec_receive_frame(track->decoder, cursor->frame)) >= 0) {
        track->usDecode += av_gettime_relative() - began;
        status = take_frame(cursor, track, cursor->frame);
        av_frame_unref(cursor->frame);
        if (status < 0) return status;
    }
    return status == AVERROR(EAGAIN) || status == AVERROR_EOF ? 0 : status;
}

static int finish_video(TVMCursor *cursor, Track *track) {
    if (!track->encoder) return 0;
    int status = mapper_drain(cursor, track, 1);
    if (status < 0) { mapper_discard(track->mapper); return status; }
    status = avcodec_send_frame(track->encoder, NULL);
    if (status >= 0) status = receive_video(cursor, track);
    avcodec_free_context(&track->encoder);
    return status;
}

// MARK: Segments

/// The decode time of the next copied video packet in decode order: packet i decodes at the (i - reorder)-th
/// smallest presentation time, which no later packet can undercut; the first ones count back from the segment's
/// keyframe one frame at a time. Never earlier than the previous packet's.
static int64_t decode_time(Track *track, int64_t pts) {
    int count = track->windowCount, at = count;
    while (at > 0 && track->window[at - 1] > pts) { track->window[at] = track->window[at - 1]; at--; }
    track->window[at] = pts;
    track->windowCount = ++count;
    int64_t dts;
    if (count > track->reorder) {
        dts = track->window[0];
        memmove(track->window, track->window + 1, (count - 1) * sizeof(int64_t));
        track->windowCount--;
    } else dts = track->window[0] - (int64_t)(track->reorder - track->decoded) * track->frameDuration;
    track->decoded++;
    if (track->lastDts != AV_NOPTS_VALUE && dts + track->outOffset <= track->lastDts) dts = track->lastDts - track->outOffset + 1;
    return dts;
}

static int64_t packet_time(const Track *track, const AVPacket *packet) {
    int64_t value = packet->pts != AV_NOPTS_VALUE ? packet->pts : packet->dts;
    return value == AV_NOPTS_VALUE ? AV_NOPTS_VALUE : av_rescale_q(value, track->in->time_base, AV_TIME_BASE_Q);
}

/// Sends a packet where it belongs: this segment's output, the queue for the next one, or nowhere.
/// The packet is left empty either way.
static int route(TVMCursor *cursor, AVPacket *packet) {
    int index = packet->stream_index < (int)cursor->input->format->nb_streams ? cursor->trackOf[packet->stream_index] : -1;
    if (index < 0) { av_packet_unref(packet); return 0; }
    Track *track = &cursor->tracks[index];
    int64_t time = packet_time(track, packet);
    if (time != AV_NOPTS_VALUE && time > cursor->readPosition) cursor->readPosition = time;
    int past = cursor->end >= 0 && time != AV_NOPTS_VALUE && time >= cursor->end;
    int status = 0;
    if (!cursor->active[index] || track->type == AVMEDIA_TYPE_SUBTITLE) {
        if (past) return push_pending(cursor, packet);
        if (cursor->active[index] && time != AV_NOPTS_VALUE && cursor->cue) {
            int64_t length = packet->duration > 0 ? av_rescale_q(packet->duration, track->in->time_base, AV_TIME_BASE_Q) : -1;
            // A line read before the segment's start that is still on screen at it belongs to this segment too (#576).
            if (time >= cursor->start - TOLERANCE || (length > 0 && time + length > cursor->start))
                cursor->cue(cursor->context, index, time, length >= 0 ? time + length : -1, packet->data, packet->size);
        }
        // An inactive converted video track restarts at a keyframe when it is wanted again.
        if (!cursor->active[index]) track->started = 0;
        av_packet_unref(packet);
        return 0;
    }
    if (track->ended) return push_pending(cursor, packet);
    if (track->type == AVMEDIA_TYPE_VIDEO) {
        int key = (packet->flags & AV_PKT_FLAG_KEY) != 0;
        if (track->spec.mode == TVMModeCopy) {
            if (!track->started) {
                if (!key || time == AV_NOPTS_VALUE || time < cursor->start - TOLERANCE) { av_packet_unref(packet); return 0; }
                if (cursor->end >= 0 && time >= cursor->end - TOLERANCE) {
                    // No keyframe in the whole segment (a long GOP in a file without an index): it shows the
                    // next one, which also begins the next segment, rather than coming out empty.
                    track->ended = 1;
                    AVPacket *frame = av_packet_clone(packet);
                    if (!frame) { av_packet_unref(packet); return AVERROR(ENOMEM); }
                    av_packet_rescale_ts(frame, track->in->time_base, track->outBase);
                    if (frame->pts != AV_NOPTS_VALUE) frame->dts = decode_time(track, frame->pts);
                    status = write_out(track, frame);
                    av_packet_free(&frame);
                    if (status < 0) { av_packet_unref(packet); return status; }
                    return push_pending(cursor, packet);
                }
                track->started = 1;
            } else if (key && cursor->end >= 0 && time != AV_NOPTS_VALUE && time >= cursor->end - TOLERANCE) {
                track->ended = 1;
                return push_pending(cursor, packet);
            }
            av_packet_rescale_ts(packet, track->in->time_base, track->outBase);
            if (packet->pts != AV_NOPTS_VALUE) packet->dts = decode_time(track, packet->pts);
            status = write_out(track, packet);
        } else {
            if (!track->started) {
                if (!key) { av_packet_unref(packet); return 0; }
                if (track->decoder) avcodec_flush_buffers(track->decoder);
                track->started = 1;
            }
            status = convert_video(cursor, track, packet);
        }
    } else if (track->type == AVMEDIA_TYPE_AUDIO) {
        // Converted sound goes on past the end until the encoder has given every packet before it (#4332).
        if (past && (track->spec.mode == TVMModeCopy || track->reached)) { track->ended = 1; return push_pending(cursor, packet); }
        if (time != AV_NOPTS_VALUE && time < FFMAX(cursor->start, cursor->audioNotBefore)) { av_packet_unref(packet); return 0; }
        track->started = 1;
        status = track->spec.mode == TVMModeCopy ? copy_audio(track, packet) : convert_audio(cursor, track, packet);
        if (past && track->reached) track->ended = 1;
    }
    av_packet_unref(packet);
    return status;
}

/// Whether every active track has reached the segment's end. Subtitles have no packet at each boundary:
/// theirs is reached once the reader is past it.
static int finished(TVMCursor *cursor) {
    if (cursor->end < 0) return 0;
    int reached = cursor->readPosition != INT64_MIN && cursor->readPosition >= cursor->end;
    for (int i = 0; i < cursor->count; i++) {
        Track *track = &cursor->tracks[i];
        if (!cursor->active[i] || track->ended) continue;
        if (track->type == AVMEDIA_TYPE_SUBTITLE) { if (!reached) return 0; continue; }
        // A track can pause (an audio gap, or audio that stops early): don't read on forever for it.
        // Copied video that has begun must reach its next keyframe, or the next segment would lose the frames between.
        int64_t wait = track->type == AVMEDIA_TYPE_VIDEO && track->spec.mode == TVMModeCopy && track->started ? MAXGOP : LOOKAHEAD;
        if (cursor->readPosition != INT64_MIN && cursor->readPosition >= cursor->end + wait) continue;
        return 0;
    }
    return 1;
}

static int64_t indexed_until(AVStream *st) {
    int count = avformat_index_get_entries_count(st);
    const AVIndexEntry *entry = count > 0 ? avformat_index_get_entry(st, count - 1) : NULL;
    return entry ? av_rescale_q(entry->timestamp, st->time_base, AV_TIME_BASE_Q) : INT64_MIN;
}

/// Without an index that reaches the time, FFmpeg would read every packet up to it (a whole download for a
/// remote FLV). A byte position from the average bit rate, corrected until the reader lands a little before
/// the time, costs a few short reads. MPEG streams search by timestamp on their own.
static int seek_by_bytes(TVMCursor *cursor, int64_t start) {
    AVFormatContext *format = cursor->input->format;
    int64_t size = cursor->input->size, duration = format->duration;
    const char *name = format->iformat->name;
    if (size <= 0 || duration <= 0 || !strcmp(name, "mpegts") || !strcmp(name, "mpeg")) return AVERROR(ENOSYS);
    if (cursor->videoStream < 0 || start <= indexed_until(format->streams[cursor->videoStream]) + UNINDEXED) return AVERROR(ENOSYS);
    int64_t first = format->start_time == AV_NOPTS_VALUE ? 0 : format->start_time;
    int64_t target = start - 15000000;
    for (int attempt = 0; attempt < 6; attempt++) {
        int64_t position = av_rescale(FFMAX(target - first, 0), size, duration);
        int status = av_seek_frame(format, -1, FFMIN(position, size - 1), AVSEEK_FLAG_BYTE);
        if (status < 0) return status;
        int64_t time = AV_NOPTS_VALUE;
        for (int read = 0; read < 2000 && time == AV_NOPTS_VALUE; read++) {
            if ((status = av_read_frame(format, cursor->packet)) < 0) return status;
            int index = cursor->packet->stream_index < (int)format->nb_streams ? cursor->trackOf[cursor->packet->stream_index] : -1;
            if (index >= 0) time = packet_time(&cursor->tracks[index], cursor->packet);
            if (time == AV_NOPTS_VALUE) av_packet_unref(cursor->packet);
        }
        if (time == AV_NOPTS_VALUE) return AVERROR_INVALIDDATA;
        // Landed after the time, or far before it: move by the miss, and a margin when too late.
        if ((time > start || time < start - 60000000) && position > 0 && attempt < 5) {
            av_packet_unref(cursor->packet);
            target -= time > start ? time - start + 15000000 : time - (start - 15000000);
            continue;
        }
        return push_pending(cursor, cursor->packet);
    }
    return AVERROR(ENOSYS);
}

static int reposition(TVMCursor *cursor, int64_t start) {
    clear_pending(cursor);
    for (int i = 0; i < cursor->count; i++) reset_track(&cursor->tracks[i]);
    cursor->eof = 0;
    AVFormatContext *format = cursor->input->format;
    // The first segment starts where the reader already is: nothing to seek.
    int64_t first = format->start_time == AV_NOPTS_VALUE ? 0 : format->start_time;
    if (cursor->untouched && start <= first + 500000) return 0;
    int status = seek_by_bytes(cursor, start);
    if (status >= 0) return status;
    clear_pending(cursor);
    if (cursor->videoStream >= 0) {
        AVStream *st = format->streams[cursor->videoStream];
        status = av_seek_frame(format, cursor->videoStream, av_rescale_q(start + TOLERANCE, AV_TIME_BASE_Q, st->time_base), AVSEEK_FLAG_BACKWARD);
    } else status = av_seek_frame(format, -1, start + TOLERANCE, AVSEEK_FLAG_BACKWARD);
    if (status < 0) status = avformat_seek_file(format, -1, INT64_MIN, start, start, 0);
    if (status < 0 && start <= first + 500000) status = avformat_seek_file(format, -1, INT64_MIN, INT64_MIN, INT64_MAX, AVSEEK_FLAG_BYTE);
    return status;
}

/// Whether an HEVC track's decoder configuration lacks the parameter sets a decoder needs: an hvcC record whose
/// arrays hold no SPS or no PPS. Dolby's MP4 packager writes such a record (DV 5 and 8 files tagged `hev1`, "DOVI
/// Coding"); the sets are in the stream itself. Copied as they are, the initialization segment's hvcC is empty too and
/// AVPlayer fails at once with CoreMedia error -4 (#769, #1644). Extradata that isn't an hvcC record is not judged.
static int hvcc_lacks_parameter_sets(const AVCodecParameters *par) {
    const uint8_t *data = par->extradata;
    int size = par->extradata_size;
    if (par->codec_id != AV_CODEC_ID_HEVC || size < 23 || data[0] != 1) return 0;
    int sps = 0, pps = 0, at = 23;
    for (int array = 0; array < data[22]; array++) {
        if (at + 3 > size) return 1;
        int type = data[at] & 0x3f, count = AV_RB16(data + at + 1);
        at += 3;
        for (int i = 0; i < count; i++) {
            if (at + 2 > size) return 1;
            at += 2 + AV_RB16(data + at);
            if (at > size) return 1;
            if (type == 33) sps++;
            else if (type == 34) pps++;
        }
    }
    return !sps || !pps;
}

/// Completes such a record from the parameter sets in `packet` (the track's first, a keyframe): its NAL units have
/// the record's length size. The record's own header (profile, level, chroma, bit depth, length size) is kept.
/// False, and the record as it was, when the packet carries no SPS and PPS.
static int complete_hvcc(AVCodecParameters *par, const AVPacket *packet) {
    const int lengthSize = (par->extradata[21] & 3) + 1;
    const uint8_t *units[3] = {NULL, NULL, NULL};   // VPS, SPS, PPS
    int sizes[3] = {0, 0, 0};
    for (int at = 0; at + lengthSize <= packet->size;) {
        uint32_t length = 0;
        for (int i = 0; i < lengthSize; i++) length = length << 8 | packet->data[at + i];
        at += lengthSize;
        if (length == 0 || length > (uint32_t)(packet->size - at)) break;
        int type = (packet->data[at] >> 1) & 0x3f;
        if (type >= 32 && type <= 34 && !units[type - 32] && length <= 0xffff) { units[type - 32] = packet->data + at; sizes[type - 32] = (int)length; }
        at += (int)length;
    }
    if (!units[1] || !units[2]) return 0;
    int size = 23;
    for (int i = 0; i < 3; i++) if (units[i]) size += 5 + sizes[i];
    uint8_t *record = av_mallocz(size + AV_INPUT_BUFFER_PADDING_SIZE);
    if (!record) return 0;
    memcpy(record, par->extradata, 22);
    int at = 23, arrays = 0;
    for (int i = 0; i < 3; i++) {
        if (!units[i]) continue;
        record[at] = 0x80 | (32 + i);   // array_completeness, NAL unit type
        AV_WB16(record + at + 1, 1);
        AV_WB16(record + at + 3, sizes[i]);
        memcpy(record + at + 5, units[i], sizes[i]);
        at += 5 + sizes[i];
        arrays++;
    }
    record[22] = arrays;
    av_freep(&par->extradata);
    par->extradata = record;
    par->extradata_size = size;
    return 1;
}

/// Reads from the start to the track's first packet. The reader is left there, so the next segment seeks.
static int load_sample(TVMCursor *cursor, Track *track) {
    if (track->sample) return 0;
    AVFormatContext *format = cursor->input->format;
    clear_pending(cursor);
    cursor->nextStart = INT64_MIN;
    cursor->untouched = 0;
    int status = avformat_seek_file(format, -1, INT64_MIN, format->start_time == AV_NOPTS_VALUE ? 0 : format->start_time, INT64_MAX, 0);
    if (status < 0) status = av_seek_frame(format, -1, 0, AVSEEK_FLAG_BYTE);
    if (status < 0) return status;
    for (int read = 0; read < 10000; read++) {
        if ((status = av_read_frame(format, cursor->packet)) < 0) return status;
        if (cursor->packet->stream_index == track->in->index && cursor->packet->size > 0) {
            track->sample = av_packet_alloc();
            if (!track->sample) { av_packet_unref(cursor->packet); return AVERROR(ENOMEM); }
            av_packet_move_ref(track->sample, cursor->packet);
            return 0;
        }
        av_packet_unref(cursor->packet);
    }
    return AVERROR_STREAM_NOT_FOUND;
}

int tvm_cursor_init(TVMCursor *cursor, int index, void *context, TVMWriteFunction write, char *error, int errorSize) {
    if (index < 0 || index >= cursor->count) return fail(error, errorSize, AVERROR(EINVAL), "init");
    Track *track = &cursor->tracks[index];
    if (track->type != AVMEDIA_TYPE_VIDEO && track->type != AVMEDIA_TYPE_AUDIO) return fail(error, errorSize, AVERROR(EINVAL), "init");
    AVCodecContext *encoder = NULL;
    int status = 0;
    if (converts_audio(track)) status = open_audio_encoder(track, &encoder);
    else if (track->spec.mode == TVMModeH264 || track->spec.mode == TVMModeHEVC) status = open_video_encoder(track, &encoder);
    if (status < 0) return fail(error, errorSize, status, "encoder");
    if (track->delayed && !encoder && (status = load_sample(cursor, track)) < 0) return fail(error, errorSize, status, "first packet");
    // The record the track's every writer copies, completed once from its first keyframe.
    if (!encoder && hvcc_lacks_parameter_sets(track->in->codecpar)) {
        if ((status = load_sample(cursor, track)) < 0) return fail(error, errorSize, status, "first packet");
        if (complete_hvcc(track->in->codecpar, track->sample)) av_log(NULL, AV_LOG_INFO, "hvcC completed from the stream\n");
    }
    cursor->context = context;
    cursor->write = write;
    AVFormatContext *saved = track->mux;
    int64_t fragmentStart = track->fragmentStart, lastDts = track->lastDts, nextSample = track->nextSample;
    track->mux = NULL;
    status = open_mux(track, encoder, 1);
    if (status >= 0 && track->delayed && !encoder) {
        // The moov comes out with the first fragment; the box filter keeps it and drops the fragment.
        AVPacket *packet = av_packet_clone(track->sample);
        if (!packet) status = AVERROR(ENOMEM);
        else {
            av_packet_rescale_ts(packet, track->in->time_base, track->outBase);
            if (packet->dts == AV_NOPTS_VALUE) packet->dts = packet->pts;
            status = write_out(track, packet);
            av_packet_free(&packet);
        }
        if (status >= 0) status = close_mux(track);
    }
    if (track->mux) { avio_flush(track->mux->pb); free_mux(&track->mux); }
    track->mux = saved;
    track->fragmentStart = fragmentStart; track->lastDts = lastDts; track->nextSample = nextSample;
    avcodec_free_context(&encoder);
    cursor->write = NULL;
    return status < 0 ? fail(error, errorSize, status, "header") : 0;
}

int tvm_cursor_segment(TVMCursor *cursor, int64_t start, int64_t end, const uint8_t *active, void *context,
                       TVMWriteFunction write, TVMCueFunction cue, char *error, int errorSize) {
    cursor->context = context; cursor->write = write; cursor->cue = cue; cursor->active = active;
    cursor->start = start; cursor->end = end;
    cursor->readPosition = INT64_MIN;
    // A read given up for another segment (or one that failed) leaves its error on the reader for good, and FFmpeg
    // hands a reader's old error back in place of the end of the file: the last segment then failed every time it
    // was asked for, and the film never reached its end (#5148). Each segment starts with a reader that has none.
    if (cursor->input->format->pb) cursor->input->format->pb->error = 0;
    int status = 0;
    if (cursor->nextStart == INT64_MIN || start != cursor->nextStart) {
        if ((status = reposition(cursor, start)) < 0) { fail(error, errorSize, status, "seek"); goto done; }
    } else {
        // Going on from the previous segment: its packets and frames past the end begin this one.
        for (int i = 0; i < cursor->count; i++) {
            Track *track = &cursor->tracks[i];
            track->ended = 0;
            if (track->type == AVMEDIA_TYPE_VIDEO && track->spec.mode == TVMModeCopy) track->started = 0;
            // Sound left out of this segment starts afresh when it is wanted again, not with what it held.
            if (converts_audio(track) && !active[i] && track->encoder) reset_track(track);
            track->reached = 0;
        }
    }
    cursor->untouched = 0;
    cursor->usRead = 0;
    int64_t segmentBegan = av_gettime_relative();
    for (int i = 0; i < cursor->count; i++) {
        Track *track = &cursor->tracks[i];
        track->usDecode = track->usMap = track->usEncode = 0;
        track->frames = track->hwDecoded = track->reshaped = 0;
        if (track->mapper) { pthread_mutex_lock(&track->mapper->lock); track->mapper->usBusy = 0; pthread_mutex_unlock(&track->mapper->lock); }
    }
    for (int i = 0; i < cursor->count; i++) {
        Track *track = &cursor->tracks[i];
        if (!active[i] || (track->type != AVMEDIA_TYPE_VIDEO && track->type != AVMEDIA_TYPE_AUDIO)) continue;
        // A converted track's writer takes its parameters from the encoder: audio keeps one across
        // segments (its priming would otherwise gap every segment), video opens one per segment.
        if (converts_audio(track) && !track->encoder) status = open_audio_encoder(track, &track->encoder);
        else if (track->type == AVMEDIA_TYPE_VIDEO && track->spec.mode != TVMModeCopy) {
            avcodec_free_context(&track->encoder);
            status = open_video_encoder(track, &track->encoder);
            track->firstFrame = 1;
            track->lastFramePts = AV_NOPTS_VALUE;
        }
        if (status >= 0) status = open_mux(track, track->spec.mode == TVMModeCopy ? NULL : track->encoder, 0);
        // The sound the segment before encoded past its end begins this one.
        for (int j = 0; j < track->carriedCount && status >= 0; j++) status = write_out(track, track->carried[j]);
        drop_carried(track);
        if (status < 0) { fail(error, errorSize, status, "writer"); goto done; }
        if (track->type == AVMEDIA_TYPE_VIDEO && track->spec.mode == TVMModeCopy) {
            // One frame more than the stream says it reorders: a later decode time costs nothing.
            track->reorder = FFMIN(16, FFMAX(track->in->codecpar->video_delay, 0) + 1);
            AVRational rate = track->in->avg_frame_rate.num && track->in->avg_frame_rate.den ? track->in->avg_frame_rate : track->in->r_frame_rate;
            track->frameDuration = rate.num && rate.den ? av_rescale_q(1, av_inv_q(rate), track->outBase) : track->outBase.den / 24;
            track->windowCount = track->decoded = 0;
        }
    }
    // Converted frames decoded past the previous segment's end begin this one.
    for (int i = 0; i < cursor->count; i++) {
        Track *track = &cursor->tracks[i];
        if (!active[i] || track->type != AVMEDIA_TYPE_VIDEO || track->spec.mode == TVMModeCopy || !track->heldCount) continue;
        int count = track->heldCount;
        AVFrame **frames = av_malloc_array(count, sizeof(AVFrame *));
        if (!frames) { status = fail(error, errorSize, AVERROR(ENOMEM), "video"); goto done; }
        memcpy(frames, track->held, count * sizeof(AVFrame *));
        track->heldCount = 0;
        for (int j = 0; j < count; j++) {
            if (status >= 0) status = take_frame(cursor, track, frames[j]);
            av_frame_free(&frames[j]);
        }
        av_free(frames);
        if (status < 0) { fail(error, errorSize, status, "video"); goto done; }
    }
    // Only what the previous segment queued is replayed; what this one queues is for the next.
    int replay = cursor->pendingCount;
    while (!finished(cursor)) {
        AVPacket *queued = replay > 0 ? (replay--, pop_pending(cursor)) : NULL;
        if (!queued) {
            if (cursor->eof) break;
            int64_t began = av_gettime_relative();
            status = av_read_frame(cursor->input->format, cursor->packet);
            cursor->usRead += av_gettime_relative() - began;
            if (status == AVERROR_EOF) { cursor->eof = 1; status = 0; break; }
            if (status < 0) { fail(error, errorSize, status, "read"); goto done; }
        }
        status = route(cursor, queued ? queued : cursor->packet);
        av_packet_free(&queued);
        if (status < 0) { fail(error, errorSize, status, "write"); goto done; }
    }
    if (cursor->eof && !cursor->pendingCount) {
        // The end of the file: what the converters still hold belongs to this, the last segment.
        for (int i = 0; i < cursor->count; i++) {
            Track *track = &cursor->tracks[i];
            if (!active[i] || track->spec.mode == TVMModeCopy || !track->decoder) continue;
            status = track->type == AVMEDIA_TYPE_VIDEO ? convert_video(cursor, track, NULL) : convert_audio(cursor, track, NULL);
            if (status < 0) { fail(error, errorSize, status, "flush"); goto done; }
        }
    }
    for (int i = 0; i < cursor->count; i++) {
        Track *track = &cursor->tracks[i];
        if (!active[i] || track->type != AVMEDIA_TYPE_VIDEO || track->spec.mode == TVMModeCopy) continue;
        if ((status = finish_video(cursor, track)) < 0) { fail(error, errorSize, status, "encode"); goto done; }
    }
    for (int i = 0; i < cursor->count; i++) {
        if ((status = close_mux(&cursor->tracks[i])) < 0) { fail(error, errorSize, status, "finish"); goto done; }
    }
    for (int i = 0; i < cursor->count; i++) {
        Track *track = &cursor->tracks[i];
        if (!active[i] || track->type != AVMEDIA_TYPE_VIDEO || track->spec.mode == TVMModeCopy) continue;
        const AVCodecParameters *par = track->in->codecpar;
        double fps = av_q2d(track->in->avg_frame_rate.den ? track->in->avg_frame_rate : track->in->r_frame_rate);
        int64_t busy = 0;
        if (track->mapper) { pthread_mutex_lock(&track->mapper->lock); busy = track->mapper->usBusy; pthread_mutex_unlock(&track->mapper->lock); }
        // Seconds of picture against seconds of work (the download's waits left out).
        double made = fps > 0 ? track->frames * (track->halve ? 2 : 1) / fps : 0;
        double spent = (av_gettime_relative() - segmentBegan - cursor->usRead) / 1e6;
        av_log(NULL, AV_LOG_WARNING, "convert frames=%d hw=%d read=%lld decode=%lld wait=%lld busy=%lld encode=%lld ms in=%dx%d %s fps=%.2f halve=%d speed=%.2f toneMap=%d dovi=%d out=%dx%d\n",
               track->frames, track->hwDecoded, (long long)(cursor->usRead / 1000), (long long)(track->usDecode / 1000),
               (long long)(track->usMap / 1000), (long long)(busy / 1000), (long long)(track->usEncode / 1000), par->width, par->height,
               av_get_pix_fmt_name(par->format) ?: "-", fps, track->halve, spent > 0 ? made / spent : 0, track->spec.toneMap, track->reshaped, track->spec.width, track->spec.height);
        // Too slow to keep up at full rate: half the rate from the next segment on, for this file.
        if (track->spec.toneMap && !track->halve && fps > 31 && made > 1 && made < spent * 1.15) {
            cursor->input->halveVideo = 1;
            av_log(NULL, AV_LOG_WARNING, "convert too slow for %.0f fps; half the rate from now on\n", fps);
        }
    }
    cursor->nextStart = end >= 0 && !(cursor->eof && !cursor->pendingCount) ? end : INT64_MIN;
    cursor->write = NULL; cursor->cue = NULL; cursor->context = NULL;
    return 0;
done:
    for (int i = 0; i < cursor->count; i++) {
        Track *track = &cursor->tracks[i];
        free_mux(&track->mux);
        mapper_discard(track->mapper);
        if (track->type == AVMEDIA_TYPE_VIDEO) avcodec_free_context(&track->encoder);
    }
    cursor->nextStart = INT64_MIN;
    cursor->write = NULL; cursor->cue = NULL; cursor->context = NULL;
    return status < 0 ? status : AVERROR_UNKNOWN;
}

// MARK: - Rewrap

/// tx3g's sample description, as FFmpeg's mov_text encoder writes it: centred at the bottom, white text.
static const uint8_t text_sample_entry[] = {
    0x00, 0x00, 0x00, 0x00,                         // displayFlags
    0x01, 0xFF,                                     // horizontal and vertical justification
    0x00, 0x00, 0x00, 0x00,                         // background colour
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // default text box
    0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x12, // style: characters, font 1, plain, 18
    0xFF, 0xFF, 0xFF, 0xFF,                         // text colour
    0x00, 0x00, 0x00, 0x12, 'f', 't', 'a', 'b',     // font table: one font, Serif
    0x00, 0x01, 0x00, 0x01, 0x05, 'S', 'e', 'r', 'i', 'f',
};

static int file_read(void *context, int64_t offset, uint8_t *buffer, int size) {
    ssize_t count = pread((int)(intptr_t)context, buffer, size, offset);
    return count < 0 ? -1 : (int)count;
}

TVMInput *tvm_open_file(const char *path, char *error, int errorSize) {
    int descriptor = open(path, O_RDONLY);
    if (descriptor < 0) { fail(error, errorSize, AVERROR(errno), "open"); return NULL; }
    struct stat info;
    if (fstat(descriptor, &info) != 0) { fail(error, errorSize, AVERROR(errno), "open"); close(descriptor); return NULL; }
    TVMInput *input = tvm_open((void *)(intptr_t)descriptor, file_read, NULL, info.st_size, error, errorSize);
    if (!input) { close(descriptor); return NULL; }
    input->descriptor = descriptor;
    return input;
}

static int output_write(void *opaque, const uint8_t *bytes, int size) {
    return fwrite(bytes, 1, size, opaque) == (size_t)size ? size : AVERROR(EIO);
}

static int64_t output_seek(void *opaque, int64_t offset, int whence) {
    if (whence & AVSEEK_SIZE) return AVERROR(ENOSYS);
    return fseeko(opaque, offset, whence & ~AVSEEK_FORCE) == 0 ? ftello(opaque) : AVERROR(EIO);
}

int tvm_rewrap(TVMInput *input, const int *streams, int count, int dolbyVision, const char *path, void *context,
               TVMTextFunction text, TVMProgressFunction progress, char *error, int errorSize) {
    // A reader of its own from the very start: going back to the first keyframe, as the input did, would leave out
    // the sound and subtitles before it (a picture often starts seconds after them).
    TVMInput *reader = open_input(input->context, input->read, input->interrupted, input->size, 0, 0, error, errorSize);
    if (!reader) return AVERROR(EIO);
    if (reader->format->nb_streams != input->format->nb_streams) {
        tvm_close(reader);
        return fail(error, errorSize, AVERROR(EINVAL), "streams");
    }
    AVFormatContext *format = reader->format, *mux = NULL;
    FILE *file = NULL;
    AVPacket *packet = av_packet_alloc(), *sample = av_packet_alloc();
    int *outOf = av_malloc_array(format->nb_streams, sizeof(int));
    int64_t *lastDts = av_malloc_array(count > 0 ? count : 1, sizeof(int64_t));
    uint8_t *line = av_malloc(4096);
    // Copied video's decode times, rebuilt from presentation times as the cursor does (Matroska stores only those).
    int64_t window[17];
    int windowCount = 0, reorder = 1, decoded = 0, video = -1;
    int64_t frameDuration = 1;
    int status = packet && sample && outOf && lastDts && line ? 0 : AVERROR(ENOMEM);
    if (status < 0) { fail(error, errorSize, status, "rewrap"); goto done; }
    for (unsigned i = 0; i < format->nb_streams; i++) outOf[i] = -1;
    if ((status = avformat_alloc_output_context2(&mux, NULL, "mp4", NULL)) < 0) { fail(error, errorSize, status, "writer"); goto done; }
    for (int i = 0; i < count; i++) {
        if (streams[i] < 0 || streams[i] >= (int)format->nb_streams) { status = fail(error, errorSize, AVERROR(EINVAL), "stream"); goto done; }
        AVStream *in = format->streams[streams[i]], *st = avformat_new_stream(mux, NULL);
        if (!st) { status = fail(error, errorSize, AVERROR(ENOMEM), "stream"); goto done; }
        if (in->codecpar->codec_type == AVMEDIA_TYPE_SUBTITLE) {
            // Text subtitles become tx3g, which an MP4 carries and AVPlayer lists; `text` gives each cue's plain text.
            st->codecpar->codec_type = AVMEDIA_TYPE_SUBTITLE;
            st->codecpar->codec_id = AV_CODEC_ID_MOV_TEXT;
            st->codecpar->extradata = av_mallocz(sizeof text_sample_entry + AV_INPUT_BUFFER_PADDING_SIZE);
            if (!st->codecpar->extradata) { status = fail(error, errorSize, AVERROR(ENOMEM), "stream"); goto done; }
            memcpy(st->codecpar->extradata, text_sample_entry, sizeof text_sample_entry);
            st->codecpar->extradata_size = sizeof text_sample_entry;
            st->time_base = (AVRational){1, 1000};
        } else {
            if ((status = avcodec_parameters_copy(st->codecpar, in->codecpar)) < 0) { fail(error, errorSize, status, "stream"); goto done; }
            st->codecpar->codec_tag = 0;
            st->time_base = in->time_base;
            if (in->codecpar->codec_type == AVMEDIA_TYPE_VIDEO) {
                if (st->codecpar->codec_id == AV_CODEC_ID_HEVC)
                    st->codecpar->codec_tag = dolbyVision == TVMDolbyVisionDVH1 ? MKTAG('d', 'v', 'h', '1') : MKTAG('h', 'v', 'c', '1');
                if (dolbyVision == TVMDolbyVisionDrop)
                    av_packet_side_data_remove(st->codecpar->coded_side_data, &st->codecpar->nb_coded_side_data, AV_PKT_DATA_DOVI_CONF);
                else if (dolbyVision == TVMDolbyVisionP81) describe_p81(st->codecpar);
                st->avg_frame_rate = in->avg_frame_rate;
                if (!st->codecpar->sample_aspect_ratio.num) st->codecpar->sample_aspect_ratio = in->sample_aspect_ratio;
                // The colours the input found in the picture when its container named none.
                const AVCodecParameters *probed = input->format->streams[streams[i]]->codecpar;
                if (st->codecpar->color_trc == AVCOL_TRC_UNSPECIFIED) {
                    st->codecpar->color_trc = probed->color_trc;
                    st->codecpar->color_primaries = probed->color_primaries;
                    st->codecpar->color_space = probed->color_space;
                }
                video = i;
                reorder = FFMIN(16, FFMAX(in->codecpar->video_delay, 0) + 1);
                AVRational rate = in->avg_frame_rate.num && in->avg_frame_rate.den ? in->avg_frame_rate : in->r_frame_rate;
                frameDuration = FFMAX(1, rate.num && rate.den ? av_rescale_q(1, av_inv_q(rate), in->time_base) : av_rescale_q(1, (AVRational){1, 24}, in->time_base));
            } else if (!st->codecpar->frame_size) {
                switch (st->codecpar->codec_id) {
                case AV_CODEC_ID_AAC: st->codecpar->frame_size = 1024; break;
                case AV_CODEC_ID_AC3: case AV_CODEC_ID_EAC3: st->codecpar->frame_size = 1536; break;
                default: break;
                }
            }
        }
        av_dict_copy(&st->metadata, in->metadata, 0);
        st->disposition = in->disposition & (AV_DISPOSITION_DEFAULT | AV_DISPOSITION_FORCED);
        outOf[streams[i]] = i;
        lastDts[i] = AV_NOPTS_VALUE;
    }
    if (!(file = fopen(path, "wb"))) { status = fail(error, errorSize, AVERROR(errno), "create"); goto done; }
    const int bufferSize = 1 << 20;
    uint8_t *buffer = av_malloc(bufferSize);
    mux->pb = buffer ? avio_alloc_context(buffer, bufferSize, 1, file, NULL, output_write, output_seek) : NULL;
    if (!mux->pb) { av_free(buffer); status = fail(error, errorSize, AVERROR(ENOMEM), "writer"); goto done; }
    mux->pb->seekable = AVIO_SEEKABLE_NORMAL;
    // Dolby Vision's dvcC box is "unofficial" to FFmpeg; Apple players read it.
    mux->strict_std_compliance = FF_COMPLIANCE_UNOFFICIAL;
    if ((status = avformat_write_header(mux, NULL)) < 0) { fail(error, errorSize, status, "header"); goto done; }
    for (int64_t packets = 0;; packets++) {
        if (progress && packets % 256 == 0 && progress(context, reader->position)) { status = fail(error, errorSize, AVERROR_EXIT, "cancelled"); goto done; }
        status = av_read_frame(format, packet);
        if (status == AVERROR_EOF) { status = 0; break; }
        if (status < 0) { fail(error, errorSize, status, "read"); goto done; }
        int out = packet->stream_index < (int)format->nb_streams ? outOf[packet->stream_index] : -1;
        if (out < 0) { av_packet_unref(packet); continue; }
        AVStream *in = format->streams[packet->stream_index], *st = mux->streams[out];
        AVPacket *write = packet;
        if (st->codecpar->codec_id == AV_CODEC_ID_MOV_TEXT) {
            int64_t start = packet->pts != AV_NOPTS_VALUE ? packet->pts : packet->dts;
            int size = start == AV_NOPTS_VALUE || !text ? 0 : text(context, out, packet->data, packet->size, line + 2, 4096 - 2);
            if (size <= 0) { av_packet_unref(packet); continue; }
            if ((status = av_new_packet(sample, size + 2)) < 0) { fail(error, errorSize, status, "subtitle"); goto done; }
            AV_WB16(sample->data, size);
            memcpy(sample->data + 2, line + 2, size);
            sample->pts = sample->dts = start;
            // A cue with no end shows for four seconds, as in the repackager.
            sample->duration = packet->duration > 0 ? packet->duration : av_rescale_q(4000000, AV_TIME_BASE_Q, in->time_base);
            av_packet_unref(packet);
            write = sample;
        } else if (out == video && packet->pts != AV_NOPTS_VALUE) {
            int at = windowCount;
            while (at > 0 && window[at - 1] > packet->pts) { window[at] = window[at - 1]; at--; }
            window[at] = packet->pts;
            windowCount++;
            if (windowCount > reorder) {
                packet->dts = window[0];
                memmove(window, window + 1, (windowCount - 1) * sizeof(int64_t));
                windowCount--;
            } else packet->dts = window[0] - (int64_t)(reorder - decoded) * frameDuration;
            decoded++;
        }
        if (write->dts == AV_NOPTS_VALUE) write->dts = write->pts;
        if (write->pts == AV_NOPTS_VALUE) write->pts = write->dts;
        if (write->dts == AV_NOPTS_VALUE) { av_packet_unref(write); continue; }
        if (lastDts[out] != AV_NOPTS_VALUE && write->dts <= lastDts[out]) write->dts = lastDts[out] + 1;
        if (write->pts < write->dts) write->pts = write->dts;
        lastDts[out] = write->dts;
        av_packet_rescale_ts(write, in->time_base, st->time_base);
        write->stream_index = out;
        write->pos = -1;
        if (out == video && dolbyVision == TVMDolbyVisionP81 && (status = packet_p81(write, in->codecpar)) < 0) {
            av_packet_unref(write);
            fail(error, errorSize, status, "write");
            goto done;
        }
        status = av_write_frame(mux, write);
        av_packet_unref(write);
        if (status < 0) { fail(error, errorSize, status, "write"); goto done; }
    }
    if ((status = av_write_trailer(mux)) < 0) { fail(error, errorSize, status, "finish"); goto done; }
    avio_flush(mux->pb);
    if (fflush(file) != 0) status = fail(error, errorSize, AVERROR(EIO), "finish");
done:
    if (mux) {
        if (mux->pb) { av_freep(&mux->pb->buffer); avio_context_free(&mux->pb); }
        avformat_free_context(mux);
    }
    if (file && fclose(file) != 0 && status >= 0) status = fail(error, errorSize, AVERROR(EIO), "finish");
    if (status < 0 && file) remove(path);
    av_packet_free(&packet); av_packet_free(&sample);
    av_free(outOf); av_free(lastDts); av_free(line);
    tvm_close(reader);
    return status < 0 ? status : 0;
}

// MARK: - Bitmap subtitles

struct TVMBitmapDecoder {
    AVCodecContext *codec;
    AVPacket *packet;
};

static int bitmap_codec(enum AVCodecID id) { return id == AV_CODEC_ID_HDMV_PGS_SUBTITLE || id == AV_CODEC_ID_DVD_SUBTITLE; }

int tvm_bitmap_available(const char *codec) {
    const AVCodecDescriptor *descriptor = codec ? avcodec_descriptor_get_by_name(codec) : NULL;
    return descriptor && bitmap_codec(descriptor->id) && avcodec_find_decoder(descriptor->id) != NULL;
}

TVMBitmapDecoder *tvm_bitmap_open(const TVMInput *input, int index) {
    if (!input || index < 0 || index >= (int)input->format->nb_streams) return NULL;
    const AVCodecParameters *parameters = input->format->streams[index]->codecpar;
    if (parameters->codec_type != AVMEDIA_TYPE_SUBTITLE || !bitmap_codec(parameters->codec_id)) return NULL;
    const AVCodec *codec = avcodec_find_decoder(parameters->codec_id);
    if (!codec) return NULL;
    TVMBitmapDecoder *decoder = av_mallocz(sizeof *decoder);
    if (!decoder) return NULL;
    decoder->codec = avcodec_alloc_context3(codec);
    decoder->packet = av_packet_alloc();
    if (!decoder->codec || !decoder->packet || avcodec_parameters_to_context(decoder->codec, parameters) < 0) {
        tvm_bitmap_close(decoder);
        return NULL;
    }
    decoder->codec->pkt_timebase = AV_TIME_BASE_Q;
    if (avcodec_open2(decoder->codec, codec, NULL) < 0) { tvm_bitmap_close(decoder); return NULL; }
    return decoder;
}

int tvm_bitmap_decode(TVMBitmapDecoder *decoder, const uint8_t *data, int size, int64_t time, int64_t duration,
                      TVMBitmapSubtitle *out) {
    memset(out, 0, sizeof *out);
    if (!decoder || !data || size <= 0) return -1;
    // The decoder reads the packet and keeps nothing of it; `data` stays the caller's.
    AVPacket *packet = decoder->packet;
    av_packet_unref(packet);
    packet->data = (uint8_t *)data;
    packet->size = size;
    packet->pts = packet->dts = time;
    packet->duration = duration > 0 ? duration : 0;
    AVSubtitle subtitle;
    int got = 0;
    int status = avcodec_decode_subtitle2(decoder->codec, &subtitle, &got, packet);
    packet->data = NULL; packet->size = 0;
    if (status < 0) return status;
    if (!got) return 0;
    int64_t base = subtitle.pts != AV_NOPTS_VALUE ? subtitle.pts : time;
    out->start = base + (int64_t)subtitle.start_display_time * 1000;
    // PGS leaves the end to the next display set (end_display_time 0 or UINT32_MAX); VobSub usually says.
    uint32_t end = subtitle.end_display_time;
    out->end = end > subtitle.start_display_time && end != UINT32_MAX ? base + (int64_t)end * 1000
             : duration > 0 ? time + duration : -1;
    out->canvasWidth = decoder->codec->width;
    out->canvasHeight = decoder->codec->height;
    for (unsigned i = 0; i < subtitle.num_rects && out->count < (int)(sizeof out->rects / sizeof out->rects[0]); i++) {
        const AVSubtitleRect *rect = subtitle.rects[i];
        if (rect->type != SUBTITLE_BITMAP || rect->w <= 0 || rect->h <= 0 || !rect->data[0] || !rect->data[1]) continue;
        uint8_t *pixels = av_malloc((size_t)rect->w * rect->h * 4);
        if (!pixels) break;
        const uint32_t *palette = (const uint32_t *)rect->data[1];
        for (int y = 0; y < rect->h; y++) {
            const uint8_t *source = rect->data[0] + (size_t)y * rect->linesize[0];
            uint8_t *target = pixels + (size_t)y * rect->w * 4;
            for (int x = 0; x < rect->w; x++) {
                // The palette is 0xAARRGGBB; the picture premultiplied BGRA.
                uint32_t color = source[x] < rect->nb_colors ? palette[source[x]] : 0;
                uint32_t alpha = color >> 24;
                target[4 * x + 0] = (uint8_t)(((color & 0xFF) * alpha + 127) / 255);
                target[4 * x + 1] = (uint8_t)((((color >> 8) & 0xFF) * alpha + 127) / 255);
                target[4 * x + 2] = (uint8_t)((((color >> 16) & 0xFF) * alpha + 127) / 255);
                target[4 * x + 3] = (uint8_t)alpha;
            }
        }
        out->rects[out->count++] = (TVMBitmapRect){ rect->x, rect->y, rect->w, rect->h, pixels };
    }
    avsubtitle_free(&subtitle);
    return 1;
}

void tvm_bitmap_clear(TVMBitmapSubtitle *subtitle) {
    if (!subtitle) return;
    for (int i = 0; i < subtitle->count; i++) av_freep(&subtitle->rects[i].pixels);
    subtitle->count = 0;
}

void tvm_bitmap_close(TVMBitmapDecoder *decoder) {
    if (!decoder) return;
    avcodec_free_context(&decoder->codec);
    av_packet_free(&decoder->packet);
    av_free(decoder);
}

// MARK: Speech audio (generated subtitles, Docs/speech-subtitles.md)

/// One audio stream of an input decoded and resampled to 16 kHz mono float, the sound a speech model listens to. Every
/// other stream is discarded, so a film's picture is read past but never decoded.
struct TVMSpeechAudio {
    TVMInput *input;
    int stream;
    AVCodecContext *decoder;
    SwrContext *resampler;
    AVPacket *packet;
    AVFrame *frame;
    /// What the resampler was set up for: a frame in another layout, rate or format sets it up again.
    AVChannelLayout layout;
    int rate, format;
    /// Decoded samples not handed out yet, and the time of the first (microseconds of the file's clock).
    float *pending;
    int count, capacity;
    int64_t pendingStart;
    /// After a seek: samples before this time are dropped (the demuxer lands on a keyframe before it).
    int64_t notBefore;
    int ended;
};

int tvm_speech_stream(const TVMInput *input, int preferred) {
    if (!input) return -1;
    int found = av_find_best_stream(input->format, AVMEDIA_TYPE_AUDIO, preferred, -1, NULL, 0);
    return found < 0 ? -1 : found;
}

TVMSpeechAudio *tvm_speech_open(TVMInput *input, int stream, char *error, int errorSize) {
    if (!input || stream < 0 || stream >= (int)input->format->nb_streams) { fail(error, errorSize, AVERROR(EINVAL), "stream"); return NULL; }
    const AVCodecParameters *parameters = input->format->streams[stream]->codecpar;
    if (parameters->codec_type != AVMEDIA_TYPE_AUDIO) { fail(error, errorSize, AVERROR(EINVAL), "not audio"); return NULL; }
    const AVCodec *codec = avcodec_find_decoder(parameters->codec_id);
    if (!codec) { fail(error, errorSize, AVERROR_DECODER_NOT_FOUND, avcodec_get_name(parameters->codec_id)); return NULL; }
    TVMSpeechAudio *audio = av_mallocz(sizeof *audio);
    if (!audio) { fail(error, errorSize, AVERROR(ENOMEM), "speech"); return NULL; }
    audio->input = input;
    audio->stream = stream;
    audio->notBefore = AV_NOPTS_VALUE;
    audio->pendingStart = AV_NOPTS_VALUE;
    audio->format = -1;
    audio->decoder = avcodec_alloc_context3(codec);
    audio->packet = av_packet_alloc();
    audio->frame = av_frame_alloc();
    int status = audio->decoder && audio->packet && audio->frame ? avcodec_parameters_to_context(audio->decoder, parameters) : AVERROR(ENOMEM);
    if (status >= 0) {
        audio->decoder->pkt_timebase = input->format->streams[stream]->time_base;
        // One thread: the sound is a small part of the work, and the speech model wants the cores.
        audio->decoder->thread_count = 1;
        status = avcodec_open2(audio->decoder, codec, NULL);
    }
    if (status < 0) { fail(error, errorSize, status, "decoder"); tvm_speech_close(audio); return NULL; }
    for (unsigned i = 0; i < input->format->nb_streams; i++) input->format->streams[i]->discard = (int)i == stream ? AVDISCARD_DEFAULT : AVDISCARD_ALL;
    return audio;
}

void tvm_speech_close(TVMSpeechAudio *audio) {
    if (!audio) return;
    avcodec_free_context(&audio->decoder);
    swr_free(&audio->resampler);
    av_channel_layout_uninit(&audio->layout);
    av_packet_free(&audio->packet);
    av_frame_free(&audio->frame);
    av_freep(&audio->pending);
    av_free(audio);
}

int tvm_speech_seek(TVMSpeechAudio *audio, int64_t time) {
    if (!audio) return AVERROR(EINVAL);
    int status = avformat_seek_file(audio->input->format, -1, INT64_MIN, time, time, 0);
    if (status < 0) status = av_seek_frame(audio->input->format, -1, time, AVSEEK_FLAG_BACKWARD);
    avcodec_flush_buffers(audio->decoder);
    swr_free(&audio->resampler);
    audio->format = -1;
    audio->count = 0;
    audio->pendingStart = AV_NOPTS_VALUE;
    audio->notBefore = time;
    audio->ended = 0;
    return status < 0 ? status : 0;
}

static int speech_reserve(TVMSpeechAudio *audio, int more) {
    if (audio->count + more <= audio->capacity) return 0;
    int capacity = FFMAX(audio->capacity * 2, audio->count + more);
    float *grown = av_realloc_array(audio->pending, capacity, sizeof(float));
    if (!grown) return AVERROR(ENOMEM);
    audio->pending = grown;
    audio->capacity = capacity;
    return 0;
}

/// The resampler for this frame's sound: mono, 16 kHz, float.
static int speech_resampler(TVMSpeechAudio *audio, const AVFrame *frame) {
    if (audio->resampler && audio->rate == frame->sample_rate && audio->format == frame->format &&
        !av_channel_layout_compare(&audio->layout, &frame->ch_layout)) return 0;
    swr_free(&audio->resampler);
    av_channel_layout_uninit(&audio->layout);
    int status = av_channel_layout_copy(&audio->layout, &frame->ch_layout);
    if (status < 0) return status;
    if (audio->layout.order == AV_CHANNEL_ORDER_UNSPEC) av_channel_layout_default(&audio->layout, audio->layout.nb_channels);
    AVChannelLayout mono = AV_CHANNEL_LAYOUT_MONO;
    status = swr_alloc_set_opts2(&audio->resampler, &mono, AV_SAMPLE_FMT_FLT, TVM_SPEECH_RATE, &audio->layout, frame->format,
                                 frame->sample_rate, 0, NULL);
    if (status < 0 || (status = swr_init(audio->resampler)) < 0) { swr_free(&audio->resampler); return status; }
    audio->rate = frame->sample_rate;
    audio->format = frame->format;
    return 0;
}

/// Adds one decoded frame to `pending`, at its own time: a gap in the sound (a missing stretch) becomes silence, so the
/// samples keep the file's clock.
static int speech_add(TVMSpeechAudio *audio, AVFrame *frame) {
    int status = speech_resampler(audio, frame);
    if (status < 0) return status;
    const AVStream *stream = audio->input->format->streams[audio->stream];
    int64_t time = frame->best_effort_timestamp == AV_NOPTS_VALUE ? AV_NOPTS_VALUE
        : av_rescale_q(frame->best_effort_timestamp, stream->time_base, AV_TIME_BASE_Q);
    if (audio->count > 0 && time != AV_NOPTS_VALUE) {
        int64_t expected = audio->pendingStart + (int64_t)audio->count * 1000000 / TVM_SPEECH_RATE;
        int64_t gap = time - expected;
        // Up to 10 s of missing sound is filled with silence; a jump back, or a longer gap, keeps the samples together.
        if (gap > 250000 && gap < 10000000) {
            int silence = (int)(gap * TVM_SPEECH_RATE / 1000000);
            if ((status = speech_reserve(audio, silence)) < 0) return status;
            memset(audio->pending + audio->count, 0, (size_t)silence * sizeof(float));
            audio->count += silence;
        }
    }
    int room = swr_get_out_samples(audio->resampler, frame->nb_samples);
    if (room <= 0) return 0;
    if ((status = speech_reserve(audio, room)) < 0) return status;
    uint8_t *target = (uint8_t *)(audio->pending + audio->count);
    int made = swr_convert(audio->resampler, &target, room, (const uint8_t **)frame->extended_data, frame->nb_samples);
    if (made <= 0) return made;
    if (audio->count == 0) {
        audio->pendingStart = time != AV_NOPTS_VALUE ? time : audio->pendingStart != AV_NOPTS_VALUE ? audio->pendingStart
            : (audio->notBefore != AV_NOPTS_VALUE ? audio->notBefore : 0);
        if (audio->notBefore != AV_NOPTS_VALUE) {
            int64_t early = audio->notBefore - audio->pendingStart;
            int drop = early > 0 ? (int)FFMIN((int64_t)made, early * TVM_SPEECH_RATE / 1000000) : 0;
            if (drop >= made) { audio->pendingStart += (int64_t)made * 1000000 / TVM_SPEECH_RATE; return 0; }
            if (drop > 0) {
                memmove(audio->pending, audio->pending + drop, (size_t)(made - drop) * sizeof(float));
                made -= drop;
                audio->pendingStart += (int64_t)drop * 1000000 / TVM_SPEECH_RATE;
            }
            audio->notBefore = AV_NOPTS_VALUE;
        }
    }
    audio->count += made;
    return 0;
}

/// Reads and decodes until `pending` holds `wanted` samples or the sound ends.
static int speech_fill(TVMSpeechAudio *audio, int wanted) {
    while (audio->count < wanted && !audio->ended) {
        int status = avcodec_receive_frame(audio->decoder, audio->frame);
        if (status >= 0) {
            status = speech_add(audio, audio->frame);
            av_frame_unref(audio->frame);
            if (status < 0) return status;
            continue;
        }
        if (status == AVERROR_EOF) { audio->ended = 1; break; }
        if (status != AVERROR(EAGAIN)) return status;
        status = av_read_frame(audio->input->format, audio->packet);
        if (status == AVERROR_EOF) { avcodec_send_packet(audio->decoder, NULL); continue; }
        if (status < 0) return status;
        if (audio->packet->stream_index == audio->stream) {
            status = avcodec_send_packet(audio->decoder, audio->packet);
            // A damaged packet is skipped, as a player would.
            if (status < 0 && status != AVERROR(EAGAIN) && status != AVERROR_INVALIDDATA) { av_packet_unref(audio->packet); return status; }
        }
        av_packet_unref(audio->packet);
    }
    return 0;
}

int tvm_speech_read(TVMSpeechAudio *audio, float *out, int capacity, int64_t *start) {
    if (!audio || !out || capacity <= 0) return AVERROR(EINVAL);
    int status = speech_fill(audio, capacity);
    if (status < 0 && audio->count == 0) return status;
    int count = FFMIN(capacity, audio->count);
    if (count == 0) return 0;
    memcpy(out, audio->pending, (size_t)count * sizeof(float));
    if (start) *start = audio->pendingStart;
    memmove(audio->pending, audio->pending + count, (size_t)(audio->count - count) * sizeof(float));
    audio->count -= count;
    audio->pendingStart += (int64_t)count * 1000000 / TVM_SPEECH_RATE;
    return count;
}
