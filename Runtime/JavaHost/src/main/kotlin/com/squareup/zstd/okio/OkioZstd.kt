@file:JvmName("OkioZstd")

package com.squareup.zstd.okio

import okio.BufferedSource
import java.io.IOException
import okio.Sink
import okio.Source
import okio.buffer

/*
 * Stands in for zstd-kmp's okio functions, which the host does not ship: they call native
 * code (JNI) that the embedded iOS/tvOS JVM cannot load. keiyoushi's core uses them only
 * for its own on-disk filter cache (`filters.json.zst` in the source's profile), which it
 * writes and reads back itself, so here that cache is simply kept uncompressed. Real zstd
 * data (a cache written by a host that had real zstd) is refused with an IOException, as an
 * unreadable cache, rather than handed on as garbage.
 */

private const val ZSTD_MAGIC = 0xFD2FB528.toInt()

fun Sink.zstdCompress(): Sink = this

fun Source.zstdDecompress(): Source {
    val buffered: BufferedSource = this.buffer()
    if (buffered.request(4) && buffered.peek().readIntLe() == ZSTD_MAGIC) {
        buffered.close()
        throw IOException("zstd data is not supported by this host")
    }
    return buffered
}
