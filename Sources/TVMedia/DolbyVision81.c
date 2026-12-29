#include "TVMedia.h"

#include <stdlib.h>
#include <string.h>

// Dolby Vision 7 as 8.1. Profile 7 (Blu-ray) is an HDR10 base layer, an enhancement layer (NAL units of type 63) that
// Apple devices don't decode, and an RPU (type 62) per frame telling how the two make a 12-bit picture. Without the
// enhancement layer it is profile 8.1: the same base layer and RPU, rewritten as dovi_tool's mode 2 does it (MIT,
// quietvoid/dovi_tool, DoviRpu::convert_with_mode(To81)): the residual is switched off and its quantizer parameters
// left out, a full enhancement layer's mapping (which only made sense with the residual) becomes an identity, and the
// display management metadata get profile 8.1's colour coefficients. Its extension blocks (the scene's brightness,
// trims) are kept as they are.

typedef struct { const uint8_t *data; size_t bits, at; int bad; } Bits;
typedef struct { uint8_t *data; size_t capacity, at; int bad; } Out;

static uint64_t get(Bits *b, int count) {
    uint64_t value = 0;
    while (count-- > 0) {
        if (b->at >= b->bits) { b->bad = 1; return 0; }
        value = value << 1 | ((b->data[b->at >> 3] >> (7 - (b->at & 7))) & 1);
        b->at++;
    }
    return value;
}

static uint64_t get_ue(Bits *b) {
    int zeros = 0;
    while (!get(b, 1)) if (b->bad || ++zeros > 32) { b->bad = 1; return 0; }
    return ((uint64_t)1 << zeros) - 1 + get(b, zeros);
}

static int64_t get_se(Bits *b) {
    uint64_t code = get_ue(b);
    return code & 1 ? (int64_t)((code + 1) >> 1) : -(int64_t)(code >> 1);
}

static void put(Out *o, uint64_t value, int count) {
    while (count-- > 0) {
        if (o->at >= o->capacity * 8) { o->bad = 1; return; }
        uint8_t *byte = o->data + (o->at >> 3);
        int shift = 7 - (int)(o->at & 7);
        if (shift == 7) *byte = 0;
        *byte |= (uint8_t)(((value >> count) & 1) << shift);
        o->at++;
    }
}

static void put_ue(Out *o, uint64_t value) {
    int length = 0;
    for (uint64_t rest = value + 1; rest; rest >>= 1) length++;
    put(o, 0, length - 1);
    put(o, value + 1, length);
}

static void put_se(Out *o, int64_t value) { put_ue(o, value > 0 ? 2 * (uint64_t)value - 1 : 2 * (uint64_t)-value); }

/// Copies the bits of `b` between `from` and `to` as they are.
static void copy_bits(Out *o, const Bits *b, size_t from, size_t to) {
    Bits read = *b;
    read.at = from;
    while (read.at < to) {
        int count = to - read.at > 32 ? 32 : (int)(to - read.at);
        put(o, get(&read, count), count);
    }
}

/// Dolby's RPU checksum: CRC-32/MPEG-2.
static uint32_t rpu_crc(const uint8_t *data, size_t size) {
    uint32_t crc = 0xffffffff;
    for (size_t i = 0; i < size; i++) {
        crc ^= (uint32_t)data[i] << 24;
        for (int bit = 0; bit < 8; bit++) crc = crc & 0x80000000 ? crc << 1 ^ 0x04c11db7 : crc << 1;
    }
    return crc;
}

