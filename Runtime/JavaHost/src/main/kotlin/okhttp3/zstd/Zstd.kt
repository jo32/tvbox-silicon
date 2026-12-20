package okhttp3.zstd

import okhttp3.CompressionInterceptor
import okio.BufferedSource
import okio.Source

/**
 * Stands in for okhttp-zstd, which the host does not ship: its decoder is native code
 * (zstd-kmp over JNI) that the embedded iOS/tvOS JVM cannot load. keiyoushi's core still
 * builds `CompressionInterceptor(Gzip, …, Brotli, Zstd)`, so the class must exist.
 *
 * `CompressionInterceptor` sends every algorithm's encoding in Accept-Encoding and decodes
 * a response by its Content-Encoding. This one is "identity" (RFC 9110: no transformation),
 * so zstd is never asked for, a server never has a reason to send it, and an "identity"
 * response passes through unchanged.
 */
object Zstd : CompressionInterceptor.DecompressionAlgorithm {
    override val encoding: String get() = "identity"

    override fun decompress(compressedSource: BufferedSource): Source = compressedSource
}
