package eu.kanade.tachiyomi.util

import android.graphics.Bitmap
import okhttp3.Response
import org.jsoup.Jsoup
import org.jsoup.nodes.Document
import java.io.InputStream

/** Parses this response as an HTML document, resolving relative URLs against the request. */
fun Response.asJsoup(html: String? = null): Document {
    val body = html ?: body.string()
    return Jsoup.parse(body, request.url.toString())
}

object ImageDecoder {
    fun decode(stream: InputStream): Bitmap =
        throw UnsupportedOperationException("ImageDecoder is not available in this host")
}