/// A profile 7 RPU (`rpu`: the 0x19 prefix to the 0x80 end, emulation prevention removed) as profile 8.1, into `out`.
/// Returns its size, 0 when it isn't profile 7's (it stays as it is), -1 when it can't be read.
static long rpu_p81(const uint8_t *rpu, size_t size, uint8_t *out, size_t capacity) {
    size_t end = size;
    while (end > 0 && rpu[end - 1] == 0) end--;
    if (end < 7 || rpu[0] != 0x19 || rpu[end - 1] != 0x80) return -1;
    const size_t crcAt = end - 5;
    const uint32_t crc = (uint32_t)rpu[crcAt] << 24 | (uint32_t)rpu[crcAt + 1] << 16 | (uint32_t)rpu[crcAt + 2] << 8 | rpu[crcAt + 3];
    if (rpu_crc(rpu + 1, crcAt - 1) != crc) return -1;
    Bits b = {rpu, crcAt * 8, 8, 0};
    Out o = {out, capacity, 0, 0};

    // rpu_data_header: profile 7 is vdr_rpu_profile 1 with a residual from a spatially resampled layer, 12 bits deep.
    unsigned type = (unsigned)get(&b, 6), format = (unsigned)get(&b, 11), profile = (unsigned)get(&b, 4), level = (unsigned)get(&b, 4);
    if (type != 2 || !get(&b, 1) || (format & 0x700) || profile != 1) return b.bad ? -1 : 0;
    unsigned chromaFilter = (unsigned)get(&b, 1), coefType = (unsigned)get(&b, 2);
    uint64_t denom = coefType == 0 ? get_ue(&b) : 0;
    unsigned normalized = (unsigned)get(&b, 2), fullRange = (unsigned)get(&b, 1);
    uint64_t blDepth = get_ue(&b) + 8, elCode = get_ue(&b), vdrDepth = get_ue(&b) + 8;
    unsigned spatial = (unsigned)get(&b, 1), reserved = (unsigned)get(&b, 3), elSpatial = (unsigned)get(&b, 1), noResidual = (unsigned)get(&b, 1);
    unsigned dmPresent = (unsigned)get(&b, 1), usePrevious = (unsigned)get(&b, 1);
    uint64_t previous = usePrevious ? get_ue(&b) : 0;
    if (b.bad || coefType > 1 || denom > 32 || blDepth > 16 || (elCode & 0xff) + 8 > 16) return -1;
    if (!elSpatial || noResidual || vdrDepth != 12) return 0;
    const int coefBits = coefType == 0 ? (int)denom : 32, elDepth = (int)(elCode & 0xff) + 8;
    put(&o, 0x19, 8);
    put(&o, type, 6); put(&o, format, 11); put(&o, profile, 4); put(&o, level, 4); put(&o, 1, 1);
    put(&o, chromaFilter, 1); put(&o, coefType, 2);
    if (coefType == 0) put_ue(&o, denom);
    put(&o, normalized, 2); put(&o, fullRange, 1);
    put_ue(&o, blDepth - 8); put_ue(&o, elCode); put_ue(&o, vdrDepth - 8);
    put(&o, spatial, 1); put(&o, reserved, 3);
    put(&o, 0, 1);   // el_spatial_resampling_filter_flag
    put(&o, 1, 1);   // disable_residual_flag
    put(&o, dmPresent, 1); put(&o, usePrevious, 1);
    if (usePrevious) put_ue(&o, previous);

    // rpu_data_mapping, unless the frame reuses an earlier one (already rewritten).
    if (!usePrevious) {
        const size_t start = b.at;
        get_ue(&b); get_ue(&b); get_ue(&b);   // vdr_rpu_id, mapping_color_space, mapping_chroma_format_idc
        const size_t pivotsAt = b.at;
        int pieces[3];
        for (int c = 0; c < 3; c++) {
            uint64_t pivots = get_ue(&b) + 2;
            if (pivots > 9) return -1;
            pieces[c] = (int)pivots - 1;
            for (uint64_t i = 0; i < pivots; i++) get(&b, (int)blDepth);
        }
        const size_t quantizerAt = b.at;
        if (get(&b, 3) != 0) return -1;   // nlq_method_idc: only the linear dead zone exists
        get(&b, (int)blDepth); get(&b, (int)blDepth);
        get_ue(&b); get_ue(&b);   // num_x_partitions_minus1, num_y_partitions_minus1
        const size_t curvesAt = b.at;
        for (int c = 0; c < 3; c++) {
            for (int piece = 0; piece < pieces[c]; piece++) {
                uint64_t method = get_ue(&b);
                if (method == 0) {
                    uint64_t order = get_ue(&b);
                    if (order > 1 || (order == 0 && get(&b, 1))) return -1;   // linear interpolation: never written
                    for (uint64_t i = 0; i < order + 2; i++) { if (coefType == 0) get_se(&b); get(&b, coefBits); }
                } else if (method == 1) {
                    uint64_t order = get(&b, 2);
                    if (order > 2) return -1;
                    if (coefType == 0) get_se(&b);
                    get(&b, coefBits);
                    for (uint64_t i = 0; i < (order + 1) * 7; i++) { if (coefType == 0) get_se(&b); get(&b, coefBits); }
                } else return -1;
                if (b.bad) return -1;
            }
        }
        const size_t curvesEnd = b.at;
        // A minimal enhancement layer (MEL) adds nothing: every offset and range zero, every maximum exactly one.
        int minimal = coefType == 0;
        for (int c = 0; c < 3; c++) {
            if (get(&b, elDepth) != 0) minimal = 0;
            if (coefType == 0 && get_ue(&b) != 1) minimal = 0;
            if (get(&b, coefBits) != 0) minimal = 0;
            for (int i = 0; i < 2; i++) {   // linear_deadzone_slope, linear_deadzone_threshold
                if (coefType == 0 && get_ue(&b) != 0) minimal = 0;
                if (get(&b, coefBits) != 0) minimal = 0;
            }
        }
        if (b.bad) return -1;
        copy_bits(&o, &b, start, pivotsAt);
        if (minimal) {
            copy_bits(&o, &b, pivotsAt, quantizerAt);
            put_ue(&o, 0); put_ue(&o, 0);
            copy_bits(&o, &b, curvesAt, curvesEnd);
        } else {
            for (int c = 0; c < 3; c++) { put_ue(&o, 0); put(&o, 0, (int)blDepth); put(&o, 1023, (int)blDepth); }
            put_ue(&o, 0); put_ue(&o, 0);
            for (int c = 0; c < 3; c++) {
                put_ue(&o, 0); put_ue(&o, 0); put(&o, 0, 1);   // polynomial, first order, no interpolation
                if (coefType == 0) put_se(&o, 0);
                put(&o, 0, coefBits);
                if (coefType == 0) put_se(&o, 1);
                put(&o, coefType == 0 ? 0 : 0x3f800000, coefBits);   // 1.0
            }
        }
    }

    // vdr_dm_data_payload: its fixed part (absent when compressed) takes profile 8.1's coefficients.
    if (dmPresent) {
        for (int i = 0; i < 3; i++) put_ue(&o, get_ue(&b));   // affected/current_dm_metadata_id, scene_refresh_flag
        if (reserved != 1) {
            static const int16_t yccToRgb[9] = {9574, 0, 13802, 9574, -1540, -5348, 9574, 17610, 0};
            static const uint32_t yccOffsets[3] = {16777216, 134217728, 134217728};
            static const int16_t rgbToLms[9] = {7222, 8771, 390, 2654, 12430, 1300, 0, 422, 15962};
            for (int i = 0; i < 9 + 3 + 9; i++) get(&b, i >= 9 && i < 12 ? 32 : 16);
            for (int i = 0; i < 9; i++) put(&o, (uint16_t)yccToRgb[i], 16);
            for (int i = 0; i < 3; i++) put(&o, yccOffsets[i], 32);
            for (int i = 0; i < 9; i++) put(&o, (uint16_t)rgbToLms[i], 16);
            put(&o, get(&b, 16 + 16 + 16), 16 + 16 + 16);   // signal_eotf, signal_eotf_param0, signal_eotf_param1
            put(&o, get(&b, 32), 32);   // signal_eotf_param2
            put(&o, get(&b, 5), 5);   // signal_bit_depth
            get(&b, 2); put(&o, 0, 2);   // signal_color_space
            put(&o, get(&b, 2 + 2), 2 + 2);   // signal_chroma_format, signal_full_range_flag
            put(&o, get(&b, 12 + 12 + 10), 12 + 12 + 10);   // source_min_pq, source_max_pq, source_diagonal
        }
        put_ue(&o, get_ue(&b));   // num_ext_blocks
    }
    while (b.at & 7) if (get(&b, 1)) return -1;
    while (o.at & 7) put(&o, 0, 1);
    if (b.bad || o.bad) return -1;
    // From here on everything is byte-aligned: the extension blocks (content light, trims, ...) as they are.
    const size_t from = b.at / 8, rest = crcAt - from, at = o.at / 8;
    if (at + rest + 5 + (size - end) > capacity) return -1;
    memcpy(out + at, rpu + from, rest);
    o.at += rest * 8;
    put(&o, rpu_crc(out + 1, at + rest - 1), 32);
    put(&o, 0x80, 8);
    for (size_t i = end; i < size; i++) put(&o, 0, 8);
    return o.bad ? -1 : (long)(o.at / 8);
}

