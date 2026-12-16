// Makes the separate-layer fixtures (see README.md) from a single-track Dolby Vision 7 file. Build against FFmpeg:
//   clang -O1 -o split split-layers.c $(pkg-config --cflags --libs libavformat libavcodec libavutil)
// Splits a single-track Dolby Vision 7 HEVC (its enhancement layer in NAL units of type 63) into separate layers.
// usage: split IN OUT MODE  (bd: m2ts PIDs 0x1011/0x1015; dual: both tracks marked; dolby: EL track marked only;
//                            bl, blts: base layer only, no DV record, MKV/MP4 or M2TS)
#include <libavformat/avformat.h>
#include <libavutil/dovi_meta.h>
#include <string.h>
#include <stdio.h>
static void put(uint8_t *o, int *n, const uint8_t *nal, int len, int annexb) {
    if (annexb) memcpy(o + *n, "\0\0\0\1", 4);
    else { o[*n] = len >> 24; o[*n + 1] = len >> 16; o[*n + 2] = len >> 8; o[*n + 3] = len; }
    *n += 4; memcpy(o + *n, nal, len); *n += len;
}
static void dovi(AVStream *s, int bl, int el) {
    AVPacketSideData *sd = av_packet_side_data_new(&s->codecpar->coded_side_data, &s->codecpar->nb_coded_side_data,
                                                   AV_PKT_DATA_DOVI_CONF, sizeof(AVDOVIDecoderConfigurationRecord), 0);
    AVDOVIDecoderConfigurationRecord *r = (void *)sd->data; memset(r, 0, sizeof *r);
    r->dv_version_major = 1; r->dv_profile = 7; r->dv_level = 6; r->rpu_present_flag = 1;
    r->el_present_flag = el; r->bl_present_flag = bl; r->dv_bl_signal_compatibility_id = 6;
}
int main(int argc, char **argv) {
    if (argc < 4) return 2;
    const char *mode = argv[3];
    int ts = !strcmp(mode, "bd") || !strcmp(mode, "blts"), wantEL = strcmp(mode, "bl") && strcmp(mode, "blts");
    AVFormatContext *in = NULL, *out = NULL;
    if (avformat_open_input(&in, argv[1], 0, 0) < 0 || avformat_find_stream_info(in, 0) < 0) return 3;
    avformat_alloc_output_context2(&out, NULL, ts ? "mpegts" : NULL, argv[2]);
    int vin = -1, map[64]; AVStream *bl = NULL, *el = NULL;
    for (unsigned i = 0; i < in->nb_streams && i < 64; i++) {
        AVCodecParameters *par = in->streams[i]->codecpar; map[i] = -1;
        if (par->codec_type == AVMEDIA_TYPE_VIDEO && par->codec_id == AV_CODEC_ID_HEVC && vin < 0) {
            vin = i; bl = avformat_new_stream(out, NULL); avcodec_parameters_copy(bl->codecpar, par);
            av_packet_side_data_free(&bl->codecpar->coded_side_data, &bl->codecpar->nb_coded_side_data);
            bl->codecpar->codec_tag = 0; bl->time_base = in->streams[i]->time_base; map[i] = bl->index;
            if (ts) bl->id = 0x1011;
            if (wantEL) {
                el = avformat_new_stream(out, NULL);
                el->codecpar->codec_type = AVMEDIA_TYPE_VIDEO; el->codecpar->codec_id = AV_CODEC_ID_HEVC;
                el->codecpar->width = par->width / 2; el->codecpar->height = par->height / 2;
                el->time_base = in->streams[i]->time_base; el->avg_frame_rate = in->streams[i]->avg_frame_rate;
                if (ts) el->id = 0x1015;
            }
        } else if (par->codec_type == AVMEDIA_TYPE_AUDIO && avformat_query_codec(out->oformat, par->codec_id, FF_COMPLIANCE_NORMAL) == 1) {
            AVStream *a = avformat_new_stream(out, NULL); avcodec_parameters_copy(a->codecpar, par);
            a->codecpar->codec_tag = 0; a->time_base = in->streams[i]->time_base; map[i] = a->index;
            if (ts) a->id = 0x1100 + a->index;
        }
    }
    if (vin < 0) return 4;
    if (!strcmp(mode, "dual")) { dovi(bl, 1, 1); dovi(el, 0, 1); }
    if (!strcmp(mode, "dolby")) dovi(el, 0, 1);
    const AVCodecParameters *vp = in->streams[vin]->codecpar;
    const int ls = vp->extradata_size > 22 ? (vp->extradata[21] & 3) + 1 : 4;
    AVPacket *pkt = av_packet_alloc();
    // Matroska has no decode times: make them from the sorted presentation times, shifted to stay before each.
    int64_t *pts = malloc(sizeof(int64_t) * 200000), *dts = malloc(sizeof(int64_t) * 200000); int count = 0;
    while (av_read_frame(in, pkt) >= 0) { if (pkt->stream_index == vin && count < 200000) pts[count++] = pkt->pts; av_packet_unref(pkt); }
    av_seek_frame(in, vin, 0, AVSEEK_FLAG_BACKWARD);
    memcpy(dts, pts, sizeof(int64_t) * count);
    for (int i = 1; i < count; i++) for (int j = i; j > 0 && dts[j - 1] > dts[j]; j--) { int64_t t = dts[j]; dts[j] = dts[j - 1]; dts[j - 1] = t; }
    int64_t shift = 0; for (int i = 0; i < count; i++) if (dts[i] - pts[i] > shift) shift = dts[i] - pts[i];
    for (int i = 0; i < count; i++) dts[i] -= shift;
    int vframe = 0;
    // The EL's parameter sets, from its first access unit, as Annex-B extradata.
    if (el) {
        while (av_read_frame(in, pkt) >= 0) {
            if (pkt->stream_index != vin) { av_packet_unref(pkt); continue; }
            uint8_t *x = malloc(pkt->size * 2); int n = 0;
            for (int at = 0; at + ls <= pkt->size;) {
                int len = 0; for (int k = 0; k < ls; k++) len = len << 8 | pkt->data[at + k];
                const uint8_t *nal = pkt->data + at + ls; at += ls + len;
                if (((nal[0] >> 1) & 63) == 63 && len > 2) { int t = (nal[2] >> 1) & 63; if (t >= 32 && t <= 34) put(x, &n, nal + 2, len - 2, 1); }
            }
            el->codecpar->extradata = av_mallocz(n + AV_INPUT_BUFFER_PADDING_SIZE); memcpy(el->codecpar->extradata, x, n);
            el->codecpar->extradata_size = n; free(x); av_packet_unref(pkt); break;
        }
        av_seek_frame(in, vin, 0, AVSEEK_FLAG_BACKWARD);
    }
    out->strict_std_compliance = FF_COMPLIANCE_UNOFFICIAL;
    AVDictionary *opts = NULL;
    if (ts) av_dict_set(&opts, "mpegts_m2ts_mode", "1", 0);
    if (!(out->oformat->flags & AVFMT_NOFILE) && avio_open(&out->pb, argv[2], AVIO_FLAG_WRITE) < 0) return 5;
    if (avformat_write_header(out, &opts) < 0) return 6;
    int frames = 0;
    while (av_read_frame(in, pkt) >= 0) {
        int o = pkt->stream_index < 64 ? map[pkt->stream_index] : -1;
        if (o < 0) { av_packet_unref(pkt); continue; }
        AVRational tb = in->streams[pkt->stream_index]->time_base;
        if (pkt->stream_index == vin) {
            AVPacket *b = av_packet_alloc(), *e = av_packet_alloc();
            av_new_packet(b, pkt->size); av_new_packet(e, pkt->size + 64);
            int nb = 0, ne = 0;
            for (int at = 0; at + ls <= pkt->size;) {
                int len = 0; for (int k = 0; k < ls; k++) len = len << 8 | pkt->data[at + k];
                const uint8_t *nal = pkt->data + at + ls; at += ls + len;
                int t = (nal[0] >> 1) & 63;
                if (t == 63 && len > 2) put(e->data, &ne, nal + 2, len - 2, 1);
                else if (t == 62) put(e->data, &ne, nal, len, 1);
                else put(b->data, &nb, nal, len, 0);
            }
            b->size = nb; e->size = ne;
            if (vframe < count) pkt->dts = dts[vframe]; vframe++;
            av_packet_copy_props(b, pkt); av_packet_copy_props(e, pkt);
            b->stream_index = bl->index; av_packet_rescale_ts(b, tb, bl->time_base);
            if (el && ne) { e->stream_index = el->index; av_packet_rescale_ts(e, tb, el->time_base); }
            if (av_interleaved_write_frame(out, b) < 0) return 7;
            if (el && ne && av_interleaved_write_frame(out, e) < 0) return 8;
            av_packet_free(&b); av_packet_free(&e); frames++;
        } else {
            pkt->stream_index = o; av_packet_rescale_ts(pkt, tb, out->streams[o]->time_base);
            av_interleaved_write_frame(out, pkt);
        }
        av_packet_unref(pkt);
    }
    av_write_trailer(out);
    if (!(out->oformat->flags & AVFMT_NOFILE)) avio_closep(&out->pb);
    fprintf(stderr, "frames %d\n", frames);
    return 0;
}