/// A profile 7 RPU NAL unit (header, then the payload with emulation prevention) as 8.1 into `out`; as rpu_p81.
static long nal_p81(const uint8_t *nal, size_t size, uint8_t *out, size_t capacity) {
    if (size < 3) return -1;
    uint8_t *plain = malloc(2 * size + 64);
    if (!plain) return -1;
    uint8_t *converted = plain + size;
    size_t length = 0;
    for (size_t i = 2; i < size; i++) {
        if (i + 2 < size && nal[i] == 0 && nal[i + 1] == 0 && nal[i + 2] == 3) { plain[length++] = 0; plain[length++] = 0; i += 2; }
        else plain[length++] = nal[i];
    }
    long result = rpu_p81(plain, length, converted, size + 64);
    if (result > 0) {
        size_t at = 0;
        int zeros = 0;
        if (capacity < 2) result = -1;
        else { out[at++] = nal[0]; out[at++] = nal[1]; }
        for (long i = 0; i < result && result > 0; i++) {
            if (zeros >= 2 && converted[i] <= 3) {
                if (at >= capacity) { result = -1; break; }
                out[at++] = 3;
                zeros = 0;
            }
            if (at >= capacity) { result = -1; break; }
            out[at++] = converted[i];
            zeros = converted[i] == 0 ? zeros + 1 : 0;
        }
        if (result > 0) result = (long)at;
    }
    free(plain);
    return result;
}

/// Where the next start code (00 00 01) begins at or after `from`; `size` when there is none.
static size_t start_code(const uint8_t *data, size_t size, size_t from) {
    for (size_t i = from; i + 2 < size; i++) {
        if (data[i + 2] > 1) { i += 2; continue; }
        if (data[i] == 0 && data[i + 1] == 0 && data[i + 2] == 1) return i;
    }
    return size;
}

long tvm_dovi_unit_p81(const uint8_t *data, size_t size, int lengthSize, uint8_t *out, size_t capacity) {
    if (lengthSize < 0 || lengthSize > 4) return -1;
    size_t at = 0, read = 0;
    if (!lengthSize) {
        read = start_code(data, size, 0);
        if (read == size) return -1;
        read += 3;
    }
    while (read < size) {
        size_t nal = read, length;
        if (lengthSize) {
            if (size - read < (size_t)lengthSize) return -1;
            length = 0;
            for (int i = 0; i < lengthSize; i++) length = length << 8 | data[read + i];
            nal = read + lengthSize;
            if (length > size - nal) return -1;
            read = nal + length;
        } else {
            size_t next = start_code(data, size, nal);
            read = next == size ? size : next + 3;
            while (next > nal && data[next - 1] == 0) next--;   // the next start code's leading zero
            length = next - nal;
        }
        if (length < 2) continue;
        const int type = (data[nal] >> 1) & 0x3f;
        if (type == 63) continue;   // the enhancement layer
        const size_t prefix = lengthSize ? (size_t)lengthSize : 4;
        if (at + prefix > capacity) return -2;
        long written = 0;
        if (type == 62) {
            written = nal_p81(data + nal, length, out + at + prefix, capacity - at - prefix);
            if (written < 0 && capacity - at - prefix < 2 * length + 64) return -2;
            if (written < 0) continue;   // an RPU that can't be read is left out with the layer it described
        }
        if (written == 0) {
            if (length > capacity - at - prefix) return -2;
            memcpy(out + at + prefix, data + nal, length);
            written = (long)length;
        }
        if (lengthSize && lengthSize < 4 && (uint64_t)written >> (8 * lengthSize)) continue;
        for (size_t i = 0; i < prefix; i++) out[at + i] = lengthSize ? (uint8_t)((uint64_t)written >> (8 * (prefix - 1 - i))) : i == prefix - 1;
        at += prefix + (size_t)written;
    }
    return (long)at;
}

// MARK: The enhancement layer

// Dolby Vision 7 whole: the base layer is mapped by the RPU's curves to a 12-bit prediction, and a full enhancement
// layer (FEL) adds a residual, its 10-bit picture dequantized (a linear dead zone). The arithmetic is that of
// DoViBaker (MIT, erazortt/DoViBaker, DoViProcessor.cpp), which follows ETSI GS CCM 001.

static int64_t coefficient(Bits *b, int coefType, int denom, int isSigned) {
    if (coefType == 0) {
        int64_t whole = isSigned ? get_se(b) : (int64_t)get_ue(b);
        return whole * ((int64_t)1 << denom) + (int64_t)get(b, denom);
    }
    union { uint32_t bits; float value; } number = {(uint32_t)get(b, 32)};
    return (int64_t)((double)number.value * (double)((int64_t)1 << denom));
}

/// The mapping curves of a frame, from its `mapping_color_space` on: a curve in pieces per component. With `residual` the
/// quantizer of an enhancement layer is declared among them. Returns 0, or -1 when they cannot be read.
static int rpu_curves(Bits *b, int coefType, int denom, int blDepth, int residual, TVMEnhancement *out) {
    get_ue(b); get_ue(b);
    for (int c = 0; c < 3; c++) {
        uint64_t pivots = get_ue(b) + 2;
        if (pivots > 9) return -1;
        out->pivots[c] = (int)pivots;
        unsigned sum = 0;
        for (uint64_t i = 0; i < pivots; i++) { sum += (unsigned)get(b, blDepth); out->pivot[c][i] = (uint16_t)sum; }
    }
    if (residual) {
        if (get(b, 3) != 0) return -1;
        get(b, blDepth); get(b, blDepth);
    }
    get_ue(b); get_ue(b);
    for (int c = 0; c < 3; c++) {
        for (int piece = 0; piece < out->pivots[c] - 1; piece++) {
            uint64_t method = get_ue(b);
            if (method == 0) {
                uint64_t order = get_ue(b);
                if (order > 1 || (order == 0 && get(b, 1))) return -1;
                out->order[c][piece] = (int)order + 1;
                for (uint64_t i = 0; i < order + 2; i++) out->poly[c][piece][i] = coefficient(b, coefType, denom, 1);
            } else if (method == 1) {
                uint64_t order = get(b, 2);
                if (order > 2) return -1;
                out->regression[c][piece] = 1;
                out->order[c][piece] = (int)order + 1;
                out->mmrConstant[c][piece] = coefficient(b, coefType, denom, 1);
                for (uint64_t o = 0; o <= order; o++)
                    for (int i = 0; i < 7; i++) out->mmr[c][piece][o][i] = coefficient(b, coefType, denom, 1);
            } else return -1;
            if (b->bad) return -1;
        }
    }
    return b->bad ? -1 : 0;
}

static int rpu_enhancement(const uint8_t *rpu, size_t size, TVMEnhancement *out) {
    size_t end = size;
    while (end > 0 && rpu[end - 1] == 0) end--;
    if (end < 7 || rpu[0] != 0x19 || rpu[end - 1] != 0x80) return -1;
    const size_t crcAt = end - 5;
    const uint32_t crc = (uint32_t)rpu[crcAt] << 24 | (uint32_t)rpu[crcAt + 1] << 16 | (uint32_t)rpu[crcAt + 2] << 8 | rpu[crcAt + 3];
    if (rpu_crc(rpu + 1, crcAt - 1) != crc) return -1;
    Bits b = {rpu, crcAt * 8, 8, 0};
    unsigned type = (unsigned)get(&b, 6), format = (unsigned)get(&b, 11), profile = (unsigned)get(&b, 4);
    get(&b, 4);
    if (type != 2 || !get(&b, 1) || (format & 0x700) || profile != 1) return b.bad ? -1 : 0;
    get(&b, 1);
    unsigned coefType = (unsigned)get(&b, 2);
    uint64_t denom = coefType == 0 ? get_ue(&b) : 23;
    get(&b, 3);
    uint64_t blDepth = get_ue(&b) + 8, elDepth = (get_ue(&b) & 0xff) + 8, vdrDepth = get_ue(&b) + 8;
    get(&b, 4);
    unsigned elSpatial = (unsigned)get(&b, 1), noResidual = (unsigned)get(&b, 1);
    get(&b, 1);
    unsigned usePrevious = (unsigned)get(&b, 1);
    if (b.bad || coefType > 1 || denom > 23 || blDepth > 10 || elDepth > 10 || blDepth < 8 || elDepth < 8) return -1;
    if (!elSpatial || noResidual || vdrDepth != 12) return 0;
    if (usePrevious) return 2;
    memset(out, 0, sizeof *out);
    out->blDepth = (int)blDepth; out->elDepth = (int)elDepth; out->vdrDepth = (int)vdrDepth; out->denom = (int)denom;
    const int coefBits = (int)denom;
    get_ue(&b);
    if (rpu_curves(&b, (int)coefType, coefBits, (int)blDepth, 1, out) < 0) return -1;
    int minimal = 1;
    for (int c = 0; c < 3; c++) {
        out->offset[c] = (int)get(&b, (int)elDepth);
        out->maximum[c] = coefficient(&b, (int)coefType, coefBits, 0);
        out->slope[c] = coefficient(&b, (int)coefType, coefBits, 0);
        out->threshold[c] = coefficient(&b, (int)coefType, coefBits, 0);
        if (out->offset[c] || out->slope[c] || out->threshold[c] || out->maximum[c] != (int64_t)1 << denom) minimal = 0;
    }
    if (b.bad) return -1;
    return minimal ? 0 : 1;
}

int tvm_dovi_enhancement(const uint8_t *nal, size_t size, TVMEnhancement *out) {
    if (size < 3 || ((nal[0] >> 1) & 0x3f) != 62) return -1;
    uint8_t *plain = malloc(size);
    if (!plain) return -1;
    size_t length = 0;
    for (size_t i = 2; i < size; i++) {
        if (i + 2 < size && nal[i] == 0 && nal[i + 1] == 0 && nal[i + 2] == 3) { plain[length++] = 0; plain[length++] = 0; i += 2; }
        else plain[length++] = nal[i];
    }
    int result = rpu_enhancement(plain, length, out);
    free(plain);
    return result;
}

// MARK: Dolby Vision 5

/// The profile 5 mapping of an RPU without emulation prevention: vdr_rpu_profile 0 on a full-range picture, as FFmpeg
/// tells it too. The colour matrices follow the curves (vdr_dm_data).
static int rpu_reshaping(const uint8_t *rpu, size_t size, TVMReshaping *out) {
    size_t end = size;
    while (end > 0 && rpu[end - 1] == 0) end--;
    if (end < 7 || rpu[0] != 0x19 || rpu[end - 1] != 0x80) return -1;
    const size_t crcAt = end - 5;
    const uint32_t crc = (uint32_t)rpu[crcAt] << 24 | (uint32_t)rpu[crcAt + 1] << 16 | (uint32_t)rpu[crcAt + 2] << 8 | rpu[crcAt + 3];
    if (rpu_crc(rpu + 1, crcAt - 1) != crc) return -1;
    Bits b = {rpu, crcAt * 8, 8, 0};
    unsigned type = (unsigned)get(&b, 6), format = (unsigned)get(&b, 11), profile = (unsigned)get(&b, 4);
    get(&b, 4);
    if (type != 2 || !get(&b, 1) || (format & 0x700) || profile != 0) return b.bad ? -1 : 0;
    get(&b, 1);
    const unsigned coefType = (unsigned)get(&b, 2);
    const uint64_t denom = coefType == 0 ? get_ue(&b) : 23;
    get(&b, 2);
    const unsigned fullRange = (unsigned)get(&b, 1);
    const uint64_t blDepth = get_ue(&b) + 8;
    get_ue(&b); get_ue(&b);
    get(&b, 4);
    get(&b, 1);
    const unsigned noResidual = (unsigned)get(&b, 1), dmPresent = (unsigned)get(&b, 1), usePrevious = (unsigned)get(&b, 1);
    if (b.bad || coefType > 1 || denom > 23 || blDepth > 16) return -1;
    if (!fullRange) return 0;
    if (usePrevious) return 2;
    if (!noResidual || !dmPresent) return -1;
    TVMEnhancement curves;
    memset(&curves, 0, sizeof curves);
    get_ue(&b);
    if (rpu_curves(&b, (int)coefType, (int)denom, (int)blDepth, 0, &curves) < 0) return -1;
    get_ue(&b); get_ue(&b); get_ue(&b);
    float matrix[9], offset[3], lms[9];
    for (int i = 0; i < 9; i++) matrix[i] = (float)(int16_t)get(&b, 16) / 8192;
    for (int i = 0; i < 3; i++) offset[i] = (float)((double)get(&b, 32) / (1 << 28));
    for (int i = 0; i < 9; i++) lms[i] = (float)(int16_t)get(&b, 16) / 16384;
    if (b.bad) return -1;
    memset(out, 0, sizeof *out);
    const float sample = 1.0f / (float)(1 << blDepth), unit = 1.0f / (float)(1 << denom);
    for (int c = 0; c < 3; c++) {
        out->pieces[c] = curves.pivots[c] - 1;
        for (int i = 0; i < curves.pivots[c]; i++) out->pivots[c][i] = curves.pivot[c][i] * sample;
        for (int i = 0; i < out->pieces[c]; i++) {
            out->method[c][i] = curves.regression[c][i];
            if (curves.regression[c][i]) {
                out->order[c][i] = curves.order[c][i];
                out->mmrConstant[c][i] = curves.mmrConstant[c][i] * unit;
                for (int j = 0; j < curves.order[c][i]; j++)
                    for (int k = 0; k < 7; k++) out->mmr[c][i][j][k] = curves.mmr[c][i][j][k] * unit;
            } else {
                for (int k = 0; k <= curves.order[c][i]; k++) out->poly[c][i][k] = curves.poly[c][i][k] * unit;
            }
        }
    }
    memcpy(out->offset, offset, sizeof offset);
    memcpy(out->toLMS, matrix, sizeof matrix);
    tvm_dovi_to_rgb(lms, out->toRGB);
    return 1;
}

int tvm_dovi_reshaping(const uint8_t *rpu, size_t size, TVMReshaping *out) {
    int result = rpu_reshaping(rpu, size, out);
    if (result >= 0 || size < 3) return result;
    // As it lies in the stream, with emulation prevention.
    uint8_t *plain = malloc(size);
    if (!plain) return -1;
    size_t length = 0;
    for (size_t i = 0; i < size; i++) {
        if (i + 2 < size && rpu[i] == 0 && rpu[i + 1] == 0 && rpu[i + 2] == 3) { plain[length++] = 0; plain[length++] = 0; i += 2; }
        else plain[length++] = rpu[i];
    }
    result = rpu_reshaping(plain, length, out);
    free(plain);
    return result;
}

void tvm_dovi_to_rgb(const float lms[9], float rgb[9]) {
    // Dolby's LMS is BT.2020-referred Hunt-Pointer-Estevez LMS after the RPU's own matrix; this is its way back to RGB.
    static const double hpe[9] = {3.064396767855625, -2.165961226711146, 0.1015574148869036,
                                  -0.65613130540261551, 1.7855694129834121, -0.12943951030147041,
                                  0.017360633500538487, -0.047244531564539943, 1.0298894699757705};
    for (int i = 0; i < 3; i++) {
        for (int j = 0; j < 3; j++) {
            double sum = 0;
            for (int k = 0; k < 3; k++) sum += hpe[i * 3 + k] * lms[k * 3 + j];
            rgb[i * 3 + j] = (float)sum;
        }
    }
}

int tvm_enhancement_predict(const TVMEnhancement *m, int c, int bl, int y, int u, int v) {
    const int last = m->pivots[c] - 1;
    if (last < 1) return bl << (16 - m->blDepth);
    int piece = last - 1;
    for (int i = 0; i < last - 1; i++) if (bl < m->pivot[c][i + 1]) { piece = i; break; }
    if (!m->regression[c][piece]) {
        int64_t s = bl < m->pivot[c][0] ? m->pivot[c][0] : bl > m->pivot[c][last] ? m->pivot[c][last] : bl;
        int64_t power = 1, sum = 0;
        int shift = 20;
        for (int i = 0; i <= m->order[c][piece]; i++) {
            sum += shift >= 0 ? m->poly[c][piece][i] * (power << shift) : m->poly[c][piece][i] * power >> -shift;
            power *= s;
            shift -= m->blDepth;
        }
        if (sum < 0) sum = 0;
        sum >>= 4 + m->denom;
        return sum > 0xffff ? 0xffff : (int)sum;
    }
    const double scale = 1.0 / (double)(1 << m->blDepth), unit = 1.0 / (double)((int64_t)1 << m->denom);
    const double a = y * scale, d = u * scale, e = v * scale;
    const double terms[7] = {a, d, e, a * d, a * e, d * e, a * d * e};
    double sum = (double)m->mmrConstant[c][piece] * unit;
    for (int o = 0; o < m->order[c][piece]; o++)
        for (int i = 0; i < 7; i++) {
            double term = terms[i];
            for (int k = 0; k < o; k++) term *= terms[i];
            sum += (double)m->mmr[c][piece][o][i] * unit * term;
        }
    sum = sum < 0 ? 0 : sum > 1 ? 1 : sum;
    int value = (int)(sum * 65536.0);
    return value > 0xffff ? 0xffff : value;
}

int tvm_enhancement_residual(const TVMEnhancement *m, int c, int el) {
    int64_t r = el - m->offset[c];
    if (r == 0) return 0;
    const int sign = r < 0 ? -1 : 1, up = 10 - m->elDepth;
    r = ((r << 1) - sign) << up;
    int64_t dq = r * m->slope[c] + (m->threshold[c] << (up + 1)) * sign;
    const int64_t limit = m->maximum[c] << (up + 1);
    if (dq > limit) dq = limit; else if (dq < -limit) dq = -limit;
    const int shift = m->denom - 5 - m->elDepth;
    return (int)(shift >= 0 ? dq >> shift : dq << -shift);
}

int tvm_enhancement_sample(const TVMEnhancement *m, int c, int bl, int el, int y, int u, int v) {
    int h = tvm_enhancement_predict(m, c, bl, y, u, v) + tvm_enhancement_residual(m, c, el);
    h = (h + (1 << (15 - m->vdrDepth))) >> (16 - m->vdrDepth);
    const int most = (1 << m->vdrDepth) - 1;
    return h < 0 ? 0 : h > most ? most : h;
}

long tvm_dovi_layers(const uint8_t *data, size_t size, int lengthSize, uint8_t *layer, size_t capacity,
                     const uint8_t **rpu, size_t *rpuSize) {
    if (lengthSize < 0 || lengthSize > 4) return -1;
    size_t at = 0, read = 0;
    *rpu = NULL; *rpuSize = 0;
    if (!lengthSize) {
        read = start_code(data, size, 0);
        if (read == size) return -1;
        read += 3;
    }
    while (read < size) {
        size_t nal = read, length;
        if (lengthSize) {
            if (size - read < (size_t)lengthSize) return -1;
            length = 0;
            for (int i = 0; i < lengthSize; i++) length = length << 8 | data[read + i];
            nal = read + lengthSize;
            if (length > size - nal) return -1;
            read = nal + length;
        } else {
            size_t next = start_code(data, size, nal);
            read = next == size ? size : next + 3;
            while (next > nal && data[next - 1] == 0) next--;
            length = next - nal;
        }
        if (length < 3) continue;
        const int type = (data[nal] >> 1) & 0x3f;
        if (type == 62) { *rpu = data + nal; *rpuSize = length; }
        if (type != 63) continue;
        // The layer's own NAL unit follows the two bytes that wrap it.
        const size_t inner = length - 2;
        if (at + 4 + inner > capacity) return -2;
        layer[at] = (uint8_t)(inner >> 24); layer[at + 1] = (uint8_t)(inner >> 16); layer[at + 2] = (uint8_t)(inner >> 8); layer[at + 3] = (uint8_t)inner;
        memcpy(layer + at + 4, data + nal + 2, inner);
        at += 4 + inner;
    }
    return (long)at;
}
